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
        input = inWrite
        output = outRead
        let reading = outRead, waiting = information.hProcess
        Thread.detachNewThread { [weak self] in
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
