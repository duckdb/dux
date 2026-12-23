// The load of dux itself on Windows: the sampler against the system as it is (what must hold whatever the machine
// is doing), and the reading the window asks for, with samples and times the tests make up. Nothing here sleeps
// or holds anything against the clock on the wall: where time matters it is given.
#if os(Windows)
import AppBasics
import Assistant
import Foundation
import Testing
import WinSDK
@testable import DuxCore
@testable import SystemLoad

/// A program of the system's that waits (for a signal nobody sends) until it is ended.
private func waiting() throws -> WindowlessProcess {
    let root = ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows"
    let helper = WindowlessProcess()
    helper.executableURL = URL(fileURLWithPath: root + "\\System32\\waitfor.exe")
    helper.arguments = ["/t", "600", "dux-load-test-\(GetCurrentProcessId())-\(UInt32.random(in: 0..<UInt32.max))"]
    try helper.run()
    return helper
}

@Suite struct WindowsLoadSamplerTests {
    private var ownPid: Int32 { Int32(bitPattern: GetCurrentProcessId()) }

    @Test func theAppsOwnProcessIsReadFirst() {
        let sampler = WindowsLoadSampler()
        let first = sampler.sample()
        #expect(first.ownProcesses == 1 && first.processes.first?.identity.pid == ownPid)
        #expect(first.processes[0].memoryBytes > 0 && first.processes[0].cpuSeconds > 0 && first.processes[0].identity.started > 0)
        #expect(first.cores >= 1 && first.physicalMemory > first.processes[0].memoryBytes)
        // No process twice, and the counters only grow; the clock only goes forward.
        #expect(Set(first.processes.map(\.identity)).count == first.processes.count)
        let second = sampler.sample()
        #expect(second.time >= first.time && second.processes[0].identity == first.processes[0].identity)
        #expect(second.processes[0].cpuSeconds >= first.processes[0].cpuSeconds && second.processes[0].diskBytesRead >= first.processes[0].diskBytesRead)
    }

    /// Processor time is in seconds. This thread works until the system says it has had a fifth of a second (in the
    /// system's own unit, converted here); the process, of which the thread is a part, has then had at least that
    /// much, and no more than all cores can give in the time that went by.
    @Test func processorTimeIsInSeconds() {
        func threadSeconds() -> Double {
            var created = FILETIME(), ended = FILETIME(), kernel = FILETIME(), user = FILETIME()
            guard GetThreadTimes(GetCurrentThread(), &created, &ended, &kernel, &user) else { return 0 }
            let ticks = (UInt64(kernel.dwHighDateTime) << 32 | UInt64(kernel.dwLowDateTime)) + (UInt64(user.dwHighDateTime) << 32 | UInt64(user.dwLowDateTime))
            return Double(ticks) / 1e7
        }
        let sampler = WindowsLoadSampler()
        let before = sampler.sample()
        let threadBefore = threadSeconds()
        var spin = 0.0, rounds = 0
        // (The limit is a number of rounds, not a time: far more work than a fifth of a second is.)
        while threadSeconds() - threadBefore < 0.2, rounds < 100_000 {
            for index in 0..<200_000 { spin += sin(Double(index)) }
            rounds += 1
        }
        let thread = threadSeconds() - threadBefore
        let after = sampler.sample()
        #expect(spin.isFinite && thread >= 0.2, "the thread had \(thread) s after \(rounds) rounds")
        let process = after.processes[0].cpuSeconds - before.processes[0].cpuSeconds
        let elapsed = after.time - before.time
        // (The system counts processor time in steps of about 16 ms.)
        #expect(process >= thread - 0.05, "the process had \(process) s while one of its threads had \(thread) s")
        #expect(process <= elapsed * Double(after.cores) + 0.05, "the process had \(process) s in \(elapsed) s on \(after.cores) cores")
        // The clock is in seconds as well: the thread's work took at least as long as the processor time it had.
        #expect(elapsed >= thread - 0.05, "\(elapsed) s went by for \(thread) s of work")
    }

