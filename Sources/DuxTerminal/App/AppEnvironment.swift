// What every window of the program shares: the engine, the settings, where things are kept,
// the model that answers in Ask, and where the parts that come with the program are found.
//
// Where things are (not on a Mac there is no bundle and no ~/Library; the same places as
// `duckdb-ask`, Sources/AssistantLlama/LlamaRuntime.swift):
//   what comes with the program   beside it: llama-server, duckdb (the command line client),
//                                 Assistant/ (cheat-sheet, documentation pack), Help/ (the
//                                 pages of the help), Demo/penguins (the sample). In the Mac
//                                 app (Contents/Helpers/dux): the programs beside it, the rest
//                                 in the app's Contents/Resources. In a checkout: Resources/ and build/. `DUX_RESOURCES` names
//                                 another folder, `DUX_DUCKDB` another client.
//   what is kept                  $XDG_DATA_HOME/duckdb-app (~/.local/share/duckdb-app): the
//                                 tabs of every database (Tabs), scratch databases, models.
//   what may be thrown away       $XDG_CACHE_HOME/duckdb-app (~/.cache/duckdb-app): results.
import Assistant
import AssistantLlama
import DuckDBEngine
import DuckDBEngineMock
import Foundation
import Workbench

@MainActor
public final class AppEnvironment {
    /// What the program calls itself on screen: the name it is started by, in lower case.
    public static let name = "dux"
    /// The version of the Mac app whose windows these are.
    public nonisolated static let version = "0.4.1"

    public let home: String
    public let engine: Engine
    public let defaults: UserDefaults
    public let settings: WorkbenchSettings
    public let askSettings: AskSettings
    public let tabStore: TabStore?
    public let supportDirectory: URL
    public let cachesDirectory: URL
    /// The folder that holds Help/ and Demo/ (and Assistant/): beside the program, or a checkout's.
    public let resources: URL?
    /// The DuckDB command line client, for the terminal mode; `nil` when there is none.
    public let clientURL: URL?
    public var instanceOptions: InstanceOptions

    // Asking in plain language.
    public let assistant: Assistant?
    public let library: ModelLibrary?
    public let knowledge: KnowledgeSource?
    /// The line the questions of all conversations stand in: one model answers one at a time.
    public let line = AskTurnLine()
    public private(set) lazy var modelSetup: ModelSetupModel? = library.map { ModelSetupModel(library: $0, settings: askSettings) }
    /// The menus of the bar as they are now (the application sets it): the help writes the
    /// keys of its commands from them, as the Mac app's help does from its menu bar.
    public var menusProvider: () -> [Menu] = { [] }
    /// Stops the helper that runs the model (before the program ends).
    public var stopAssistant: (() async -> Void)?

    public struct Options {
        public var mockEngine = false
        public var mockAssistant = false
        /// Keep nothing between launches (tests, `--no-state`).
        public var ephemeral = false
        public var environment = ProcessInfo.processInfo.environment
        public init() {}
    }

    public init(options: Options = Options()) throws {
        let environment = options.environment
        home = ["CFFIXED_USER_HOME", "HOME"].lazy.compactMap { environment[$0] }.first { $0.hasPrefix("/") } ?? NSHomeDirectory()
        defaults = options.ephemeral ? (UserDefaults(suiteName: "dux-ephemeral-\(UUID().uuidString)") ?? .standard) : .standard
        settings = WorkbenchSettings(store: defaults)
        askSettings = AskSettings(store: defaults)
        supportDirectory = options.ephemeral
            ? URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dux-\(UUID().uuidString)", isDirectory: true)
            : LlamaRuntime.supportDirectory(home: home, environment: environment)
        cachesDirectory = options.ephemeral ? supportDirectory.appendingPathComponent("cache", isDirectory: true) : Self.caches(home: home, environment: environment)
        try? FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: cachesDirectory, withIntermediateDirectories: true)
        tabStore = options.ephemeral ? nil : TabStore(directory: supportDirectory.appendingPathComponent("Tabs", isDirectory: true))
        resources = Self.findResources(environment: environment, beside: Self.besideProgram)
        clientURL = Self.findClient(environment: environment)
        if options.mockEngine {
            engine = MockEngine()
        } else {
            engine = try LocalEngine(configuration: .init(resultStoreDirectory: cachesDirectory.appendingPathComponent("results", isDirectory: true),
                                                          temporaryDirectory: cachesDirectory.appendingPathComponent("tmp", isDirectory: true),
                                                          scratchDirectory: supportDirectory.appendingPathComponent("Scratch", isDirectory: true)))
        }
        var instance = InstanceOptions()
        instance.autoinstallExtensions = settings.autoinstallExtensions
        instanceOptions = instance

