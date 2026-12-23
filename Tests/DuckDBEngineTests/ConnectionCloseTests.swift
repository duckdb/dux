// A connection is closed on whatever thread lets go of it, also while a statement of another thread has it.
// DuckDB frees a connection that is disconnected: the statement must never meet the freed one.
// (It did: an instance that was let go of without `close()` closed the connection its own queue was reading the
// extensions with, and the process ended with an access violation under duckdb_prepare, most often on Windows.)
import Foundation
import Testing
@testable import DuckDBEngine

@Suite struct AConnectionClosedUnderAStatement {
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
    private final class Count: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func add() { lock.withLock { count += 1 } }
    }

    /// Closed by another thread while its statement runs, the connection takes nothing new, and is still the
    /// statement's: an interrupt reaches it. (Disconnected under the statement, nothing could stop it any more.)
    @Test func theStatementKeepsItsConnectionAndCanStillBeInterrupted() throws {
        let database = try NativeDatabase(path: nil, settings: [("threads", "\(TestTiming.threads)")])
        defer { database.close() }
        let connection = try database.connect()
        let closed = Flag()
        var openAfterClose: Bool?
        // (Long enough to be still running when it is interrupted, and with an end, should it not be.)
        let outcome = Result { try connection.execute("SELECT max(md5(i::VARCHAR)) FROM range(300000000) t(i)", tick: {
            guard !closed.isSet else { return true }
            let done = DispatchSemaphore(value: 0)
            Thread.detachNewThread { connection.close(); done.signal() }
            // The close does not wait for the statement (which waits for it, here).
            guard done.wait(timeout: .now() + TestTiming.patience) == .success else { return false }
            closed.set()
            openAfterClose = connection.isOpen
            connection.interrupt()
            return true
        }) }
        #expect(closed.isSet && openAfterClose == false)
        switch outcome {
        case .success: Issue.record("the statement ran to its end: the interrupt did not reach it")
        case .failure(let error): #expect((error as? NativeError)?.text.contains("INTERRUPT") == true, "\(error)")
        }
        // Closed for good once the statement has left it.
        #expect(!connection.isOpen)
        #expect(throws: EngineError.self) { _ = try connection.execute("SELECT 1") }
        #expect(throws: EngineError.self) { _ = try connection.prepare("SELECT 1") }
        #expect(connection.profile() == nil)
        connection.close()
    }

    /// One thread runs statement after statement, another closes the connection at some moment: every statement
    /// either has its answer or is told that the connection is closed, and the process is still there.
    @Test func closedAtAnyMomentAStatementAnswersOrIsRefused() throws {
        let database = try NativeDatabase(path: nil, settings: [("threads", "1")])
        defer { database.close() }
        let answered = Count(), refused = Count()
        for round in 0..<400 {
            let connection = try database.connect()
            let started = DispatchSemaphore(value: 0), ended = DispatchSemaphore(value: 0)
            let wrong = Flag()
            Thread.detachNewThread {
                var first = true
                while true {
                    do {
                        let rows = try connection.execute("SELECT 42")
                        if rows.cells != ["42"] { wrong.set() }
                        answered.add()
                    } catch EngineError.closed {
                        refused.add()
                        break
                    } catch {
                        wrong.set()
                        break
                    }
                    if first { first = false; started.signal() }
                }
                if first { started.signal() }
                ended.signal()
            }
            started.wait()
            // (At a different moment of a statement each round.)
            pause(microseconds: UInt32(round % 40) * 25)
            connection.close()
            #expect(ended.wait(timeout: .now() + TestTiming.patience) == .success)
            #expect(!wrong.isSet && !connection.isOpen)
        }
        #expect(answered.value >= 400 && refused.value == 400)
    }

    /// The way it happened: a session's statement has the instance look at its extensions, on a queue of the
    /// instance, and the instance is let go of meanwhile without having been closed.
    @Test func anInstanceLetGoOfWhileItsQueueReads() async throws {
        let scratch = try Scratch()
        for _ in 0..<12 {
            var instance: Instance? = try await scratch.open()
            var session: Session? = try #require(instance).newSession()
            #expect(await session?.run("SELECT 1", onProgress: nil).result != nil)
            session = nil
            instance = nil
        }
        // (The engine goes on: another instance opens and answers.)
        let instance = try await scratch.open()
        #expect(try await instance.newSession().run("SELECT 2", onProgress: nil).result?.page(offset: 0, count: 1).rowCount == 1)
        await instance.close()
    }
}
