// The editor without a view (`EditorSession`), worked the way a window with the system's text control works
// it: a character is typed, the session is told, and what it answers is put into the text. The formatter is
// DuckDB's, so what comes out is what the Mac editor writes for the same keys.
import Foundation
import Testing
import DuckDBEngine
@testable import Workbench

/// A stand-in for the text control: text and cursor, and the keys of a keyboard.
private final class Desk {
    let session: EditorSession
    var text = ""
    var selection = NSRange(location: 0, length: 0)

    init(_ configure: (EditorSession) -> Void = { _ in }) {
        session = EditorSession(syntax: editorSyntax)
        configure(session)
    }

    private func put(_ edit: TextEdit, origin: EditorSession.Origin) {
        text = edit.applied(to: text)
        selection = edit.selection
        if let more = session.edited(text, selection: selection, origin: origin) {
            text = more.applied(to: text)
            selection = more.selection
            #expect(session.edited(text, selection: selection, origin: .formatter) == nil)
        }
    }

    func type(_ characters: String) {
        for character in characters {
            let typed = String(character)
            if typed == "\n" { put(session.key(.newline, selection: selection)!, origin: .command); continue }
            if let pair = session.pair(typed: typed, selection: selection) { put(pair, origin: .typed(typed)); continue }
            put(TextEdit(range: selection, replacement: typed, selection: NSRange(location: selection.location + typed.utf16.count, length: 0)), origin: .person)
        }
    }

    func paste(_ pasted: String) {
        put(TextEdit(range: selection, replacement: pasted, selection: NSRange(location: selection.location + pasted.utf16.count, length: 0)), origin: .person)
    }

    func backspace() {
        if let edit = session.key(.backspace, selection: selection) { put(edit, origin: .deleted); return }
        guard selection.location > 0 else { return }
        put(TextEdit(range: NSRange(location: selection.location - 1, length: 1), replacement: "", selection: NSRange(location: selection.location - 1, length: 0)), origin: .person)
    }

    func undo(to earlier: String, selection earlierSelection: NSRange) {
        text = earlier
        selection = earlierSelection
        #expect(session.edited(text, selection: selection, origin: .undone) == nil)
    }
}

@Suite struct EditorSessions {
    @Test func aStatementIsLaidOutWhileItIsTyped() {
        let desk = Desk()
        desk.type("select a, b from t where x = 1;")
        // (The same text as `EngineFormatter.format` gives, which is what Format SQL writes on the Mac.)
        #expect(desk.text == "SELECT a, b\nFROM t\nWHERE x = 1;")
        #expect(desk.selection.location == (desk.text as NSString).length)
        #expect(desk.session.text == desk.text)
    }

    @Test func aChangeToldAsItsPartDoesTheSame() {
        let whole = EditorSession(syntax: editorSyntax), part = EditorSession(syntax: editorSyntax)
        var text = ""
        for character in "select a, b from t where x = 1;" {
            let at = (text as NSString).length
            text += String(character)
            let caret = NSRange(location: at + 1, length: 0)
            let one = whole.edited(text, selection: caret, origin: .typed(String(character)))
            let other = part.edited(replacing: NSRange(location: at, length: 0), with: String(character), selection: caret, origin: .typed(String(character)))
            #expect(one == other)
            if let one {
                text = one.applied(to: text)
                _ = whole.edited(text, selection: one.selection, origin: .formatter)
                _ = part.edited(replacing: one.range, with: one.replacement, selection: one.selection, origin: .formatter)
            }
            #expect(part.text == text)
        }
        #expect(text == "SELECT a, b\nFROM t\nWHERE x = 1;")
        #expect(part.edited(replacing: NSRange(location: 400, length: 2), with: "x", selection: NSRange(location: 0, length: 0)) == nil)
    }

    @Test func nothingMovesInsideAWord() {
        let desk = Desk()
        desk.type("select a fro")
        #expect(desk.text == "SELECT a fro")
    }

    @Test func atTheSemicolonOnlyWhenThatIsChosen() {
        let desk = Desk { $0.autoFormat = .onStatementEnd }
        desk.type("select a from t")
        #expect(desk.text == "select a from t")
        desk.type(";")
        #expect(desk.text == "SELECT a\nFROM t;")
        let never = Desk { $0.autoFormat = .never }
        never.type("select a from t;")
        #expect(never.text == "select a from t;")
    }

    @Test func pastedStatementsAreFormattedAndFragmentsAreNot() {
        let desk = Desk { $0.autoFormat = .never }
        desk.paste("select a from t; select b from u;")
        #expect(desk.text == "SELECT a\nFROM t;\nSELECT b\nFROM u;")
        let other = Desk { $0.autoFormat = .never; $0.formatOnPaste = false }
        other.paste("select a from t;")
        #expect(other.text == "select a from t;")
        let fragment = Desk { $0.autoFormat = .never }
        fragment.type("select a from t where ")
        fragment.paste("x = 1 and y = 2")
        #expect(fragment.text == "select a from t where x = 1 and y = 2")
    }

