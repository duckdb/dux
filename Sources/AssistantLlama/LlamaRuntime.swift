// Where the runtime's parts are, and the one call that puts them together.
//
//   the helper        Contents/Helpers/llama-server of the app; `DUCKDB_APP_LLAMA_SERVER`;
//                     in a checkout, build/llama/out/universal/llama-server (scripts/build-llama.sh)
//   the cheat-sheet   Contents/Resources/Assistant/duckdb-cheatsheet.md of the app;
//                     `DUCKDB_APP_ASSISTANT_RESOURCES` (a folder); in a checkout, Resources/Assistant
//   the models        <home>/Library/Application Support/DuckDB/Models (the app's own folder),
//                     and for development, read only: `DUCKDB_APP_MODELS_DIR` (a folder),
//                     `DUCKDB_APP_MODEL_PATH` (one file), and the folder the app's Info.plist
//                     names under `AssistantDevelopmentModels` (a preview build's way to find
//                     model files that are on this Mac already; a release has no such key)
//   the layers        how many of the model's layers the helper puts on the GPU: all of them,
//                     unless `DUCKDB_APP_GPU_LAYERS` says a number (0: none, the processor only)
//   what is written   the helper's pid file, in <home>/Library/Application Support/DuckDB/Assistant;
//                     `DUCKDB_APP_CACHE_DIR` (a folder) instead, when set
//
// Not on a Mac (Linux: `duckdb-ask`, scripts/build-linux.sh) there is no bundle and no
// ~/Library. The helper and the folder `Assistant` (cheat-sheet, documentation pack) are
// looked for beside the program (build/linux/duckdb-ask is put together that way), after
// the environment and before a checkout's build/llama/out/linux-x86_64; the models are in
// $XDG_DATA_HOME/duckdb-app/Models (~/.local/share/duckdb-app/Models), what is written goes to
// $XDG_CACHE_HOME/duckdb-app (~/.cache/duckdb-app).
//
// On Windows (`duckdb-ask.exe`, scripts/build-windows.ps1) the same as on Linux, with the
// places Windows has: the helper is llama-server.exe (and beside it, when the build has one, a
// helper for graphics cards: `graphicsChoice`), a checkout has it in
// build/llama/out/windows-<arm64|x86_64>; the models are in %LOCALAPPDATA%\DuckDB\Models
// and what is written goes to %LOCALAPPDATA%\DuckDB\Cache. And one more thing beside the
// program: `extensions`, where the build puts DuckDB's httpfs and fts (on a Mac and on
// Linux they are part of the program; DuckDB's library for Windows comes without them).
import Assistant
#if os(Windows)
import WinSDK
#endif
import Foundation
#if canImport(Metal)
import Metal
#endif

public struct LlamaRuntime {
    public var assistant: LlamaAssistant
    public var library: LlamaModelLibrary

    #if os(Windows)
    public static let helperName = "llama-server.exe"
    #else
    public static let helperName = "llama-server"
    #endif
    public static let cheatSheetName = "duckdb-cheatsheet.md"
    public static let developmentModelsKey = "AssistantDevelopmentModels"

