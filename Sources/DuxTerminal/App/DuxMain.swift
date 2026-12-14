// `dux`: the program. What is on its command line, and the start of the interface.
//
//   dux [file ...]         opens databases, files with SQL, data files and folders
//   --light, --dark        the colours for this run (else the setting, else what the terminal's background says)
//   --colors 256           for a terminal without 24-bit colour
//   --no-state             keeps nothing and restores nothing (settings, tabs, windows)
//   --mock-engine          canned data in place of DuckDB, for working on the interface
//   --mock-assistant       a scripted stand-in for the model
//   --version, --help
import Foundation
import TerminalKit

public enum DuxMain {
    static let usage = """
    usage: dux [file ...] [--light | --dark] [--colors 256] [--no-state]

    DUX, the DuckDB User eXperience, in a terminal: ask questions about your data in plain
    language, write SQL in an editor that shows results as you type, or use the DuckDB
    command line client. Files named on the command line are opened: a DuckDB database in a
    window of its own, a .sql file as a query tab, data files and folders as something to ask about.

    Everything runs on this computer. F10 opens the menus, F1 the help, Ctrl+Q quits.
    """

    public static func run() -> Never {
        var paths: [String] = []
        var options = AppEnvironment.Options()
        var appearance: Appearance?
        var depth = ColorDepth.full
        var arguments = Array(CommandLine.arguments.dropFirst())
        while !arguments.isEmpty {
            let argument = arguments.removeFirst()
            switch argument {
            case "--help", "-h":
                print(usage)
                exit(0)
            case "--version":
                print("dux \(AppEnvironment.version)")
                exit(0)
            case "--light": appearance = .light
            case "--dark": appearance = .dark
            case "--colors":
                if !arguments.isEmpty, arguments.removeFirst() == "256" { depth = .palette }
            case "--no-state": options.ephemeral = true
            case "--mock-engine": options.mockEngine = true
            case "--mock-assistant": options.mockAssistant = true
            default:
                if argument.hasPrefix("--") {
                    FileHandle.standardError.write(Data("dux: unknown option \(argument)\n\n\(usage)\n".utf8))
                    exit(2)
                }
                paths.append(argument)
            }
        }
        let environment = ProcessInfo.processInfo.environment
        if environment["DUX_COLORS"] == "256" || ["linux", "vt100", "vt220", "ansi"].contains(environment["TERM"] ?? "") { depth = .palette }
        guard let device = TerminalDevice() else {
            FileHandle.standardError.write(Data("dux: this is an interface for a terminal; its input and output must be one.\n".utf8))
            exit(2)
        }
        // (Terminals that draw an underline in waves say who they are.)
        let program = (environment["TERM_PROGRAM"] ?? "") + " " + (environment["TERM"] ?? "")
        let curly = ["kitty", "ghostty", "WezTerm", "iTerm", "foot", "alacritty"].contains { program.localizedCaseInsensitiveContains($0) }
        MainActor.assumeIsolated {
            do {
                let appEnvironment = try AppEnvironment(options: options)
                let tui = TUI(device: device, colorDepth: depth, curlyUnderlines: curly)
                let app = DuxApp(environment: appEnvironment)
                app.appearanceOverride = appearance
                tui.screen = app
                Task { @MainActor in await app.launch(opening: paths) }
                tui.start()
            } catch {
                FileHandle.standardError.write(Data("dux: could not start: \(error)\n".utf8))
                exit(1)
            }
        }
        #if canImport(Darwin)
        // The main thread stays and serves the main queue itself. (After `dispatchMain()` it
        // is gone here and another thread serves the queue, where the main actor's checks fail.)
        while true { CFRunLoopRun() }
        #else
        dispatchMain()
        #endif
    }
}
