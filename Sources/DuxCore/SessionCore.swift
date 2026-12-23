// Files, windows and what is kept between launches, for the window of dux for Windows. The rules are the shared
// code's: what a window is and which tabs it has (SessionStore, TabStore, DatabaseWindowModel), what a program
// that was started becomes (WindowLaunch), the questions on closing (CloseDecision, CloseQuestion, FileWords),
// what was opened recently (RecentList). Here is what Windows adds: every window is a program of its own, so each
// keeps its own folder of the session (WindowSessions), holds a file in it open for as long as it lives, and a
// program that is started while others run hands its files to one of them and ends.
#if os(Windows)
import AppBasics
import AssistantLlama
import ClientIdentity
import DuckDBEngine
import Foundation
import WinSDK
import Workbench

/// A window's program holds the file `live` of its folder open for writing, shared for reading only: nobody else
/// can open it for writing while the program lives, and Windows lets go of it when the program ends, however it
/// ends. The file holds the window's handle, as a number, once there is a window.
enum LiveWindow {
    static let name = "live"

    private static func handle(_ directory: URL, access: DWORD, share: DWORD, creation: DWORD) -> HANDLE? {
        let path = directory.appendingPathComponent(name).path.replacingOccurrences(of: "/", with: "\\")
        let found = path.withCString(encodedAs: UTF16.self) { CreateFileW($0, access, share, nil, creation, DWORD(FILE_ATTRIBUTE_NORMAL), nil) }
        return found == INVALID_HANDLE_VALUE ? nil : found
    }

