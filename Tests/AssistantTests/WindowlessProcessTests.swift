// A program started beside the app on Windows: without a window, with what it prints and how it ended.
#if os(Windows)
import Foundation
import Testing
import WinSDK
@testable import Assistant

@Suite struct AProgramStartedWithoutAWindow {
    private static var system: String { (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32" }

    private final class Said: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func add(_ more: Data) { lock.withLock { data.append(more) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    /// The windows on the desktop that can be seen and belong to a process.
    private static func windows(of pid: Int32) -> Int {
        final class Count { var pid: DWORD = 0; var found = 0 }
        let count = Count()
        count.pid = DWORD(bitPattern: pid)
        let context = Unmanaged.passUnretained(count)
        EnumWindows({ window, parameter in
            let count = Unmanaged<Count>.fromOpaque(UnsafeRawPointer(bitPattern: Int(parameter))!).takeUnretainedValue()
            var owner: DWORD = 0
            GetWindowThreadProcessId(window, &owner)
            if owner == count.pid, IsWindowVisible(window) { count.found += 1 }
            return true
        }, LPARAM(Int(bitPattern: context.toOpaque())))
        return count.found
    }

    @Test func argumentsArriveAsTheyWereGiven() {
        #expect(WindowlessProcess.quoted("plain") == "plain")
        #expect(WindowlessProcess.quoted("") == "\"\"")
        #expect(WindowlessProcess.quoted("C:\\Program Files\\a model.gguf") == "\"C:\\Program Files\\a model.gguf\"")
        #expect(WindowlessProcess.quoted("ends with a backslash\\") == "\"ends with a backslash\\\\\"")
        #expect(WindowlessProcess.quoted("say \"hello\"") == "\"say \\\"hello\\\"\"")
    }

    @Test func whatItPrintsArrivesAndItsEndIsKnown() throws {
        let process = WindowlessProcess(), said = Said()
        process.executableURL = URL(fileURLWithPath: Self.system + "\\cmd.exe")
        process.arguments = ["/d", "/c", "echo %DUX_SAYS% & exit 7"]
        process.environment = ["SystemRoot": ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows", "DUX_SAYS": "two words"]
        process.output = { said.add($0) }
        try process.run()
        process.waitUntilExit()
        #expect(!process.isRunning && process.terminationStatus == 7)
        #expect(said.text.contains("two words"))
    }

    @Test(.timeLimit(.minutes(1))) func itHasNoWindowAndIsEndedWhenToldTo() throws {
        let process = WindowlessProcess()
        process.executableURL = URL(fileURLWithPath: Self.system + "\\ping.exe")
        process.arguments = ["-n", "60", "127.0.0.1"]
        try process.run()
        #expect(process.isRunning && process.processIdentifier != 0)
        Thread.sleep(forTimeInterval: 0.5)
        #expect(Self.windows(of: process.processIdentifier) == 0)
        process.terminate()
        process.waitUntilExit()
        #expect(!process.isRunning)
    }

    @Test func aProgramThatIsNotThereIsAnError() {
        let process = WindowlessProcess()
        process.executableURL = URL(fileURLWithPath: Self.system + "\\no-such-program.exe")
        #expect(throws: WindowlessProcess.Failure.self) { try process.run() }
    }
}
#endif
