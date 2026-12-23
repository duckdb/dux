// A program on a pseudo-console of the system's (ConPTY): DuckDB's command line client in Terminal mode.
#if os(Windows)
import Foundation
import WinSDK

/// A program on a pseudo-console: what it prints arrives as bytes on the main queue, what is typed goes to it.
final class PseudoConsole: @unchecked Sendable {
    private var console: HPCON?
    private var input: HANDLE?
    private var output: HANDLE?
    private var process: HANDLE?
    private var processId: DWORD = 0
    private let lock = NSLock()
    private var closed = false
    private var arrived: [UInt8] = []
    /// Both on the main actor. What the program printed comes in the order it was printed.
    var onData: (@MainActor ([UInt8]) -> Void)?
    var onExit: (@MainActor (Int32) -> Void)?

    @MainActor private func deliver() {
        let bytes: [UInt8] = lock.withLock {
            let all = arrived
            arrived = []
            return all
        }
        if !bytes.isEmpty { onData?(bytes) }
    }

    var isRunning: Bool {
        guard let process else { return false }
        return WaitForSingleObject(process, 0) == 258 /* WAIT_TIMEOUT */
    }

    /// Starts `commandLine` (the program first, as the system takes a command line). `nil`: started; else what went wrong.
    func start(commandLine: String, columns: Int, rows: Int, directory: String?) -> String? {
        var inRead: HANDLE?, inWrite: HANDLE?, outRead: HANDLE?, outWrite: HANDLE?
        guard CreatePipe(&inRead, &inWrite, nil, 0), CreatePipe(&outRead, &outWrite, nil, 0) else { return "no pipe (error \(GetLastError()))" }
        var made: HPCON?
        let size = COORD(X: Int16(max(2, columns)), Y: Int16(max(2, rows)))
        let result = CreatePseudoConsole(size, inRead, outWrite, 0, &made)
        guard result >= 0, let made else { return "no pseudo-console (result \(result))" }
        console = made
        // The program is told its console in a list of attributes.
        var bytes: SIZE_T = 0
        InitializeProcThreadAttributeList(nil, 1, 0, &bytes)
        let memory = UnsafeMutableRawPointer.allocate(byteCount: Int(bytes), alignment: 16)
        defer { memory.deallocate() }
        let list = OpaquePointer(memory)
        guard InitializeProcThreadAttributeList(list, 1, 0, &bytes),
              UpdateProcThreadAttribute(list, 0, 0x00020016 /* PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE */, made, SIZE_T(MemoryLayout<HPCON>.size), nil, nil) else {
            return "no attribute list (error \(GetLastError()))"
        }
        defer { DeleteProcThreadAttributeList(list) }
        var startup = STARTUPINFOEXW()
        startup.StartupInfo.cb = DWORD(MemoryLayout<STARTUPINFOEXW>.size)
        startup.lpAttributeList = list
        var information = PROCESS_INFORMATION()
        var line = commandLine.wide
        let folder = directory?.wide
        let started: Bool = withUnsafeMutablePointer(to: &startup) { pointer in
            pointer.withMemoryRebound(to: STARTUPINFOW.self, capacity: 1) { info in
                if let folder {
                    return folder.withUnsafeBufferPointer { CreateProcessW(nil, &line, nil, nil, false, 0x00080000 /* EXTENDED_STARTUPINFO_PRESENT */, nil, $0.baseAddress, info, &information) }
                }
                return CreateProcessW(nil, &line, nil, nil, false, 0x00080000, nil, nil, info, &information)
            }
        }
        // (Our ends of the pipes stay; the console has its own.)
        CloseHandle(inRead)
        CloseHandle(outWrite)
        guard started else {
            let code = GetLastError()
            CloseHandle(inWrite)
            CloseHandle(outRead)
            ClosePseudoConsole(made)
            console = nil
            return "the program could not be started (error \(code))"
        }
        CloseHandle(information.hThread)
        process = information.hProcess
        processId = information.dwProcessId
        input = inWrite
        output = outRead
        // (A handle names an object of the system's and points at no memory: the threads get the number, which
        // may go from one thread to another.)
        let readingNumber = UInt(bitPattern: outRead), waitingNumber = UInt(bitPattern: information.hProcess)
        Thread.detachNewThread { [weak self] in
            let reading = HANDLE(bitPattern: readingNumber)
            var buffer = [UInt8](repeating: 0, count: 16384)
            while true {
                var count: DWORD = 0
                guard ReadFile(reading, &buffer, DWORD(buffer.count), &count, nil), count > 0 else { break }
                guard let self else { break }
                self.lock.withLock { self.arrived.append(contentsOf: buffer[0..<Int(count)]) }
                Task { @MainActor in self.deliver() }
            }
        }
        Thread.detachNewThread { [weak self] in
            let waiting = HANDLE(bitPattern: waitingNumber)
            WaitForSingleObject(waiting, 0xFFFF_FFFF)
            var code: DWORD = 0
            GetExitCodeProcess(waiting, &code)
            // (What it printed last is on its way through the other thread: let it arrive first.)
            Thread.sleep(forTimeInterval: 0.15)
            let ended = Int32(bitPattern: code)
            Task { @MainActor in
                self?.deliver()
                self?.onExit?(ended)
            }
        }
        return nil
    }

