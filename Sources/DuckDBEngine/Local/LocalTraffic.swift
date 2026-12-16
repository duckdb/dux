// What a database moved over the network, for whoever wants to know (`LocalEngine.Configuration.onTraffic`:
// the app's load indicator).
//
// DuckDB says it in one place only: its log. With `CALL enable_logging('HTTP')` every HTTP request DuckDB
// makes (https, s3 and the like through httpfs, and the download of an extension) leaves an entry in
// `duckdb_logs` when it has ended, with the length of what was sent (`request_body_length`) and the answer's
// headers, of which `Content-Length` is the length of what came back. The profile of a statement has no such
// figure (its `io.total_bytes_read` is storage of every kind), and a request that is still under way is nowhere.
// So what is counted is: the bodies of requests that have ended, at the moment they end. Not the headers, not
// what TLS adds, not an answer that states no length (a chunked one), not a request that was cut off.
//
// Measured with DuckDB 2.0.1 against a local server that counted what it sent: a Parquet file read in 12
// requests, 12 132 074 bytes by the server's count and by this one; a multipart upload to an S3 address,
// 7 243 272 bytes in its PUT by both. A connection can read the log while another runs a statement. An answer
// to HEAD states the length of the file and has no body: it is not counted.
//
// The log is a setting of the whole database and it is the person's as well, so the rules are:
//   - Logging off and nothing but HTTP entries in the log: it is switched on, for HTTP only, into memory
//     (DuckDB's default place). A statement that switches it off again finds it on again a moment later.
//   - Logging on as this file sets it: the entries are counted, and the log is emptied when the database has
//     nothing in hand and when it holds `capacity` entries (about 0.6 KB each), so it does not grow.
//   - Logging on in another way (the person's own `CALL enable_logging(...)`): nothing is changed and nothing
//     is emptied. If that way writes HTTP entries into memory they are counted; if not, the database's traffic
//     is not counted until logging is switched off again.
//   - Entries of another kind in the log are the person's (they logged something, switched logging off and
//     have yet to look): the log is not emptied, and logging is not switched on over them. The database's
//     traffic is not counted until the person has emptied the log (`CALL truncate_duckdb_logs()`).
// Whoever is told can say that nobody is looking (`LocalEngine.Configuration.countsTraffic`): nothing is read
// then, and logging that is on as this file sets it is switched off again and its entries dropped, the next time
// the database works.
// Emptying while requests are under way can lose the entries that arrive between the reading and the emptying
// (a millisecond in every `capacity` requests): the count errs on the quiet side.
//
// All of it runs on a queue of the instance with a connection of its own, as everything the engine asks of
// DuckDB does: while a connection of the database is inside DuckDB every `interval`, and once shortly after the
// last one has come out. A database nobody uses is not asked anything. Reading costs about 6 µs an entry
// (measured: 24 ms for 4200); a log of the person's that is long makes a reading slow, and the next one then
// waits `patience` times as long as it took.
import Foundation

/// How DuckDB's logging is set, as `duckdb_settings()` has it.
struct LoggingSettings: Equatable {
    var enabled = false
    /// LEVEL_ONLY, ENABLE_SELECTED or DISABLE_SELECTED.
    var mode = ""
    var level = ""
    var enabledTypes = ""
    var disabledTypes = ""
    /// Where the entries go: "memory", "stdout", "file".
    var storage = ""

    init() {}
    init(_ values: [String: String]) {
        enabled = ["1", "true"].contains(values["enable_logging"]?.lowercased() ?? "")
        mode = values["logging_mode"]?.uppercased() ?? ""
        level = values["logging_level"]?.uppercased() ?? ""
        enabledTypes = values["enabled_log_types"] ?? ""
        disabledTypes = values["disabled_log_types"] ?? ""
        storage = (values["logging_storage"] ?? values["logging_sink"] ?? "").lowercased()
    }

