// A program started beside the app on Windows, without a window.
//
// The app is a program with windows and has no console. A program for the console that such
// an app starts (the model's helper, the system's tar) is given a console of its own by
// Windows, and that console is a window: it came up on the screen whenever the model was
// used. Foundation's `Process` has no way to say otherwise, so these programs are started
// here, with CreateProcessW and CREATE_NO_WINDOW. What they print comes through a pipe.
#if os(Windows)
import Foundation
import WinSDK

/// A child process without a window; what `Process` is used for elsewhere, by the same names.
public final class WindowlessProcess: @unchecked Sendable {
    public var executableURL: URL?
    public var arguments: [String] = []
    /// `nil`: this process's own.
    public var environment: [String: String]?
    public var currentDirectoryURL: URL?
    /// What the program prints (standard output and standard error together), as it comes, on a thread of its own.
    /// Its standard input is empty.
    public var output: (@Sendable (Data) -> Void)?
    /// The program does work somebody waits for: it is started with normal priority, whatever this process has, and
    /// Windows is told not to slow it down to save power. Windows decides by itself how fast a process may run
    /// (its "quality of service") from the window it or its parent owns: in focus, visible, or neither; on battery
    /// a process whose window is covered or minimized is given the most frugal processor frequency and the
    /// efficient cores. The model's helper computes for minutes while the person may look at another window.
    /// (SetProcessInformation, ProcessPowerThrottling: the control mask names the execution speed and the state
    /// mask is 0, which Windows' documentation calls HighQoS.)
    public var fullSpeed = false
    /// What Windows says of the process after it was started: its priority class and its power throttling.
    public private(set) var speed = ""
    public private(set) var processIdentifier: Int32 = 0

    private let lock = NSLock()
    private var process: HANDLE?
    private let read = DispatchGroup()
    /// One start at a time: a handle that is made to be inherited by one child must not be inherited by another
    /// that is started in the same moment (it would keep the first one's pipe open after it has ended).
    private static let starting = NSLock()

    public init() {}

    deinit {
        if let process { CloseHandle(process) }
    }

    public struct Failure: Error, LocalizedError {
        public let what: String
        public var errorDescription: String? { what }
    }

    /// One argument as the C runtime of the program that is started takes a command line apart.
    static func quoted(_ argument: String) -> String {
        if !argument.isEmpty, !argument.contains(where: { $0 == " " || $0 == "\t" || $0 == "\"" }) { return argument }
        var result = "\"", backslashes = 0
        for character in argument {
            if character == "\\" {
                backslashes += 1
            } else if character == "\"" {
                result += String(repeating: "\\", count: backslashes * 2 + 1) + "\""
                backslashes = 0
            } else {
                result += String(repeating: "\\", count: backslashes) + String(character)
                backslashes = 0
            }
        }
        return result + String(repeating: "\\", count: backslashes * 2) + "\""
    }

