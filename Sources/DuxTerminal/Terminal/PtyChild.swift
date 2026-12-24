// A program running on a pseudo-terminal of its own: what is behind the terminal mode. The
// program is started by CPty (forkpty, and between fork and exec nothing but system calls);
// this is its output, its input, the size of its window, and its end. It is the small
// portable sibling of LauncherCore's PtyProcess (the Mac app's, which leans on what only
// macOS has); no terminal emulation here.
import CPty
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

public final class PtyChild: @unchecked Sendable {
    /// How the program ended.
    public enum Ending: Equatable, Sendable {
        case exited(Int32)
        case signaled(Int32)

        /// From the status waitpid(2) reports.
        public init(waitStatus status: Int32) {
            let signal = status & 0x7f
            self = signal == 0 ? .exited((status >> 8) & 0xff) : .signaled(signal)
        }
    }

    public struct StartError: Error, LocalizedError, Equatable {
        /// What was being done ("starting /path/duckdb").
        public let action: String
        public let code: Int32
        public var errorDescription: String? { "\(action): \(String(cString: strerror(code)))" }
    }

    public let pid: pid_t
    /// The controlling side of the pseudo-terminal. Closed by the reading thread when it is
    /// done, under the lock; nothing touches it afterwards.
    private let terminal: Int32
    private let lock = NSLock()
    // Under the lock:
    private var closed = false
    private var running = true
    private var ending: Ending?
    private var outputIsOver = false
    private var reported = false
    private var stopReading = false

    private let writeQueue = DispatchQueue(label: "org.duckdb.DuckDB.terminal.pty.write")
    private let onOutput: ([UInt8]) -> Void
    private let onEnd: (Ending) -> Void

    private static let spawnLock = NSLock()