    private static func types(_ list: String) -> Set<String> {
        Set(list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).uppercased() })
    }
    /// HTTP entries are written at the level DEBUG.
    private var levelReaches: Bool { ["DEBUG", "TRACE"].contains(level) }

    /// What `CALL enable_logging('HTTP')` leaves behind: the log is this file's to empty.
    var isOwn: Bool { enabled && storage == "memory" && mode == "ENABLE_SELECTED" && Self.types(enabledTypes) == ["HTTP"] }

    /// Whether a request leaves an entry that can be read.
    var recordsRequests: Bool {
        guard enabled, storage == "memory" else { return false }
        switch mode {
        case "ENABLE_SELECTED": return Self.types(enabledTypes).contains("HTTP")
        case "DISABLE_SELECTED": return levelReaches && !Self.types(disabledTypes).contains("HTTP")
        case "LEVEL_ONLY": return levelReaches
        default: return false
        }
    }
}

/// What the log holds: its HTTP entries and the bytes they add up to.
struct TrafficTotals: Equatable {
    var entries: UInt64 = 0
    var received: UInt64 = 0
    var sent: UInt64 = 0

    /// What came since `before`. A log that holds less than before was emptied in between (by the person): all
    /// it holds now is new.
    func growth(since before: TrafficTotals) -> (received: UInt64, sent: UInt64) {
        guard entries >= before.entries, received >= before.received, sent >= before.sent else { return (received, sent) }
        return (received - before.received, sent - before.sent)
    }
}

final class TrafficWatch: @unchecked Sendable {
    /// Seconds between two readings while the database works, and after its work until the last reading.
    static let interval = 0.5
    static let settle = 0.05
    /// The log is emptied when it holds this many entries, also while the database works.
    static let capacity = 1000
    /// A reading that took a while is not repeated before this many times that while has passed.
    static let patience = 20.0

    static let settingsSQL = "SELECT name, value::VARCHAR FROM duckdb_settings() WHERE name IN "
        + "('enable_logging', 'logging_mode', 'logging_level', 'enabled_log_types', 'disabled_log_types', 'logging_storage', 'logging_sink')"
    static let enableSQL = "CALL enable_logging('HTTP')"
    static let emptySQL = "CALL truncate_duckdb_logs()"
    static let disableSQL = "CALL disable_logging()"
    static let othersSQL = "SELECT count(*) FROM duckdb_logs WHERE \"type\" IS DISTINCT FROM 'HTTP'"
    /// One row: the HTTP entries, the bytes of the answers' bodies, the bytes of the requests' bodies. The name of
    /// the header is written as the server wrote it ("Content-Length", "content-length").
    static let totalsSQL = """
        SELECT count(*)::UBIGINT, \
        coalesce(sum(CASE WHEN upper(request."type") = 'HEAD' THEN 0 ELSE coalesce(list_sum(list_transform(list_filter(map_entries(response.headers), \
        lambda e: lower(e.key) = 'content-length'), lambda e: TRY_CAST(e.value AS UBIGINT))), 0) END), 0)::UBIGINT, \
        coalesce(sum(request.request_body_length), 0)::UBIGINT \
        FROM duckdb_logs_parsed('HTTP')
        """

    private let sink: @Sendable (_ received: UInt64, _ sent: UInt64) -> Void
    private let wanted: @Sendable () -> Bool
    private let lock = NSLock()
    private var worker: Worker?
    /// Calls that are inside DuckDB with a connection of the database.
    private var users = 0
    private var scheduled = false
    /// What the log held at the last reading. The worker's queue only (and `start`, before there is one).
    private var last = TrafficTotals()
    /// Readings were left out because nobody was looking: what the log has gathered since is not counted late.
    private var skipped = false

    init(sink: @escaping @Sendable (_ received: UInt64, _ sent: UInt64) -> Void, wanted: @escaping @Sendable () -> Bool = { true }) {
        self.sink = sink
        self.wanted = wanted
    }

