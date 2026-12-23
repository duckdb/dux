// What the user interface can still hold after an instance is closed or gone must fail gently;
// previews keep to their budget and do not queue up.
import Foundation
import Testing
@testable import DuckDBEngine
import DuckDBEngineMock

@Suite struct AfterTheInstanceIsGone {
    /// Everything a window can hold, used after `close()`.
    static func afterClose(_ engine: Engine, options: InstanceOptions) async throws {
        let instance = try await engine.open(.memory, options: options)
        let session = try instance.newSession()
        let outcome = await session.run("SELECT 1 AS a, 'x' AS b", onProgress: nil)
        let result = try #require(outcome.result)
        let sorted = try await result.sorted(by: [SortKey(column: 0)])
        let statistics = result.statistics
        let catalog = instance.catalog, completion = instance.completion, extensions = instance.extensions
        let changes = instance.extensionChanges()
        await instance.close()
        // None of these may trap; each ends in an error, an empty answer or a refusal.
        #expect(await completion.suggestions(for: "SEL", cursor: 3, limit: 5).isEmpty)
        _ = try? await catalog.snapshot()
        _ = try? await catalog.attach(URL(fileURLWithPath: "/nonexistent/x.duckdb"), as: "x", readOnly: true)
        _ = try? await catalog.detach("x")
        _ = try? await extensions.list()
        _ = try? await extensions.load("tpch")
        _ = try? await extensions.update("tpch")
        extensions.cancel()
        await #expect(throws: EngineError.self) { _ = try await result.page(offset: 0, count: 1) }
        _ = try? await sorted.page(offset: 0, count: 1)
        _ = try? await result.sorted(by: [SortKey(column: 0)])
        _ = try? await statistics.summary()
        _ = try? await statistics.histograms(binCount: 5)
        _ = try? await statistics.topValues(limit: 5)
        statistics.cancel()
        result.dispose()
        _ = result.approximateByteSize
        guard case .failed = await session.run("SELECT 1", onProgress: nil).status else { Issue.record("a closed session ran a statement"); return }
        _ = await session.preview("SELECT 1", policy: .patient)
        _ = await session.check("SELECT 1", policy: .standard)
        _ = await session.lastProfile()
        _ = session.pipelineProgress()
        session.interrupt()
        session.close()
        for await _ in changes {}                         // the stream has ended
        _ = try? await instance.persistedResults()
        _ = await instance.remoteCacheStatistics()
        await instance.clearRemoteCache()
        _ = instance.resultStoreByteSize
        #expect(throws: EngineError.self) { _ = try instance.newSession() }
        await instance.close()                            // again does no harm
    }

    /// The parts of an instance that do not keep it alive, used after the instance is gone
    /// (this is what crashed: a suggestion request that outlived its window).
    static func afterRelease(_ engine: Engine, options: InstanceOptions) async throws {
        var instance: Instance? = try await engine.open(.memory, options: options)
        let catalog = instance!.catalog, completion = instance!.completion, extensions = instance!.extensions
        weak let gone: AnyObject? = instance as AnyObject?
        instance = nil
        #expect(gone == nil)
        #expect(await completion.suggestions(for: "SELECT c", cursor: 8, limit: 5).isEmpty)
        await #expect(throws: (any Error).self) { _ = try await catalog.snapshot() }
        _ = try? await catalog.attach(URL(fileURLWithPath: "/nonexistent/x.duckdb"), as: "x", readOnly: true)
        _ = try? await catalog.detach("x")
        _ = try? await extensions.list()
        _ = try? await extensions.install("tpch_not_really")
        extensions.cancel()
    }

