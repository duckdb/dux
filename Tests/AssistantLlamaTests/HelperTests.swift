// The runtime against a stand-in for the helper: the protocol (what is sent, what is read),
// the helper's life (lazy start, reuse, idle stop, restart after a death, stop), and every
// failure the contract names (no model, out of memory, an unreadable file, a taken port, a
// context that is full), and cancelling.
import Assistant
@testable import AssistantLlama
import Foundation
import TestServer
import Testing

@Suite struct TheHelperAndItsProtocol {
    @Test func aDraftStartsTheHelperAndGivesTheStatement() async throws {
        let rig = try Rig()
        let events = await rig.events(request())
        #expect(events == [.status("Loading Test Model…"), .status("Writing a query…"), .statement("SELECT 42 AS answer")])
        // What the helper was started with: this Mac only, offline, the key not on the command line.
        let launch = try #require(rig.launches.first)
        #expect(launch.contains("--offline") && launch.contains("--no-webui"))
        let host = try #require(launch.firstIndex(of: "--host"))
        #expect(launch[host + 1] == "127.0.0.1")
        #expect(launch[try #require(launch.firstIndex(of: "-m")) + 1] == rig.modelFile.path)
        #expect(launch[try #require(launch.firstIndex(of: "-c")) + 1] == "16384")
        #expect(rig.notes.first?["has_key"] as? Bool == true && rig.notes.first?["key_in_arguments"] as? Bool == false)
        // The request: the key was accepted (the stand-in answers 401 otherwise), the grammar, no sampling.
        let sent = try #require(rig.requests.first)
        #expect(sent["grammar"] as? String == LlamaPrompt.sqlGrammar && sent["temperature"] as? Double == 0 && sent["stream"] as? Bool == true)
        #expect(rig.messages(0).map(\.role) == ["system", "user"])
        #expect(rig.messages(0)[0].content.contains("GROUP BY ALL") && rig.messages(0)[1].content.hasSuffix("Question: How many ducks?"))
        await rig.close()
    }

    @Test func theWholeModelGoesOnTheGPUUnlessALayerCountIsGiven() async throws {
        // The app: all layers, as it always was. (On Windows the helper is left to say how many fit the card's memory.)
        let rig = try Rig()
        _ = await rig.events(request())
        let launch = try #require(rig.launches.first)
        #if os(Windows)
        let all = "auto"
        #else
        let all = "99"
        #endif
        #expect(launch[try #require(launch.firstIndex(of: "-ngl")) + 1] == all)
        await rig.close()
        // `duckdb-ask --gpu-layers 0` (DUCKDB_APP_GPU_LAYERS): the processor only.
        let onProcessor = try Rig(gpuLayers: 0)
        _ = await onProcessor.events(request())
        let second = try #require(onProcessor.launches.first)
        #expect(second[try #require(second.firstIndex(of: "-ngl")) + 1] == "0")
        await onProcessor.close()
        #expect(LlamaRuntime.gpuLayers(environment: [:]) == 99 && LlamaRuntime.gpuLayers(environment: ["DUCKDB_APP_GPU_LAYERS": "0"]) == 0)
        #expect(LlamaRuntime.gpuLayers(environment: ["DUCKDB_APP_GPU_LAYERS": "24"]) == 24 && LlamaRuntime.gpuLayers(environment: ["DUCKDB_APP_GPU_LAYERS": "many"]) == 99)
    }

    @Test func whatTheHelperWritesGoesWhereTheRunSays() {
        // Without a word the pid file is in the app's own folder; DUCKDB_APP_CACHE_DIR (`--cache`) moves it.
        let own = LlamaRuntime.stateDirectory(home: "/home/of/someone", environment: [:])
        #if canImport(Darwin)
        #expect(own.path == "/home/of/someone/Library/Application Support/DuckDB/Assistant")
        #elseif os(Windows)
        // (Among the account's local application data: where %LOCALAPPDATA% says, else under the home folder.)
        let folder = { (path: String) in URL(fileURLWithPath: path, isDirectory: true).path }
        #expect(own.path == folder("/home/of/someone/AppData/Local/DuckDB/Cache/Assistant"))
        #expect(LlamaRuntime.stateDirectory(home: "/home/of/someone", environment: ["LOCALAPPDATA": "D:\\data\\local"]).path == folder("D:\\data\\local\\DuckDB\\Cache\\Assistant"))
        #expect(LlamaRuntime.supportDirectory(home: "/home/of/someone", environment: ["LOCALAPPDATA": "D:\\data\\local"]).path == folder("D:\\data\\local\\DuckDB"))
        #expect(LlamaRuntime.supportDirectory(home: "/home/of/someone", environment: [:]).path == folder("/home/of/someone/AppData/Local/DuckDB"))
        #else
        #expect(own.path == "/home/of/someone/.cache/duckdb-app/Assistant")
        #expect(LlamaRuntime.stateDirectory(home: "/home/of/someone", environment: ["XDG_CACHE_HOME": "/var/cache/mine"]).path == "/var/cache/mine/duckdb-app/Assistant")
        #expect(LlamaRuntime.supportDirectory(home: "/home/of/someone", environment: ["XDG_DATA_HOME": "/data"]).path == "/data/duckdb-app")
        #expect(LlamaRuntime.supportDirectory(home: "/home/of/someone", environment: [:]).path == "/home/of/someone/.local/share/duckdb-app")
        #endif
        #expect(LlamaRuntime.stateDirectory(home: "/home/of/someone", environment: ["DUCKDB_APP_CACHE_DIR": "/scratch/run"]).path == URL(fileURLWithPath: "/scratch/run/Assistant", isDirectory: true).path)
    }

