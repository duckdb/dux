import Foundation
import Testing
import TerminalKit
@testable import DuxTerminal

/// The terminal mode's pane on a real pseudo-terminal, with a shell in place of the DuckDB client.
extension TerminalInterfaceTests {
@MainActor
@Suite(.serialized) struct TerminalPaneTests {
    /// Waits (letting the main queue run) until `condition` holds, for `seconds` at most.
    private func wait(_ seconds: Double = 10, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return true
    }

    private func draw(_ pane: TerminalPane, columns: Int = 40, rows: Int = 8, focused: Bool = true) -> Surface {
        let surface = Surface(width: columns, height: rows)
        pane.draw(surface.canvas, in: surface.bounds, theme: .dark, isFocused: focused)
        return surface
    }

    @Test func whatTheProgramPrintsIsOnScreenAndWhatIsTypedReachesIt() async throws {
        let pane = try TerminalPane(executable: "/bin/sh", arguments: ["-c", "printf 'hello\\n'; read line; echo got:$line"],
                                    environment: ["PATH": "/usr/bin:/bin"], directory: nil, preamble: nil, theme: .dark)
        var ended = false
        var message: String?
        pane.onExit = { ended = true; message = $0 }
        _ = draw(pane)      // (the size of the pane is the terminal's from here on)
        #expect(await wait { pane.screenText.contains("hello") })
        #expect(draw(pane).text.contains("hello"))
        #expect(pane.isRunning)

        #expect(pane.key(KeyEvent(.character("a"))))
        #expect(pane.key(KeyEvent(.character("b"))))
        #expect(pane.key(KeyEvent(.enter)))
        #expect(await wait { pane.screenText.contains("got:ab") })
        #expect(draw(pane).text.contains("got:ab"))
        #expect(await wait { ended })
        #expect(message == nil)
        #expect(!pane.isRunning)
        // No client any more: a key means nothing here.
        #expect(!pane.key(KeyEvent(.character("x"))))
    }

    @Test func thePreambleIsTheFirstLineAndColoursAreTheThemes() async throws {
        let pane = try TerminalPane(executable: "/bin/sh", arguments: ["-c", "printf '\\033[31mred\\033[0m plain \\033[38;5;33mkey\\033[0m\\n'; sleep 5"],
                                    environment: [:], directory: nil, preamble: "This terminal is a separate session.", theme: .dark)
        _ = draw(pane, columns: 60)
        #expect(await wait { pane.screenText.contains("red plain key") })
        let surface = draw(pane, columns: 60)
        #expect(surface.text(row: 0).hasPrefix("This terminal is a separate session."))
        #expect(surface[0, 0].style.fg == Theme.dark.ansi[8])
        // ANSI red is the theme's; index 33 is the shell's keyword colour, shown as DuckDB's.
        #expect(surface[0, 1].character == "r")
        #expect(surface[0, 1].style.fg == Theme.dark.ansi[1])
        #expect(surface[4, 1].style.fg == Theme.dark.codeText)
        #expect(surface[4, 1].style.bg == Theme.dark.code)
        #expect(surface[10, 1].character == "k")
        #expect(surface[10, 1].style.fg == Theme.dark.keyword)
        await pane.hangUp()
        #expect(!pane.isRunning)
    }

    @Test func theProgramIsToldTheSizeOfThePaneAndGetsTheTerminalsAnswers() async throws {
        // `stty size` reads the terminal's size; the question for the background colour
        // (OSC 11) is answered by the emulation with the theme's colour, and read back here.
        let script = "stty -echo -icanon min 1 time 5; sleep 0.3; stty size; printf '\\033]11;?\\033\\\\'; dd bs=1 count=24 2>/dev/null | od -c | head -3; sleep 5"
        let pane = try TerminalPane(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"], directory: nil, preamble: nil, theme: .dark)
        _ = draw(pane, columns: 72, rows: 9)
        #expect(await wait { pane.screenText.contains("9 72") })
        // (od prints each byte in a field of four: "r   g   b" is the answer's "rgb".)
        #expect(await wait { pane.screenText.contains("r   g   b") })
        await pane.hangUp()
    }

    @Test func aProgramThatCannotBeStartedIsAnError() {
        #expect(throws: PtyChild.StartError.self) {
            _ = try TerminalPane(executable: "/nonexistent/duckdb", arguments: [], environment: [:], directory: nil, preamble: nil, theme: .dark)
        }
    }

    @Test func aProgramThatFailsBeforeAnythingWasTypedSaysSo() async throws {
        let pane = try TerminalPane(executable: "/bin/sh", arguments: ["-c", "exit 3"], environment: [:], directory: nil, preamble: nil, theme: .dark)
        var message: String?
        var ended = false
        pane.onExit = { ended = true; message = $0 }
        #expect(await wait { ended })
        #expect(message == "sh ended with exit status 3.")
        #expect(draw(pane).text.contains("[sh ended with exit status 3.]"))
    }