    @Test func theRealEngineFailsGentlyAfterClose() async throws {
        let scratch = try Scratch()
        try await AfterTheInstanceIsGone.afterClose(scratch.engine, options: scratch.options())
    }
    @Test func theRealEngineFailsGentlyAfterTheInstanceWasLetGoOf() async throws {
        let scratch = try Scratch()
        try await AfterTheInstanceIsGone.afterRelease(scratch.engine, options: scratch.options())
    }
    @Test func theMockFailsGentlyAfterClose() async throws {
        try await AfterTheInstanceIsGone.afterClose(MockEngine(), options: InstanceOptions())
    }
    @Test func theMockFailsGentlyAfterTheInstanceWasLetGoOf() async throws {
        // (The mock's catalog and extensions hold their own data and go on answering; its suggestions need the instance.)
        let engine = MockEngine()
        var instance: Instance? = try await engine.open(.memory, options: InstanceOptions())
        let completion = instance!.completion
        instance = nil
        #expect(await completion.suggestions(for: "SELECT c", cursor: 8, limit: 5).isEmpty)
    }
}

@Suite struct SyntaxErrorsHaveAPlace {
    @Test func withoutASession() throws {
        let syntax = try DuckDBSyntax.make()
        let cases: [(String, String)] = [
            ("SELECT * FRM customers", "customers"),
            ("SELECT 'ü🦆', FROM t WHERE (a >", ">"),
            ("-- ünïcödé 🦆\nSELECT a b c FROM t", "c"),
            ("SELECT 1;\nSELECT 'ü' FRM t", "t"),
            ("SELECT * FROM t WHERE", "WHERE"),
            ("INSERT INTO VALUES (1)", "1"),
        ]
        for (text, expected) in cases {
            let error = try #require(syntax.syntaxError(in: text), "\(text) parsed")
            #expect(error.kind == .syntax)
            #expect(substring(text, error.range) == expected, "\(text): \(String(describing: error.range)) \(error.message)")
            #expect(!error.message.contains("{\""), "\(error.message)")
        }
        #expect(syntax.syntaxError(in: "SELECT 'ü🦆' AS x") == nil)
        #expect(syntax.kind(of: "SELECT 1") == .select)
    }
}

@Suite struct PreviewsKeepTime {
    @Test func aPreviewOverItsBudgetIsPausedCloseToTheBudget() async throws {
        let scratch = try Scratch()
        let instance = try await scratch.open()
        let session = try instance.newSession()
        // A cross product: single steps of it take long, which a check between steps would not notice in time.
        var worst = 0.0, best = Double.infinity
        for _ in 0..<3 {
            let started = Date()
            let outcome = await session.preview("SELECT count(*) FROM range(100000000) a, range(100) b", policy: PreviewPolicy(timeBudget: 0.4))
            guard case .paused(let elapsed) = outcome else {
                Issue.record("not paused: \(outcome)"); return
            }
            worst = max(worst, Date().timeIntervalSince(started))
            best = min(best, Date().timeIntervalSince(started))
            #expect(elapsed >= 0.4)
        }
        print("preview budget 0.4 s: paused after at most \(String(format: "%.3f", worst)) s")
        // Measured on a quiet machine: 0.43 s for a budget of 0.4 s (it was 0.65 s when the
        // budget was only looked at between steps). The bound here is wide: this Mac is shared.
        // Paused and not finished, every time, and never a minute late. "Close to the budget"
        // is said of the best of the three rounds: what the engine does when it gets the
        // processor, whatever else the machine was doing in the other rounds.
        #expect(worst < TestTiming.patience, "paused only after \(worst) s")
        #expect(best < TestTiming.bound(2), "paused after \(best) s at best")
        #expect(try await scalar(session, "SELECT 1") == "1")
        await instance.close()
    }