    /// Starts `executable` as the process of a new pseudo-terminal: a session of its own with
    /// that terminal as its controlling terminal, standard input, output and error on it,
    /// nothing else inherited. Throws when the program cannot be started.
    ///
    /// - Parameters:
    ///   - arguments: without the program's own name.
    ///   - onOutput: what the program wrote, in order, on the main queue. The next piece is
    ///     read only when this has returned: a program that prints faster than the screen
    ///     is drawn is slowed down instead of filling memory.
    ///   - onEnd: once, on the main queue, after the last output.
    public init(executable: String, arguments: [String] = [], environment: [String: String], directory: String?, columns: Int, rows: Int,
                onOutput: @escaping ([UInt8]) -> Void, onEnd: @escaping (Ending) -> Void) throws {
        self.onOutput = onOutput
        self.onEnd = onEnd
        var argv: [UnsafeMutablePointer<CChar>?] = ([executable] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var child: pid_t = 0
        var primary: Int32 = -1
        var failedStep: Int32 = 0
        func clamp(_ value: Int) -> UInt16 { UInt16(max(1, min(value, Int(UInt16.max)))) }
        // (One at a time: a program started by another thread meanwhile would inherit this one's descriptors for a moment.)
        Self.spawnLock.lock()
        let code = duckdb_pty_spawn(executable, &argv, &envp, directory, clamp(columns), clamp(rows), 0, 0, &child, &primary, &failedStep)
        Self.spawnLock.unlock()
        guard code == 0 else {
            let action: String
            switch failedStep {
            case DUCKDB_PTY_STEP_DIRECTORY: action = "changing to \(directory ?? "the directory")"
            case DUCKDB_PTY_STEP_EXECUTE: action = "starting \(executable)"
            default: action = "opening a pseudo-terminal"
            }
            throw StartError(action: action, code: code)
        }
        pid = child
        terminal = primary
        // Nothing here waits in a read or a write: both ask first (poll) or try again.
        let flags = fcntl(primary, F_GETFL)
        if flags >= 0 { _ = fcntl(primary, F_SETFL, flags | O_NONBLOCK) }

        let reader = Thread { [self] in readLoop() }
        reader.name = "pty output"
        reader.stackSize = 1 << 20
        reader.start()
        let waiter = Thread { [self] in waitForEnd() }
        waiter.name = "pty wait"
        waiter.stackSize = 256 << 10
        waiter.start()
    }

    private func readLoop() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if lock.withLock({ stopReading }) { break }
            var descriptor = pollfd(fd: terminal, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, 100)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { continue }
            let count = read(terminal, &buffer, buffer.count)
            if count > 0 {
                let piece = Array(buffer[0..<count])
                DispatchQueue.main.sync { onOutput(piece) }
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                // The last program holding the terminal has closed it (Linux says so with EIO).
                break
            }
        }
        lock.lock()
        closed = true
        close(terminal)
        outputIsOver = true
        lock.unlock()
        reportEndIfComplete()
    }

    private func waitForEnd() {
        var status: Int32 = 0
        var waited: pid_t
        repeat { waited = waitpid(pid, &status, 0) } while waited < 0 && errno == EINTR
        // With `running`, under the lock: no signal is sent to a process id that has been
        // collected (and may by now be somebody else's).
        lock.lock()
        running = false
        ending = waited == pid ? Ending(waitStatus: status) : .exited(0)
        lock.unlock()
        // What the program printed last is usually read by now. If something it started
        // still holds the terminal open, the end is reported all the same, a moment later.
        var waitedFor = 0
        while waitedFor < 25, !lock.withLock({ outputIsOver }) {
            usleep(10_000)
            waitedFor += 1
        }
        lock.withLock { stopReading = true }
        // (If the reading thread is still at it, it reports when it has closed the terminal: within a tenth of a second.)
        reportEndIfComplete()
    }

    /// Both threads call this when they are done; the end is reported by the second of them.
    private func reportEndIfComplete() {
        lock.lock()
        guard let ending, outputIsOver, !reported else { return lock.unlock() }
        reported = true
        lock.unlock()
        DispatchQueue.main.async { [self] in onEnd(ending) }
    }

    /// The program has not ended yet.
    public var isRunning: Bool { lock.withLock { running } }

    /// The program reads its keys one by one (a line editor at its prompt), not lines that
    /// the terminal collects for it: what the terminal is set to at this moment.
    public var readsKeysItself: Bool {
        lock.lock(); defer { lock.unlock() }
        guard running, !closed else { return false }
        var settings = termios()
        return tcgetattr(terminal, &settings) == 0 && settings.c_lflag & tcflag_t(ICANON) == 0
    }

    /// What was typed (or pasted): written to the program in order, without blocking the caller.
    public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        writeQueue.async { [self] in
            var offset = 0
            var stalled = 0
            while offset < bytes.count {
                lock.lock()
                guard running, !closed else { lock.unlock(); return }
                let written = bytes[offset...].withUnsafeBytes { systemWrite(terminal, $0.baseAddress!, $0.count) }
                let code = errno
                lock.unlock()
                if written > 0 {
                    offset += written
                    stalled = 0
                } else if code == EAGAIN || code == EINTR {
                    // The program reads nothing just now: the rest waits here (for a minute at most).
                    usleep(2_000)
                    stalled += 1
                    if stalled > 30_000 { return }
                } else {
                    return
                }
            }
        }
    }

    private func systemWrite(_ fd: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.write(fd, pointer, count)
        #elseif canImport(Musl)
        return Musl.write(fd, pointer, count)
        #else
        return Darwin.write(fd, pointer, count)
        #endif
    }

    /// The window has a new size: the terminal is told, and the program gets SIGWINCH.
    public func resize(columns: Int, rows: Int) {
        lock.lock(); defer { lock.unlock() }
        guard running, !closed else { return }
        func clamp(_ value: Int) -> UInt16 { UInt16(max(1, min(value, Int(UInt16.max)))) }
        var size = winsize(ws_row: clamp(rows), ws_col: clamp(columns), ws_xpixel: 0, ws_ypixel: 0)
        #if canImport(Darwin)
        let request: UInt = 0x8008_7467     // TIOCSWINSZ
        #else
        let request: UInt = 0x5414
        #endif
        _ = ioctl(terminal, request, &size)
    }

    /// The window is going away: the program is told so as a terminal does (SIGHUP, to the
    /// whole session's process group), and killed if it is still there after `grace` seconds.
    public func hangUp(killAfter grace: TimeInterval = 2) {
        guard isRunning else { return }
        signalGroup(SIGHUP)
        signalGroup(SIGCONT)
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { [self] in
            signalGroup(SIGKILL)
        }
    }

    /// Only while the program has not been collected: afterwards its process id means nothing.
    private func signalGroup(_ signal: Int32) {
        lock.lock(); defer { lock.unlock() }
        guard running else { return }
        // The program leads its own process group (it leads its session).
        if kill(-pid, signal) != 0 { _ = kill(pid, signal) }
    }

    /// A signal's name as people know it ("SIGKILL"), for saying how a program ended.
    public static func signalName(_ signal: Int32) -> String? {
        let names: [Int32: String] = [SIGHUP: "SIGHUP", SIGINT: "SIGINT", SIGQUIT: "SIGQUIT", SIGILL: "SIGILL", SIGABRT: "SIGABRT", SIGFPE: "SIGFPE",
                                      SIGKILL: "SIGKILL", SIGBUS: "SIGBUS", SIGSEGV: "SIGSEGV", SIGPIPE: "SIGPIPE", SIGTERM: "SIGTERM", SIGTRAP: "SIGTRAP"]
        return names[signal]
    }
}