    public func run() throws {
        guard let executableURL else { throw Failure(what: "no program was named") }
        let program = executableURL.path.replacingOccurrences(of: "/", with: "\\")
        var line: [WCHAR] = Array(([program] + arguments).map(WindowlessProcess.quoted).joined(separator: " ").utf16) + [0]
        // The environment as one block: NAME=value, each ended by a zero, the block by one more.
        var block: [WCHAR]?
        if let environment {
            var all: [WCHAR] = []
            for (name, value) in environment.sorted(by: { $0.key.uppercased() < $1.key.uppercased() }) { all += Array("\(name)=\(value)".utf16) + [0] }
            if all.isEmpty { all.append(0) }
            all.append(0)
            block = all
        }
        let folder: [WCHAR]? = currentDirectoryURL.map { Array($0.path.replacingOccurrences(of: "/", with: "\\").utf16) + [0] }

        WindowlessProcess.starting.lock()
        defer { WindowlessProcess.starting.unlock() }
        var inherited = SECURITY_ATTRIBUTES()
        inherited.nLength = DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size)
        inherited.bInheritHandle = true
        var readEnd: HANDLE?, writeEnd: HANDLE?
        guard CreatePipe(&readEnd, &writeEnd, &inherited, 0), let readEnd, let writeEnd else { throw Failure(what: "no pipe (error \(GetLastError()))") }
        // (Our end is ours alone.)
        SetHandleInformation(readEnd, DWORD(0x1) /* HANDLE_FLAG_INHERIT */, 0)
        var nothingName: [WCHAR] = Array("NUL".utf16) + [0]
        // (0x80000000: GENERIC_READ; 3: shared for reading and writing; 3: OPEN_EXISTING.)
        let nothing = CreateFileW(&nothingName, DWORD(0x8000_0000), DWORD(3), &inherited, DWORD(3), 0, nil)
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        startup.dwFlags = DWORD(0x100) /* STARTF_USESTDHANDLES */
        startup.hStdInput = nothing
        startup.hStdOutput = writeEnd
        startup.hStdError = writeEnd
        var information = PROCESS_INFORMATION()
        // (0x08000000: CREATE_NO_WINDOW, the point of all this; 0x400: CREATE_UNICODE_ENVIRONMENT.)
        // (0x20: NORMAL_PRIORITY_CLASS, instead of what this process happens to have.)
        let flags = DWORD(0x0800_0000 | 0x400 | (fullSpeed ? 0x20 : 0))
        let started: Bool
        switch (block, folder) {
        case (var block?, let folder?): started = folder.withUnsafeBufferPointer { CreateProcessW(nil, &line, nil, nil, true, flags, &block, $0.baseAddress, &startup, &information) }
        case (var block?, nil): started = CreateProcessW(nil, &line, nil, nil, true, flags, &block, nil, &startup, &information)
        case (nil, let folder?): started = folder.withUnsafeBufferPointer { CreateProcessW(nil, &line, nil, nil, true, flags, nil, $0.baseAddress, &startup, &information) }
        case (nil, nil): started = CreateProcessW(nil, &line, nil, nil, true, flags, nil, nil, &startup, &information)
        }
        let code = GetLastError()
        // (The child has its own ends now.)
        CloseHandle(writeEnd)
        if let nothing, nothing != INVALID_HANDLE_VALUE { CloseHandle(nothing) }
        guard started else {
            CloseHandle(readEnd)
            throw Failure(what: "\(program) could not be started (error \(code))")
        }
        CloseHandle(information.hThread)
        var said = ""
        if let handle = information.hProcess {
            // (Version 1; 0x1: PROCESS_POWER_THROTTLING_EXECUTION_SPEED.)
            var state = PROCESS_POWER_THROTTLING_STATE()
            let size = DWORD(MemoryLayout<PROCESS_POWER_THROTTLING_STATE>.size)
            if fullSpeed {
                state.Version = 1
                state.ControlMask = 1
                state.StateMask = 0
                if !SetProcessInformation(handle, ProcessPowerThrottling, &state, size) { said += "power throttling could not be set (error \(GetLastError())); " }
            }
            var now = PROCESS_POWER_THROTTLING_STATE()
            now.Version = 1
            let asked = GetProcessInformation(handle, ProcessPowerThrottling, &now, size)
            said += "priority class 0x" + String(GetPriorityClass(handle), radix: 16) + ", power throttling "
                + (asked ? WindowlessProcess.throttling(control: UInt32(now.ControlMask), state: UInt32(now.StateMask)) : "not told (error \(GetLastError()))")
        }
        lock.withLock {
            process = information.hProcess
            processIdentifier = Int32(bitPattern: information.dwProcessId)
            speed = said
        }
        let output = self.output, read = self.read
        read.enter()
        // (A handle names an object of the system's and points at no memory: the thread gets the number, which
        // may go from one thread to another.)
        let readNumber = UInt(bitPattern: readEnd)
        Thread.detachNewThread {
            let readEnd = HANDLE(bitPattern: readNumber)
            var buffer = [UInt8](repeating: 0, count: 16384)
            while true {
                var count: DWORD = 0
                guard ReadFile(readEnd, &buffer, DWORD(buffer.count), &count, nil), count > 0 else { break }
                output?(Data(buffer[0..<Int(count)]))
            }
            CloseHandle(readEnd)
            read.leave()
        }
    }

    /// The two masks of a process's power throttling, in words.
    static func throttling(control: UInt32, state: UInt32) -> String {
        let words: String
        if control & 1 == 0 { words = "left to Windows" } else if state & 1 == 0 { words = "off: always full speed" } else { words = "on: frugal" }
        return "\(words) (control \(control), state \(state))"
    }

    public var isRunning: Bool {
        guard let process = lock.withLock({ process }) else { return false }
        return WaitForSingleObject(process, 0) == 258 /* WAIT_TIMEOUT */
    }

    /// Ends it outright (Windows has no way to ask).
    public func terminate() {
        guard let process = lock.withLock({ process }) else { return }
        TerminateProcess(process, 1)
    }

    /// Until it has ended and what it printed has been handed over. (A program it started itself can still hold
    /// the pipe: that is not waited for longer than a moment.)
    public func waitUntilExit() {
        guard let process = lock.withLock({ process }) else { return }
        WaitForSingleObject(process, 0xFFFF_FFFF)
        _ = read.wait(timeout: .now() + 2)
    }

    public var terminationStatus: Int32 {
        guard let process = lock.withLock({ process }) else { return -1 }
        var code: DWORD = 0
        GetExitCodeProcess(process, &code)
        return Int32(bitPattern: code)
    }
}
#endif