    @Test func ofThreeQuickPreviewsOnlyTheLastOneRuns() async throws {
        let scratch = try Scratch()
        let instance = try await scratch.open()
        let session = try instance.newSession()
        // A statement without an end and a budget of two minutes: a preview that came back
        // within one did so because it was interrupted, cancelled or done, not because its
        // time was up.
        let slow = TestTiming.endless
        let policy = PreviewPolicy(timeBudget: 2 * TestTiming.patience)
        // Three keystrokes: each interrupts what is there and asks anew, without waiting for answers.
        session.interrupt()
        async let first = session.preview(slow + " -- 1", policy: policy)
        for _ in 0..<Int(TestTiming.patience * 50) where !session.isBusy { try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)          // the first one is running
        async let second = session.preview(slow + " -- 2", policy: policy)       // waits behind the first
        try await Task.sleep(nanoseconds: 50_000_000)
        let started = Date()
        session.interrupt()                                     // ends the first, cancels the second where it waits
        async let third = session.preview("SELECT 3 AS three", policy: policy)
        let (one, two, three) = await (first, second, third)
        guard case .interrupted = one else { Issue.record("the first preview was not interrupted: \(one)"); return }
        guard case .interrupted = two else { Issue.record("the second preview ran: \(two)"); return }
        guard case .result(let handle) = three else { Issue.record("the third preview did not run: \(three)"); return }
        #expect(try await handle.page(offset: 0, count: 1).text(row: 0, column: 0) == "3")
        #expect(Date().timeIntervalSince(started) < TestTiming.patience)           // the second did not run (it would for two minutes)
        // A run that waits behind a preview is not cancelled by an interrupt: the preview gives way to it.
        async let running = session.preview(slow, policy: policy)
        for _ in 0..<Int(TestTiming.patience * 50) where !session.isBusy { try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        async let queuedRun = session.run("SELECT 7 AS seven", onProgress: nil)
        try await Task.sleep(nanoseconds: 50_000_000)
        session.interrupt()
        _ = await running
        #expect(await queuedRun.result != nil)
        await instance.close()
    }

    @Test func theMockCancelsWaitingPreviewsToo() async throws {
        let engine = MockEngine()
        engine.slowSeconds = 30
        let instance = try await engine.open(.memory, options: InstanceOptions())
        let session = try instance.newSession()
        let policy = PreviewPolicy(timeBudget: 30)
        async let first = session.preview("SELECT * FROM events -- slow 1", policy: policy)
        try await Task.sleep(nanoseconds: 150_000_000)
        async let second = session.preview("SELECT * FROM events -- slow 2", policy: policy)
        try await Task.sleep(nanoseconds: 50_000_000)
        session.interrupt()
        guard case .interrupted = await first, case .interrupted = await second else { Issue.record("the mock ran a stale preview"); return }
        guard case .result = await session.preview("SELECT * FROM customers", policy: policy) else { Issue.record("no preview"); return }
    }
}

@Suite struct AStatementThatGoesDeep {
    /// DuckDB binds and plans some statements as deep as they are wide; the threads of a queue have little stack.
    @Test func someHundredDistinctCountsAreCheckedPreviewedAndRun() async throws {
        let scratch = try Scratch()
        let instance = try await scratch.open()
        let session = try instance.newSession()
        let count = 400
        let sql = "SELECT " + (0..<count).map { "count(DISTINCT range + \($0)) AS n\($0)" }.joined(separator: ", ") + " FROM range(10)"
        _ = await session.check(sql, policy: .standard)
        _ = await session.preview(sql, policy: .patient)
        let result = try #require(await session.run(sql, onProgress: nil).result)
        #expect(result.columns.count == count)
        let page = try await result.page(offset: 0, count: 1)
        #expect(page.text(row: 0, column: 0) == "10" && page.text(row: 0, column: count - 1) == "10")
        await instance.close()
    }
}

@Suite struct AnInstanceLetGoOfWhileTheEngineLooksAtIt {
    /// The engine looks through its open instances with its lock held (which of them has a file). An instance that
    /// its owner lets go of in that moment is taken down by whoever looked, and an instance that goes takes the
    /// same lock: it has to go after the lock is free again, or the thread waits for itself for ever.
    @Test(.timeLimit(.minutes(1))) func itGoesWhenTheLookIsOverAndNothingWaitsForItself() async throws {
        let scratch = try Scratch()
        final class Owner: @unchecked Sendable { var instance: Instance?; var looks = 0 }
        let owner = Owner()
        let file = scratch.directory.appendingPathComponent("open.duckdb")
        owner.instance = try await scratch.engine.open(.file(file), options: scratch.options())
        weak let gone: AnyObject? = owner.instance as AnyObject?
        // (Another file that is there: the engine then asks every open instance whether it has that file under another name.)
        let other = scratch.directory.appendingPathComponent("other.duckdb")
        try Data("not a database".utf8).write(to: other)
        scratch.engine.whileLooking = {
            owner.looks += 1
            owner.instance = nil
        }
        #expect(scratch.engine.openInstance(at: other) == nil)
        scratch.engine.whileLooking = nil
        #expect(owner.looks == 1)
        #expect(gone == nil)
        // The engine is as it was: the file can be opened again.
        let again = try await scratch.engine.open(.file(file), options: scratch.options())
        #expect(scratch.engine.openInstance(at: file) != nil)
        await again.close()
    }
}

@Suite struct AFileAttachedAgainRightAfterItWasDetached {
    /// A script detaches a file and attaches it again (read-only, say) while the catalog is being read for the
    /// sidebar. The read began before the file was detached and has it until it ends: DuckDB then refuses the file
    /// as one that is attached already. Seen as a run that stopped at its ATTACH on a machine with much else to do.
    @Test(.timeLimit(.minutes(1))) func theCatalogBeingReadDoesNotMakeTheAttachFail() async throws {
        let scratch = try Scratch()
        let instance = try await scratch.engine.open(.file(scratch.directory.appendingPathComponent("w.duckdb")), options: scratch.options())
        let session = try instance.newSession()
        let archive = scratch.directory.appendingPathComponent("archive.duckdb").path
        func done(_ sql: String) async -> Bool {
            let outcome = await session.run(sql, onProgress: nil)
            if case .failed(let error) = outcome.status { Issue.record("\(sql.prefix(12)): \(error.message)"); return false }
            return true
        }
        #expect(await done("ATTACH '\(archive)' AS old"))
        #expect(await done("CREATE TABLE old.t (i INTEGER)"))
        // The read, as one statement that takes its time: it has looked at every database and is not over yet.
        let local = try #require(instance as? LocalInstance)
        let (looked, looking) = AsyncStream<Void>.makeStream()
        async let read: Void = local.meta.perform { connection in
            _ = try connection.execute("BEGIN")
            _ = try connection.execute("SELECT count(*) FROM duckdb_tables()")
            looking.yield()
            Thread.sleep(forTimeInterval: 0.3)
            _ = try connection.execute("COMMIT")
        }
        for await _ in looked { break }
        #expect(await done("DETACH old"))
        #expect(await done("ATTACH '\(archive)' AS old (READ_ONLY)"))
        try await read
        let catalog = try await instance.catalog.snapshot()
        #expect(catalog.databases.first { $0.name == "old" }?.isReadOnly == true)
        await instance.close()
    }
}

@Suite struct TheFileIsFreeWhenTheCloseHasReturned {
    /// A window that is closed in the moment after it was opened: what its session had set up is being put back,
    /// on a connection of its own that is being made just then. The close closed the connections it knew, said
    /// that it was done, and the new one had the database, and its file, for some milliseconds more: on Windows
    /// the file could not be opened again in that time ("used by another process").
    @Test func aConnectionThatIsBeingMadeWhileTheInstanceClosesIsWaitedFor() async throws {
        let scratch = try Scratch()
        let file = scratch.file("free.duckdb")
        for round in 0..<40 {
            let instance = try #require(try await scratch.engine.open(.file(file), options: scratch.options()) as? LocalInstance)
            let making = Task.detached { for _ in 0..<8 { _ = try? instance.makeWorker(label: "late") } }
            // (At another moment of the making each time.)
            if round % 4 != 0 { await Task.yield() }
            await instance.close()
            #if canImport(Darwin)
            #expect(openDescriptors(on: file) == 0, "round \(round)")
            #endif
            // (Where a file that is open cannot be opened again, this says the same.)
            let again = try await scratch.engine.open(.file(file), options: scratch.options())
            await again.close()
            await making.value
        }
    }
}

#if canImport(Darwin)
/// How many descriptors of this process are open on the file.
private func openDescriptors(on file: URL) -> Int {
    let wanted = file.resolvingSymlinksInPath().path
    var count = 0
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    for descriptor in Int32(0)..<4096 where fcntl(descriptor, F_GETPATH, &buffer) == 0 {
        if URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path == wanted { count += 1 }
    }
    return count
}
#endif