    @Test func theCommandFormatsTheStatementOfTheCursorOrEverything() {
        let desk = Desk { $0.autoFormat = .never; $0.formatOnPaste = false }
        desk.paste("select 1 as a;\nselect b from u where c;")
        desk.selection = NSRange(location: 3, length: 0)
        let one = desk.session.format(.selectionOrStatement, selection: desk.selection)
        #expect(one.found && one.note == nil)
        #expect(one.edit.map { $0.applied(to: desk.text) } == "SELECT 1 AS a;\nselect b from u where c;")
        let all = desk.session.format(.all, selection: desk.selection)
        #expect(all.edit.map { $0.applied(to: desk.text) } == "SELECT 1 AS a;\nSELECT b\nFROM u\nWHERE c;")
        // The cursor stays in its token.
        #expect(all.edit?.selection == NSRange(location: 3, length: 0))

        let wrong = Desk { $0.autoFormat = .never; $0.formatOnPaste = false }
        wrong.paste("select from where;")
        let result = wrong.session.format(.selectionOrStatement, selection: NSRange(location: 2, length: 0))
        #expect(result.edit == nil)
        #expect(result.note == "Not formatted: the statement does not parse")
        #expect(Desk().session.format(.selectionOrStatement, selection: NSRange(location: 0, length: 0)).found == false)
    }

    @Test func anUndoneFormattingIsNotDoneAgain() {
        let desk = Desk()
        desk.type("select a from")
        let before = desk.text, place = desk.selection
        desk.type(" ")
        #expect(desk.text != before + " ")
        desk.undo(to: before + " ", selection: NSRange(location: place.location + 1, length: 0))
        desk.type("t ")
        #expect(desk.text == before + " t ")
    }

    @Test func bracketsAndQuotesComeInPairs() {
        let desk = Desk { $0.autoFormat = .never }
        desk.type("select (")
        #expect(desk.text == "select ()")
        #expect(desk.selection.location == 8)
        desk.type("1)")
        #expect(desk.text == "select (1)")
        desk.type(" + '")
        #expect(desk.text == "select (1) + ''")
        desk.backspace()
        #expect(desk.text == "select (1) + ")
        let off = Desk { $0.autoFormat = .never; $0.autoClosePairs = false }
        off.type("select (")
        #expect(off.text == "select (")
    }

    @Test func aNewLineKeepsTheIndentAndTabsAreSpaces() {
        let desk = Desk { $0.autoFormat = .never }
        desk.type("select\n")
        desk.selection = NSRange(location: 7, length: 0)
        let tab = desk.session.key(.indent, selection: desk.selection)!
        #expect(tab.applied(to: desk.text) == "select\n    ")
        desk.text = "    a,"
        _ = desk.session.edited(desk.text, selection: NSRange(location: 6, length: 0), origin: .command)
        #expect(desk.session.key(.newline, selection: NSRange(location: 6, length: 0))!.applied(to: desk.text) == "    a,\n    ")
        #expect(desk.session.key(.comment, selection: NSRange(location: 2, length: 0))!.applied(to: desk.text) == EditorCommands.toggleComment(in: desk.text, selection: NSRange(location: 2, length: 0)).applied(to: desk.text))
    }

    @Test func runTakesTheStatementOfTheCursorOrThoseOfTheSelection() {
        let session = EditorSession(text: "create table t (a int);\ninsert into t values (1);\nfrom t;", syntax: editorSyntax)
        #expect(session.statements(for: .statementOrSelection, selection: NSRange(location: 30, length: 0)).map(\.text) == ["insert into t values (1)"])
        #expect(session.statements(for: .statementOrSelection, selection: NSRange(location: 3, length: 30)).map(\.index) == [0, 1])
        #expect(session.statements(for: .all, selection: NSRange(location: 0, length: 0)).count == 3)
    }

