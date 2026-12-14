// The name the app gives itself on DuckDB's own requests: what a database says its user agent
// is, where the version in it comes from, and what a statement can do about it (nothing).
import ClientIdentity
import Foundation
import Testing
@testable import DuckDBEngine

/// One after the other: one test states a version for the whole process for a moment.
@Suite(.serialized) struct UserAgentTests {
    /// The repository's Resources folder.
    static let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources")

    static func info(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: resources.appendingPathComponent(name))
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func theNameIsWrittenAsDuckDBsClientsWriteTheirs() {
        #expect(UserAgent.text(version: "0.2.0") == "dux/0.2.0")
        #expect(UserAgent.text(version: "1.0.0-beta.2+7") == "dux/1.0.0-beta.2+7")
        // Without a version the name alone; nothing that is not a version gets into a header.
        #expect(UserAgent.text(version: nil) == "dux" && UserAgent.text(version: "") == "dux" && UserAgent.text(version: " \n") == "dux")
        #expect(UserAgent.text(version: "0.2.0 (18)\r\nX-Other: 1") == "dux/0.2.018X-Other1")
    }

    #if os(macOS)
    /// The version is the app's: the one in the bundle's Info.plist, which release/set-version.sh
    /// stamps, for the app and for the Quick Look extension inside it. No other bundle's.
    @Test func theVersionIsTheOneOfTheAppsBundle() throws {
        for name in ["Info.plist", "QuickLook-Info.plist"] {
            let info = try Self.info(name)
            let version = try #require(info["CFBundleShortVersionString"] as? String)
            #expect(!version.isEmpty && UserAgent.version(inInfo: info) == version, "\(name)")
            #expect(UserAgent.text(version: UserAgent.version(inInfo: info)) == "dux/" + version, "\(name)")
            var stamped = info
            stamped["CFBundleShortVersionString"] = "0.2.0"
            #expect(UserAgent.text(version: UserAgent.version(inInfo: stamped)) == "dux/0.2.0", "\(name)")
        }
        #expect(UserAgent.version(inInfo: ["CFBundleIdentifier": "com.example.runner", "CFBundleShortVersionString": "16.0"]) == nil)
        #expect(UserAgent.version(inInfo: ["CFBundleIdentifier": "org.duckdb.DuckDBOther", "CFBundleShortVersionString": "3"]) == nil)
        #expect(UserAgent.version(inInfo: ["CFBundleIdentifier": UserAgent.bundleIdentifier]) == nil && UserAgent.version(inInfo: nil) == nil)
    }
    #endif

    @Test func settingsCarryTheNameOnceAndInFront() {
        let plain = UserAgent.settings([("threads", "1"), ("memory_limit", "1GiB")], agent: "dux/0.2.0")
        #expect(plain.map(\.0) == ["custom_user_agent", "threads", "memory_limit"] && plain[0].1 == "dux/0.2.0")
        // A further name follows the app's and does not replace it; the app's own is not said twice.
        let further = UserAgent.settings([("threads", "1"), ("CUSTOM_USER_AGENT", " mine/1 ")], agent: "dux/0.2.0")
        #expect(further.map(\.0) == ["custom_user_agent", "threads"] && further[0].1 == "dux/0.2.0 mine/1")
        let same = UserAgent.settings([("custom_user_agent", "dux/0.2.0"), ("custom_user_agent", "")], agent: "dux/0.2.0")
        #expect(same.count == 1 && same[0].1 == "dux/0.2.0")
    }

    /// What DuckDB says without the app's name: "duckdb/v2.0.1(osx_arm64) capi".
    static func duckdbsOwn(_ session: Session) async throws -> String {
        let platform = try #require(try await scalar(session, "PRAGMA platform"))
        return "duckdb/\(Native.libraryVersion)(\(platform)) capi"
    }

    @Test func everySessionSaysItIsTheApp() async throws {
        let scratch = try Scratch()
        let expected = UserAgent.current
        #expect(expected == UserAgent.text(version: UserAgent.version) && expected.hasPrefix("dux"))
        let instance = try await scratch.open()
        let session = try instance.newSession()
        let own = try await Self.duckdbsOwn(session)
        #expect(try await scalar(session, "PRAGMA user_agent") == own + " " + expected)
        #expect(try await scalar(session, "SELECT value FROM duckdb_settings() WHERE name = 'custom_user_agent'") == expected)
        // Another session of the same database (Ask has its own), and a database that is attached.
        let other = try instance.newSession()
        let file = scratch.directory.appendingPathComponent("attached.duckdb").path
        let attaching = await other.run("ATTACH \(sqlLiteral(file)) AS attached", onProgress: nil)
        attaching.result?.dispose()
        #expect(try await scalar(other, "SELECT count(*) FROM duckdb_databases() WHERE database_name = 'attached'") == "1")
        #expect(try await scalar(other, "PRAGMA user_agent") == own + " " + expected)
        // A database file, opened by itself.
        let opened = try await scratch.open(.file(scratch.directory.appendingPathComponent("own.duckdb")))
        #expect(try await scalar(try opened.newSession(), "PRAGMA user_agent") == own + " " + expected)
    }

    /// DuckDB takes the setting when a database is opened and at no other time, so a
    /// statement cannot change the name, and a restored session does not try to.
    @Test func aStatementCannotChangeIt() async throws {
        let scratch = try Scratch()
        let instance = try await scratch.open()
        let session = try instance.newSession()
        let before = try #require(try await scalar(session, "PRAGMA user_agent"))
        for statement in ["SET custom_user_agent = 'mine/1'", "SET GLOBAL custom_user_agent = 'mine/1'", "RESET custom_user_agent", "SET duckdb_api = 'mine'"] {
            let outcome = await session.run(statement, onProgress: nil)
            outcome.result?.dispose()
            guard case .failed(let error) = outcome.status else { Issue.record("\(statement): \(outcome.status)"); continue }
            #expect(error.message.contains("while database is running"), "\(statement): \(error.message)")
        }
        #expect(try await scalar(session, "PRAGMA user_agent") == before)
        #expect(StateSettings.neverReplayed.isSuperset(of: ["custom_user_agent", "duckdb_api"]))
    }

    /// A caller that opens a database with a user agent of its own gets both, the app's first.
    @Test func aNameGivenWithTheOptionsFollowsTheApps() async throws {
        let scratch = try Scratch()
        var options = scratch.options()
        options.settings["custom_user_agent"] = "mine/1"
        let instance = try await scratch.engine.open(.memory, options: options)
        let session = try instance.newSession()
        #expect(try await scalar(session, "PRAGMA user_agent") == (try await Self.duckdbsOwn(session)) + " " + UserAgent.current + " mine/1")
    }

    /// A host without a bundle of the app's states the version; databases opened after that carry it.
    @Test func aStatedVersionIsTheOneThatIsSent() async throws {
        let before = UserAgent.current
        UserAgent.version = "9.8.7"
        defer { UserAgent.version = nil }
        #expect(UserAgent.current == "dux/9.8.7")
        let scratch = try Scratch()
        let session = try await scratch.open().newSession()
        #expect(try await scalar(session, "PRAGMA user_agent") == (try await Self.duckdbsOwn(session)) + " dux/9.8.7")
        UserAgent.version = nil
        #expect(UserAgent.current == before)
    }
}