        // Who answers: the local model through the helper, when the helper is there.
        var runtimeEnvironment = environment
        if runtimeEnvironment["DUCKDB_APP_ASSISTANT_RESOURCES"] == nil, let folder = resources?.appendingPathComponent("Assistant", isDirectory: true),
           FileManager.default.fileExists(atPath: folder.path) {
            runtimeEnvironment["DUCKDB_APP_ASSISTANT_RESOURCES"] = folder.path
        }
        if options.mockAssistant {
            let mock = MockAssistant.demo(pace: 0.02)
            assistant = mock
            library = mock.library
            knowledge = InMemoryKnowledgeSource()
        } else if let runtime = LlamaRuntime.make(home: home, bundle: Self.appBundle(holding: Self.besideProgram).flatMap { Bundle(url: $0) } ?? .main, environment: runtimeEnvironment) {
            runtime.assistant.usesAgent = true
            assistant = runtime.assistant
            library = runtime.library
            if let pack = LlamaRuntime.docsPack(environment: runtimeEnvironment), let docsEngine = try? LocalEngine() {
                knowledge = KnowledgePack(engine: docsEngine, file: pack)
            } else {
                knowledge = nil
            }
            let helper = runtime.assistant.helper
            stopAssistant = { await helper.stop() }
        } else {
            assistant = nil
            library = nil
            knowledge = nil
        }
    }

    private static func caches(home: String, environment: [String: String]) -> URL {
        #if canImport(Darwin)
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Library/Caches/org.duckdb.DuckDB.terminal", isDirectory: true)
        #else
        let base: URL
        if let path = environment["XDG_CACHE_HOME"], path.hasPrefix("/") { base = URL(fileURLWithPath: path, isDirectory: true) }
        else { base = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".cache", isDirectory: true) }
        return base.appendingPathComponent("duckdb-app", isDirectory: true)
        #endif
    }

    /// The folder of the program itself (links resolved).
    static var besideProgram: URL? { Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() }

    /// The Mac app that `folder` is the Contents/Helpers of; `nil` when it is not. (For a program
    /// there `Bundle.main` is that folder and not the app.)
    static func appBundle(holding folder: URL?) -> URL? {
        guard let folder, folder.lastPathComponent == "Helpers" else { return nil }
        let contents = folder.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        return contents.lastPathComponent == "Contents" && app.pathExtension == "app" ? app : nil
    }

    /// The checkout the program was built in, when it runs from its build folder.
    static var checkout: URL? {
        var folder = besideProgram
        for _ in 0..<6 {
            guard let current = folder else { return nil }
            if FileManager.default.fileExists(atPath: current.appendingPathComponent("Package.swift").path),
               FileManager.default.fileExists(atPath: current.appendingPathComponent("Resources/Help").path) { return current }
            folder = current.path == "/" ? nil : current.deletingLastPathComponent()
        }
        return nil
    }

    static func findResources(environment: [String: String], beside: URL?) -> URL? {
        let manager = FileManager.default
        if let path = environment["DUX_RESOURCES"], !path.isEmpty { return URL(fileURLWithPath: path, isDirectory: true) }
        if let beside, manager.fileExists(atPath: beside.appendingPathComponent("Help").path) { return beside }
        if let app = appBundle(holding: beside) { return app.appendingPathComponent("Contents/Resources", isDirectory: true) }
        if let checkout { return checkout.appendingPathComponent("Resources", isDirectory: true) }
        return nil
    }

    private static func findClient(environment: [String: String]) -> URL? {
        let manager = FileManager.default
        var candidates: [String] = []
        if let path = environment["DUX_DUCKDB"], !path.isEmpty { candidates.append(path) }
        if let beside = besideProgram { candidates.append(beside.appendingPathComponent("duckdb").path) }
        if let checkout {
            let versions = (try? manager.contentsOfDirectory(atPath: checkout.appendingPathComponent("build/duckdb").path)) ?? []
            for version in versions.sorted().reversed() { candidates.append(checkout.appendingPathComponent("build/duckdb/\(version)/duckdb").path) }
        }
        for folder in (environment["PATH"] ?? "").split(separator: ":") { candidates.append(String(folder) + "/duckdb") }
        return candidates.first { isProgram(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// An executable file whose name is written exactly so. A Mac's volume does not tell
    /// "duckdb" from "DuckDB", and the Mac app's executable has that name: in a build folder
    /// it is beside this program, and it is not the command line client.
    static func isProgram(atPath path: String, manager: FileManager = .default) -> Bool {
        guard manager.isExecutableFile(atPath: path) else { return false }
        let url = URL(fileURLWithPath: path)
        guard let names = try? manager.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) else { return false }
        return names.contains(url.lastPathComponent)
    }

    /// The sample of Ask's start page.
    public var sample: AskSample? {
        if let sample = AskSample.penguins(resources: resources) { return sample }
        // (A checkout keeps it under build/.)
        return AskSample.penguins(resources: nil, environment: ["DUCKDB_APP_DEMO_DATA": (Self.checkout?.appendingPathComponent("build/demo/penguins").path ?? "")])
    }

    /// Where the pages of the help are.
    public var helpDirectory: URL? {
        let folder = resources?.appendingPathComponent("Help", isDirectory: true)
        return folder.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    // MARK: settings that are the program's own

    public static let appearanceKey = "Appearance"
    public static let confirmCloseKey = "ConfirmBeforeClosing"
    public static let openWindowsKey = "TerminalOpenWindows"
    public static let didChange = Notification.Name("org.duckdb.DuckDB.terminalSettingsDidChange")

    /// The terminal's own colours (Terminal), Light or Dark.
    public var appearance: Appearance {
        get { Appearance(rawValue: defaults.string(forKey: Self.appearanceKey) ?? "") ?? .system }
        set {
            if newValue == .system { defaults.removeObject(forKey: Self.appearanceKey) } else { defaults.set(newValue.rawValue, forKey: Self.appearanceKey) }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    public var confirmClose: Bool {
        get { defaults.object(forKey: Self.confirmCloseKey) == nil ? true : defaults.bool(forKey: Self.confirmCloseKey) }
        set { defaults.set(newValue, forKey: Self.confirmCloseKey) }
    }

    /// The databases whose windows were open when the program ended (paths; "" is a scratch database).
    public var openWindows: [String] {
        get { defaults.stringArray(forKey: Self.openWindowsKey) ?? [] }
        set { defaults.set(newValue, forKey: Self.openWindowsKey) }
    }
}
