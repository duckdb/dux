// swift-tools-version:5.9
import PackageDescription
import Foundation

// dux.app: a small AppKit app whose windows are terminals (SwiftTerm) running the DuckDB
// command line client, plus the updater (Sparkle). The client itself is not built here;
// scripts/fetch-duckdb.sh downloads the official binary and scripts/build-app.sh puts it into
// the bundle. The same script fetches the engine the app links for its own (non-terminal)
// windows; ARCHITECTURE.md has the module map.

// With Command Line Tools only (no Xcode), the Swift Testing macro plugin is outside the default
// plugin search path, so the test target has to be pointed at it. This must not happen when
// Xcode is the active toolchain: Xcode finds its own plugin, and the CLT copy may not match
// its compiler.
func commandLineToolsAreActive() -> Bool {
    let clt = "/Library/Developer/CommandLineTools"
    if let dir = ProcessInfo.processInfo.environment["DEVELOPER_DIR"], !dir.isEmpty {
        return dir.hasPrefix(clt)
    }
    if let selected = try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link") {
        return selected.hasPrefix(clt)
    }
    return !FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
}
let cltTestingPlugins = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let testSettings: [SwiftSetting] =
    commandLineToolsAreActive() && FileManager.default.fileExists(atPath: cltTestingPlugins)
    ? [.unsafeFlags(["-plugin-path", cltTestingPlugins])] : []

// The engine of the app's own windows: DuckDB's official static libraries and C headers, of the
// same version as the bundled CLI, fetched into build/duckdb/<version>/engine by
// scripts/fetch-duckdb.sh (build/engine points at the version fetched last). CDuckDB is the C
// module over the headers and carries the link flags, so that whatever depends on it links the
// same engine and nothing else has to know where it is. (On the Mac the archives are linked
// once, into a dynamic library: see below.)
// (DUCKDB_ENGINE_DIR names another folder: the Windows build sets it when it builds for the other architecture.)
let engineDir = Context.environment["DUCKDB_ENGINE_DIR"].flatMap { $0.isEmpty ? nil : $0 } ?? Context.packageDirectory + "/build/engine"
// The engine, the extensions the official CLI links as well, and what INSTALL and LOAD need.
// httpfs_extension, ssl and crypto are not DuckDB's download: scripts/build-httpfs.sh builds
// them (httpfs from the sources of DuckDB's own extension, with OpenSSL) into the same directory.
// fts_extension (full-text search) likewise: scripts/build-fts.sh, from DuckDB's duckdb-fts.
let engineLibraries = ["duckdb_static", "core_functions_extension", "autocomplete_extension", "icu_extension",
                       "json_extension", "parquet_extension", "duckdb_loadable_extensions", "duckdb_httplib",
                       "httpfs_extension", "ssl", "crypto", "fts_extension"]
// On Windows the engine is not these archives but DuckDB's own shared library: duckdb.dll and
// its import library duckdb.lib, with the same headers (scripts/build-windows.ps1 puts them
// into build/engine). DuckDB's static libraries for Windows are built against the static C
// runtime, which a Swift program does not use; the shared library brings its own.
#if os(Windows)
let engineFiles = ["lib/duckdb.lib", "lib/duckdb.dll"]
let engineScript = "scripts/build-windows.ps1 engine"
#else
let engineFiles = engineLibraries.map { "lib/lib" + $0 + ".a" }
let engineScript = "scripts/fetch-duckdb.sh"
#endif
let engineMissing = (engineFiles + ["duckdb.h", "duckdb_v2.h", "duckdb_static_extension.h"].map { "include/" + $0 })
    .filter { !FileManager.default.fileExists(atPath: engineDir + "/" + $0) }
    .map { $0.split(separator: "/").last.map(String.init) ?? $0 }
