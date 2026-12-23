// The session of an app whose windows are programs of their own (dux for Windows): what the Mac app keeps in one
// file for all of its windows (SessionStore.swift) is kept here as one folder per window, each with a session
// file of the same kind that holds that one window and its workspace. A window's program reads and writes its own
// folder alone, so no two programs write one file; the session as the Mac knows it is all the folders together.
// The folder is named by the window's workspace (`TabStore.key(forFile:)`, `SessionSnapshot.scratchKey`), so a
// database file that is opened again finds the tabs it had.
//
// Here are the rules and nothing of Windows: which folders there are and what they hold, and what a program that
// was just started is to become (`WindowLaunch`). Whether another window's program still runs is asked of the caller.
import DuckDBEngine
import Foundation

public struct WindowSessions: Sendable {
    /// One window's folder, as it was read.
    public struct Entry: Equatable, Sendable {
        public var key: String
        public var snapshot: SessionSnapshot
        /// A program has this window now.
        public var isLive: Bool
        public init(key: String, snapshot: SessionSnapshot, isLive: Bool = false) {
            self.key = key
            self.snapshot = snapshot
            self.isLive = isLive
        }
    }

    public let root: URL
    public init(root: URL) { self.root = root }

    public func directory(for key: String) -> URL { root.appendingPathComponent(key, isDirectory: true) }

    /// The folders that hold a session that can be read, in the order of their names.
    public func entries(isLive: (String) -> Bool = { _ in false }) -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.sorted().compactMap { name in
            SessionStore.peek(directory(for: name)).map { Entry(key: name, snapshot: $0, isLive: isLive(name)) }
        }
    }

    /// A window's folder goes, with everything in it (it was discarded, or fell off the list of closed windows).
    public func remove(_ key: String) {
        guard !key.isEmpty, !key.contains("/"), !key.contains("\\"), key != ".", key != ".." else { return }
        try? FileManager.default.removeItem(at: directory(for: key))
    }
}

public extension Array where Element == WindowSessions.Entry {
    private func byTime(_ entries: [WindowSessions.Entry]) -> [WindowSessions.Entry] {
        entries.sorted { ($0.snapshot.savedAt ?? .distantPast, $0.key) < ($1.snapshot.savedAt ?? .distantPast, $1.key) }
    }

    /// The windows that were open when their programs ended and have no program now: what a launch restores.
    /// The one that was written last (the one that was worked in) is last, and comes back in front.
    var wereOpen: [WindowSessions.Entry] { byTime(filter { !$0.isLive && !$0.snapshot.windows.isEmpty }) }

    /// Windows that were closed with "Keep for Later", the one closed last at the end.
    var closed: [(key: String, window: WindowState)] {
        filter { !$0.isLive }.flatMap { entry in (entry.snapshot.closedWindows ?? []).map { (key: entry.key, window: $0) } }
            .sorted { ($0.window.closedAt ?? .distantPast, $0.key) < ($1.window.closedAt ?? .distantPast, $1.key) }
    }

    /// The windows of the last session that a launch did not restore.
    var setAside: [WindowSessions.Entry] { byTime(filter { !$0.isLive && !($0.snapshot.lastSessionWindows ?? []).isEmpty }) }

    /// The number of the next scratch database: one more than the highest that a window has, open, closed or set aside.
    var nextScratchNumber: Int { (map(\.snapshot.nextScratchNumber).max() ?? 1) }

    /// The closed windows that are too many (`SessionSnapshot.closedWindowLimit`), the oldest: their folders go.
    var closedBeyondLimit: [(key: String, window: WindowState)] {
        closed.dropLast(SessionSnapshot.closedWindowLimit).map { $0 }
    }

    /// The scratch files that no window names, among `files` (`SessionSnapshot.orphanedScratchFiles`, for all windows).
    func orphanedScratchFiles(among files: [URL]) -> [URL] {
        var all = SessionSnapshot()
        for entry in self {
            all.windows += entry.snapshot.allWindows
            all.spareScratchFiles((entry.snapshot.sparedScratchFiles ?? []).map { URL(fileURLWithPath: $0) })
        }
        return all.orphanedScratchFiles(among: files)
    }
}

/// What a program that was just started becomes, and what it starts beside itself.
public struct WindowLaunch: Equatable, Sendable {
    public enum Role: Equatable, Sendable {
        /// A new window on a new scratch database.
        case scratch
        /// The window that is kept under this key: one that was open last time, was closed and kept, or was set aside.
        case restore(key: String)
        /// A window on this database file (with the tabs the file had, when it was open before).
        case database(URL)
        /// No window: the files go to the window that has this key and that window comes forward. Without files it
        /// only comes forward (its database was asked for again).
        case handOver(key: String, files: [URL])
    }

    public var role = Role.scratch
    /// Files of SQL and data that this window opens once it is there (`OpenPlan`).
    public var files: [URL] = []
    /// What further programs are started with, one window each.
    public var others: [[String]] = []
    /// The folders whose windows are not restored now: they are set aside, to be asked for.
    public var setAside: [String] = []
    /// The window begins in its terminal (File > New Terminal Window).
    public var terminal = false
    /// What was asked for and is not there.
    public var missing: [URL] = []

    public static let windowFlag = "--window", terminalFlag = "--terminal", databaseFlag = "--database"

    public init(role: Role) { self.role = role }