    /// A program the process started is read with it, after the app itself; once it has ended it is not.
    @Test func whatTheProcessStartedIsReadWithIt() throws {
        let helper = try waiting()
        defer { helper.terminate() }
        let sampler = WindowsLoadSampler()
        let with = sampler.sample()
        let read = try #require(with.processes.dropFirst().first { $0.identity.pid == helper.processIdentifier })
        #expect(with.ownProcesses == 1 && with.processes[0].identity.pid == ownPid)
        // It began after the process that started it, and it holds memory of its own.
        #expect(read.identity.started >= with.processes[0].identity.started && read.memoryBytes > 0)
        helper.terminate()
        helper.waitUntilExit()
        #expect(!sampler.sample().processes.contains { $0.identity.pid == helper.processIdentifier })
    }

    /// Every window of the app is a process of its own, and one opened from another is no helper of it: a
    /// process under the app with the app's own program name is left out.
    @Test func anotherWindowOfTheAppIsNotAHelper() throws {
        let helper = try waiting()
        defer { helper.terminate() }
        #expect(WindowsLoadSampler(root: nil, windowName: "other.exe").sample().processes.contains { $0.identity.pid == helper.processIdentifier })
        #expect(!WindowsLoadSampler(root: nil, windowName: "WaitFor.exe").sample().processes.contains { $0.identity.pid == helper.processIdentifier })
    }

    /// The system's list names for every process the one that started it; this process is in it.
    @Test func theListOfProcessesHasThisOne() {
        let listed = WindowsLoadSampler.listed()
        let own = listed.first { $0.pid == GetCurrentProcessId() }
        #expect(own != nil && own?.name.lowercased().hasSuffix(".exe") == true && listed.count > 1)
    }

    @Test func aProcessThatIsNotThereGivesNothing() {
        // (No process has this number: they are multiples of four.)
        let sample = WindowsLoadSampler(root: 0x3FFF_FFF1).sample()
        #expect(sample.processes.isEmpty && sample.ownProcesses == 0 && sample.cores >= 1 && sample.physicalMemory > 0)
    }
}

/// The reading as the window gets it, from samples that are made up: time is what the samples say.
@MainActor
@Suite struct LoadCoreTests {
    private static let gigabyte: UInt64 = 1 << 30

    /// A source of samples a quarter of a second apart: `cores` busy, so much memory, so many bytes read a step.
    @MainActor final class Source {
        var step = 0
        var asked = 0
        var cores = 0.0
        var memory: UInt64 = LoadCoreTests.gigabyte
        var read: UInt64 = 0
        private var cpu = 0.0, bytes: UInt64 = 0

        func next() -> LoadSample {
            asked += 1
            step += 1
            cpu += cores * 0.25
            bytes += read
            let app = ProcessCounters(identity: .init(pid: 1, started: 1), cpuSeconds: cpu, diskBytesRead: bytes, diskBytesWritten: 0, memoryBytes: memory)
            let helper = ProcessCounters(identity: .init(pid: 2, started: 2), cpuSeconds: 0, diskBytesRead: 0, diskBytesWritten: 0, memoryBytes: 2 * LoadCoreTests.gigabyte)
            return LoadSample(time: Double(step) * 0.25, processes: [app, helper], cores: 8, physicalMemory: 16 * LoadCoreTests.gigabyte)
        }
    }

    private func core(_ source: Source, environment: [String: String] = [:]) -> LoadCore {
        LoadCore(environment: environment, sample: { MainActor.assumeIsolated { source.next() } })
    }

