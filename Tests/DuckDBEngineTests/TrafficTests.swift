// What a database moved over the network, as the engine reads it from DuckDB's log of HTTP requests
// (LocalTraffic.swift): the bytes are the server's, the log stays small, and a person's own logging is theirs.
import Foundation
import Testing
@testable import DuckDBEngine

/// What the engine said was moved.
private final class Tally: @unchecked Sendable {
    private let lock = NSLock()
    private var received: UInt64 = 0
    private var sent: UInt64 = 0
    func add(_ received: UInt64, _ sent: UInt64) { lock.withLock { self.received += received; self.sent += sent } }
    var totals: (received: UInt64, sent: UInt64) { lock.withLock { (received, sent) } }
}

@Suite struct NetworkTrafficOfADatabase {
    /// The body the local server sends for everything it is asked for but HEAD.
    private static let body: UInt64 = 12
    /// How logging is set (the mode, the kinds, whether it is on): "ENABLE_SELECTED HTTP 1" is the engine's way.
    private static let how = "SELECT string_agg(value, ' ' ORDER BY name DESC) FROM duckdb_settings() WHERE name IN ('enable_logging', 'logging_mode', 'enabled_log_types')"

    private func text(_ session: Session, _ sql: String) async throws -> String? {
        let outcome = await session.run(sql, onProgress: nil)
        #expect(outcome.error == nil, "\(sql): \(String(describing: outcome.error))")
        let result = try #require(outcome.result)
        return try await result.page(offset: 0, count: 1).text(row: 0, column: 0)
    }
    private func run(_ session: Session, _ sql: String) async {
        let outcome = await session.run(sql, onProgress: nil)
        #expect(outcome.error == nil, "\(sql): \(String(describing: outcome.error))")
    }
    /// Waits until `done` says so; false when it never did.
    private func eventually(_ done: () async throws -> Bool) async rethrows -> Bool {
        let deadline = Date().addingTimeInterval(TestTiming.patience)
        while Date() < deadline {
            if try await done() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }
    private func bodies(_ server: CountingServer) -> UInt64 { UInt64(server.log.filter { !$0.hasPrefix("HEAD") }.count) * Self.body }

    @Test func howLoggingIsSetSaysWhetherRequestsCanBeRead() {
        let own = LoggingSettings(["enable_logging": "1", "logging_mode": "ENABLE_SELECTED", "logging_level": "DEBUG", "enabled_log_types": "HTTP", "logging_sink": "memory"])
        #expect(own.isOwn && own.recordsRequests)
        var other = own
        other.enabledTypes = "QueryLog"
        #expect(!other.isOwn && !other.recordsRequests)
        other.enabledTypes = "QueryLog, http"
        #expect(!other.isOwn && other.recordsRequests)
        // Everything at one level: HTTP entries are written at DEBUG.
        var level = LoggingSettings(["enable_logging": "true", "logging_mode": "LEVEL_ONLY", "logging_level": "INFO", "logging_sink": "memory"])
        #expect(!level.isOwn && !level.recordsRequests)
        level.level = "TRACE"
        #expect(!level.isOwn && level.recordsRequests)
        var without = LoggingSettings(["enable_logging": "1", "logging_mode": "DISABLE_SELECTED", "logging_level": "DEBUG", "disabled_log_types": "HTTP,QueryLog", "logging_sink": "memory"])
        #expect(!without.recordsRequests)
        without.disabledTypes = "QueryLog"
        #expect(without.recordsRequests && !without.isOwn)
        // Off, or written where it cannot be read.
        var elsewhere = own
        elsewhere.storage = "file"
        #expect(!elsewhere.isOwn && !elsewhere.recordsRequests)
        var off = own
        off.enabled = false
        #expect(!off.isOwn && !off.recordsRequests && !LoggingSettings().recordsRequests && !LoggingSettings([:]).enabled)
    }

    @Test func whatCameSinceTheLastReading() {
        let before = TrafficTotals(entries: 3, received: 100, sent: 10)
        #expect(TrafficTotals(entries: 5, received: 180, sent: 10).growth(since: before) == (80, 0))
        #expect(before.growth(since: before) == (0, 0))
        // A log that holds less than it did was emptied by somebody: what it holds is new.
        #expect(TrafficTotals(entries: 1, received: 40, sent: 2).growth(since: before) == (40, 2))
        #expect(TrafficTotals().growth(since: before) == (0, 0))
    }

    @Test func theBytesAreTheServersAndTheLogStaysEmpty() async throws {
        try await NetworkTurn.shared.oneAtATime { try await self.theBytesAreTheServersAndTheLogStaysEmptyAlone() }
    }
    private func theBytesAreTheServersAndTheLogStaysEmptyAlone() async throws {
        let server = try CountingServer()
        defer { server.stop() }
        let tally = Tally()
        let scratch = try Scratch(onTraffic: { tally.add($0, $1) })
        let instance = try await scratch.open()
        let session = try instance.newSession()
        // On before the first statement, for HTTP only.
        #expect(try await text(session, Self.how) == "ENABLE_SELECTED HTTP 1")
        for sql in ["SET http_timeout = \(Int(TestTiming.patience))", "SET http_retries = 0", "SET enable_external_file_cache = false"] { await run(session, sql) }
        #expect(tally.totals == (0, 0))
        for round in 1...3 {
            #expect(try await text(session, "SELECT count(*)::VARCHAR FROM read_csv('http://127.0.0.1:\(server.port)/data.csv')") == "2")
            let counted = await eventually { tally.totals.received == bodies(server) }
            #expect(counted, "round \(round): counted \(tally.totals.received), the server sent \(bodies(server)): \(server.log)")
            #expect(bodies(server) >= UInt64(round) * Self.body && tally.totals.sent == 0)
            // With nothing in hand, what was counted is gone from the log.
            let emptied = try await eventually { try await text(session, "SELECT count(*)::VARCHAR FROM duckdb_logs") == "0" }
            #expect(emptied)
        }
        // A statement that switches logging off finds it on again.
        await run(session, "CALL disable_logging()")
        let onAgain = try await eventually { try await text(session, Self.how) == "ENABLE_SELECTED HTTP 1" }
        #expect(onAgain)
        // How logging is set is no part of a session's state.
        let state = try await session.captureState()
        #expect(!state.settings.contains { $0.name.contains("log") }, "\(state.settings)")
        await instance.close()
    }

    @Test func countedWhileTheStatementStillRuns() async throws {
        try await NetworkTurn.shared.oneAtATime { try await self.countedWhileTheStatementStillRunsAlone() }
    }
    private func countedWhileTheStatementStillRunsAlone() async throws {
        let server = try CountingServer()
        defer { server.stop() }
        let tally = Tally()
        let scratch = try Scratch(onTraffic: { tally.add($0, $1) })
        let instance = try await scratch.open()
        let session = try instance.newSession()
        for sql in ["SET http_timeout = \(Int(TestTiming.patience))", "SET http_retries = 0"] { await run(session, sql) }
        // The file is read in the statement's first moments; the statement itself never ends.
        let running = Task { await session.run("SELECT max(md5(i::VARCHAR || a::VARCHAR)) FROM read_csv('http://127.0.0.1:\(server.port)/data.csv'), range(2000000000000) t(i)", onProgress: nil) }
        let counted = await eventually { tally.totals.received > 0 && tally.totals.received == bodies(server) }
        #expect(counted, "counted \(tally.totals.received), the server sent \(bodies(server)): \(server.log)")
        #expect(session.isBusy)
        session.interrupt()
        _ = await running.value
        await instance.close()
    }

    @Test func aPersonsOwnLogIsLeftAlone() async throws {
        try await NetworkTurn.shared.oneAtATime { try await self.aPersonsOwnLogIsLeftAloneAlone() }
    }
    private func aPersonsOwnLogIsLeftAloneAlone() async throws {
        let server = try CountingServer()
        defer { server.stop() }
        let tally = Tally()
        let scratch = try Scratch(onTraffic: { tally.add($0, $1) })
        let instance = try await scratch.open()
        let session = try instance.newSession()
        let fetch = "SELECT count(*)::VARCHAR FROM read_csv('http://127.0.0.1:\(server.port)/data.csv')"
        let settings = Self.how
        for sql in ["SET http_timeout = \(Int(TestTiming.patience))", "SET http_retries = 0", "SET enable_external_file_cache = false", "CALL enable_logging('QueryLog')"] { await run(session, sql) }
        #expect(try await text(session, fetch) == "2")
        // Long enough for several readings: nothing is counted, changed or emptied.
        try await Task.sleep(nanoseconds: UInt64((TrafficWatch.interval + TrafficWatch.settle) * 3e9))
        #expect(tally.totals == (0, 0))
        #expect(try await text(session, settings) == "ENABLE_SELECTED QueryLog 1")
        #expect(try await text(session, "SELECT (count(*) >= 2)::VARCHAR FROM duckdb_logs WHERE type = 'QueryLog'") == "true")
        // Switched off, the entries are still the person's to read: logging stays off over them.
        await run(session, "CALL disable_logging()")
        #expect(try await text(session, fetch) == "2")
        try await Task.sleep(nanoseconds: UInt64((TrafficWatch.interval + TrafficWatch.settle) * 3e9))
        #expect(try await text(session, settings) == "ENABLE_SELECTED QueryLog 0")
        #expect(try await text(session, "SELECT (count(*) >= 2)::VARCHAR FROM duckdb_logs WHERE type = 'QueryLog'") == "true")
        #expect(tally.totals == (0, 0))
        // Emptied by the person, the log is the engine's again, and what is fetched from then on is counted.
        await run(session, "CALL truncate_duckdb_logs()")
        let onAgain = try await eventually { try await text(session, settings) == "ENABLE_SELECTED HTTP 1" }
        #expect(onAgain)
        let before = bodies(server)
        #expect(try await text(session, fetch) == "2")
        let counted = await eventually { tally.totals.received == bodies(server) - before && tally.totals.received > 0 }
        #expect(counted, "counted \(tally.totals.received), the server sent \(bodies(server) - before) after the log was emptied")
        // A person who logs HTTP among other things is counted as well, and their log is not emptied.
        await run(session, "CALL enable_logging(['HTTP', 'QueryLog'])")
        let had = tally.totals.received, sentBefore = bodies(server)
        #expect(try await text(session, fetch) == "2")
        let both = await eventually { tally.totals.received - had == bodies(server) - sentBefore && tally.totals.received > had }
        #expect(both, "counted \(tally.totals.received - had), the server sent \(bodies(server) - sentBefore)")
        try await Task.sleep(nanoseconds: UInt64((TrafficWatch.interval + TrafficWatch.settle) * 2e9))
        #expect(try await text(session, "SELECT (count(*) >= 1)::VARCHAR FROM duckdb_logs WHERE type = 'HTTP'") == "true")
        await instance.close()
    }

    @Test func withNobodyLookingLoggingIsSwitchedOffAgain() async throws {
        try await NetworkTurn.shared.oneAtATime { try await self.withNobodyLookingLoggingIsSwitchedOffAgainAlone() }
    }
    private func withNobodyLookingLoggingIsSwitchedOffAgainAlone() async throws {
        final class Switch: @unchecked Sendable {
            private let lock = NSLock()
            private var on = true
            var isOn: Bool {
                get { lock.withLock { on } }
                set { lock.withLock { on = newValue } }
            }
        }
        let server = try CountingServer()
        defer { server.stop() }
        let tally = Tally(), looking = Switch()
        let scratch = try Scratch(onTraffic: { tally.add($0, $1) }, countsTraffic: { looking.isOn })
        let instance = try await scratch.open()
        let session = try instance.newSession()
        let fetch = "SELECT count(*)::VARCHAR FROM read_csv('http://127.0.0.1:\(server.port)/data.csv')"
        for sql in ["SET http_timeout = \(Int(TestTiming.patience))", "SET http_retries = 0", "SET enable_external_file_cache = false"] { await run(session, sql) }
        #expect(try await text(session, Self.how) == "ENABLE_SELECTED HTTP 1")
        looking.isOn = false
        #expect(try await text(session, fetch) == "2")
        let off = try await eventually { try await text(session, Self.how)?.hasSuffix(" 0") == true }
        #expect(off)
        #expect(try await text(session, fetch) == "2")
        try await Task.sleep(nanoseconds: UInt64((TrafficWatch.interval + TrafficWatch.settle) * 3e9))
        #expect(tally.totals == (0, 0))
        #expect(try await text(session, "SELECT count(*)::VARCHAR FROM duckdb_logs") == "0")
        // Looked at again: on with the next work, and counted from there.
        looking.isOn = true
        let before = bodies(server)
        let on = try await eventually { try await text(session, Self.how) == "ENABLE_SELECTED HTTP 1" }
        #expect(on)
        #expect(try await text(session, fetch) == "2")
        let counted = await eventually { tally.totals.received == bodies(server) - before && tally.totals.received > 0 }
        #expect(counted, "counted \(tally.totals.received), the server sent \(bodies(server) - before)")
        await instance.close()
    }

    @Test func nobodyAskedNothingIsLogged() async throws {
        let scratch = try Scratch()
        let instance = try await scratch.open()
        let session = try instance.newSession()
        #expect(try await text(session, Self.how)?.hasSuffix(" 0") == true)
        await instance.close()
    }

    @Test func aDatabaseThatIsOnlyReadIsCountedToo() async throws {
        let tally = Tally()
        let scratch = try Scratch(onTraffic: { tally.add($0, $1) })
        let file = scratch.file("kept.duckdb")
        let first = try await scratch.open(.file(file))
        let writer = try first.newSession()
        await run(writer, "CREATE TABLE t AS SELECT 1 AS a")
        await first.close()
        let instance = try await scratch.open(.file(file), readOnly: true)
        let session = try instance.newSession()
        #expect(try await text(session, Self.how) == "ENABLE_SELECTED HTTP 1")
        await instance.close()
    }
}