    @Test func pastedTextGoesToTheProgramAsReturnsNotLineFeeds() async throws {
        let pane = try TerminalPane(executable: "/bin/sh", arguments: ["-c", "read a; read b; echo \"<$a|$b>\"; sleep 5"], environment: [:], directory: nil, preamble: nil, theme: .dark)
        _ = draw(pane)
        pane.paste("one\ntwo\n")
        #expect(await wait { pane.screenText.contains("<one|two>") })
        await pane.hangUp()
    }

    /// The DuckDB command line client that scripts/build-linux.sh (cli) or scripts/fetch-duckdb.sh
    /// left in the checkout, or the one `DUX_DUCKDB` names; `nil`: the tests with it are skipped.
    private nonisolated static var client: String? {
        if let path = ProcessInfo.processInfo.environment["DUX_DUCKDB"], FileManager.default.isExecutableFile(atPath: path) { return path }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("build/duckdb")
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().reversed()
        return versions.map { folder.appendingPathComponent($0).appendingPathComponent("duckdb").path }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @Test(.enabled(if: TerminalPaneTests.client != nil)) func theDuckDBClientAnswersInThePaneAndLeavesWithQuit() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("dux-pane-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let pane = try TerminalPane(executable: try #require(Self.client), arguments: [], environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"],
                                    directory: home.path, preamble: "This terminal is a separate in-memory session.", theme: .dark)
        var ended = false
        var message: String? = "not called"
        pane.onExit = { ended = true; message = $0 }
        _ = draw(pane, columns: 100, rows: 30)
        // Its prompt.
        #expect(await wait(20) { pane.screenText.split(separator: "\n").contains { $0.hasSuffix("D ") || $0.hasPrefix("D ") || $0.contains(" D ") } })
        for character in "SELECT 6 * 7 AS answer;" { _ = pane.key(KeyEvent(.character(character))) }
        // What is typed is coloured by the client with the indexes that the pane shows as DuckDB's colours.
        #expect(await wait { pane.screenText.contains("SELECT 6 * 7 AS answer;") })
        let typed = draw(pane, columns: 100, rows: 30)
        let row = try #require((0..<typed.height).first { typed.text(row: $0).contains("SELECT 6 * 7") })
        let column = try #require(typed.text(row: row).range(of: "SELECT").map { typed.text(row: row).distance(from: typed.text(row: row).startIndex, to: $0.lowerBound) })
        #expect(typed[column, row].style.fg == Theme.dark.keyword)
        _ = pane.key(KeyEvent(.enter))
        #expect(await wait { pane.screenText.contains("answer") && pane.screenText.contains("42") })
        // Clear: the lines above go, the prompt is there again.
        pane.clear()
        #expect(await wait { !pane.screenText.contains("42") })
        for character in ".quit" { _ = pane.key(KeyEvent(.character(character))) }
        _ = pane.key(KeyEvent(.enter))
        #expect(await wait { ended })
        #expect(message == nil)
        #expect(!pane.isRunning)
    }

    @Test func theWheelScrollsBackAndAKeyReturns() async throws {
        let pane = try TerminalPane(executable: "/bin/sh", arguments: ["-c", "i=1; while [ $i -le 40 ]; do echo line$i; i=$((i+1)); done; read x"],
                                    environment: ["PATH": "/usr/bin:/bin"], directory: nil, preamble: nil, theme: .dark)
        let surface = draw(pane, columns: 50, rows: 6)
        #expect(await wait { pane.screenText.contains("line40") })
        #expect(!pane.screenText.contains("line30"))
        // The wheel, over the pane: three lines up for each notch.
        let wheel = MouseEvent(.wheel(dx: 0, dy: -1), at: Point(2, 2))
        for _ in 0..<3 { _ = surface.hits.last?.handler(wheel) }
        #expect(pane.screenText.contains("line30"))
        #expect(draw(pane, columns: 50, rows: 6).text.contains("scrolled back"))
        // Any key is typed at the bottom.
        _ = pane.key(KeyEvent(.character("y")))
        #expect(pane.screenText.contains("line40"))
        await pane.hangUp()
    }

    @Test func theClientsEnvironmentIsATerminals() {
        let environment = TerminalPane.clientEnvironment(["HOME": "/home/x", "COLORFGBG": "15;0", "TERM": "dumb", "LANG": "C"])
        #expect(environment["TERM"] == "xterm-256color")
        #expect(environment["COLORTERM"] == "truecolor")
        #expect(environment["TERM_PROGRAM"] == "DuckDB")
        #expect(environment["COLORFGBG"] == nil)
        #expect(environment["LANG"] == "C.UTF-8")
        #expect(environment["HOME"] == "/home/x")
        #expect(TerminalPane.clientEnvironment(["LANG": "en_US.UTF-8"])["LANG"] == "en_US.UTF-8")
    }
}
}
