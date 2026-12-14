// The terminal the program runs in: raw mode and the alternate screen for as long as the
// interface is up, its size, reading what is typed (on a thread of its own) and writing
// frames. Whatever ends the program, the terminal is given back as it was.
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

public final class TerminalDevice: @unchecked Sendable {
    public struct Size: Equatable, Sendable {
        public var columns: Int
        public var rows: Int
    }

    private let input: Int32
    private let output: Int32
    private var original = termios()
    private var isRaw = false
    private var reader: Thread?
    private var resizeSource: DispatchSourceSignal?
    private var endSources: [DispatchSourceSignal] = []
    private let lock = NSLock()
    private var paused = false
    /// Mouse reports with every movement of the pointer (for what shows under it), not only with a button down.
    public var reportsPointerMovement = false

    /// Called on the main queue.
    public var onEvents: (([InputEvent]) -> Void)?
    public var onResize: ((Size) -> Void)?
    /// SIGTERM or SIGHUP (the connection is gone): the program should save and leave.
    public var onEndRequest: (() -> Void)?

    /// `nil` when the program is not on a terminal (its input or output is a file or a pipe).
    public init?(input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) {
        guard isatty(input) == 1, isatty(output) == 1 else { return nil }
        self.input = input
        self.output = output
    }

    public var size: Size {
        var window = winsize()
        #if canImport(Darwin)
        let request: UInt = 0x40087468
        #else
        let request: UInt = 0x5413
        #endif
        if ioctl(output, request, &window) == 0, window.ws_col > 0, window.ws_row > 0 {
            return Size(columns: Int(window.ws_col), rows: Int(window.ws_row))
        }
        return Size(columns: 80, rows: 24)
    }

    // What is switched on for the interface, and off again in the opposite order: the
    // alternate screen, mouse reports (buttons, dragging, SGR coordinates), bracketed
    // paste, and the kitty keyboard protocol's first level (keys that the classic bytes
    // cannot tell apart, such as Ctrl+Enter, arrive as sequences).
    private var enterSequence: String {
        "\u{1b}[?1049h\u{1b}[?1000h\u{1b}[?1002h" + (reportsPointerMovement ? "\u{1b}[?1003h" : "") + "\u{1b}[?1006h\u{1b}[?2004h\u{1b}[>1u\u{1b}[?25l"
    }
    static let leaveSequence = "\u{1b}[<u\u{1b}[?2004l\u{1b}[?1006l\u{1b}[?1003l\u{1b}[?1002l\u{1b}[?1000l\u{1b}[0m\u{1b}[0 q\u{1b}[?25h\u{1b}[?1049l"

    public func enter() {
        guard !isRaw else { return }
        tcgetattr(input, &original)
        var raw = original
        cfmakeraw(&raw)
        tcsetattr(input, TCSAFLUSH, &raw)
        isRaw = true
        write(enterSequence)
        Self.armCrashRestore(original, input)
    }

    public func leave() {
        guard isRaw else { return }
        write(Self.leaveSequence)
        tcsetattr(input, TCSAFLUSH, &original)
        isRaw = false
        Self.crashInput = -1
    }

    /// Asks the terminal for its background colour; the answer, when there is one, arrives
    /// as `InputEvent.backgroundColor`.
    public func askBackgroundColor() { write("\u{1b}]11;?\u{1b}\\") }

    /// Puts `text` on the clipboard of the terminal's own machine (OSC 52), which is the
    /// person's also over SSH. Terminals that do not know it ignore it.
    public func copyToClipboard(_ text: String) {
        let encoded = Data(text.utf8).base64EncodedString()
        write("\u{1b}]52;c;\(encoded)\u{1b}\\")
    }