    /// The checkout this file is in, when it is still there. Development builds only: a
    /// release build has no path of the machine it was built on in it.
    static var checkout: URL? {
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) ? root : nil
        #else
        return nil
        #endif
    }

    /// Not on a Mac: the folder the program itself is in (links resolved).
    static var besideProgram: URL? {
        #if canImport(Darwin)
        return nil
        #else
        return Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        #endif
    }

    /// Where a checkout has the helper that was built for this system.
    static var builtHelper: String {
        #if canImport(Darwin)
        return "build/llama/out/universal/\(helperName)"
        #elseif os(Windows) && arch(arm64)
        return "build/llama/out/windows-arm64/\(helperName)"
        #elseif os(Windows)
        return "build/llama/out/windows-x86_64/\(helperName)"
        #else
        return "build/llama/out/linux-x86_64/\(helperName)"
        #endif
    }

    /// What the environment says for one of the places above: DUCKDB_APP_<name>, when it is
    /// not empty.
    public static func setting(_ name: String, _ environment: [String: String]) -> String? {
        environment["DUCKDB_APP_" + name].flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func helper(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        var candidates: [URL] = []
        if let path = setting("LLAMA_SERVER", environment) { candidates.append(URL(fileURLWithPath: path)) }
        if let besideProgram { candidates.append(besideProgram.appendingPathComponent(helperName)) }
        if bundle.bundleURL.pathExtension == "app" { candidates.append(bundle.bundleURL.appendingPathComponent("Contents/Helpers/\(helperName)")) }
        else if let checkout { candidates.append(checkout.appendingPathComponent(builtHelper)) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The helper that also computes on a graphics card, when the app has one beside the plain helper and this
    /// computer has what it cannot start without: `llama-server-vulkan.exe` (x64) needs Vulkan's loader,
    /// `vulkan-1.dll`; `llama-server-opencl.exe` (ARM64, for Qualcomm's Adreno graphics) needs OpenCL's,
    /// `OpenCL.dll`. Both libraries come with the graphics driver and are looked for where Windows keeps them.
    /// `DUCKDB_APP_GPU=off` keeps to the plain helper. Without a card it can use, such a helper computes on the
    /// processor as the plain one does.
    public static let graphicsHelperName = "llama-server-vulkan.exe"
    public static let openCLHelperName = "llama-server-opencl.exe"
    /// The helpers for graphics cards a build may have, each with the system's library it needs.
    static let graphicsHelpers: [(program: String, needs: String)] = [(graphicsHelperName, "vulkan-1.dll"), (openCLHelperName, "OpenCL.dll")]

    /// Which helper for a graphics card is started in the plain one's place, and a line for the helper's log
    /// when one is there and is not taken: a person who expected the graphics card reads there why not.
    static func graphicsChoice(beside helper: URL, environment: [String: String],
                               isThere: (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) },
                               loads: (String) -> UInt32? = systemLibraryError) -> (helper: URL?, note: String?) {
        var notes: [String] = []
        for (program, needs) in graphicsHelpers {
            let other = helper.deletingLastPathComponent().appendingPathComponent(program)
            guard isThere(other) else { continue }
            if setting("GPU", environment)?.lowercased() == "off" {
                notes.append("\(program) is not used: DUCKDB_APP_GPU is off")
                continue
            }
            if let error = loads(needs) {
                notes.append("\(program) is not used: Windows could not load \(needs) from its system folder (error \(error)\(error == 126 ? ": it is not there" : "")); the graphics driver brings it")
                continue
            }
            return (other, "\(program) is used: \(needs) is in Windows' system folder. Should it not come up, or stop while it works, \(helper.lastPathComponent) takes its place")
        }
        return (nil, notes.isEmpty ? nil : notes.joined(separator: "; "))
    }

    /// Whether a library of the system loads: `nil` when it does, else Windows' error number (126: there is no
    /// such file). Looked for in the system's folder and nowhere else. Not on Windows: nothing loads.
    static func systemLibraryError(_ name: String) -> UInt32? {
        #if os(Windows)
        // (0x800: LOAD_LIBRARY_SEARCH_SYSTEM32.)
        let loader: HMODULE? = name.withCString(encodedAs: UTF16.self) { LoadLibraryExW($0, nil, DWORD(0x800)) }
        guard let loader else { return UInt32(GetLastError()) }
        FreeLibrary(loader)
        return nil
        #else
        return 1
        #endif
    }

    public static func cheatSheet(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        var candidates: [URL] = []
        if let path = setting("ASSISTANT_RESOURCES", environment) { candidates.append(URL(fileURLWithPath: path, isDirectory: true)) }
        if let besideProgram { candidates.append(besideProgram.appendingPathComponent("Assistant", isDirectory: true)) }
        if let resources = bundle.resourceURL { candidates.append(resources.appendingPathComponent("Assistant", isDirectory: true)) }
        if let checkout { candidates.append(checkout.appendingPathComponent("Resources/Assistant", isDirectory: true)) }
        for folder in candidates {
            if let text = try? String(contentsOf: folder.appendingPathComponent(cheatSheetName), encoding: .utf8), !text.isEmpty { return text }
        }
        return nil
    }

    /// The documentation pack (scripts/build-docs-pack.sh): Contents/Resources/Assistant/docs.duckdb
    /// of the app; `DUCKDB_APP_ASSISTANT_RESOURCES`; in a checkout, build/knowledge. `nil`: there is none.
    public static let docsPackName = "docs.duckdb"
    public static func docsPack(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        var candidates: [URL] = []
        if let path = setting("ASSISTANT_RESOURCES", environment) { candidates.append(URL(fileURLWithPath: path, isDirectory: true)) }
        if let besideProgram { candidates.append(besideProgram.appendingPathComponent("Assistant", isDirectory: true)) }
        if let resources = bundle.resourceURL { candidates.append(resources.appendingPathComponent("Assistant", isDirectory: true)) }
        if let checkout { candidates.append(checkout.appendingPathComponent("build/knowledge", isDirectory: true)) }
        return candidates.map { $0.appendingPathComponent(docsPackName) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The app's own folder: the models are in it. Not on a Mac: $XDG_DATA_HOME/duckdb-app.
    public static func supportDirectory(home: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        #if canImport(Darwin)
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Library/Application Support/DuckDB", isDirectory: true)
        #elseif os(Windows)
        return localAppData(home: home, environment: environment)
        #else
        return xdg("XDG_DATA_HOME", default: ".local/share", home: home, environment: environment)
        #endif
    }

    /// Where the helper's pid file is kept: `DUCKDB_APP_CACHE_DIR` when set; else the app's own
    /// folder (not on a Mac: $XDG_CACHE_HOME/duckdb-app).
    public static func stateDirectory(home: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let path = setting("CACHE_DIR", environment) { return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("Assistant", isDirectory: true) }
        #if canImport(Darwin)
        return supportDirectory(home: home, environment: environment).appendingPathComponent("Assistant", isDirectory: true)
        #elseif os(Windows)
        return localAppData(home: home, environment: environment).appendingPathComponent("Cache/Assistant", isDirectory: true)
        #else
        return xdg("XDG_CACHE_HOME", default: ".cache", home: home, environment: environment).appendingPathComponent("Assistant", isDirectory: true)
        #endif
    }

    #if os(Windows)
    /// The program's folder among the account's local application data: %LOCALAPPDATA%\DuckDB,
    /// when the variable is set, else <home>\AppData\Local\DuckDB.
    static func localAppData(home: String, environment: [String: String]) -> URL {
        let base: URL
        if let path = environment["LOCALAPPDATA"], !path.isEmpty { base = URL(fileURLWithPath: path, isDirectory: true) }
        else { base = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("AppData/Local", isDirectory: true) }
        return base.appendingPathComponent("DuckDB", isDirectory: true)
    }

    /// DuckDB's extensions that the build put beside the program (httpfs and fts, which the
    /// library for Windows does not have in it): the folder, when it is there.
    public static func installedExtensions(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        var candidates: [URL] = []
        if let path = setting("EXTENSIONS_DIR", environment) { candidates.append(URL(fileURLWithPath: path, isDirectory: true)) }
        if let besideProgram { candidates.append(besideProgram.appendingPathComponent("extensions", isDirectory: true)) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    #endif

    #if !canImport(Darwin) && !os(Windows)
    /// A folder of the XDG base directories, for this program: $<variable>/duckdb-app, when the
    /// variable is an absolute path (as the specification wants), else <home>/<default>/duckdb-app.
    static func xdg(_ variable: String, default fallback: String, home: String, environment: [String: String]) -> URL {
        let base: URL
        if let path = environment[variable], path.hasPrefix("/") { base = URL(fileURLWithPath: path, isDirectory: true) }
        else { base = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(fallback, isDirectory: true) }
        return base.appendingPathComponent("duckdb-app", isDirectory: true)
    }
    #endif

    /// How many of the model's layers go on the GPU: `DUCKDB_APP_GPU_LAYERS`, else all of them.
    public static func gpuLayers(environment: [String: String] = ProcessInfo.processInfo.environment) -> Int {
        setting("GPU_LAYERS", environment).flatMap { Int($0) }.map { max(0, $0) } ?? LlamaHelperConfiguration.allLayers
    }

    /// What the helper of this build computes on, as far as the build and the system know it. The helper for
    /// the Mac puts the whole model on the graphics processor the system names (Metal's default device, which
    /// is the one the helper takes): on Apple silicon it shares the computer's memory; a graphics card with
    /// memory of its own says how much; a Mac without one that can be used computes on the processor. The
    /// builds for other systems compute on the processor. `DUCKDB_APP_GPU_LAYERS` says otherwise: 0 is the
    /// processor everywhere, a number is a graphics processor that takes so many layers. (What a running helper
    /// reports about itself is the better answer, and is to take this one's place: `ModelCompute` holds it.)
    public static func compute(environment: [String: String] = ProcessInfo.processInfo.environment) -> ModelCompute {
        let asked = setting("GPU_LAYERS", environment).flatMap { Int($0) }
        if let asked, asked <= 0 { return .processor }
        let layers: ModelCompute.Layers = (asked ?? LlamaHelperConfiguration.allLayers) >= LlamaHelperConfiguration.allLayers ? .all : .some
        #if canImport(Metal)
        guard var graphics = systemGraphics else { return .processor }
        graphics.layers = layers
        return .graphics(graphics)
        #else
        return asked == nil ? .processor : .graphics(.init(layers: layers))
        #endif
    }

    #if canImport(Metal)
    /// The graphics processor Metal gives a program by default; `nil`: none.
    private static let systemGraphics: ModelCompute.Graphics? = MTLCreateSystemDefaultDevice().map { device in
        // (A card's own memory, as the size the system advises a program to stay under; 0: it does not say.)
        let own = device.hasUnifiedMemory ? 0 : device.recommendedMaxWorkingSetSize
        return ModelCompute.Graphics(name: device.name, memory: own > 0 ? own : nil)
    }
    #endif

    public static func library(home: String, bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) -> LlamaModelLibrary {
        var folders: [URL] = []
        if let path = setting("MODELS_DIR", environment) { folders.append(URL(fileURLWithPath: path, isDirectory: true)) }
        // (Only a preview build reads the key: a release looks in its own folder and nowhere else.)
        if bundle.bundleIdentifier?.hasSuffix(".preview") == true, let path = bundle.object(forInfoDictionaryKey: developmentModelsKey) as? String, !path.isEmpty {
            folders.append(URL(fileURLWithPath: path, isDirectory: true))
        }
        var files: [URL] = []
        if let path = setting("MODEL_PATH", environment) { files.append(URL(fileURLWithPath: path)) }
        return LlamaModelLibrary(directory: supportDirectory(home: home, environment: environment).appendingPathComponent("Models", isDirectory: true), readOnlyDirectories: folders, files: files,
                                 compute: compute(environment: environment))
    }

    /// Where the model computes on the processor (Windows, Linux without a graphics card) it is kept for half an
    /// hour after the last question when the memory has room: loading it again and reading the first prompt again
    /// are minutes there. A Mac loads and reads in seconds, and gives the memory back after five minutes as before.
    static var roomyIdleSeconds: Double? {
        #if canImport(Darwin)
        return nil
        #else
        return 1_800
        #endif
    }

    /// The runtime, when its helper is there; `nil` otherwise (a build without it).
    public static func make(home: String = NSHomeDirectory(), bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment,
                            idleSeconds: Double = 300) -> LlamaRuntime? {
        guard let executable = helper(bundle: bundle, environment: environment) else { return nil }
        let library = library(home: home, bundle: bundle, environment: environment)
        var configuration = LlamaHelperConfiguration(executable: executable, idleSeconds: idleSeconds,
                                                     stateDirectory: stateDirectory(home: home, environment: environment),
                                                     gpuLayers: gpuLayers(environment: environment), roomyIdleSeconds: roomyIdleSeconds)
        let choice = graphicsChoice(beside: executable, environment: environment)
        configuration.choiceNote = choice.note
        if let other = choice.helper {
            configuration.plainExecutable = executable
            configuration.executable = other
        }
        let helper = LlamaHelper(configuration: configuration)
        let assistant = LlamaAssistant(helper: helper, models: library, cheatSheet: cheatSheet(bundle: bundle, environment: environment))
        if let path = setting("LLAMA_TRACE", environment) { assistant.traceDirectory = URL(fileURLWithPath: path, isDirectory: true) }
        return LlamaRuntime(assistant: assistant, library: library)
    }
}