    /// With a connection of the database that is not watched itself. On the caller's thread (the database is not
    /// in use yet): logging is on before the first statement.
    func start(_ worker: Worker) {
        if wanted() { _ = try? prepare(worker.connection) }
        lock.withLock { self.worker = worker }
    }

    func begin() {
        let first: Bool = lock.withLock {
            users += 1
            return users == 1
        }
        if first { schedule(after: Self.interval) }
    }

    func end() {
        let last: Bool = lock.withLock {
            users -= 1
            return users == 0
        }
        if last { schedule(after: Self.settle) }
    }

    /// One reading is always ahead while the database works and after its work has ended: `end` asks for one
    /// unless one is ahead already, which then comes after that end.
    private func schedule(after seconds: Double) {
        let queue: DispatchQueue? = lock.withLock {
            guard let worker, !scheduled else { return nil }
            scheduled = true
            return worker.queue
        }
        queue?.asyncAfter(deadline: .now() + seconds) { [weak self] in self?.tick() }
    }

    private func tick() {
        guard let worker = lock.withLock({ () -> Worker? in
            scheduled = false
            return self.worker
        }) else { return }
        let began = DispatchTime.now().uptimeNanoseconds
        // (A connection that was closed, a database that takes no settings: nothing is counted.)
        try? read(worker.connection)
        let took = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
        if lock.withLock({ users > 0 }) { schedule(after: max(Self.interval, took * Self.patience)) }
    }

    private func settings(_ connection: NativeConnection) throws -> LoggingSettings {
        let rows = try connection.execute(Self.settingsSQL)
        var values: [String: String] = [:]
        for row in 0..<rows.rowCount {
            if let name = rows.cell(row, 0) { values[name] = rows.cell(row, 1) ?? "" }
        }
        return LoggingSettings(values)
    }

    /// The settings as they are, after logging was switched on if it was off.
    @discardableResult
    private func prepare(_ connection: NativeConnection) throws -> LoggingSettings {
        let found = try settings(connection)
        guard !found.enabled, try !holdsOthers(connection) else { return found }
        _ = try connection.execute(Self.enableSQL)
        return try settings(connection)
    }

    /// Whether the log holds entries that are not of HTTP requests: somebody else's.
    private func holdsOthers(_ connection: NativeConnection) throws -> Bool {
        let rows = try connection.execute(Self.othersSQL)
        return rows.rowCount != 1 || rows.cell(0, 0) != "0"
    }

    /// Nobody is looking: logging that is on as `prepare` set it is switched off, and what it wrote is dropped.
    private func standDown(_ connection: NativeConnection) throws {
        skipped = true
        guard try settings(connection).isOwn else { return }
        _ = try connection.execute(Self.disableSQL)
        if try !holdsOthers(connection) { _ = try connection.execute(Self.emptySQL) }
    }

    private func read(_ connection: NativeConnection) throws {
        guard wanted() else { return try standDown(connection) }
        let settings = try prepare(connection)
        guard settings.recordsRequests else { return }
        let rows = try connection.execute(Self.totalsSQL)
        guard rows.rowCount == 1, rows.columnCount == 3 else { return }
        func number(_ column: Int) -> UInt64 { rows.cell(0, column).flatMap { UInt64($0) } ?? 0 }
        let now = TrafficTotals(entries: number(0), received: number(1), sent: number(2))
        let growth = skipped ? (received: 0, sent: 0) : now.growth(since: last)
        (last, skipped) = (now, false)
        if growth.received > 0 || growth.sent > 0 { sink(growth.received, growth.sent) }
        guard settings.isOwn, now.entries > 0 else { return }
        if now.entries >= UInt64(Self.capacity) || lock.withLock({ users == 0 }), try !holdsOthers(connection) {
            _ = try connection.execute(Self.emptySQL)
            last = TrafficTotals()
        }
    }
}