    /// This program has the window of the folder from now on; `nil` when another has.
    static func take(_ directory: URL) -> HANDLE? {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return handle(directory, access: DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), share: DWORD(FILE_SHARE_READ), creation: DWORD(OPEN_ALWAYS))
    }

    /// Whether a program has the window of the folder.
    static func isHeld(_ directory: URL) -> Bool {
        if let probe = handle(directory, access: DWORD(GENERIC_WRITE), share: DWORD(FILE_SHARE_READ), creation: DWORD(OPEN_EXISTING)) {
            CloseHandle(probe)
            return false
        }
        return GetLastError() == DWORD(ERROR_SHARING_VIOLATION)
    }

    static func write(_ window: UInt, to held: HANDLE) {
        let text = Array(String(window).utf8)
        SetFilePointer(held, 0, nil, DWORD(FILE_BEGIN))
        var written: DWORD = 0
        _ = text.withUnsafeBufferPointer { WriteFile(held, $0.baseAddress, DWORD($0.count), &written, nil) }
        SetEndOfFile(held)
        FlushFileBuffers(held)
    }

    /// The handle of the window that has the folder; 0 while it has none yet.
    static func window(of directory: URL) -> UInt {
        guard let reading = handle(directory, access: DWORD(GENERIC_READ), share: DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE), creation: DWORD(OPEN_EXISTING)) else { return 0 }
        defer { CloseHandle(reading) }
        var bytes = [UInt8](repeating: 0, count: 32)
        var count: DWORD = 0
        guard ReadFile(reading, &bytes, DWORD(bytes.count), &count, nil) else { return 0 }
        return UInt(String(decoding: bytes.prefix(Int(count)), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    /// The one of `windows` that is in front of the others on the desktop; `nil` when none of them is a window.
    static func front(of windows: [UInt]) -> UInt? {
        var next = GetTopWindow(nil)
        while let window = next {
            let number = UInt(bitPattern: window)
            if windows.contains(number), IsWindowVisible(window) { return number }
            next = GetWindow(window, UINT(GW_HWNDNEXT))
        }
        return windows.first { $0 != 0 }
    }

    /// The word a window is told with that files are for it, in `WM_COPYDATA` (Windows/DUX/Placement.cs knows it too).
    static let handOverMark: UInt = 0x4455_5801

    /// Files for the window, which then comes forward (it may: this program, which the person just started, says so).
    static func handOver(_ files: [URL], to window: UInt) -> Bool {
        guard let target = HWND(bitPattern: window), IsWindow(target) else { return false }
        var process: DWORD = 0
        GetWindowThreadProcessId(target, &process)
        AllowSetForegroundWindow(process)
        guard let data = try? JSONSerialization.data(withJSONObject: ["paths": files.map { $0.path.replacingOccurrences(of: "/", with: "\\") }]) else { return false }
        var bytes = [UInt8](data)
        var result: DWORD_PTR = 0
        return bytes.withUnsafeMutableBytes { buffer -> Bool in
            var copy = COPYDATASTRUCT(dwData: ULONG_PTR(handOverMark), cbData: DWORD(buffer.count), lpData: buffer.baseAddress)
            return withUnsafeMutablePointer(to: &copy) { SendMessageTimeoutW(target, UINT(WM_COPYDATA), 0, LPARAM(Int(bitPattern: $0)), UINT(SMTO_ABORTIFHUNG), 10_000, &result) != 0 }
        }
    }
}

/// The part of the session that is this window's, and the other windows' as far as this one has to know them.
@MainActor
final class SessionCore {
    let sessions: WindowSessions
    private(set) var key: String
    private(set) var store: SessionStore
    let tabs: TabStore
    var window: WindowState
    private var held: HANDLE?
    private var windowHandle: UInt = 0
    /// What the window says once, under its title bar: what did not come back, what could not be read.
    var notice: String?
    /// The windows of last time are being brought back: until the window has settled, a crash counts against them.
    private(set) var isRestoring = false
    /// No other window had a program when this one began: the app opened with it.
    let openedTheApp: Bool

    static func root(home: String, environment: [String: String]) -> URL {
        if let folder = environment["DUX_SESSION"], !folder.isEmpty { return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("Session", isDirectory: true) }
        return LlamaRuntime.supportDirectory(home: home, environment: environment).appendingPathComponent("Session", isDirectory: true)
    }

    /// Where scratch databases that are files are kept: beside the session.
    static func scratchDirectory(home: String, environment: [String: String]) -> URL {
        root(home: home, environment: environment).deletingLastPathComponent().appendingPathComponent("Scratch", isDirectory: true)
    }

    static func entries(_ sessions: WindowSessions) -> [WindowSessions.Entry] {
        sessions.entries { LiveWindow.isHeld(sessions.directory(for: $0)) }
    }

    /// The windows that have a program, without this one.
    var others: [WindowSessions.Entry] { SessionCore.entries(sessions).filter { $0.isLive && $0.key != key } }

    // MARK: what a program that was started becomes

    /// What `dux_launch` decided for this program, for `dux_start` to go by.
    static var decided: WindowLaunch?

    /// The program was started: what it becomes. True: nothing, its files are another window's now and it ends.
    /// Otherwise the other windows of the launch are started, and `decided` says what this one is.
    static func launch(arguments: [String], home: String, environment: [String: String]) -> Bool {
        let sessions = WindowSessions(root: root(home: home, environment: environment))
        let found = entries(sessions)
        let live = found.filter(\.isLive)
        let windows = live.map { LiveWindow.window(of: sessions.directory(for: $0.key)) }
        let front = LiveWindow.front(of: windows).flatMap { number in zip(live, windows).first { $0.1 == number }?.0.key } ?? live.last?.key
        var launch = WindowLaunch(arguments: arguments, entries: found, front: front, restores: WorkbenchSettings(store: Preferences.store).restoreWindows)
        Log.line("launch: \(launch.role), \(launch.others.count) more, \(launch.setAside.count) set aside, \(launch.files.count) files, \(launch.missing.count) missing, \(live.count) windows open")
        if case .handOver(let key, let files) = launch.role {
            // (A window that is just coming up has no handle yet: it is waited for, a little.)
            for _ in 0..<40 {
                let window = LiveWindow.window(of: sessions.directory(for: key))
                if window != 0 {
                    let taken = LiveWindow.handOver(files, to: window)
                    Log.line("launch: window \(window) of \(key) \(taken ? "took" : "did not take") \(files.count) files")
                    if taken {
                        for arguments in launch.others { start(arguments) }
                        return true
                    }
                    break
                }
                if !LiveWindow.isHeld(sessions.directory(for: key)) { break }
                Thread.sleep(forTimeInterval: 0.25)
            }
            Log.line("launch: nothing was handed over to \(key)")
            // The window is gone, or does not answer: this program takes the files itself.
            launch.role = .scratch
            launch.files = files
        }
        for key in launch.setAside {
            let store = SessionStore(directory: sessions.directory(for: key), writesInline: true)
            store.load()
            store.update(.now) { $0.markTablesInMemoryLost(); $0.setWindowsAside() }
            store.flush()
        }
        for arguments in launch.others { start(arguments) }
        decided = launch
        return false
    }

    /// Another window: another one of this program.
    static func start(_ arguments: [String]) {
        guard let program = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        try? process.run()
    }

    // MARK: this window

    struct Begun {
        var session: SessionCore
        var location: DatabaseLocation
        var readOnly = false
        var scratchNumber: Int?
        var launch: WindowLaunch
        /// The database file of the window is not there any more (it is never made anew): the window says so.
        var missingFile: String?
    }

    /// The window of this program: its folder, taken, and what it holds from last time.
    static func begin(arguments: [String], home: String, environment: [String: String], engine: LocalEngine) -> Begun {
        let sessions = WindowSessions(root: root(home: home, environment: environment))
        let found = entries(sessions)
        var launch = decided ?? WindowLaunch(arguments: arguments, entries: found, front: nil, restores: WorkbenchSettings(store: Preferences.store).restoreWindows)
        decided = nil
        if case .handOver(_, let files) = launch.role { launch.role = .scratch; launch.files = files }
        let settings = WorkbenchSettings(store: Preferences.store)
        var key = SessionSnapshot.scratchKey()
        switch launch.role {
        case .restore(let named): key = named
        case .database(let file): key = TabStore.key(forFile: file)
        default: break
        }
        // (Another program took the folder between the decision and now: this one is a new window instead.)
        var held = LiveWindow.take(sessions.directory(for: key))
        if held == nil {
            launch.role = .scratch
            key = SessionSnapshot.scratchKey()
            held = LiveWindow.take(sessions.directory(for: key))
        }
        let store = SessionStore(directory: sessions.directory(for: key))
        store.writtenBy = UserAgent.version
        let loaded = store.load()
        var state: WindowState?
        var notice = loaded.message
        store.update(.now) { snapshot in
            snapshot.markTablesInMemoryLost()
            state = snapshot.windows.last ?? snapshot.reopenClosedWindow() ?? snapshot.takeLastSessionWindows().first
            snapshot.lastSessionWindows = nil
            snapshot.endedCleanly = false
        }
        var scratchNumber: Int?
        var missingFile: String?
        var location = DatabaseLocation.memory
        var window: WindowState
        if case .database(let file) = launch.role {
            // The file that was asked for, with what its window had last time (its place, its mode) when it had one.
            window = state ?? WindowState(database: .file(file), workspace: key)
            window.database = .file(file, readOnly: window.database.readOnly ?? false)
            location = .file(file)
        } else if let kept = state, kept.database.kind != nil {
            window = kept
            switch kept.database.kind {
            case .file:
                let file = URL(fileURLWithPath: kept.database.path ?? "")
                location = .file(file)
                if !FilePresence.exists(file.path) { missingFile = file.lastPathComponent }
            case .scratchFile:
                scratchNumber = kept.database.scratchNumber
                let file = URL(fileURLWithPath: kept.database.path ?? "")
                if FilePresence.exists(file.path) { location = .file(file) } else {
                    window.database = DatabaseReference(kind: .memory, scratchNumber: scratchNumber)
                    notice = "Scratch \(scratchNumber ?? 1)’s database file was removed from the app’s folder; its tables are gone. Your query tabs are kept."
                }
            default:
                scratchNumber = kept.database.scratchNumber
            }
            if window.lostTables == true {
                notice = FileWords.tablesWereInMemory(title: "Scratch \(scratchNumber ?? 1)")
                window.lostTables = nil
            }
        } else {
            // A new window on a new scratch database: in memory, or a file of the app's (Settings > Data).
            var number = max(found.nextScratchNumber, 1)
            var reference = DatabaseReference(kind: .memory, scratchNumber: number)
            if settings.keepScratchOnDisk {
                for _ in 0..<20 {
                    if let file = try? engine.newScratchDatabase(named: "scratch_\(number)") {
                        reference = DatabaseReference(kind: .scratchFile, path: file.path, scratchNumber: number)
                        location = .file(file)
                        break
                    }
                    number += 1
                    reference.scratchNumber = number
                }
            }
            scratchNumber = number
            window = WindowState(database: reference, workspace: key)
        }
        window.workspace = key
        window.closedAt = nil
        let session = SessionCore(sessions: sessions, key: key, store: store, window: window, held: held, openedTheApp: !found.contains(where: \.isLive))
        session.notice = notice
        // (A window with tabs or a file to come back to is being restored; a crash on the way counts against the session.)
        if state != nil, loaded.snapshot?.workspaces[key] != nil {
            store.beginRestoring()
            session.isRestoring = true
        }
        store.update(.now) { $0.windows = [window] }
        return Begun(session: session, location: location, readOnly: window.database.readOnly ?? false, scratchNumber: scratchNumber, launch: launch, missingFile: missingFile)
    }

    private init(sessions: WindowSessions, key: String, store: SessionStore, window: WindowState, held: HANDLE?, openedTheApp: Bool) {
        self.sessions = sessions
        self.key = key
        self.store = store
        self.window = window
        self.held = held
        self.openedTheApp = openedTheApp
        tabs = TabStore(directory: sessions.root.deletingLastPathComponent().appendingPathComponent("Tabs", isDirectory: true))
        tabs.backing = store
    }

    /// The window has a handle: other programs find it by that.
    func windowIsThere(_ handle: UInt) {
        windowHandle = handle
        if let held { LiveWindow.write(handle, to: held) }
    }

    /// The window has been there for a while after it came back: the session is one that can be lived with.
    func settled() {
        guard isRestoring else { return }
        isRestoring = false
        store.restoringSettled()
    }

    /// What changed about the window is written (soon; at once when `now`).
    func sync(_ urgency: SessionStore.Urgency = .soon, _ change: (inout WindowState) -> Void = { _ in }) {
        change(&window)
        let window = window
        store.update(urgency) { $0.windows = [window] }
    }

    /// Save Database As: the window is on a file of the person's from now on, under that file's key; its folder is
    /// the file's. False when a program has the file's window. (The caller moves the model: `relocate`.)
    func move(toFile file: URL) -> Bool {
        let next = TabStore.key(forFile: file)
        guard next != key else { return true }
        guard let taken = LiveWindow.take(sessions.directory(for: next)) else { return false }
        let old = key, oldHeld = held, oldStore = store
        let target = SessionStore(directory: sessions.directory(for: next))
        target.writtenBy = oldStore.writtenBy
        target.load()
        window.workspace = next
        window.database = .file(file)
        window.lostTables = nil
        let window = window
        target.update(.now) { snapshot in
            snapshot.windows = [window]
            snapshot.closedWindows = nil
            snapshot.lastSessionWindows = nil
            snapshot.endedCleanly = false
        }
        store = target
        key = next
        held = taken
        tabs.backing = target
        if windowHandle != 0 { LiveWindow.write(windowHandle, to: taken) }
        oldStore.flush()
        if let oldHeld { CloseHandle(oldHeld) }
        sessions.remove(old)
        return true
    }

    /// The window has closed. `choice`: what becomes of it (`nil`: the app ends with it, and it comes back).
    /// Returns the scratch files that go with it.
    func end(_ choice: SessionSnapshot.CloseChoice?) -> [String] {
        var files: [String] = []
        var discarded = false
        let id = window.id
        if let choice {
            let wasScratch = window.database.isScratch
            store.update(.now) { snapshot in
                files = snapshot.closeWindow(id, choice: choice).compactMap(\.scratchFile)
            }
            discarded = wasScratch && choice == .discard
        } else {
            store.update(.now) { $0.endedCleanly = true }
        }
        store.flush()
        store.restoringSettled()
        if let held { CloseHandle(held) }
        held = nil
        if discarded { sessions.remove(key) }
        // The closed windows that are too many go, the oldest first, with their files.
        for extra in SessionCore.entries(sessions).closedBeyondLimit {
            if extra.window.database.kind == .scratchFile, let path = extra.window.database.path { files.append(path) }
            sessions.remove(extra.key)
        }
        return files
    }
}

extension Core {
    // MARK: the state

    func filesState() -> [String: Any] {
        var state: [String: Any] = ["isScratch": session.window.database.isScratch]
        if let notice = session.notice { state["notice"] = notice }
        if let saving { state["saving"] = saving }
        return state
    }

    /// What the menu shows of files and windows: the recent ones, and which commands rest.
    func filesMenu(disabled: inout [String], titles: inout [String: String]) -> [[String: Any]] {
        let entries = SessionCore.entries(session.sessions)
        if entries.closed.isEmpty { disabled.append("file.reopenWindow") }
        if entries.setAside.isEmpty { disabled.append("file.reopenSession") }
        let canSave = mode != "terminal" && model.phase == .open && saving == nil
        if !canSave { disabled.append("file.saveAs") }
        // (As on the Mac: Save Database… is for a database without a file; a database file is saved as it goes.)
        if !canSave || !session.window.database.isScratch { disabled.append("file.save") }
        let recent = recentPaths()
        if recent.isEmpty { disabled.append("file.openRecent") }
        return RecentList.menuTitles(for: recent, homeDirectory: home).map { ["path": $0.path.replacingOccurrences(of: "/", with: "\\"), "title": $0.title] }
    }

    /// The recent files that are still there, newest first.
    func recentPaths() -> [String] {
        Preferences.fresh()
        return Core.outline.workbench.recentDatabases.filter { FilePresence.exists($0) }
    }

    /// Something was opened: it is the first of the recent files, here and in the list Windows keeps for the app's
    /// icon on the task bar.
    func noteOpened(_ file: URL) {
        Preferences.fresh()
        Core.outline.workbench.noteOpened(file)
        Preferences.keep()
        let path = file.path.replacingOccurrences(of: "/", with: "\\")
        path.withCString(encodedAs: UTF16.self) { SHAddToRecentDocs(UINT(SHARD_PATHW.rawValue), $0) }
    }

    /// What Ask's start page shows of them (`RecentList.items`): at most four.
    func recentForStart() -> [[String: Any]] {
        RecentList.items(for: recentPaths(), homeDirectory: home, limit: 4).map { ["path": $0.path.replacingOccurrences(of: "/", with: "\\"), "name": $0.name, "detail": $0.detail.replacingOccurrences(of: "/", with: "\\")] }
    }

    // MARK: closing

    /// The next question before the window closes, or nothing: DuckDB running in the terminal, statements running,
    /// and then what becomes of a window without a file of the person's.
    func nextCloseQuestion() -> [String: Any] {
        let settings = Core.outline
        if !closeAnswers.contains("terminal"), CloseQuestion.shouldAskBeforeClosing(sessionIsRunning: terminalIsRunning, confirmClose: settings.app.confirmClose) {
            return ["kind": "terminal", "title": CloseQuestion.closeTitle, "text": CloseQuestion.closeText, "confirm": "Close", "doNotAsk": CloseQuestion.doNotAskAgain]
        }
        if !closeAnswers.contains("running"), mode != "terminal", model.runningCount > 0 {
            return ["kind": "running", "title": FileWords.runningTitle(count: model.runningCount), "text": FileWords.runningCloseText, "confirm": "Close"]
        }
        // (An answer stands for this closing: "Close" to the tables in memory is not asked for a second time.)
        guard closeChoice == nil, !closeAnswers.contains("window"), !closeAnswers.contains("tables") else { return [:] }
        let reference = session.window.database
        let holdsTables = CloseDecision.holdsTables(catalogShows: model.hasTables, isOpen: model.phase == .open, lastKnown: session.window.hasTables ?? false)
        let hasWork = model.hasText || model.conversations.contains { !$0.turns.isEmpty }
        if session.others.isEmpty {
            // The last window: the app ends, and everything comes back the next time, except tables in memory.
            guard reference.kind == .memory, holdsTables, settings.workbench.confirmLosingTables else { return [:] }
            var question: [String: Any] = ["kind": "tables", "title": FileWords.tablesInMemoryTitle(names: [model.title]),
                                           "text": FileWords.tablesInMemoryText(app: Core.appName, quits: "closes"), "confirm": "Close", "doNotAsk": FileWords.doNotAskAgain]
            if model.phase == .open, mode != "terminal" { question["saveAs"] = FileWords.saveAs }
            return question
        }
        switch CloseDecision.question(isScratch: reference.isScratch, hasTables: holdsTables, hasText: hasWork, inMemory: reference.kind == .memory, stored: settings.workbench.scratchCloseChoice) {
        case .none, .decided: return [:]
        case .ask(let tablesInMemory):
            var question: [String: Any] = ["kind": "window", "title": CloseDecision.title(name: model.title), "text": CloseDecision.text(hasTables: holdsTables, tablesInMemory: tablesInMemory),
                                           "confirm": FileWords.keepForLater, "discard": FileWords.discard]
            if tablesInMemory, model.phase == .open, mode != "terminal" { question["saveAs"] = FileWords.saveAs }
            if !tablesInMemory { question["doNotAsk"] = FileWords.doNotAskAgain }
            return question
        }
    }

    /// The answer to a question: "go" (Close, Keep for Later), "discard", "saveAs" or "cancel".
    func closeAnswered(kind: String, answer: String, doNotAskAgain: Bool) {
        let settings = Core.outline
        guard answer == "go" || answer == "discard" else {
            closeAnswers = []
            closeChoice = nil
            return
        }
        closeAnswers.insert(kind)
        switch kind {
        case "terminal":
            let wanted = CloseQuestion.confirmCloseSetting(after: (goAhead: true, doNotAskAgain: doNotAskAgain), current: settings.app.confirmClose)
            if wanted != settings.app.confirmClose { settings.app.confirmClose = wanted }
        case "tables":
            if doNotAskAgain { settings.workbench.confirmLosingTables = false }
        case "window":
            let choice: SessionSnapshot.CloseChoice = answer == "discard" ? .discard : .keep
            if doNotAskAgain { settings.workbench.scratchCloseChoice = choice }
            closeChoice = choice
        default: break
        }
    }

    /// What becomes of the window when it closes now: `nil` when the app ends with it (it comes back).
    func closingChoice() -> SessionSnapshot.CloseChoice? {
        let reference = session.window.database
        let holdsTables = CloseDecision.holdsTables(catalogShows: model.hasTables, isOpen: model.phase == .open, lastKnown: session.window.hasTables ?? false)
        let hasWork = model.hasText || model.conversations.contains { !$0.turns.isEmpty }
        // A window with nothing in it is not kept, also when the app ends with it: there is nothing to come back to.
        if reference.isScratch, !holdsTables, !hasWork { return .discard }
        if session.others.isEmpty { return nil }
        if let closeChoice { return closeChoice }
        guard reference.isScratch else { return .keep }
        if case .decided(let choice) = CloseDecision.question(isScratch: true, hasTables: holdsTables, hasText: hasWork, inMemory: reference.kind == .memory,
                                                              stored: Core.outline.workbench.scratchCloseChoice) { return choice }
        return .keep
    }

    // MARK: files

    /// File > New Database File…: a window on a new database at the place that was chosen.
    func newDatabase(at file: URL) {
        let key = TabStore.key(forFile: file)
        if key == session.key || LiveWindow.isHeld(session.sessions.directory(for: key)) {
            emit(["event": "alert", "title": FileWords.isOpenTitle(name: file.lastPathComponent), "text": FileWords.isOpenText])
            return
        }
        // ("Replace" was confirmed in the panel: the file that is there goes to the Recycle Bin.)
        if FilePresence.exists(file.path) { Core.recycle(file) }
        // The tabs a file of this name had are not the new database's.
        session.sessions.remove(key)
        launch(with: [WindowLaunch.databaseFlag, file.path])
    }

    static func recycle(_ file: URL) {
        // (The list of names ends with two zeros.)
        let path = Array(file.path.replacingOccurrences(of: "/", with: "\\").utf16) + [0, 0]
        path.withUnsafeBufferPointer { from in
            var operation = SHFILEOPSTRUCTW()
            operation.wFunc = UINT(FO_DELETE)
            operation.pFrom = from.baseAddress
            operation.fFlags = FILEOP_FLAGS(FOF_ALLOWUNDO | FOF_NOCONFIRMATION | FOF_SILENT | FOF_NOERRORUI)
            if SHFileOperationW(&operation) != 0 { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// File > Save Database As…: the window's own database becomes a file of the person's, and the window goes on
    /// on that file with its tabs. `thenClose`: it was chosen in the question before closing, so the window is
    /// told to close once everything is in the file (not when the save fails, and not over a notice about what
    /// the file could not take).
    func saveDatabase(to file: URL, thenClose: Bool = false) {
        guard mode != "terminal", model.phase == .open, saving == nil else { return }
        let key = TabStore.key(forFile: file)
        if key != session.key, LiveWindow.isHeld(session.sessions.directory(for: key)) {
            emit(["event": "alert", "title": FileWords.notSavedTitle, "text": FileWords.openElsewhereText(name: file.lastPathComponent)])
            return
        }
        saving = FileWords.saving(name: file.lastPathComponent)
        changed()
        Task { @MainActor in
            do {
                let outcome = try await model.saveDatabase(to: file, replacing: true, onProgress: nil)
                let scratch = session.window.database.kind == .scratchFile ? model.location.fileURL : nil
                await model.suspendForRelocation()
                guard session.move(toFile: outcome.file) else { throw EngineError.failed(FileWords.openElsewhereText(name: file.lastPathComponent)) }
                model.relocate(to: outcome.file, readOnly: false)
                if let scratch { try? await engine.removeScratchDatabase(scratch) }
                saving = nil
                do { try await model.open() } catch { Log.line("open after save failed: \(error)") }
                noteOpened(outcome.file)
                if !outcome.notCarried.isEmpty { session.notice = "Saved, except: " + outcome.notCarried.joined(separator: " ") }
                emit(["event": "saved", "path": outcome.file.path.replacingOccurrences(of: "/", with: "\\"), "close": thenClose && outcome.notCarried.isEmpty])
            } catch {
                saving = nil
                if model.phase == .suspended { try? await model.resume() }
                emit(["event": "alert", "title": FileWords.notSavedTitle, "text": (error as? EngineError)?.description ?? error.localizedDescription])
            }
            changed()
        }
    }

    /// The scratch files that no window names any more go (the app opened with this window).
    func sweepScratchFiles() async {
        guard session.openedTheApp else { return }
        let all = await engine.scratchDatabases().filter { !$0.isOpen }.map(\.file)
        for file in SessionCore.entries(session.sessions).orphanedScratchFiles(among: all) { try? await engine.removeScratchDatabase(file) }
    }

    /// The commands about files and windows; `nil` for a name that is not one of them.
    func filesCommand(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        func number(_ key: String) -> Double? { (command[key] as? NSNumber)?.doubleValue }
        func flag(_ key: String) -> Bool? { (command[key] as? NSNumber)?.boolValue }
        switch name {
        case "windowReady":
            session.windowIsThere(UInt(text("handle")) ?? 0)
            var placed: [String: Any] = [:]
            let window = session.window
            if let frame = window.frame { placed["frame"] = ["x": frame.x, "y": frame.y, "width": frame.width, "height": frame.height] }
            if let maximized = window.isMaximized { placed["maximized"] = maximized }
            if let width = window.sidebarWidth { placed["sidebarWidth"] = width }
            if let collapsed = window.sidebarCollapsed { placed["sidebarCollapsed"] = collapsed }
            if let decided = window.sidebarUserDecided { placed["sidebarDecided"] = decided }
            return placed
        case "windowPlaced":
            session.sync(flag("now") == true ? .now : .soon) { window in
                if let x = number("x"), let y = number("y"), let width = number("width"), let height = number("height") { window.frame = StoredRect(x: x, y: y, width: width, height: height) }
                if let maximized = flag("maximized") { window.isMaximized = maximized }
                if let width = number("sidebarWidth") { window.sidebarWidth = width }
                if let collapsed = flag("sidebarCollapsed") { window.sidebarCollapsed = collapsed }
                if let decided = flag("sidebarDecided") { window.sidebarUserDecided = decided }
            }
        case "noticeSeen":
            session.notice = nil
            changed()
        case "saveQuestion":
            // What the panel says and proposes (the Mac's words).
            let scratch = session.window.database.isScratch
            return ["message": FileWords.saveMessage(title: model.title), "prompt": FileWords.savePrompt,
                    "name": FileWords.saveName(title: model.title, databaseName: model.databaseName, isScratch: scratch), "documents": scratch]
        case "saveDatabase":
            saveDatabase(to: URL(fileURLWithPath: text("path")), thenClose: flag("thenClose") ?? false)
        case "newDatabaseQuestion":
            return ["message": FileWords.newDatabaseMessage, "prompt": FileWords.newDatabasePrompt, "name": FileWords.newDatabaseName]
        case "newDatabase":
            newDatabase(at: URL(fileURLWithPath: text("path")))
        case "reopenWindow":
            guard let closed = SessionCore.entries(session.sessions).closed.last else { return ["done": false] }
            launch(with: [WindowLaunch.windowFlag, closed.key])
        case "reopenSession":
            let aside = SessionCore.entries(session.sessions).setAside
            guard !aside.isEmpty else { return ["done": false] }
            for entry in aside { launch(with: [WindowLaunch.windowFlag, entry.key]) }
        case "clearRecent":
            Preferences.fresh()
            Core.outline.workbench.recentDatabases = []
            changed()
        case "handedOver":
            // Files from a program that was started while this window was there: as if dropped on it.
            return open((command["paths"] as? [String] ?? []).map { URL(fileURLWithPath: $0) })
        default:
            return nil
        }
        return [:]
    }
}
#endif