if !engineMissing.isEmpty {
    // (Shown when SwiftPM evaluates this file, which it does not do on every build. What always
    // shows is where the build stops: "'run-scripts-fetch-duckdb-first.h' file not found", the
    // first include of Sources/CDuckDB/include/shim.h.)
    FileHandle.standardError.write(Data("dux.app: the DuckDB engine is missing (\(engineMissing.joined(separator: ", ")) not in build/engine). Run \(engineScript) first.\n".utf8))
}
let engineInclude = ["-I", engineDir + "/include"]
#if os(macOS)
// On the Mac those archives are linked once, into one dynamic library
// (scripts/build-duckdb-dylib.sh, which scripts/fetch-duckdb.sh runs at its end:
// build/engine/lib/libduckdb-app.dylib; it exports the C API only and links the system's
// libcurl, with which httpfs makes its requests), and everything links against that: the
// bundle holds DuckDB once, in Contents/Frameworks, for the app and for its Quick Look
// extension. Its install name is @rpath/libduckdb-app.dylib; what is built here finds it in
// build/engine/lib (the rpath below, which scripts/build-app.sh takes out of what goes into
// the bundle).
if engineMissing.isEmpty, !FileManager.default.fileExists(atPath: engineDir + "/lib/libduckdb-app.dylib") {
    FileHandle.standardError.write(Data("dux.app: build/engine/lib/libduckdb-app.dylib is missing. Run scripts/build-duckdb-dylib.sh first.\n".utf8))
}
let engineLink: [LinkerSetting] = [
    .unsafeFlags(["-L" + engineDir + "/lib", "-Xlinker", "-rpath", "-Xlinker", engineDir + "/lib"]),
    .linkedLibrary("duckdb-app"),
]
#elseif os(Windows)
// Windows: the import library of duckdb.dll and nothing else (the C++ library, httplib and
// the extensions DuckDB builds in are inside the DLL). The DLL has to be found when the
// program first calls into it: beside the program, or on the PATH (scripts/build-windows.ps1
// does both). It is loaded at that first call and not when the program starts (/DELAYLOAD, with
// the linker's helper for it, delayimp): a program whose DLL is missing at its start is ended by
// Windows before a line of it runs and without a word where there is no desktop, and this way
// `duckdb-ask` looks for the DLL itself first and says what is missing (Sources/DuckDBAsk/EngineLibrary.swift).
let engineLink: [LinkerSetting] = [.unsafeFlags(["-L" + engineDir + "/lib", "-Xlinker", "/DELAYLOAD:duckdb.dll"]), .linkedLibrary("duckdb"), .linkedLibrary("delayimp")]
#else
// Linux (scripts/build-linux.sh puts the same libraries into build/engine): the archives as one
// group, because the linker there reads each archive once, in the order given; libcurl, in the
// group as well, is the system's here too (build/engine/lib/libcurl.so points at it) or, for a
// release, an archive like the others (build/engine/lib/libcurl.a); and GNU's C++ library. The
// linker is the toolchain's lld: gold, which swiftc would take, does not get through DuckDB's
// archive in a quarter of an hour. lld must be told to keep the sections Swift finds at run
// time (`-z nostart-stop-gc`): without it the protocol conformances of our own types are thrown
// away, every `as? SomeProtocol` on them is nil, and URLSession calls no delegate.
// (libstdc++_nonshared.a is there on Red Hat's systems with a newer compiler than the
// system's own, where the release is built: scripts/build-linux.sh, `engine`, says what it is.)
let engineCxxExtra = FileManager.default.fileExists(atPath: engineDir + "/lib/libstdc++_nonshared.a") ? ["-lstdc++_nonshared"] : []
let engineLink: [LinkerSetting] = [.unsafeFlags(
    ["-use-ld=lld", "-Xlinker", "-z", "-Xlinker", "nostart-stop-gc", "-L" + engineDir + "/lib", "-Xlinker", "--start-group"] + engineLibraries.map { "-l" + $0 } + ["-lcurl", "-Xlinker", "--end-group",
     // (The C++ library by its file's name: on Ubuntu 22.04 the compiler looks in the newest
     // gcc's folder, which has no libstdc++.so unless that gcc's -dev package is installed.)
     "-l:libstdc++.so.6"] + engineCxxExtra + ["-lm", "-ldl", "-lpthread"])]
