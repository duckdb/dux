// The session of an app whose windows are programs of their own (Workbench/WindowSessions.swift): one folder a
// window, each with a session file as the Mac keeps one for all of its windows, and what a program that was
// started becomes. No window and nothing of Windows: the same on every platform.
import Foundation
import Testing
@testable import Workbench

private func kept(_ key: String, open: Bool = true, live: Bool = false, saved: TimeInterval = 0, closedAt: TimeInterval? = nil, scratch: Int? = nil, aside: Bool = false) -> WindowSessions.Entry {
    var window = WindowState(database: scratch.map { DatabaseReference(kind: .memory, scratchNumber: $0) } ?? .file(URL(fileURLWithPath: "/data/\(key).duckdb")), workspace: key)
    var snapshot = SessionSnapshot()
    if let closedAt {
        window.closedAt = Date(timeIntervalSince1970: closedAt)
        snapshot.closedWindows = [window]
    } else if aside {
        snapshot.lastSessionWindows = [window]
    } else if open {
        snapshot.windows = [window]
    }
    snapshot.savedAt = Date(timeIntervalSince1970: saved)
    return WindowSessions.Entry(key: key, snapshot: snapshot, isLive: live)
}

private func kinds(_ databases: [String] = [], sql: [String] = [], missing: [String] = []) -> (URL) -> OpenedItem {
    { url in databases.contains(url.lastPathComponent) ? .database : sql.contains(url.lastPathComponent) ? .sql : missing.contains(url.lastPathComponent) ? .missing : .data }
}

@Suite struct WindowSessionsTests {
    @Test func theFirstProgramBringsBackTheWindowsOfLastTimeAndIsTheOneThatWasInFront() {
        let entries = [kept("a", saved: 30), kept("b", saved: 10), kept("c", saved: 20), kept("closed", closedAt: 5, scratch: 4)]
        let launch = WindowLaunch(arguments: [], entries: entries, front: nil, restores: true)
        #expect(launch.role == .restore(key: "a"))
        #expect(launch.others == [["--window", "b"], ["--window", "c"]])
        #expect(launch.setAside.isEmpty && launch.files.isEmpty)
    }

    @Test func withNothingKeptTheFirstProgramIsANewWindow() {
        #expect(WindowLaunch(arguments: [], entries: [], front: nil, restores: true).role == .scratch)
        // (A window that was closed and kept does not come back by itself.)
        #expect(WindowLaunch(arguments: [], entries: [kept("closed", closedAt: 5, scratch: 1)], front: nil, restores: true).role == .scratch)
    }

    @Test func startingWithANewWindowSetsTheWindowsOfLastTimeAside() {
        let launch = WindowLaunch(arguments: [], entries: [kept("a", saved: 2), kept("b", saved: 1)], front: nil, restores: false)
        #expect(launch.role == .scratch)
        #expect(launch.others.isEmpty)
        #expect(launch.setAside == ["b", "a"])
    }

    @Test func aDatabaseThatIsAskedForIsInFrontOfTheWindowsThatComeBack() {
        let file = URL(fileURLWithPath: "/data/shop.duckdb")
        let key = TabStore.key(forFile: file)
        let launch = WindowLaunch(arguments: [file.path, "/data/q.sql"], entries: [kept("a", saved: 1), kept(key, saved: 2)], front: nil, restores: true, kind: kinds(["shop.duckdb"], sql: ["q.sql"]))
        #expect(launch.role == .database(file))
        #expect(launch.others == [["--window", "a"]])
        #expect(launch.files.map(\.lastPathComponent) == ["q.sql"])
    }

    @Test func whileTheAppIsOpenFilesGoToTheWindowInFrontAndADatabaseThatIsOpenComesForward() {
        let file = URL(fileURLWithPath: "/data/shop.duckdb")
        let key = TabStore.key(forFile: file)
        let entries = [kept("a", live: true), kept(key, live: true), kept("old", saved: 1)]
        // Files of SQL and data: the window in front takes them, and this program ends.
        let files = WindowLaunch(arguments: ["/data/q.sql", "/data/t.csv"], entries: entries, front: "a", restores: true, kind: kinds(sql: ["q.sql"]))
        #expect(files.role == .handOver(key: "a", files: [URL(fileURLWithPath: "/data/q.sql"), URL(fileURLWithPath: "/data/t.csv")]))
        #expect(files.others.isEmpty)
        // A database that a window has: that window comes forward. Nothing of last time comes back now.
        let again = WindowLaunch(arguments: [file.path], entries: entries, front: "a", restores: true, kind: kinds(["shop.duckdb"]))
        #expect(again.role == .handOver(key: key, files: []))
        // (Its program has the file to itself, so nothing can be read of it: it is that window's database all the same.)
        let unread = WindowLaunch(arguments: [file.path], entries: entries, front: "a", restores: true, kind: kinds(missing: ["shop.duckdb"]))
        #expect(unread.role == .handOver(key: key, files: []) && unread.missing.isEmpty)
        // Another database: a window of its own; the SQL beside it opens there.
        let other = WindowLaunch(arguments: ["/data/new.duckdb", "/data/q.sql"], entries: entries, front: "a", restores: true, kind: kinds(["new.duckdb"], sql: ["q.sql"]))
        #expect(other.role == .database(URL(fileURLWithPath: "/data/new.duckdb")))
        #expect(other.files.count == 1)
        // Nothing at all: a new window.
        #expect(WindowLaunch(arguments: [], entries: entries, front: "a", restores: true).role == .scratch)
        #expect(WindowLaunch(arguments: ["--terminal"], entries: entries, front: "a", restores: true).terminal)
    }