    @Test func aReadingHasTheBarsTheirWordsAndOnRequestThePanel() throws {
        let source = Source()
        let load = core(source)
        source.cores = 4
        source.read = 5_000_000
        var reading: [String: Any] = [:]
        for _ in 0..<40 { reading = load.tick(detail: false, shown: true) }
        #expect(reading["shown"] as? Bool == true && reading["interval"] as? Double == 0.25 && reading["detail"] == nil)
        #expect(reading["active"] as? Bool == true && reading["warning"] as? Bool == false)
        // Four of eight cores, smoothed for ten seconds: half a bar. Three of sixteen GB. 20 MB/s of 100.
        let cpu = try #require(reading["cpu"] as? Double), memory = try #require(reading["memory"] as? Double), disk = try #require(reading["diskRead"] as? Double)
        #expect(abs(cpu - 0.5) < 0.01 && abs(memory - 3.0 / 16) < 0.001 && abs(disk - 0.2) < 0.01)
        #expect(reading["diskWrite"] as? Double == 0 && reading["networkReceive"] == nil && reading["networkSend"] == nil)
        let bars = try #require(reading["bars"] as? [[String: Any]])
        #expect(bars.map { $0["id"] as? String } == ["cpu", "memory", "disk"])
        #expect(bars[2]["label"] as? String == "Disk transfer of dux" && bars[2]["value"] as? String == "Reading 20 MB/s, writing 0 KB/s")
        #expect(bars[0]["label"] as? String == "Processor load of dux" && bars[0]["value"] as? String == "50 percent of all cores: 4.0 of 8 cores")
        #expect((bars[1]["tip"] as? String)?.hasPrefix("Memory: 3 GB of 16 GB.") == true)
        // On Windows the transfer is what the system counts for the processes: the tip and the panel say what that is.
        #expect((bars[2]["tip"] as? String)?.contains("through files and pipes") == true)
        // With the panel open the same reading brings its three rows and their histories.
        let withDetail = load.tick(detail: true, shown: true)
        let detail = try #require(withDetail["detail"] as? [String: Any])
        let rows = try #require(detail["rows"] as? [[String: Any]])
        #expect(rows.map { $0["title"] as? String } == ["Processor", "Memory", "Disk"])
        #expect(rows.map { $0["value"] as? String } == ["4.0 of 8 cores", "3 GB of 16 GB", "R 20 MB/s · W 0 KB/s"])
        #expect(rows[1]["note"] as? String == "App 1 GB · helpers 2 GB" && rows[2]["note"] as? String == "dux and its helpers · files and pipes")
        #expect((rows[0]["series"] as? [[Double]])?.first?.count == 41 && (rows[2]["series"] as? [[Double]])?.count == 2)
        // What goes to the window is JSON.
        #expect(JSONSerialization.isValidJSONObject(withDetail))
    }

    @Test func quietWithoutWorkAndWarmWhenMostOfTheMemoryIsUsed() throws {
        let source = Source()
        let load = core(source)
        var reading: [String: Any] = [:]
        for _ in 0..<12 { reading = load.tick(detail: false, shown: true) }
        #expect(reading["active"] as? Bool == false && reading["cpu"] as? Double == 0)
        // Work: the bars come at once, and stay for two seconds after it (eight readings), not for three.
        source.cores = 2
        #expect(load.tick(detail: false, shown: true)["active"] as? Bool == true)
        source.cores = 0
        for _ in 0..<7 { reading = load.tick(detail: false, shown: true) }
        #expect(reading["active"] as? Bool == true)
        for _ in 0..<4 { reading = load.tick(detail: false, shown: true) }
        #expect(reading["active"] as? Bool == false)
        // Most of the memory: the warning needs a second (it is not there at the first reading), keeps the bars
        // up without work, and is said in the bar's words and in the panel.
        source.memory = 12 * Self.gigabyte
        #expect(load.tick(detail: false, shown: true)["warning"] as? Bool == false)
        for _ in 0..<5 { reading = load.tick(detail: true, shown: true) }
        #expect(reading["warning"] as? Bool == true && reading["active"] as? Bool == true)
        let bars = try #require(reading["bars"] as? [[String: Any]])
        #expect((bars[1]["value"] as? String)?.contains("Warning: Using most of this computer’s memory") == true)
        let rows = try #require((reading["detail"] as? [String: Any])?["rows"] as? [[String: Any]])
        #expect(rows[1]["warning"] as? Bool == true && rows[1]["note"] as? String == "Using most of this computer’s memory" && rows[0]["warning"] as? Bool == false)
    }

    @Test func nothingIsReadWhileTheBarsAreOffAndAPauseIsNotSpreadOverAStep() throws {
        let source = Source()
        let load = core(source)
        // Off: no sample is taken, and the window is told so.
        let off = load.tick(detail: true, shown: false)
        #expect(off["shown"] as? Bool == false && off.count == 1 && source.asked == 0 && load.isPaused)
        source.cores = 8
        for _ in 0..<8 { _ = load.tick(detail: false, shown: true) }
        #expect(source.asked == 8 && !load.isPaused)
        let before = try #require(load.tick(detail: false, shown: true)["cpu"] as? Double)
        #expect(before > 0.7)
        // The window is minimized for ten minutes, in which the app works on: the first reading after it is no
        // rate at all (the pause's work is not spread over one step), and the bar is where it was.
        load.pause()
        #expect(load.isPaused && load.model.history.cpuShare.count == 9)
        for _ in 0..<2400 { _ = source.next() }
        let after = load.tick(detail: false, shown: true)
        #expect(after["cpu"] as? Double == before && !load.isPaused)
        #expect(abs((load.tick(detail: false, shown: true)["cpu"] as? Double ?? 0) - before) < 0.1)
        // Switched off while it ran: paused, and nothing more is read.
        let asked = source.asked
        #expect(load.tick(detail: false, shown: false)["shown"] as? Bool == false && load.isPaused && source.asked == asked)
    }