#endif
// A Swift target that imports CDuckDB has to find duckdb.h as well, and so has every target
// that depends on one (the compiler looks at the modules behind a module, too).
let engineSwift: [SwiftSetting] = [.unsafeFlags(engineInclude.flatMap { ["-Xcc", $0] })]

// Only Linux and Windows use the fallback (the Mac has CryptoKit).
let sha256Fallback: Target.Dependency = .target(name: "SHA256Fallback", condition: .when(platforms: [.linux, .windows]))

// What is the same everywhere: the engine, the contract with the model and its runtime, the
// models of the windows, and the command-line version of asking. Foundation only.
let portableTargets: [Target] = [
    // The C module over DuckDB's headers (duckdb.h, the stable C API; duckdb_v2.h, of which only
    // the tokenizer and the parser are used). Only DuckDBEngine imports it.
    .target(name: "CDuckDB", path: "Sources/CDuckDB",
            cSettings: [.unsafeFlags(engineInclude)],
            linkerSettings: engineLink),
    // The name the app gives itself on DuckDB's own requests ("dux/0.2.0", DuckDB's setting
    // custom_user_agent): for everything that opens a database. Foundation only.
    .target(name: "ClientIdentity", path: "Sources/ClientIdentity"),
    // What the app is called, and its own settings (appearance, text size, the question before closing): for the
    // Mac's windows (through LauncherCore) and for the window for Windows. Foundation only.
    .target(name: "AppBasics", path: "Sources/AppBasics"),
    // The load indicator's core: the app's own processor, memory and transfer load as samples, smoothed, with a
    // minute of history and the words for it. Foundation only, but for the two files that read the system: the
    // Mac's (LoadSamplerMac.swift) and the one for Windows (LoadSamplerWindows.swift).
    .target(name: "SystemLoad", path: "Sources/SystemLoad"),
    .testTarget(name: "SystemLoadTests", dependencies: ["SystemLoad"], path: "Tests/SystemLoadTests", swiftSettings: testSettings),
    // The engine behind the app's own windows: the public contract (protocols and value types)
    // and its implementation on DuckDB. Foundation only; see ARCHITECTURE.md.
    .target(name: "DuckDBEngine", dependencies: ["CDuckDB", "ClientIdentity", sha256Fallback], path: "Sources/DuckDBEngine",
            swiftSettings: engineSwift),
    // The same contract with canned data, delays and progress: for building and testing the
    // user interface without a database. Knows nothing of CDuckDB.
    .target(name: "DuckDBEngineMock", dependencies: ["DuckDBEngine"], path: "Sources/DuckDBEngineMock", swiftSettings: engineSwift),
    // Models and controllers of the windows (query tabs, live querying, result paging); no views.
    // Asking in plain language: the contract between the app and a local model (catalogue,
    // session, tools, documentation), and a scripted stand-in for it. Foundation only;
    // knows nothing of DuckDB or of any runtime. See ARCHITECTURE.md, "Asking DuckDB".
    .target(name: "Assistant", path: "Sources/Assistant"),
    // Charts: Vega-Lite's JSON grammar as the description of a chart, checked and compiled to a
    // scene of plain values (groups, rects, lines, symbols, text). The algorithms are ported
    // from Vega, Vega-Lite and d3 (ThirdParty/vega). Foundation only; drawing is ChartViews.
    .target(name: "VegaLite", path: "Sources/VegaLite"),
    .testTarget(name: "VegaLiteTests", dependencies: ["VegaLite"], path: "Tests/VegaLiteTests", exclude: ["Fixtures"], swiftSettings: testSettings),
    // Geometry values for drawing: WKB and WKT read into plain shapes, their sketch for a grid
    // cell, and the world map's file, projection and view arithmetic. Foundation only; drawing
    // is GeometryViews. The map's data is Natural Earth's (ThirdParty/natural-earth).
    .target(name: "Geometry", path: "Sources/Geometry"),
    .testTarget(name: "GeometryTests", dependencies: ["Geometry"], path: "Tests/GeometryTests", swiftSettings: testSettings),
    // The build of the map file from Natural Earth's shapefiles, which it reads itself, and that as a program for
    // the builds (scripts/build-map-data.sh, scripts/build-windows.ps1). Foundation only; in no product of the app.
    .target(name: "MapBuild", dependencies: ["Geometry"], path: "Sources/MapBuild"),
    .executableTarget(name: "dux-map-build", dependencies: ["MapBuild"], path: "Sources/DuxMapBuild"),
    .testTarget(name: "MapBuildTests", dependencies: ["MapBuild", "Geometry"], path: "Tests/MapBuildTests", swiftSettings: testSettings),
    .target(name: "Workbench", dependencies: ["DuckDBEngine", "Assistant", "VegaLite", "Geometry", "AppBasics", sha256Fallback], path: "Sources/Workbench", swiftSettings: engineSwift),
    // The runtime behind the Assistant contract: a local model run by llama.cpp's server as
    // a bundled helper on 127.0.0.1 (scripts/build-llama.sh). Foundation only.
    .target(name: "AssistantLlama", dependencies: ["Assistant", sha256Fallback], path: "Sources/AssistantLlama"),
    // SHA-256 where there is no CryptoKit (Linux, Windows): the three places that hash import it
    // there under CryptoKit's names. Our own few lines, no package; on the Mac it is only
    // built for its test, which holds it against CryptoKit.
    .target(name: "SHA256Fallback", path: "Sources/SHA256Fallback"),
    // `--ask`: a conversation without a window, printed (and written as JSON for the
    // evaluation). One implementation for the app's `DuckDB --ask` and for `duckdb-ask`.
    .target(name: "AskCommandLine", dependencies: ["DuckDBEngine", "Assistant", "Workbench", "AssistantLlama"], path: "Sources/AskCommandLine",
            swiftSettings: engineSwift),
    // The command-line version of the Ask agent: the portable targets only (no AppKit), so
    // that it builds on Linux too (scripts/build-linux.sh; docs/DEVELOPING.md, "duckdb-ask on Linux"),
    // and is prepared for Windows (scripts/build-windows.ps1; "The shared code on Windows").
    .executableTarget(name: "duckdb-ask", dependencies: ["AskCommandLine"], path: "Sources/DuckDBAsk", swiftSettings: engineSwift),
    .testTarget(name: "AssistantTests", dependencies: ["Assistant"], path: "Tests/AssistantTests", swiftSettings: testSettings),
    .testTarget(name: "SHA256FallbackTests", dependencies: ["SHA256Fallback"], path: "Tests/SHA256FallbackTests", swiftSettings: testSettings),
    // For tests only: a small web server on 127.0.0.1 with the system's own sockets, and the stand-in for the model's
    // helper that is made of it: a program of its own, as the helper is, which the tests of AssistantLlama start.
    .target(name: "TestServer", path: "Tests/TestServer"),
    .executableTarget(name: "fake-llama-server", dependencies: ["TestServer"], path: "Tests/FakeLlamaServer"),
    // The runtime against the stand-in for the helper (fake-llama-server), and, when
    // DUCKDB_APP_MODEL_PATH names a model file, against the real helper, a model and DuckDB.
    .testTarget(name: "AssistantLlamaTests", dependencies: ["AssistantLlama", "Assistant", "Workbench", "DuckDBEngine", sha256Fallback, "TestServer", "fake-llama-server"], path: "Tests/AssistantLlamaTests",
                swiftSettings: testSettings + engineSwift),
    // (Geometry: that what DuckDB hands out for a GEOMETRY is what the reader reads.)
    .testTarget(name: "DuckDBEngineTests", dependencies: ["DuckDBEngine", "DuckDBEngineMock", "TestServer", "ClientIdentity", "Geometry"], path: "Tests/DuckDBEngineTests",
                swiftSettings: testSettings + engineSwift),
    // Workbench without a screen: the editor's logic and live querying (Editor*, LiveQuery*),
    // and the window's models.
    .testTarget(name: "WorkbenchTests", dependencies: ["Workbench", "DuckDBEngine", "DuckDBEngineMock", "Assistant", "Geometry"], path: "Tests/WorkbenchTests",
                swiftSettings: testSettings + engineSwift),
]