    func write(_ bytes: [UInt8]) {
        guard let input, !bytes.isEmpty else { return }
        var written: DWORD = 0
        _ = bytes.withUnsafeBufferPointer { WriteFile(input, $0.baseAddress, DWORD($0.count), &written, nil) }
    }

    // MARK: the console, asked from inside

    /// Does something with the program's console as one of the programs on it: its input and its screen. A
    /// pseudo-console's owner has two pipes and nothing else, so for the moment of the question this process
    /// joins the console the program is on, and leaves it again. `nil`: the program has ended, or the console
    /// could not be joined. (While it is joined, a Ctrl+C typed on that console is not this process's to die of;
    /// and what the system then takes for this process's standard handles is put back.)
    private func inConsole<T>(_ body: (_ input: HANDLE, _ screen: HANDLE) -> T?) -> T? {
        guard isRunning, processId != 0 else { return nil }
        let standard: [DWORD] = [DWORD(bitPattern: -10), DWORD(bitPattern: -11), DWORD(bitPattern: -12)]
        let kept = standard.map { GetStdHandle($0) }
        SetConsoleCtrlHandler(nil, true)
        defer { SetConsoleCtrlHandler(nil, false) }
        guard AttachConsole(processId) else { return nil }
        defer {
            FreeConsole()
            for (which, handle) in zip(standard, kept) { SetStdHandle(which, handle) }
        }
        let invalid = HANDLE(bitPattern: -1)
        func open(_ name: String) -> HANDLE? {
            let handle = name.wide.withUnsafeBufferPointer { CreateFileW($0.baseAddress, 0xC000_0000 /* read and write */, 3 /* shared */, nil, 3 /* OPEN_EXISTING */, 0, nil) }
            return handle == invalid ? nil : handle
        }
        guard let input = open("CONIN$") else { return nil }
        defer { CloseHandle(input) }
        guard let screen = open("CONOUT$") else { return nil }
        defer { CloseHandle(screen) }
        return body(input, screen)
    }

    /// The program reads its keys one by one (a line editor at its prompt), not lines that the console collects
    /// for it: what the console's input is set to at this moment, as the Mac asks its terminal. DuckDB's client
    /// sets the console so while it waits at its prompt and gives it back while a statement runs. `nil`: not known.
    var readsKeysItself: Bool? {
        inConsole { input, _ -> Bool? in
            var mode: DWORD = 0
            guard GetConsoleMode(input, &mode) else { return nil }
            return mode & 0x0002 /* ENABLE_LINE_INPUT */ == 0
        }
    }

    /// Empties the console's own screen and puts its cursor at the beginning, as `cls` does; the pseudo-console
    /// then says so through its pipe, like everything that changes on it. (Emptied only in the window, the
    /// console's screen would still have the lines, and would draw them again when it is next resized.)
    func emptyScreen() -> Bool {
        inConsole { _, screen -> Bool? in
            var information = CONSOLE_SCREEN_BUFFER_INFO()
            guard GetConsoleScreenBufferInfo(screen, &information) else { return false }
            let cells = DWORD(Int(information.dwSize.X) * Int(information.dwSize.Y))
            let home = COORD(X: 0, Y: 0)
            var done: DWORD = 0
            guard FillConsoleOutputCharacterW(screen, WCHAR(0x20), cells, home, &done),
                  FillConsoleOutputAttribute(screen, information.wAttributes, cells, home, &done) else { return false }
            return SetConsoleCursorPosition(screen, home)
        } ?? false
    }

    func resize(columns: Int, rows: Int) {
        guard let console else { return }
        ResizePseudoConsole(console, COORD(X: Int16(max(2, columns)), Y: Int16(max(2, rows))))
    }

    /// Ends the program (closing its console ends what is attached to it) and gives everything back.
    func close() {
        lock.lock()
        let already = closed
        closed = true
        lock.unlock()
        guard !already else { return }
        onData = nil
        onExit = nil
        if let console { ClosePseudoConsole(console) }
        console = nil
        if let process {
            if WaitForSingleObject(process, 1500) == 258 { TerminateProcess(process, 1) }
            CloseHandle(process)
        }
        process = nil
        if let input { CloseHandle(input) }
        if let output { CloseHandle(output) }
        input = nil
        output = nil
    }
}
#endif