    /// For pictures and the window's checks: a file names a made-up state, and nothing of the machine is read
    /// while it does.
    @Test func aNamedStateIsShownInPlaceOfTheMachines() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dux-load-scene-\(GetCurrentProcessId()).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let source = Source()
        let load = core(source, environment: ["DUX_LOAD_SCENE": file.path])
        // No file yet: the real readings.
        #expect(load.tick(detail: false, shown: true)["active"] as? Bool == false && source.asked == 1)
        try "memory\r\n".write(to: file, atomically: true, encoding: .utf8)
        let made = load.tick(detail: true, shown: true)
        #expect(source.asked == 1 && made["warning"] as? Bool == true && made["active"] as? Bool == true)
        let rows = try #require((made["detail"] as? [String: Any])?["rows"] as? [[String: Any]])
        #expect(rows.map { $0["value"] as? String } == ["6.3 of 10 cores", "13.5 GB of 16 GB", "R 36 MB/s · W 85 MB/s"])
        #expect((rows[0]["series"] as? [[Double]])?.first?.count == 240)
        try "idle".write(to: file, atomically: true, encoding: .utf8)
        let idle = load.tick(detail: false, shown: true)
        #expect(idle["active"] as? Bool == false && idle["warning"] as? Bool == false && source.asked == 1)
        // Anything else: the machine's again, and nothing of the made-up minute is left.
        try "live".write(to: file, atomically: true, encoding: .utf8)
        #expect(load.tick(detail: false, shown: true)["memory"] as? Double == 3.0 / 16 && source.asked == 2 && load.model.history.cpuShare.count == 1)
    }
}

extension CoreTests {
    /// Through the core as the window asks: the reading of this very process, and the setting that switches it off.
    @Test func theLoadOfTheAppIsReadThroughTheCore() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        #expect((core.state()["around"] as? [String: Any])?["showsLoad"] as? Bool == true)
        let first = core.call(["cmd": "load"])
        #expect(first["shown"] as? Bool == true && first["detail"] == nil && (first["bars"] as? [[String: Any]])?.count == 3)
        // Memory is there from the first reading on; this process holds some, and less than the computer has.
        let memory = try #require(first["memory"] as? Double)
        #expect(memory > 0 && memory < 1)
        let detailed = core.call(["cmd": "load", "detail": true])
        let rows = try #require((detailed["detail"] as? [String: Any])?["rows"] as? [[String: Any]])
        #expect(rows.count == 3 && (rows[1]["value"] as? String)?.range(of: #"^[0-9.]+ (MB|GB) of [0-9.]+ (MB|GB)$"#, options: .regularExpression) != nil)
        #expect((rows[0]["value"] as? String)?.range(of: #"^[0-9.]+ of [0-9]+ cores?$"#, options: .regularExpression) != nil)
        #expect(core.call(["cmd": "loadPause"]).isEmpty && core.load.isPaused)
        // The setting is one of General's on Windows too; off, nothing is read.
        let general = try #require((core.call(["cmd": "settings"])["panes"] as? [[String: Any]])?.first)
        let row = try #require((general["rows"] as? [[String: Any]])?.first { $0["key"] as? String == AppSettings.Key.showsLoad })
        #expect(row["title"] as? String == "Show the load of dux" && row["value"] as? String == "true")
        #expect(core.call(["cmd": "settingSet", "key": AppSettings.Key.showsLoad, "value": "false"])["done"] as? Bool == true)
        #expect((core.state()["around"] as? [String: Any])?["showsLoad"] as? Bool == false)
        let off = core.call(["cmd": "load", "detail": true])
        #expect(off["shown"] as? Bool == false && off.count == 1)
        #expect(core.call(["cmd": "settingSet", "key": AppSettings.Key.showsLoad, "value": "true"])["done"] as? Bool == true)
        #expect(core.call(["cmd": "load"])["shown"] as? Bool == true)
        _ = core.call(["cmd": "loadPause"])
    }
}
#endif