// The interface in a terminal (`dux`): the same windows as the Mac app, drawn with
// characters, for Linux and for use over SSH. TerminalKit is the screen: cells, keys,
// the mouse, and writing only what changed; it knows nothing of DuckDB. DuxTerminal is
// the windows on Workbench's models: the sidebar, the SQL editor, the result grid, Ask,
// charts, and the DuckDB command line client on a pseudo-terminal (CPty; its terminal
// emulation is SwiftTerm's, without a view). docs/DEVELOPING.md, "dux in a terminal".
// Not on Windows: the terminal there is the system's pseudo-console behind the app's own window
// (DuxCore, below), and what these targets stand on (termios, a pseudo-terminal) is not there.
// (CPty is the Mac app's as well: LauncherCore starts the DuckDB client with it.)
#if os(Windows)
let terminalTargets: [Target] = []
#else
let terminalTargets: [Target] = [
    .target(name: "TerminalKit", path: "Sources/TerminalKit"),
    .testTarget(name: "TerminalKitTests", dependencies: ["TerminalKit"], path: "Tests/TerminalKitTests", swiftSettings: testSettings),
    .target(name: "CPty", path: "Sources/CPty"),
    .target(name: "DuxTerminal",
            dependencies: ["TerminalKit", "CPty", "DuckDBEngine", "DuckDBEngineMock", "Workbench", "Assistant", "AssistantLlama", "VegaLite", "SystemLoad",
                           .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/DuxTerminal", swiftSettings: engineSwift),
    // (On a Mac it is also in the app, Contents/Helpers/dux, and loads the DuckDB library from the app's Contents/Frameworks.)
    .executableTarget(name: "dux", dependencies: ["DuxTerminal"], path: "Sources/DuxCommand", swiftSettings: engineSwift,
                      linkerSettings: [.unsafeFlags(["-Xlinker", "-dead_strip", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"],
                                                    .when(platforms: [.macOS]))]),
    .testTarget(name: "DuxTerminalTests", dependencies: ["DuxTerminal", "TerminalKit", "Workbench", "DuckDBEngine", "DuckDBEngineMock"], path: "Tests/DuxTerminalTests",
                swiftSettings: testSettings + engineSwift),
]
#endif

// The Mac app, and what only it needs. On Linux none of it is in the package (and nothing is fetched for it):
// there the package is `duckdb-ask`, `dux` and the tests of the portable targets. On Windows there is the app for
// Windows instead (below).
#if os(macOS)
let appDependencies: [Package.Dependency] = [
    // Two dependencies, both pinned exactly; bump deliberately.
    // The updater.
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
]
let appTargets: [Target] = [
    // Views of the app that are checked without the app (the executable cannot be imported by
    // tests): AppKit and Core Animation only. The line that says the app is working, and the load indicator
    // (three thin bars and their detail panel, over SystemLoad).
    .target(name: "AppViews", dependencies: ["SystemLoad"], path: "Sources/AppViews"),
    .testTarget(name: "AppViewsTests", dependencies: ["AppViews", "SystemLoad"], path: "Tests/AppViewsTests", swiftSettings: testSettings),
    // Charts on screen: draws a compiled scene (VegaLite) with Core Graphics, as a view with
    // hover and a description for VoiceOver, and as PNG and PDF. AppKit; no web view.
    .target(name: "ChartViews", dependencies: ["VegaLite"], path: "Sources/ChartViews"),
    .testTarget(name: "ChartViewsTests", dependencies: ["ChartViews", "VegaLite"], path: "Tests/ChartViewsTests", swiftSettings: testSettings),
    // A spec to a picture from the command line: for working on the renderer and for the
    // pictures in build/chart-shots. Not in the app's bundle (scripts/build-app.sh copies the
    // products it names, and this is none of them).
    .executableTarget(name: "chart-tool", dependencies: ["VegaLite", "ChartViews"], path: "Sources/ChartTool"),
    // The chart renderer held against the real Vega-Lite and Vega, which this target (and only
    // this one) runs in the system's JavaScriptCore; the bundles are fetched into build/vega-ref
    // by scripts/fetch-vega-reference.sh and are in no product. Skipped when they are not there.
    .testTarget(name: "VegaLiteReferenceTests", dependencies: ["VegaLite"], path: "Tests/VegaLiteReferenceTests", exclude: ["Corpus"], swiftSettings: testSettings),
    // Geometries on screen: the sketch of a value as it fits a grid cell, and the map panel (the
    // world's outlines from the app's own map file, drawn with Core Graphics; no map service, no
    // network, no web view), as views and as pictures.
    .target(name: "GeometryViews", dependencies: ["Geometry", "VegaLite"], path: "Sources/GeometryViews"),
    .testTarget(name: "GeometryViewsTests", dependencies: ["GeometryViews", "Geometry"], path: "Tests/GeometryViewsTests", swiftSettings: testSettings),
    // The geometry views without the app: pictures of sketches and of the map panel for a query's
    // result, timings, the panel in a window of its own, and the build of the map file from its
    // sources (MapBuild). Not in the app's bundle.
    .executableTarget(name: "geometry-check", dependencies: ["Geometry", "GeometryViews", "MapBuild", "DuckDBEngine"], path: "Sources/GeometryCheck", swiftSettings: engineSwift),
    // What can be tested without a screen: where the app is, the move to Applications, the
    // shell PATH, a program on a pseudo-terminal and its environment. Foundation only.
    .target(name: "LauncherCore", dependencies: ["CPty", "AppBasics"], path: "Sources/LauncherCore"),
    // (CPty, starting a program on a pseudo-terminal, is among the terminal's targets, above.)
    .executableTarget(
        name: "DuckDB",
        dependencies: ["AppViews", "SystemLoad", "ChartViews", "VegaLite", .product(name: "Sparkle", package: "Sparkle"), .product(name: "SwiftTerm", package: "SwiftTerm"), "LauncherCore",
                       "DuckDBEngine", "Workbench", "Assistant", "AssistantLlama", "AskCommandLine", "Geometry", "GeometryViews",
                       // The canned engine behind `DuckDB --mock-engine` and `DuckDB --editor-demo`, for developing the interface.
                       "DuckDBEngineMock"],
        path: "Sources/DuckDB",
        swiftSettings: engineSwift,
        linkerSettings: [.unsafeFlags([
            // Only what is reachable stays in the binary.
            "-Xlinker", "-dead_strip",
            // The app bundle: Contents/MacOS/DuckDB -> Contents/Frameworks (Sparkle.framework, DuckDB's library)
            "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        ])]),
    // Quick Look: what the Finder shows for a Parquet file and for a SQL file when Space is
    // pressed. The files are somebody else's, so each preview has a small reader of its own
    // that opens DuckDB locked down. PreviewSupport and SQLPreview are the only targets besides
    // DuckDBEngine that import CDuckDB:
    //   PreviewSupport   which built-in extensions the extension's process registers, a
    //                    connection for fixed statements with bound values, the time limit
    //   ParquetPreview   the first rows of one Parquet file, by three fixed statements
    //   SQLPreview       a SQL file formatted and coloured as the editor does it (Workbench's
    //                    formatter and colouring over a syntax object of its own); the file's
    //                    text is tokenized and parsed, never run
    //   DatabasePreview  what is in a DuckDB or SQLite database file and the first rows of a
    //                    table: a DuckDB file by the app's DuckDB, read-only and locked down;
    //                    a SQLite file by the system's SQLite (libsqlite3, part of macOS, no
    //                    package), read-only, immutable and defensive
    //   CPreviewSQLite   the one call of SQLite's that Swift cannot make (it is variadic)
    //   QuickLookViews   the table and the text view (AppKit)
    //   QuickLookPreview the extension's executable: scripts/build-app.sh makes
    //                    Contents/PlugIns/QuickLook.appex around it. An app extension has no
    //                    main(): its entry point is Foundation's NSExtensionMain, and it may
    //                    only use API that is safe in one.
    //   quicklook-check  the same reading as a program, for the build's checks and for pictures
    .target(name: "PreviewSupport", dependencies: ["CDuckDB", "ClientIdentity"], path: "Sources/PreviewSupport", swiftSettings: engineSwift),
    .target(name: "ParquetPreview", dependencies: ["PreviewSupport"], path: "Sources/ParquetPreview", swiftSettings: engineSwift),
    .target(name: "SQLPreview", dependencies: ["CDuckDB", "ClientIdentity", "PreviewSupport", "DuckDBEngine", "Workbench"], path: "Sources/SQLPreview", swiftSettings: engineSwift),
    .target(name: "CPreviewSQLite", path: "Sources/CPreviewSQLite", linkerSettings: [.linkedLibrary("sqlite3")]),
    .target(name: "DatabasePreview", dependencies: ["PreviewSupport", "CPreviewSQLite"], path: "Sources/DatabasePreview", swiftSettings: engineSwift),
    .target(name: "QuickLookViews", dependencies: ["ParquetPreview", "SQLPreview", "DatabasePreview", "PreviewSupport", "Workbench", "LauncherCore"], path: "Sources/QuickLookViews",
            swiftSettings: engineSwift),
    .executableTarget(
        name: "QuickLookPreview",
        dependencies: ["QuickLookViews", "ParquetPreview", "SQLPreview", "DatabasePreview", "PreviewSupport"],
        path: "Sources/QuickLookPreview",
        swiftSettings: engineSwift + [.unsafeFlags(["-application-extension", "-parse-as-library"])],
        linkerSettings: [.unsafeFlags([
            "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain",
            "-Xlinker", "-application_extension",
            "-Xlinker", "-dead_strip",
            // Contents/PlugIns/QuickLook.appex/Contents/MacOS/QuickLook -> Contents/Frameworks (DuckDB's library)
            "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../../../../Frameworks",
        ])]),
    .executableTarget(name: "quicklook-check", dependencies: ["ParquetPreview", "SQLPreview", "DatabasePreview", "CPreviewSQLite", "PreviewSupport", "QuickLookViews"], path: "Sources/QuickLookCheck",
                      swiftSettings: engineSwift),
    .testTarget(name: "QuickLookTests", dependencies: ["ParquetPreview", "SQLPreview", "DatabasePreview", "CPreviewSQLite", "PreviewSupport", "QuickLookViews", "DuckDBEngine", "Workbench", "LauncherCore", "ClientIdentity"],
                path: "Tests/QuickLookTests", exclude: ["Fixtures"], swiftSettings: testSettings + engineSwift),
    // The app itself, imported by its tests: the built-in help held against the real menus,
    // settings and constants (Tests/AppTests/HelpTests.swift).
    .testTarget(name: "AppTests", dependencies: ["DuckDB", "Workbench", "LauncherCore", "AssistantLlama", "Assistant", "DuckDBEngine"], path: "Tests/AppTests",
                swiftSettings: testSettings + engineSwift),
    // SwiftTerm is here for its terminal emulation without a view (what the window answers
    // to what a program prints: Tests/LauncherCoreTests/TerminalEmulationTests.swift).
    .testTarget(name: "LauncherCoreTests", dependencies: ["LauncherCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
                path: "Tests/LauncherCoreTests", swiftSettings: testSettings),
]
#elseif os(Windows)
// dux for Windows: the window is a WinUI 3 program (Windows/DUX, C#), and everything behind it is this package,
// as a library with a C interface (DuxCore.dll): the engine, the same models as the Mac app's (Workbench), the
// assistant, the charts (drawn with GDI+), the terminal (the system's pseudo-console). No web view.
// One package of the Mac app's is used here as well, at the same version: the terminal emulation (without its views),
// which is among the dependencies of every platform (portableDependencies, below).
let appDependencies: [Package.Dependency] = []
let appTargets: [Target] = [
    // GDI+'s flat C interface (the system's header for it is C++ only).
    .target(name: "CWinGraphics", path: "Sources/CWinGraphics", linkerSettings: [.linkedLibrary("gdiplus")]),
    .target(name: "DuxCore",
            dependencies: ["CWinGraphics", "VegaLite", "DuckDBEngine", "Workbench", "Assistant", "AssistantLlama", "ClientIdentity", "AppBasics", "Geometry", "SystemLoad",
                           .product(name: "SwiftTerm", package: "SwiftTerm")],
            path: "Sources/DuxCore", swiftSettings: engineSwift),
    // The core without its window: commands in, state and events out, against the real engine.
    .testTarget(name: "DuxCoreTests", dependencies: ["DuxCore", "Workbench", "Geometry", "SystemLoad", "Assistant"], path: "Tests/DuxCoreTests", swiftSettings: testSettings + engineSwift),
]
#else
let appDependencies: [Package.Dependency] = []
let appTargets: [Target] = []
#endif
// Everywhere: the terminal emulation (MIT), of the Mac app's terminal windows, of the terminal
// mode of `dux` and of the terminal of the app for Windows. 1.11.2 is the newest release that
// builds with the Command Line Tools alone: from 1.12.0 on the package has a Metal shader among
// its resources, and compiling that needs `metal`, which only Xcode has (the app does not use
// the Metal renderer). See docs/DEVELOPING.md, "SwiftTerm". Off the Mac only its engine is built.
let portableDependencies: [Package.Dependency] = [
    .package(url: "https://github.com/migueldeicaza/SwiftTerm", exact: "1.11.2"),
]
#if os(Windows)
let appProducts: [Product] = [.library(name: "DuxCore", type: .dynamic, targets: ["DuxCore"])]
#else
let appProducts: [Product] = []
#endif

// DUX_WARNINGS_AS_ERRORS=1 (the workflows' test jobs set it): a warning in a target of this package stops the
// build, so that none comes back unseen. Only the targets here: what the packages this one uses warn of is not
// shown at all. And only with the variable: a build for a release, or somebody's own with a newer toolchain,
// is not stopped by a warning that toolchain has added.
let allTargets = appTargets + portableTargets + terminalTargets
if ProcessInfo.processInfo.environment["DUX_WARNINGS_AS_ERRORS"] == "1" {
    for target in allTargets {
        target.swiftSettings = (target.swiftSettings ?? []) + [.unsafeFlags(["-warnings-as-errors"])]
        target.cSettings = (target.cSettings ?? []) + [.unsafeFlags(["-Werror"])]
    }
}

let package = Package(
    name: "DuckDB",
    // macOS 13: the lowest this toolchain (Command Line Tools, Swift 6.4) links for both arm64 and
    // x86_64; below it the x86_64 Swift back-deployment library is missing. The CLI needs 11.0, Sparkle
    // 10.13). scripts/build-app.sh checks that the bundle does not promise less than its parts.
    platforms: [.macOS(.v13)],
    products: appProducts,
    dependencies: appDependencies + portableDependencies,
    targets: allTargets
)