    public func setTitle(_ title: String) {
        let safe = title.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7f }
        write("\u{1b}]2;\(String(String.UnicodeScalarView(safe)))\u{1b}\\")
    }

    public func write(_ text: String) { write(Array(text.utf8)) }

    public func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var offset = 0
        bytes.withUnsafeBytes { buffer in
            while offset < buffer.count {
                let written = Self.systemWrite(output, buffer.baseAddress! + offset, buffer.count - offset)
                if written > 0 { offset += written; continue }
                if written < 0, errno == EINTR || errno == EAGAIN {
                    if errno == EAGAIN { usleep(1000) }
                    continue
                }
                break
            }
        }
    }

    private static func systemWrite(_ fd: Int32, _ pointer: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Glibc)
        return Glibc.write(fd, pointer, count)
        #elseif canImport(Musl)
        return Musl.write(fd, pointer, count)
        #else
        return Darwin.write(fd, pointer, count)
        #endif
    }

    /// Starts the thread that reads the keyboard and the mouse, and watches the window's size.
    public func start() {
        guard reader == nil else { return }
        signal(SIGWINCH, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.onResize?(self.size)
        }
        source.resume()
        resizeSource = source
        for number in [SIGTERM, SIGHUP] {
            signal(number, SIG_IGN)
            let end = DispatchSource.makeSignalSource(signal: number, queue: .main)
            end.setEventHandler { [weak self] in self?.onEndRequest?() }
            end.resume()
            endSources.append(end)
        }
        // (A program started from the interface that writes to a closed pipe must not end it.)
        signal(SIGPIPE, SIG_IGN)
        let thread = Thread { [weak self] in self?.readLoop() }
        thread.name = "terminal input"
        thread.stackSize = 1 << 20
        thread.start()
        reader = thread
    }

    /// While another program has the terminal (never the case for the built-in terminal
    /// mode, which has a terminal of its own): nothing is read here.
    public func pauseReading(_ pause: Bool) {
        lock.lock()
        paused = pause
        lock.unlock()
    }

    private func readLoop() {
        var parser = InputParser()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            var descriptor = pollfd(fd: input, events: Int16(POLLIN), revents: 0)
            // A lone Esc is the key when nothing follows it within a moment.
            let timeout: Int32 = parser.hasPending ? 40 : 500
            let ready = poll(&descriptor, 1, timeout)
            lock.lock()
            let isPaused = paused
            lock.unlock()
            if isPaused { usleep(20_000); continue }
            var events: [InputEvent] = []
            if ready > 0 {
                let count = read(input, &buffer, buffer.count)
                if count > 0 {
                    events = parser.feed(Array(buffer[0..<count]))
                } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                    // The terminal is gone.
                    DispatchQueue.main.async { [weak self] in self?.onEndRequest?() }
                    return
                }
            } else if ready == 0, parser.hasPending {
                events = parser.flush()
            }
            if !events.isEmpty {
                let delivered = events
                DispatchQueue.main.async { [weak self] in self?.onEvents?(delivered) }
            }
        }
    }

    // MARK: - when the program ends in a way nobody planned

    private nonisolated(unsafe) static var crashTermios = termios()
    private nonisolated(unsafe) static var crashInput: Int32 = -1
    private nonisolated(unsafe) static var crashBytes: UnsafeMutablePointer<UInt8>?
    private nonisolated(unsafe) static var crashCount = 0

    /// A trap or a crash would leave the terminal in raw mode with mouse reports on, and the
    /// shell behind it unusable: the handlers put it back (only calls that are safe in a
    /// signal handler) and let the signal take its course.
    private static func armCrashRestore(_ original: termios, _ input: Int32) {
        crashTermios = original
        crashInput = input
        guard crashBytes == nil else { return }
        let bytes = Array(leaveSequence.utf8)
        let pointer = UnsafeMutablePointer<UInt8>.allocate(capacity: bytes.count)
        pointer.initialize(from: bytes, count: bytes.count)
        crashBytes = pointer
        crashCount = bytes.count
        for number in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            signal(number) { number in
                if let bytes = TerminalDevice.crashBytes { _ = TerminalDevice.systemWrite(STDOUT_FILENO, bytes, TerminalDevice.crashCount) }
                if TerminalDevice.crashInput >= 0 { tcsetattr(TerminalDevice.crashInput, TCSANOW, &TerminalDevice.crashTermios) }
                signal(number, SIG_DFL)
                raise(number)
            }
        }
        atexit {
            if let bytes = TerminalDevice.crashBytes, TerminalDevice.crashInput >= 0 {
                _ = TerminalDevice.systemWrite(STDOUT_FILENO, bytes, TerminalDevice.crashCount)
                tcsetattr(TerminalDevice.crashInput, TCSANOW, &TerminalDevice.crashTermios)
            }
        }
    }
}