    /// - Parameters:
    ///   - arguments: what the program was started with: `--window <key>`, `--terminal`, `--database <file>` (a
    ///     database whatever is at the path, also nothing: New Database File), files and folders; other words that
    ///     begin with `--` are not its business.
    ///   - entries: the windows that are kept, and which of them have a program now.
    ///   - front: the key of the window in front among those that have a program; `nil` when there is none.
    ///   - restores: the setting "When dux opens" says to bring the windows of last time back (and Shift is not held).
    public init(arguments: [String], entries: [WindowSessions.Entry], front: String?, restores: Bool, kind: (URL) -> OpenedItem = OpenedItem.kind(of:)) {
        var paths: [String] = []
        var asked: String?
        var forced: [String] = []
        var index = 0
        var terminal = false
        while index < arguments.count {
            let word = arguments[index]
            if word == Self.windowFlag, index + 1 < arguments.count { asked = arguments[index + 1]; index += 1 }
            else if word == Self.databaseFlag, index + 1 < arguments.count { forced.append(arguments[index + 1]); paths.append(arguments[index + 1]); index += 1 }
            else if word == Self.terminalFlag { terminal = true }
            else if !word.hasPrefix("--") { paths.append(word) }
            index += 1
        }
        let named = Set(forced.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let live = entries.filter(\.isLive)
        func isLive(_ key: String) -> Bool { live.contains { $0.key == key } }
        // (A file that a window has as its database is a database, without a look into it: the window's program
        // has the file to itself, and what cannot be read would be taken for something else.)
        let plan = OpenPlan(paths.map { URL(fileURLWithPath: $0) }) { named.contains($0.path) || isLive(TabStore.key(forFile: $0)) ? .database : kind($0) }
        let files = plan.queries + plan.forAsk
        self.terminal = terminal
        missing = plan.missing

        // A window that is asked for by its key (Reopen Closed Window, a window of last time).
        if let asked {
            role = isLive(asked) ? .handOver(key: asked, files: files) : .restore(key: asked)
            if !isLive(asked) { self.files = files }
            return
        }
        // Each database is a window; one that has a program already comes forward.
        var roles: [(role: Role, arguments: [String])] = plan.databases.map { file in
            let key = TabStore.key(forFile: file)
            return isLive(key) ? (.handOver(key: key, files: []), [file.path]) : (.database(file), [Self.databaseFlag, file.path])
        }
        if live.isEmpty {
            // The first program: the app opens.
            let before = entries.wereOpen.map(\.key)
            if restores {
                let asked = Set(plan.databases.map { TabStore.key(forFile: $0) })
                roles = before.filter { !asked.contains($0) }.map { (.restore(key: $0), [Self.windowFlag, $0]) } + roles
            } else {
                setAside = before
            }
            if roles.isEmpty { roles = [(.scratch, [])] }
        } else if roles.isEmpty {
            // The app is open. Files go to the window in front, as if dropped on it; without any, a new window.
            if !files.isEmpty, let front, isLive(front) {
                role = .handOver(key: front, files: files)
                return
            }
            roles = [(.scratch, [])]
        }
        // This program is the last of them (the window in front); files go to it, or to the window that came forward for it.
        let mine = roles.removeLast()
        others = roles.map(\.arguments)
        if case .handOver(let key, _) = mine.role {
            role = .handOver(key: key, files: files)
        } else {
            role = mine.role
            self.files = files
        }
    }
}

/// The questions about files and windows that are the same wherever the window is drawn: their words.
public enum FileWords {
    public static let newDatabaseMessage = "Create a DuckDB database file"
    public static let newDatabasePrompt = "Create"
    public static let newDatabaseName = "database.duckdb"
    public static func isOpenTitle(name: String) -> String { "“\(name)” is open" }
    public static let isOpenText = "A database that is open in a window cannot be replaced by a new one. Close its window first, or choose another name."

    public static func saveMessage(title: String) -> String { "Save the database “\(title)” as a DuckDB file" }
    public static let savePrompt = "Save"
    /// The name the panel proposes: the scratch window's title, or the database's name with "copy".
    public static func saveName(title: String, databaseName: String, isScratch: Bool) -> String { (isScratch ? title : databaseName + " copy") + ".duckdb" }
    public static let notSavedTitle = "The database could not be saved"
    public static func openElsewhereText(name: String) -> String { "“\(name)” is open in another window. Close that window first, or save under another name." }
    public static func saving(name: String) -> String { "Saving “\(name)”…" }

    public static func runningTitle(count: Int) -> String { count == 1 ? "A query is still running" : "\(count) queries are still running" }
    public static let runningCloseText = "Closing the window cancels what is running. The text of your query tabs is kept."

    public static let keepForLater = "Keep for Later", discard = "Discard", saveAs = "Save Database As…", doNotAskAgain = "Don’t ask again"

    /// The app ends with tables that are in memory.
    public static func tablesInMemoryTitle(names: [String]) -> String {
        names.count == 1 ? "\(names[0])’s tables are in memory" : "\(names.count) scratch databases have tables in memory"
    }
    /// `quits`: what the app does ("quits" on the Mac; on Windows, where the last window's closing ends it, "closes").
    public static func tablesInMemoryText(app: String, quits: String = "quits") -> String {
        "They are gone when \(app) \(quits); Save Database As… keeps them in a file. Windows, query tabs and their texts come back the next time either way."
    }

    public static func tablesWereInMemory(title: String) -> String { "\(title)’s tables were in memory and were not kept." }
    public static func notWhereItWas(name: String) -> String { "“\(name)” is not where it was. Your query tabs are kept." }
}