    @Test func aWindowIsAskedForByItsKeyAndADatabaseByAFlagWhateverIsThere() {
        let entries = [kept("a", live: true), kept("kept", closedAt: 3, scratch: 2)]
        #expect(WindowLaunch(arguments: ["--window", "kept"], entries: entries, front: "a", restores: true).role == .restore(key: "kept"))
        #expect(WindowLaunch(arguments: ["--window", "a"], entries: entries, front: "a", restores: true).role == .handOver(key: "a", files: []))
        // New Database File: nothing is at the path yet, and it is a database all the same.
        let made = WindowLaunch(arguments: ["--database", "/data/fresh.duckdb"], entries: entries, front: "a", restores: true, kind: kinds(missing: ["fresh.duckdb"]))
        #expect(made.role == .database(URL(fileURLWithPath: "/data/fresh.duckdb")))
        #expect(made.missing.isEmpty)
        // What is not there is said, and words that are not this code's business are passed over.
        let gone = WindowLaunch(arguments: ["--dux-version=1.2.3", "/data/gone.csv"], entries: entries, front: nil, restores: true, kind: kinds(missing: ["gone.csv"]))
        #expect(gone.role == .scratch && gone.missing.count == 1)
    }

    @Test func theFoldersTogetherAreTheSessionAsTheMacKeepsIt() {
        let entries = [kept("s1", scratch: 3), kept("k1", closedAt: 10, scratch: 7), kept("k2", closedAt: 20, scratch: 5), kept("x", saved: 1, aside: true), kept("live", live: true, scratch: 9)]
        #expect(entries.nextScratchNumber == 10)
        #expect(entries.closed.map(\.key) == ["k1", "k2"])
        #expect(entries.setAside.map(\.key) == ["x"])
        #expect(entries.wereOpen.map(\.key) == ["s1"])
        #expect([WindowSessions.Entry]().nextScratchNumber == 1)
        // More closed windows than are kept: the oldest are over.
        let many = (1...12).map { kept("k\($0)", closedAt: TimeInterval($0), scratch: $0) }
        #expect(many.closedBeyondLimit.map(\.key) == ["k1", "k2"])
        // A scratch file that a window names is nobody's to remove; another one is.
        var named = kept("f", scratch: 1)
        named.snapshot.windows[0].database = DatabaseReference(kind: .scratchFile, path: "/scratch/scratch_1.duckdb", scratchNumber: 1)
        let files = [URL(fileURLWithPath: "/scratch/scratch_1.duckdb"), URL(fileURLWithPath: "/scratch/scratch_2.duckdb")]
        #expect([named].orphanedScratchFiles(among: files).map(\.lastPathComponent) == ["scratch_2.duckdb"])
    }

    @Test func aFolderIsReadWithoutBeingChangedAndRemovedWhole() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("window-sessions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let sessions = WindowSessions(root: root)
        #expect(sessions.entries().isEmpty)
        let store = SessionStore(directory: sessions.directory(for: "one"), writesInline: true)
        store.load()
        store.update(.now) { $0.windows = [WindowState(database: DatabaseReference(kind: .memory, scratchNumber: 2), workspace: "one")] }
        store.setWorkspace(PersistedTabs(tabs: [PersistedTab(number: 1, text: "SELECT 42;")], selected: 0, nextNumber: 2), for: "one")
        store.flush()
        // (A folder without a session, and a file beside the folders, are not windows.)
        try FileManager.default.createDirectory(at: sessions.directory(for: "empty"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("note.txt"))
        let found = sessions.entries { $0 == "one" }
        #expect(found.map(\.key) == ["one"])
        #expect(found[0].isLive && found[0].snapshot.workspaces["one"]?.tabs.first?.text == "SELECT 42;")
        #expect(SessionStore.peek(sessions.directory(for: "one")) == found[0].snapshot)
        // The generation before stands in for a file that cannot be read.
        store.update(.now) { $0.endedCleanly = true }
        store.flush()
        try Data("{".utf8).write(to: sessions.directory(for: "one").appendingPathComponent(SessionStore.fileName))
        #expect(SessionStore.peek(sessions.directory(for: "one"))?.windows.count == 1)
        sessions.remove("one")
        sessions.remove("../elsewhere")
        #expect(sessions.entries().isEmpty)
        #expect(FileManager.default.fileExists(atPath: root.path))
    }

    @Test func theWordsOfTheQuestionsAreTheMacs() {
        #expect(FileWords.saveName(title: "Scratch 2", databaseName: "memory", isScratch: true) == "Scratch 2.duckdb")
        #expect(FileWords.saveName(title: "shop", databaseName: "shop", isScratch: false) == "shop copy.duckdb")
        #expect(FileWords.runningTitle(count: 1) == "A query is still running" && FileWords.runningTitle(count: 3) == "3 queries are still running")
        #expect(FileWords.tablesInMemoryTitle(names: ["Scratch 1"]) == "Scratch 1’s tables are in memory")
        #expect(FileWords.tablesInMemoryText(app: "dux").hasPrefix("They are gone when dux quits;"))
        #expect(FileWords.tablesInMemoryText(app: "dux", quits: "closes").hasPrefix("They are gone when dux closes;"))
    }
}