    @Test func theHelperIsStartedOnceAndTheUsageIsReported() async throws {
        let rig = try Rig()
        let reports = Box<[LlamaDraftReport]>([])
        rig.assistant.onDraft = { report in reports.change { $0.append(report) } }
        _ = await rig.events(request())
        let second = await rig.events(request("And the geese?"))
        #expect(second == [.statement("SELECT 42 AS answer")])
        #expect(await rig.helper.starts == 1 && rig.launches.count == 1 && rig.requests.count == 2)
        #expect(reports.value.count == 2 && reports.value[0].loadSeconds != nil && reports.value[1].loadSeconds == nil)
        #expect(reports.value[1].usage.promptTokens == 100 && reports.value[1].usage.cachedTokens == 60 && reports.value[1].usage.finishReason == "stop")
        await rig.close()
    }

    @Test func theRepairLoopSendsDuckDBsWordsBack() async throws {
        let rig = try Rig(answers: ["```sql\nSELECT nope FROM ducks\n```", "```sql\nSELECT id FROM ducks\n```"])
        let binder = ScriptedBinder(refusals: ["SELECT nope FROM ducks": "Binder Error: Referenced column \"nope\" not found in FROM clause!"])
        var events: [SQLEvent] = []
        for await event in rig.assistant.sql(for: request(), binder: binder) where !event.isStatus { events.append(event) }
        #expect(events == [.candidate("SELECT nope FROM ducks"), .bindError(sql: "SELECT nope FROM ducks", message: "Binder Error: Referenced column \"nope\" not found in FROM clause!"),
                           .repaired("SELECT id FROM ducks"), .final(sql: "SELECT id FROM ducks", drafts: 2)])
        let repair = rig.messages(1)
        #expect(repair.map(\.role) == ["system", "user", "assistant", "user"])
        #expect(repair[2].content == "```sql\nSELECT nope FROM ducks\n```" && repair[3].content.contains("Referenced column \"nope\" not found"))
        await rig.close()
    }

    @Test func wordsComeInPiecesAndNoStatement() async throws {
        let answer = "You read a CSV file with read_csv('file.csv') {{doc:csv/options}}."
        let rig = try Rig(answers: [answer])
        let passage = DocPassage(id: "csv/options", title: "Reading CSV Files", text: "read_csv reads a CSV file.")
        let events = await rig.events(request("How do I read a CSV file?", documentation: [passage]))
        let words = events.compactMap { if case .text(let piece) = $0 { return piece } else { return nil } }
        #expect(words.count > 1 && words.joined() == answer)
        #expect(!events.contains { if case .statement = $0 { return true } else { return false } })
        #expect(rig.requests.first?["grammar"] as? String == LlamaPrompt.sqlOrWordsGrammar)
        await rig.close()
    }

    @Test func aModelThatIsNotThereIsNoModel() async throws {
        let rig = try Rig()
        #expect(await rig.events(request(model: "missing")) == [.failed(.noModel)])
        #expect(await rig.events(request(model: "gone")) == [.failed(.noModel)])
        #expect(rig.launches.isEmpty)
        await rig.close()
    }

    @Test func aHelperThatCannotAllocateIsOutOfMemory() async throws {
        let rig = try Rig(mode: "oom")
        #expect(await rig.events(request()) == [.status("Loading Test Model…"), .failed(.outOfMemory)])
        #expect(await rig.helper.isRunning == false)
        await rig.close()
    }

    @Test func aFileThatIsNoModelIsSaidSo() async throws {
        let rig = try Rig(mode: "badmodel")
        let events = await rig.events(request())
        guard case .failed(.runtime(let text)) = events.last else { Issue.record("\(events)"); return }
        #expect(text.hasPrefix("This model file could not be loaded."))
        await rig.close()
    }

    @Test func aHelperThatIsMissingIsSaidSo() async throws {
        let rig = try Rig(executable: URL(fileURLWithPath: "/nonexistent/llama-server"))
        let events = await rig.events(request())
        guard case .failed(.runtime(let text)) = events.last else { Issue.record("\(events)"); return }
        #expect(text.contains("helper program is missing"))
        await rig.close()
    }

    @Test func aPortThatWasTakenIsReplacedByAnother() async throws {
        let rig = try Rig(mode: "port-once")
        #expect(await rig.events(request()).last == .statement("SELECT 42 AS answer"))
        #expect(rig.launches.count == 2)
        let ports = rig.launches.compactMap { launch in launch.firstIndex(of: "--port").map { launch[$0 + 1] } }
        #expect(ports.count == 2 && ports.allSatisfy { (Int($0) ?? 0) > 1024 })
        await rig.close()
    }

    /// Two helpers and one port: the second is given the port the first listens on, and does not get to it (the
    /// stand-in for it waits half a minute before it finds the port taken, as a helper may that is slow to start). What
    /// answers on that port meanwhile is the first one, which says that it is ready, but not to this key.
    @Test func aPortThatAnotherHelperAnswersOnIsNotTakenForThisOne() async throws {
        let first = try Rig(answers: ["```sql\nSELECT 'first' AS helper\n```"])
        #expect(await first.events(request()).last == .statement("SELECT 'first' AS helper"))
        let taken = try #require(first.ports.first)
        // (The ports as they were handed out: a helper that is ended this early may not have written down its start.)
        let handed = Box<[Int]>([])
        let second = try Rig(answers: ["```sql\nSELECT 'second' AS helper\n```"], pickPort: {
            let port = handed.value.isEmpty ? taken : LlamaHelper.freePort()
            if let port { handed.change { $0.append(port) } }
            return port
        }, more: ["FAKE_LLAMA_LATE": String(taken)])
        let began = Date()
        #expect(await second.events(request()).last == .statement("SELECT 'second' AS helper"))
        // (Not after the half minute: at the first answer that the key did not prove.)
        #expect(Date().timeIntervalSince(began) < 20)
        #expect(handed.value.count == 2 && handed.value.first == taken && handed.value.last != taken && second.ports.last == handed.value.last)
        #expect(await second.helper.starts == 2)
        // The collision did happen: the first helper was asked with the second one's key, once, and for nothing
        // but who it is. No question went to it, and it answers its own as before.
        #expect(first.refused == ["/v1/models"])
        #expect(first.requests.count == 1 && second.requests.count == 1)
        #expect(await first.events(request()).last == .statement("SELECT 'first' AS helper"))
        #expect(await second.events(request()).last == .statement("SELECT 'second' AS helper"))
        #expect(await first.helper.starts == 1)
        #expect(await second.helper.starts == 2)
        await second.close()
        await first.close()
    }

    /// The same with a program that is no helper at all and says yes to whatever it is asked.
    @Test func aPortThatAProgramSayingYesToEverythingAnswersOnIsNotTakenForTheHelper() async throws {
        let stranger = try LoopbackServer()
        let asked = Box<[String]>([])
        Thread.detachNewThread {
            stranger.serve { connection in
                guard let request = connection.request() else { return }
                asked.change { $0.append(request.path) }
                connection.reply(200, body: Data(#"{"status":"ok"}"#.utf8))
            }
        }
        let handed = Box<[Int]>([])
        let rig = try Rig(pickPort: {
            let port = handed.value.isEmpty ? stranger.port : LlamaHelper.freePort()
            if let port { handed.change { $0.append(port) } }
            return port
        }, more: ["FAKE_LLAMA_LATE": String(stranger.port)])
        #expect(await rig.events(request()).last == .statement("SELECT 42 AS answer"))
        #expect(handed.value.count == 2 && handed.value.first == stranger.port && handed.value.last != stranger.port && rig.ports.last == handed.value.last)
        #expect(await rig.helper.starts == 2)
        #expect(asked.value == ["/health", "/v1/models"])
        await rig.close()
        stranger.stop()
    }

    @Test func aHelperThatDiesUnderAQuestionIsStartedAgainOnce() async throws {
        let rig = try Rig(mode: "die-once")
        let events = await rig.events(request())
        #expect(events.contains(.status("The model stopped. Starting it again…")) && events.last == .statement("SELECT 42 AS answer"))
        #expect(await rig.helper.starts == 2 && rig.launches.count == 2)
        await rig.close()
    }

    @Test func aHelperThatDiedBetweenQuestionsIsStartedAgain() async throws {
        let rig = try Rig()
        _ = await rig.events(request())
        let pid = try #require(rig.helper.processIdentifier)
        endOutright(pid)
        #expect(await waitUntil { await !rig.helper.isRunning })
        #expect(await rig.events(request()).last == .statement("SELECT 42 AS answer"))
        #expect(await rig.helper.starts == 2)
        await rig.close()
    }

    @Test func aPromptTheHelperFindsTooLongIsContextFull() async throws {
        let rig = try Rig(mode: "context")
        #expect(await rig.events(request()).last == .failed(.contextFull))
        // And one that is too long by the runtime's own count is not even sent.
        let small = try Rig(context: 1_100)
        #expect(await small.events(request()) == [.failed(.contextFull)])
        #expect(small.launches.isEmpty)
        await rig.close()
        await small.close()
    }

    @Test func cancellingClosesTheConnectionAtOnceAndTheHelperStays() async throws {
        let rig = try Rig(mode: "hang")
        let began = Box<Date?>(nil)
        let task = Task {
            var events: [DraftEvent] = []
            for await event in rig.assistant.draft(request()) { events.append(event) }
            return events
        }
        // The answer has begun (the stand-in got the request) and hangs.
        #expect(await waitUntil { rig.requests.count == 1 })
        began.change { $0 = Date() }
        task.cancel()
        #expect(await waitUntil { rig.notes.contains { $0["disconnected"] as? Bool == true } })
        #expect(Date().timeIntervalSince(began.value ?? Date()) < 2)
        let events = await task.value
        #expect(!events.contains { if case .statement = $0 { return true } else { return false } })
        #expect(await rig.helper.isRunning)
        await rig.close()
    }

    @Test func anIdleHelperIsStoppedAndStartedAgainByTheNextQuestion() async throws {
        let rig = try Rig(idleSeconds: 0.3)
        _ = await rig.events(request())
        let pid = try #require(rig.helper.processIdentifier)
        #expect(await waitUntil { await !rig.helper.isRunning } && !isAlive(pid))
        #expect(await rig.events(request()).last == .statement("SELECT 42 AS answer"))
        #expect(await rig.helper.starts == 2)
        await rig.close()
    }

    @Test func stoppingEndsTheProcessAndUnloadDoesNotBlock() async throws {
        let rig = try Rig()
        _ = await rig.events(request())
        let pid = try #require(rig.helper.processIdentifier)
        #expect(isAlive(pid) && FileManager.default.fileExists(atPath: rig.folder.appendingPathComponent("run/llama-server.pid").path),
                "in the folder: \(String(describing: try? FileManager.default.subpathsOfDirectory(atPath: rig.folder.path)))")
        rig.assistant.unload()
        #expect(await waitUntil { !isAlive(pid) })
        #expect(await rig.helper.isRunning == false && !FileManager.default.fileExists(atPath: rig.folder.appendingPathComponent("run/llama-server.pid").path))
        await rig.close()
    }

    /// Leaving the process (a quit) does not wait for the helper, and leaves none: a helper that
    /// does not end when asked to is gone all the same, with its watcher. (Asked and waited for,
    /// as a helper is stopped while the app runs, this one costs the whole wait.)
    @Test func leavingTheProcessEndsTheHelperWithoutWaitingForIt() async throws {
        let rig = try Rig(mode: "deaf")
        _ = await rig.events(request())
        let pid = try #require(rig.helper.processIdentifier)
        #if os(Windows)
        // (No watcher there: the helper is in a job that Windows ends with this process.)
        let watchers = { [(pid: Int32, command: String)]() }
        #expect(isAlive(pid))
        #else
        let watchers = { Self.children(of: ProcessInfo.processInfo.processIdentifier).filter { $0.command.contains("kill \"$0\"") && $0.command.hasSuffix(" \(pid)") } }
        #expect(isAlive(pid) && watchers().count == 1, "\(Self.children(of: ProcessInfo.processInfo.processIdentifier))")
        #endif
        let began = Date()
        rig.helper.endForExit()
        let took = Date().timeIntervalSince(began)
        // (Nothing is waited for: two signals and a pipe closed. Half a second is for a machine that is busy; the wait it replaces was a second, two while the app runs.)
        #expect(took < 0.5, "leaving took \(took) s")
        #expect(await waitUntil { !isAlive(pid) || Self.isZombie(pid) }, "the helper is still there")
        #expect(await waitUntil { watchers().isEmpty }, "the watcher is still there: \(watchers())")
        // (Its number is not handed out again while this process has not taken note of its end, which stopping does.)
        await rig.close()
    }

    // (Not on Windows: there is no watcher there, a job of the system ends the helper, and ending is outright.)
    #if !os(Windows)
    /// A quit while a helper is being stopped (it was idle long enough, another model was chosen): the helper is asked
    /// to end and waited for, for two seconds, and one that does not listen must not outlive the app in that time.
    @Test func leavingWhileTheHelperIsBeingStoppedStillEndsIt() async throws {
        let rig = try Rig(mode: "deaf")
        _ = await rig.events(request())
        let pid = try #require(rig.helper.processIdentifier)
        let watchers = { Self.children(of: getpid()).filter { $0.command.contains("kill \"$0\"") && $0.command.hasSuffix(" \(pid)") } }
        let stopping = Task.detached { await rig.helper.stop() }
        // (The stop has taken the watcher and is in its wait.)
        #expect(await waitUntil { watchers().isEmpty })
        #expect(isAlive(pid) && !Self.isZombie(pid))
        let began = Date()
        rig.helper.endForExit()
        #expect(await waitUntil { !isAlive(pid) || Self.isZombie(pid) }, "the helper is still there")
        // (Before the helper was kept in reach of the exit, it lived until the stop's own two seconds were over.)
        #expect(Date().timeIntervalSince(began) < 1)
        await stopping.value
        await rig.close()
    }

    /// The processes this one started that are there: number and command line.
    static func children(of parent: Int32) -> [(pid: Int32, command: String)] {
        let ps = Process(), output = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-axo", "pid=,ppid=,stat=,command="]
        ps.standardOutput = output
        guard (try? ps.run()) != nil else { return [] }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitForExit()
        return text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard parts.count == 4, let pid = Int32(parts[0]), Int32(parts[1]) == parent, !parts[2].hasPrefix("Z") else { return nil }
            return (pid, String(parts[3]))
        }
    }
    #endif
    /// Ended, and only its entry is left for the parent to read.
    static func isZombie(_ pid: Int32) -> Bool {
        #if os(Windows)
        return false
        #else
        let ps = Process(), output = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-o", "stat=", "-p", "\(pid)"]
        ps.standardOutput = output
        guard (try? ps.run()) != nil else { return false }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ps.waitForExit()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Z")
        #endif
    }

    @Test func twoThatAskWhileTheModelLoadsGetTheSameHelper() async throws {
        let rig = try Rig(mode: "slow")
        let helper = rig.helper, model = rig.modelFile
        async let first = helper.ready(model: model, context: 16_384)
        async let second = helper.ready(model: model, context: 16_384)
        async let third = helper.ready(model: model, context: 16_384)
        let endpoints = try await [first, second, third]
        // One start, one process, and it is the one all three were given.
        #expect(await helper.starts == 1 && rig.launches.count == 1)
        #expect(Set(endpoints.map(\.port)).count == 1)
        #expect(await helper.isRunning)
        let pid = try #require(helper.processIdentifier)
        #expect(isAlive(pid))
        await rig.close()
    }

    /// One helper, one model: a question for another model (another window, after "Use" on another model) waits
    /// for the answer that is being given, and does not end the helper under it.
    @Test func anotherModelWaitsForTheAnswerThatIsBeingGiven() async throws {
        let rig = try Rig()
        let helper = rig.helper, model = rig.modelFile
        await helper.begin()
        _ = try await helper.ready(model: model, context: 16_384, holding: true)
        let pid = try #require(helper.processIdentifier)
        let other = Task { () throws -> LlamaEndpoint in
            await helper.begin()
            return try await helper.ready(model: model, context: 8_192, holding: true)
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(isAlive(pid) && helper.processIdentifier == pid, "the helper was ended under the answer")
        #expect(await helper.starts == 1)
        // The first answer is over: the helper is the other question's now.
        await helper.end()
        _ = try await other.value
        #expect(await helper.starts == 2 && helper.processIdentifier != pid)
        await helper.end()
        await rig.close()
    }

    @Test func aSlowLoadIsWaitedFor() async throws {
        let rig = try Rig(mode: "slow")
        #expect(await rig.events(request()).last == .statement("SELECT 42 AS answer"))
        #expect((await rig.helper.lastLoadSeconds ?? 0) >= 0.5)
        await rig.close()
    }

    // A model that takes longer to load than a helper may be silent: it says that it is loading, and is waited for.
    @Test func aLoadThatTakesLongIsWaitedForWhileTheHelperSaysItIsLoading() async throws {
        // (The limit of silence is three seconds here, and the load takes six.)
        let rig = try Rig(mode: "slow", startTimeout: 3, loadSeconds: 6)
        let events = await rig.events(request())
        #expect(events.last == .statement("SELECT 42 AS answer"), "\(events) \(rig.helper.logTail)")
        // Where it computes, as it said itself: kept, and in the log in plain words.
        #expect(await rig.helper.acceleration?.processor == "AVX2")
        #expect((try? String(contentsOf: try #require(rig.helper.logFile), encoding: .utf8))?.contains("the model runs on the processor (AVX2)") == true)
        #expect((await rig.helper.lastLoadSeconds ?? 0) >= 5.9)
        // What is said meanwhile: the name at first, then the size of the file and the time so far.
        #expect(events.first == .status("Loading Test Model…"))
        #expect(events.contains(.status("Loading Test Model · 1 KB · 3 s")), "\(events)")
        // The log: what the app noted, and what the helper wrote.
        let log = try String(contentsOf: try #require(rig.helper.logFile), encoding: .utf8)
        #expect(log.contains("[app]") && log.contains("starting the model's helper") && log.contains("model.gguf") && log.contains("listening on") && log.contains("ready after"), "\(log)")
        await rig.close()
    }

    @Test func aHelperThatGivesNoSignOfItselfIsGivenUp() async throws {
        let rig = try Rig(mode: "stall", startTimeout: 1)
        let began = Date()
        let events = await rig.events(request())
        guard case .failed(.runtime(let text)) = events.last else { Issue.record("\(events)"); return }
        #expect(text.hasPrefix("The model's helper started but gave no sign of itself for 1 seconds.") && text.contains("llama-server.log"), "\(text)")
        #expect(Date().timeIntervalSince(began) < 15)
        #expect(await rig.helper.isRunning == false)
        let log = try String(contentsOf: try #require(rig.helper.logFile), encoding: .utf8)
        #expect(log.contains("given up after"), "\(log)")
        await rig.close()
    }

    @Test func aHelperThatDiesWhileItLoadsIsSaidWithHowItEnded() async throws {
        let rig = try Rig(mode: "dies", startTimeout: 10)
        let events = await rig.events(request())
        guard case .failed(.runtime(let text)) = events.last else { Issue.record("\(events)"); return }
        #expect(text == "The model's helper stopped while it was starting (status 3): llama_model_load: something went wrong half way", "\(text)")
        let log = try String(contentsOf: try #require(rig.helper.logFile), encoding: .utf8)
        #expect(log.contains("ended while starting") && log.contains("something went wrong half way"), "\(log)")
        await rig.close()
    }

    #if !os(Windows)
    @Test func whenTheHelperForTheGraphicsCardDoesNotComeUpThePlainOneIsUsed() async throws {
        let rig = try Rig(executable: URL(fileURLWithPath: "/usr/bin/false"), startTimeout: 10, plain: Rig.fake)
        let events = await rig.events(request())
        #expect(events.last == .statement("SELECT 42 AS answer"), "\(events)")
        #expect(await rig.helper.usesPlain)
        #expect(await rig.helper.acceleration?.why == "the helper for the graphics card did not start")
        let log = try String(contentsOf: try #require(rig.helper.logFile), encoding: .utf8)
        #expect(log.contains("program: \(Rig.fake.path)") && log.contains("did not come up"), "\(log)")
        // (And it stays the helper: the next question does not try the other one again.)
        await rig.helper.stop()
        _ = await rig.events(request())
        #expect(await rig.helper.starts == 3)
        await rig.close()
    }
    #endif

    @Test func whereTheModelComputesIsReadFromWhatTheHelperSays() {
        let processor = "0.00.007.505 I cmn  common_param: system_info: n_threads = 8 (n_threads_batch = 8) / 16 | CPU : SSE3 = 1 | SSSE3 = 1 | AVX = 1 | AVX2 = 1 | F16C = 1 | FMA = 1 | AVX512 = 0 | LLAMAFILE = 1 | REPACK = 1 |"
        let arm = "system_info: n_threads = 12 (n_threads_batch = 12) / 12 | CPU : NEON = 1 | ARM_FMA = 1 | DOTPROD = 1 | LLAMAFILE = 1 | REPACK = 1 |"
        let card = "0.00.310.112 I llama_model_load_from_file_impl: using device Vulkan0 (NVIDIA GeForce RTX 4050 Laptop GPU) (unknown id) - 5862 MiB free"
        let chip = "llama_model_load_from_file_impl: using device Vulkan0 (Intel(R) Arc(TM) Graphics) (0000:00:02.0) - 7921 MiB free"

        // A graphics card, with part of the model and with all of it.
        var found = LlamaAcceleration.read([processor, card, "load_tensors: offloading 24 repeating layers to GPU", "load_tensors: offloaded 25/33 layers to GPU"], forGraphics: true)
        #expect(found == LlamaAcceleration(device: "NVIDIA GeForce RTX 4050 Laptop GPU", offloaded: 25, layers: 33, processor: "AVX2", memory: 5_862 << 20))
        #expect(found.words == "runs on NVIDIA GeForce RTX 4050 Laptop GPU, 25 of 33 layers" && found.usesGraphics)
        found = LlamaAcceleration.read([chip, "load_tensors: offloaded 33/33 layers to GPU"], forGraphics: true)
        #expect(found.words == "runs on Intel(R) Arc(TM) Graphics, 33 of 33 layers")
        #expect(LlamaAcceleration.read(["x: using device MTL0 (Apple M3 Max) (unknown id) - 27647 MiB free", "load_tensors: offloaded 29/29 layers to GPU"], forGraphics: true).words
                == "runs on Apple M3 Max, 29 of 29 layers")

        // The plain helper: the processor, and which of its instructions.
        found = LlamaAcceleration.read(["warning: no usable GPU found, --gpu-layers option will be ignored", processor])
        #expect(found == LlamaAcceleration(processor: "AVX2") && found.words == "runs on the processor (AVX2)" && !found.usesGraphics)
        #expect(LlamaAcceleration.read([arm]).words == "runs on the processor (NEON with dot product)")
        #expect(LlamaAcceleration.read([processor.replacingOccurrences(of: "AVX512 = 0", with: "AVX512 = 1")]).words == "runs on the processor (AVX512)")
        #expect(LlamaAcceleration.read([]).words == "runs on the processor")

        // A helper for a graphics card that computes on the processor says why: no card, a card with none of the
        // layers, and the plain helper in the place of one that did not start.
        #expect(LlamaAcceleration.read(["ggml_vulkan: No devices found.", processor], forGraphics: true).words
                == "runs on the processor (AVX2): no graphics card it can use was found")
        #expect(LlamaAcceleration.read([processor], forGraphics: true).words == "runs on the processor (AVX2): no graphics card it can use was found")
        found = LlamaAcceleration.read([processor, card, "load_tensors: offloaded 0/33 layers to GPU"], forGraphics: true)
        #expect(found.words == "runs on the processor (AVX2): none of the model's layers went to NVIDIA GeForce RTX 4050 Laptop GPU" && found.device == nil)
        #expect(LlamaAcceleration.read([processor], fellBack: true).words == "runs on the processor (AVX2): the helper for the graphics card did not start")

        // Only these lines of the thousands are kept.
        #expect(LlamaAcceleration.isOfInterest(card) && LlamaAcceleration.isOfInterest(processor) && LlamaAcceleration.isOfInterest("load_tensors: offloaded 0/33 layers to GPU"))
        #expect(!LlamaAcceleration.isOfInterest("llama_model_loader: - kv   3: general.name str = Pond"))
    }

    /// Before a helper has loaded the model, the list of models says where it is expected to compute, as an
    /// expectation: from what the system names (a Mac), from what the helper for graphics cards found the last
    /// time (Windows), or both ways it can go.
    @Test func whereTheModelWillComputeIsSaidAsAnExpectation() throws {
        // What the build and the system say: a Mac's graphics processor, part of a model on one, the processor.
        let chip = ModelCompute.graphics(.init(name: "Apple M3 Max"))
        #expect(chip.expected == "will run on Apple M3 Max" && LlamaRuntime.expectation(compute: chip) == "will run on Apple M3 Max")
        #expect(ModelCompute.graphics(.init(name: "Apple M3 Max", layers: .some)).expected == "will run partly on Apple M3 Max, the rest on the processor")
        #expect(ModelCompute.sharedGraphics.expected == "will run on the graphics processor")
        #expect(ModelCompute.processor.expected == "will run on the processor" && ModelCompute.graphics(.init(name: "Apple M3 Max", layers: .none)).expected == "will run on the processor")
        #expect(LlamaRuntime.expectation(compute: .processor) == "will run on the processor")
        // No layers for a graphics card, whatever there is: the processor.
        #expect(LlamaRuntime.expectation(compute: chip, layers: 0) == "will run on the processor")
        #expect(LlamaRuntime.expectation(compute: .processor, layers: 0, graphics: .chosen) == "will run on the processor")

        // The helper for graphics cards. This computer has nothing it could start with: the processor, and why.
        #expect(LlamaRuntime.expectation(compute: .processor, graphics: .cannotStart) == "will run on the processor: no graphics card it can use was found")
        // It will be started and has never loaded a model here: it may find a card, or not.
        #expect(LlamaRuntime.expectation(compute: .processor, graphics: .chosen) == "will run on a graphics card if one can be used, otherwise on the processor")
        // It has: what it found then is expected again, without the layers, which were one model's.
        let card = LlamaAcceleration(device: "NVIDIA GeForce RTX 4050 Laptop GPU", offloaded: 25, layers: 33, processor: "AVX2")
        #expect(card.expected() == "will run on NVIDIA GeForce RTX 4050 Laptop GPU, 25 of 33 layers")
        #expect(LlamaRuntime.expectation(compute: .processor, graphics: .chosen, remembered: card) == "will run on NVIDIA GeForce RTX 4050 Laptop GPU")
        let none = LlamaAcceleration(processor: "AVX2", why: "no graphics card it can use was found")
        #expect(LlamaRuntime.expectation(compute: .processor, graphics: .chosen, remembered: none) == "will run on the processor (AVX2): no graphics card it can use was found")
        // (Not asked of the plain helper: what the other one found is not this one's.)
        #expect(LlamaRuntime.expectation(compute: .processor, graphics: .none, remembered: card) == "will run on the processor")

        // What a helper found is kept beside its log, under its name, for the next launch.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("runs-on-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(LlamaAcceleration.remembered(in: folder, helper: LlamaRuntime.graphicsHelperName) == nil)
        card.remember(in: folder, helper: LlamaRuntime.graphicsHelperName)
        #expect(LlamaAcceleration.remembered(in: folder, helper: LlamaRuntime.graphicsHelperName) == card)
        #expect(LlamaAcceleration.remembered(in: folder, helper: "llama-server.exe") == nil)
        none.remember(in: folder, helper: LlamaRuntime.graphicsHelperName)
        #expect(LlamaAcceleration.remembered(in: folder, helper: LlamaRuntime.graphicsHelperName) == none)
        try Data("not what was written".utf8).write(to: try #require(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first))
        #expect(LlamaAcceleration.remembered(in: folder, helper: LlamaRuntime.graphicsHelperName) == nil)
    }

    @Test func howManyThreadsTheHelperIsGiven() {
        // Twelve cores of one kind: all of them. Eight cores, each with two halves, are eight entries: eight.
        #expect(LlamaThreads.choose(classes: Array(repeating: 0, count: 12))?.count == 12)
        // Six fast and eight efficient cores: the six. Two fast and eight efficient: all ten.
        #expect(LlamaThreads.choose(classes: Array(repeating: 1, count: 6) + Array(repeating: 0, count: 8))?.count == 6)
        #expect(LlamaThreads.choose(classes: [1, 1] + Array(repeating: 0, count: 8))?.count == 10)
        #expect(LlamaThreads.choose(classes: []) == nil)
        #expect(LlamaThreads.choose(classes: [1, 1] + Array(repeating: 0, count: 8))?.words.contains("too few fast ones") == true)
    }

    @Test func aModelTheMemoryHasRoomForIsKeptLonger() {
        var configuration = LlamaHelperConfiguration(executable: Rig.fake, idleSeconds: 300)
        let gigabyte: UInt64 = 1 << 30
        #expect(LlamaHelper.idle(configuration, modelBytes: 3 << 30, memory: 16 * gigabyte) == 300)
        configuration.roomyIdleSeconds = 1_800
        #expect(LlamaHelper.idle(configuration, modelBytes: 3 << 30, memory: 16 * gigabyte) == 1_800)
        #expect(LlamaHelper.idle(configuration, modelBytes: 6 << 30, memory: 16 * gigabyte) == 300)
        #expect(LlamaHelper.idle(configuration, modelBytes: 0, memory: 16 * gigabyte) == 300)
    }

    @Test func aLoadThatNeverEndsIsGivenUpAtTheCeiling() async throws {
        let rig = try Rig(mode: "slow", startTimeout: 10, loadCeiling: 2, loadSeconds: 600)
        let events = await rig.events(request())
        guard case .failed(.runtime(let text)) = events.last else { Issue.record("\(events)"); return }
        #expect(text.hasPrefix("The model took too long to load"), "\(text)")
        #expect(await rig.helper.isRunning == false)
        await rig.close()
    }

    @Test func whatIsSaidWhileTheModelReadsALongPrompt() async throws {
        let rig = try Rig(mode: "reads")
        let events = await rig.events(request())
        #expect(events.contains(.status("Reading the question · 50 %")) && events.contains(.status("Reading the question · 100 %")), "\(events)")
        #expect(events.last == .statement("SELECT 42 AS answer"))
        #expect(LlamaReading.words(done: 10, of: 2_000, seconds: 1) == nil && LlamaReading.words(done: 0, of: 0, seconds: 9) == nil)
        #expect(LlamaLoading.words(model: "Q", bytes: 5_680_522_464, seconds: 75).hasPrefix("Loading Q · ") && LlamaLoading.words(model: "Q", bytes: 5_680_522_464, seconds: 75).hasSuffix(" · 1 min 15 s"))
        await rig.close()
    }

    #if os(Windows)
    @Test func howAHelperEndedIsSaidWithItsNumber() {
        #expect(LlamaHelper.ending(Int32(bitPattern: 0xC000_001D)).contains("0xC000001D") && LlamaHelper.ending(Int32(bitPattern: 0xC000_001D)).contains("processor"))
        #expect(LlamaHelper.ending(Int32(bitPattern: 0xC000_0135)).contains("0xC0000135") && LlamaHelper.ending(Int32(bitPattern: 0xC000_0135)).contains("missing"))
        #expect(LlamaHelper.ending(1) == " (status 1)")
        #expect(LlamaHelper.missingInstructions() == nil)
    }
    #endif

    @Test func aRequestWithoutTheKeyIsRefused() async throws {
        let rig = try Rig()
        _ = await rig.events(request())
        let endpoint = try await rig.helper.ready(model: rig.modelFile, context: 16_384)
        var failure: Error?
        do { for try await _ in LlamaClient.chat(LlamaChat(messages: [LlamaMessage("user", "hi")]), at: LlamaEndpoint(port: endpoint.port, key: "wrong")) {} } catch { failure = error }
        #expect(failure as? LlamaClientError == .server(status: 401, message: "Invalid API Key"))
        #expect(endpoint.key.count >= 32 && endpoint.base.absoluteString == "http://127.0.0.1:\(endpoint.port)")
        await rig.close()
    }
}

extension SQLEvent {
    var isStatus: Bool { if case .status = self { return true } else { return false } }
}

final class Box<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func change(_ body: (inout Value) -> Void) { lock.withLock { body(&stored) } }
}