    @Test func whatWasRunIsMarkedUntilItIsChanged() {
        let text = "create table t (a int);\ninsert into t values (1);\nfrom t;"
        let session = EditorSession(text: text, syntax: editorSyntax)
        let whole = NSRange(location: 0, length: session.length)
        // (A query changes nothing: it has no mark.)
        #expect(session.view(of: whole, selection: NSRange(location: 0, length: 0)).marks == [.init(location: 0, isDone: false), .init(location: 24, isDone: false)])
        session.noteExecuted([session.snapshot.statements[0]], succeeded: true)
        session.noteExecuted([session.snapshot.statements[1]], succeeded: false)
        #expect(session.view(of: whole, selection: NSRange(location: 0, length: 0)).marks == [.init(location: 0, isDone: true), .init(location: 24, isDone: false)])
        // Laid out differently it is the same statement; with another column it is not.
        _ = session.edited("CREATE TABLE t (\n    a int\n);\ninsert into t values (1);\nfrom t;", selection: NSRange(location: 0, length: 0), origin: .command)
        #expect(session.view(of: NSRange(location: 0, length: session.length), selection: NSRange(location: 0, length: 0)).marks.first?.isDone == true)
        _ = session.edited("CREATE TABLE t (\n    b int\n);\ninsert into t values (1);\nfrom t;", selection: NSRange(location: 0, length: 0), origin: .command)
        #expect(session.view(of: NSRange(location: 0, length: session.length), selection: NSRange(location: 0, length: 0)).marks.first?.isDone == false)
    }

    @Test func coloursAreThoseOfTheTokensOnScreen() {
        let session = EditorSession(text: "select count(*), 'x', 1 -- all\nfrom t;\nselect 2;", syntax: editorSyntax)
        let view = session.view(of: NSRange(location: 0, length: 38), selection: NSRange(location: 0, length: 0))
        let roles = view.runs.map { "\($0.role):\((session.text as NSString).substring(with: $0.range))" }
        #expect(roles == ["keyword:select", "function:count", "string:'x'", "number:1", "comment:-- all\n", "keyword:from"])
        #expect(view.statement == NSRange(location: 0, length: 37))
        // Only what was asked for.
        #expect(session.view(of: NSRange(location: 39, length: 9), selection: NSRange(location: 0, length: 0)).runs.map(\.range.location) == [39, 46])
        // The bracket at the cursor and its partner.
        let pair = session.view(of: NSRange(location: 0, length: 38), selection: NSRange(location: 12, length: 0)).brackets
        #expect(pair?.0 == NSRange(location: 12, length: 1) && pair?.1 == NSRange(location: 14, length: 1))
    }

    @Test func anErrorIsMarkedWhereItIsAndGoesWithTheText() {
        let text = "select 1;\nselect nope from range(3);"
        let session = EditorSession(text: text, syntax: editorSyntax)
        let statement = session.snapshot.statements[1]
        var failure = SQLError(kind: .binding, type: "Binder", message: "Referenced column \"nope\" not found in FROM clause!\nCandidate bindings: \"range\"\n\nLINE 1: select nope from range(3)\n               ^")
        failure.range = 7..<11
        session.showRunError(failure, in: statement)
        #expect(session.error?.range == NSRange(location: 17, length: 4))
        #expect(session.error?.beside == "Binder Error: Referenced column \"nope\" not found in FROM clause! Candidate bindings: \"range\"")
        // Text typed above it moves it; an edit in it takes it away.
        _ = session.edited("-- x\n" + text, selection: NSRange(location: 5, length: 0), origin: .command)
        #expect(session.error?.range == NSRange(location: 22, length: 4))
        _ = session.edited("-- x\nselect 1;\nselect nop from range(3);", selection: NSRange(location: 25, length: 0))
        #expect(session.error == nil)
        // Without a place: the first line of the statement.
        let plain = EditorSession(text: "select 1;\nfrom\n  nowhere;", syntax: editorSyntax)
        plain.showRunError(SQLError(kind: .catalog, type: "Catalog", message: "Catalog Error: Table with name nowhere does not exist!"), in: plain.snapshot.statements[1])
        #expect(plain.error?.range == NSRange(location: 10, length: 4))
        plain.showRunError(nil, in: nil)
        #expect(plain.error == nil)
    }

    @Test func aLongScriptIsQuickToTypeIn() {
        var script = ""
        for line in 0..<5_000 { script += "select \(line) as n, 'text' as t from range(10) where n > \(line % 7); -- line \(line)\n" }
        let session = EditorSession(text: script, syntax: editorSyntax)
        session.autoFormat = .never
        var text = script as NSString
        var times: [Double] = []
        for step in 0..<50 {
            let place = 200_000 + step
            text = text.replacingCharacters(in: NSRange(location: place, length: 0), with: "x") as NSString
            let start = Date()
            _ = session.edited(text as String, selection: NSRange(location: place + 1, length: 0))
            _ = session.view(of: NSRange(location: 199_000, length: 4_000), selection: NSRange(location: place + 1, length: 0))
            times.append(Date().timeIntervalSince(start))
        }
        // The middle one of the fifty, not their mean: one keystroke during which another test took the processor
        // says nothing about the editor. And on a machine that is busy or small throughout, the bound is the loaded one.
        let each = times.sorted()[times.count / 2]
        #expect(each < TestTiming.bound(0.05), "a keystroke in a 5,000-line script took \(each) s (the middle of \(times.count); the slowest \(times.max() ?? 0) s)")
    }
}
