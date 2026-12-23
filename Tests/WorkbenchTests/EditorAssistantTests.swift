// What stands beside the text of an editor whose text control is the system's own (`EditorAssistant`, and the
// navigation of `EditorSession`): worked the way the window of dux for Windows works it. A character is typed,
// the assistant is told what replaced what and where the cursor is, and what it answers is put into the text.
// The engine is DuckDB, so the suggestions, signatures and errors are what the Mac editor shows for the same keys.
import Foundation
import Testing
import DuckDBEngine
@testable import Workbench

/// A stand-in for the text control and the window around it.
@MainActor private final class AssistedDesk {
    let scratch: EditorScratch
    let instance: Instance
    let engineSession: Session
    let session: EditorSession
    let assistant: EditorAssistant
    let scheduler = FakeScheduler()
    var clock: TimeInterval = 100
    var text = ""
    var selection = NSRange(location: 0, length: 0)
    var previews: [PreviewState] = []
    var popupChanges = 0

    init(autoFormat: AutoFormatMode = .never, setup: [String] = []) async throws {
        scratch = try EditorScratch()
        instance = try await scratch.open()
        engineSession = try instance.newSession()
        for statement in setup {
            let outcome = await engineSession.run(statement, onProgress: nil)
            if case .failed(let error) = outcome.status { Issue.record("\(statement): \(error)") }
        }
        session = EditorSession(syntax: scratch.engine.syntax)
        session.autoFormat = autoFormat
        session.formatOnPaste = autoFormat != .never
        let time = Clock()
        assistant = EditorAssistant(session: session, syntax: scratch.engine.syntax, scheduler: scheduler, now: { time.now })
        self.time = time
        assistant.onPreviewChange = { [weak self] in self?.previews.append($0) }
        assistant.onPopupChange = { [weak self] in self?.popupChanges += 1 }
        assistant.attach(session: engineSession, catalog: instance.catalog, completion: instance.completion)
        await assistant.settle()
    }
    final class Clock: @unchecked Sendable { var now: TimeInterval = 100 }
    let time: Clock

    func close() async { await instance.close() }

    private func put(_ edit: TextEdit, origin: EditorSession.Origin) {
        text = edit.applied(to: text)
        selection = edit.selection
        if let more = assistant.edited(replacing: edit.range, with: edit.replacement, selection: selection, origin: origin) {
            text = more.applied(to: text)
            selection = more.selection
            #expect(assistant.edited(replacing: more.range, with: more.replacement, selection: selection, origin: .formatter) == nil)
        }
        // (The control says where the cursor is after every change, as it does when the cursor is moved.)
        _ = assistant.cursorMoved(to: selection)
        #expect(session.text == text)
    }

    func type(_ characters: String) async {
        for character in characters {
            let typed = String(character)
            if let commit = assistant.commit(before: typed, selection: selection) {
                put(commit.edit, origin: .command)
                if commit.skip { continue }
            }
            if typed == "\n", let edit = session.key(.newline, selection: selection) { put(edit, origin: .command); continue }
            if let pair = session.pair(typed: typed, selection: selection) { put(pair, origin: .typed(typed)); continue }
            put(TextEdit(range: selection, replacement: typed, selection: NSRange(location: selection.location + typed.utf16.count, length: 0)), origin: .person)
            await assistant.completion.settle()
        }
        await assistant.settle()
    }

    func paste(_ pasted: String) async {
        put(TextEdit(range: selection, replacement: pasted, selection: NSRange(location: selection.location + pasted.utf16.count, length: 0)), origin: .person)
        await assistant.settle()
    }

    func backspace() async {
        guard selection.location > 0 else { return }
        put(TextEdit(range: NSRange(location: selection.location - 1, length: 1), replacement: "", selection: NSRange(location: selection.location - 1, length: 0)), origin: .person)
        await assistant.settle()
    }

    func move(to location: Int) async {
        selection = NSRange(location: location, length: 0)
        if let edit = assistant.cursorMoved(to: selection) { put(edit, origin: .formatter) }
        await assistant.settle()
    }

    /// A key of the list; false: the key is the text's.
    @discardableResult func key(_ key: EditorAssistant.CompletionKey) -> Bool {
        let answer = assistant.completionKey(key, selection: selection)
        if let edit = answer.edit { put(edit, origin: .command) }
        return answer.handled
    }

    /// The preview's clock runs, and the engine answers.
    func pause(_ seconds: TimeInterval = 0.15) async {
        scheduler.advance(by: seconds)
        await assistant.settle()
        scheduler.advance(by: 1)
        await assistant.settle()
    }

    /// What the window does for Run: run, and tell.
    func run(_ index: Int) async {
        let statement = session.snapshot.statements[index]
        assistant.isRunInFlight = true
        let outcome = await engineSession.run(statement.text, onProgress: nil)
        var succeeded = true
        if case .failed = outcome.status { succeeded = false }
        assistant.noteExecuted([statement], succeeded: succeeded)
        assistant.isRunInFlight = false
        await pause()
    }

    var labels: [String] { assistant.completion.items.map(\.suggestion.label) }
}

@MainActor @Suite struct EditorAssistantTests {
    @Test func theListFollowsTheTypingAndTabTakesARow() async throws {
        let desk = try await AssistedDesk(setup: ["CREATE TABLE ships (name VARCHAR, tonnage INTEGER)", "CREATE TABLE shops (city VARCHAR)"])
        await desk.type("FROM sh")
        #expect(desk.assistant.completion.isVisible)
        #expect(desk.labels.contains("ships") && desk.labels.contains("shops"))
        // Return is a new line for somebody who has not looked at the list...
        #expect(desk.assistant.completion.items.first?.replaceStart == 5)
        await desk.type("i")
        #expect(desk.labels.first == "ships")
        // ... and Tab takes the row.
        #expect(desk.key(.accept))
        #expect(desk.text.hasPrefix("FROM ships"))
        #expect(!desk.assistant.completion.isVisible)
        // The columns behind an alias come from the catalog.
        await desk.type(" s SELECT s.")
        #expect(desk.labels == ["name", "tonnage"])
        #expect(desk.assistant.completion.items.first?.suggestion.detail == "VARCHAR · ships")
        // Down chooses; a comma takes the chosen row and is typed behind it.
        #expect(desk.key(.down))
        #expect(desk.assistant.completion.selectedIndex == 1)
        await desk.type(",")
        #expect(desk.text.hasSuffix("SELECT s.tonnage,"))
        await desk.close()
    }

    @Test func returnEscapeAndTheCursorCloseTheList() async throws {
        let desk = try await AssistedDesk(setup: ["CREATE TABLE ships (name VARCHAR)"])
        await desk.type("FROM s")
        #expect(desk.assistant.completion.isVisible)
        // The list that `s` opened does not take the key that ends the line.
        #expect(!desk.key(.acceptWithReturn))
        #expect(!desk.assistant.completion.isVisible)
        await desk.type("hi")
        #expect(desk.assistant.completion.isVisible)
        // Typed on after it opened: now Return takes the row.
        #expect(desk.key(.acceptWithReturn))
        #expect(desk.text.hasPrefix("FROM ships"))
        // Esc closes it for the word; Ctrl+Space brings it back.
        await desk.type(" WHERE na")
        #expect(desk.assistant.completion.isVisible)
        #expect(desk.key(.dismiss))
        await desk.type("m")
        #expect(!desk.assistant.completion.isVisible)
        desk.assistant.toggleCompletion(at: desk.selection)
        await desk.assistant.settle()
        #expect(desk.assistant.completion.isVisible && desk.labels.contains("name"))
        // The cursor goes elsewhere: the list goes.
        await desk.move(to: 2)
        #expect(!desk.assistant.completion.isVisible)
        // Without a list the keys are the text's.
        #expect(!desk.key(.down) && !desk.key(.accept) && !desk.key(.dismiss))
        await desk.close()
    }

    @Test func theListStaysWhileTheEditorFormatsWhatIsTyped() async throws {
        let desk = try await AssistedDesk(autoFormat: .asYouType, setup: ["CREATE TABLE ships (name VARCHAR)"])
        await desk.type("select name from sh")
        // (The formatter wrote the keywords in capitals, as an edit of its own after the space.)
        #expect(desk.text == "SELECT name\nFROM sh")
        #expect(desk.assistant.completion.isVisible && desk.labels.contains("ships"))
        #expect(desk.key(.accept))
        #expect(desk.text.hasPrefix("SELECT name\nFROM ships"))
        await desk.close()
    }

    @Test func theSignatureFollowsTheArgumentThatIsWritten() async throws {
        let desk = try await AssistedDesk()
        await desk.type("SELECT substr(")
        #expect(desk.text == "SELECT substr()")
        let first = try #require(desk.assistant.signature)
        #expect(first.name == "substr" && first.anchor == 7 && first.text.hasPrefix("substr("))
        #expect(first.parameter?.contains("VARCHAR") == true)
        await desk.type("'duck', ")
        let second = try #require(desk.assistant.signature)
        #expect(second.parameter?.contains("BIGINT") == true && second.parameter != first.parameter)
        // Several ways of calling: the next one, and around.
        if second.ways > 1 {
            #expect(second.counter == "\(second.way + 1) of \(second.ways)")
            #expect(desk.assistant.cycleSignature(forward: true))
            #expect(desk.assistant.signature?.way == (second.way + 1) % second.ways)
        } else {
            #expect(!desk.assistant.cycleSignature(forward: true))
        }
        // Esc takes it away; outside the call there is none.
        #expect(desk.assistant.cancel())
        #expect(desk.assistant.signature == nil && !desk.assistant.cancel())
        await desk.move(to: 3)
        #expect(desk.assistant.signature == nil)
        desk.assistant.showsSignatureHelp = false
        await desk.move(to: 14)
        #expect(desk.assistant.signature == nil)
        await desk.close()
    }

    @Test func aNameSaysWhatItIs() async throws {
        let desk = try await AssistedDesk(setup: ["CREATE TABLE ships (name VARCHAR, tonnage INTEGER)", "COMMENT ON TABLE ships IS 'Everything afloat.'"])
        await desk.paste("SELECT upper(name) FROM ships")
        // The pointer rested on the table: not while somebody types.
        let table = (desk.text as NSString).range(of: "ships").location + 2
        #expect(desk.assistant.documentationSubject(at: table) == NSRange(location: table - 2, length: 5))
        #expect(!desk.assistant.showDocumentation(at: table, asked: false))
        desk.time.now += 2
        #expect(desk.assistant.showDocumentation(at: table, asked: false))
        #expect(desk.assistant.documentation?.signature?.contains("ships") == true && desk.assistant.documentation?.text?.hasPrefix("Everything afloat.") == true)
        desk.assistant.hideDocumentation()
        #expect(desk.assistant.documentation == nil)
        // A function, asked for with a key: every way of calling it.
        #expect(desk.assistant.showDocumentation(at: 9, asked: true))
        await desk.assistant.settle()
        let card = try #require(desk.assistant.documentation)
        #expect(card.name == "upper" && card.range == 7..<12 && card.signature?.contains("upper(") == true)
        // Typing takes the card away.
        await desk.type(" ")
        #expect(desk.assistant.documentation == nil)
        // Nothing to say about a keyword.
        #expect(desk.assistant.documentationSubject(at: 2) == nil && !desk.assistant.showDocumentation(at: 2, asked: true))
        await desk.close()
    }

    @Test func thePreviewShowsWhatIsWrongWhileItIsWrittenAndItsFix() async throws {
        let desk = try await AssistedDesk(setup: ["CREATE TABLE ships (name VARCHAR, tonnage INTEGER)"])
        await desk.paste("SELECT name FROM ships")
        await desk.pause()
        guard case .result(let handle, _, _)? = desk.previews.last else { Issue.record("\(desk.previews)"); return }
        #expect(handle.columns.map(\.name) == ["name"])
        #expect(desk.session.liveError == nil)
        // A name that is not there: marked where it is, with DuckDB's words.
        await desk.move(to: 11)
        for _ in 0..<4 { await desk.backspace() }
        await desk.type("nme")
        desk.key(.dismiss)
        await desk.pause(1)
        let mark = try #require(desk.session.liveError)
        #expect((desk.text as NSString).substring(with: mark.range) == "nme")
        #expect(mark.message.contains("nme"))
        #expect(desk.session.view(of: NSRange(location: 0, length: desk.session.length), selection: desk.selection).liveError == mark)
        // While the list is open the mark is not drawn.
        desk.assistant.toggleCompletion(at: desk.selection)
        await desk.assistant.settle()
        if desk.assistant.completion.isVisible {
            #expect(desk.session.view(of: NSRange(location: 0, length: desk.session.length), selection: desk.selection).liveError == nil)
            desk.key(.dismiss)
        }
        #expect(desk.session.view(of: NSRange(location: 0, length: desk.session.length), selection: desk.selection).liveError != nil)
        // DuckDB proposes the name: Apply Fix writes it.
        let fix = try #require(desk.session.errorFix(at: desk.selection.location))
        #expect(fix.title.contains("name"))
        desk.text = fix.edit.applied(to: desk.text)
        desk.selection = fix.edit.selection
        _ = desk.assistant.edited(replacing: fix.edit.range, with: fix.edit.replacement, selection: desk.selection, origin: .command)
        #expect(desk.text == "SELECT name FROM ships")
        #expect(desk.session.liveError == nil)
        await desk.pause()
        guard case .result? = desk.previews.last else { Issue.record("\(desk.previews)"); return }
        await desk.close()
    }

    /// A part of a statement is previewed alone: a step in towards the cursor and out again, a crumb, a click
    /// with the key held, Esc. What is chosen stays while the cursor moves and while its statement is edited, and
    /// is given up by an edit outside it.
    @Test func aPartOfAStatementIsPreviewedAlone() async throws {
        let desk = try await AssistedDesk(setup: ["CREATE TABLE ships (name VARCHAR, tonnage INTEGER)", "INSERT INTO ships VALUES ('Batavia', 650), ('Halve Maen', 80)"])
        var targets: [PreviewTargetInfo?] = []
        desk.assistant.onTargetChange = { targets.append($0) }
        func columns() -> [String]? { if case .result(let handle, _, _)? = desk.previews.last { return handle.columns.map(\.name) } else { return nil } }
        func titles() -> [String] { desk.assistant.crumbs.map(\.title) }
        let text = "WITH heavy AS (SELECT name FROM ships WHERE tonnage > 100) SELECT count(*) AS n FROM heavy;\nSELECT 42 AS answer;"
        await desk.paste(text)
        // The cursor in the CTE: the whole statement is previewed, the crumbs name it and the part the cursor is in.
        await desk.move(to: 20)
        await desk.pause()
        #expect(columns() == ["n"] && titles() == ["whole query", "heavy"] && desk.assistant.hasPreviewParts)
        #expect(desk.assistant.liveQuery.target?.isWholeStatement == true && desk.assistant.targetedPart == nil)
        // One step in: the CTE alone. Its rows are the preview, and it is the part that is marked.
        #expect(desk.assistant.narrowPreview(inwards: true))
        await desk.pause()
        #expect(columns() == ["name"] && desk.assistant.liveQuery.target?.kind == .cte && desk.assistant.liveQuery.target?.name == "heavy")
        #expect(desk.assistant.targetedPart == NSRange(location: 15, length: 42) && targets.last??.title == "heavy")
        // (There is nothing further in; the cursor is free, and typing inside the statement keeps the part.)
        #expect(!desk.assistant.narrowPreview(inwards: true))
        await desk.move(to: 75)
        await desk.pause()
        #expect(columns() == ["name"] && titles() == ["whole query", "heavy"])
        await desk.move(to: 26)
        await desk.type(", tonnage")
        await desk.pause()
        #expect(columns() == ["name", "tonnage"] && desk.assistant.liveQuery.target?.kind == .cte)
        // One step out, and in again by the crumb.
        await desk.move(to: 20)
        #expect(desk.assistant.narrowPreview(inwards: false))
        await desk.pause()
        #expect(columns() == ["n"] && desk.assistant.targetedPart == nil && !desk.assistant.narrowPreview(inwards: false))
        desk.assistant.chooseCrumb(1)
        await desk.pause()
        #expect(columns() == ["name", "tonnage"])
        // Esc: the whole statement under the cursor again.
        #expect(desk.assistant.cancel() && !desk.assistant.targeting.isNarrowed)
        await desk.pause()
        #expect(columns() == ["n"] && !desk.assistant.cancel())
        // A click with the key held, in the CTE's body, from another statement: chosen, wherever the cursor is.
        // On an item of the select list it is that item; elsewhere the innermost part.
        await desk.move(to: desk.text.utf16.count - 11)
        await desk.pause()
        #expect(columns() == ["answer"] && titles() == ["whole query"])
        #expect(desk.assistant.choosePreview(at: 30))
        await desk.pause()
        #expect(columns() == ["tonnage"] && desk.assistant.liveQuery.target?.kind == .expression)
        #expect(desk.assistant.choosePreview(at: 37))
        await desk.pause()
        #expect(columns() == ["name", "tonnage"] && titles() == ["whole query", "heavy"])
        // An edit outside its statement gives it up: the preview follows what is typed.
        await desk.type("1")
        await desk.pause()
        #expect(columns() == ["answer"] && !desk.assistant.targeting.isNarrowed)
        // What was the target is chosen again (a tab that comes back).
        let kept = PreviewTargetInfo(kind: .cte, name: "heavy", range: NSRange(location: 15, length: 51), statementIndex: 0)
        #expect(desk.assistant.selectPreviewTarget(kept))
        await desk.pause()
        #expect(columns() == ["name", "tonnage"] && desk.assistant.targetedPart?.location == 15)
        await desk.close()
    }

    /// What is said about statements that arrived in one piece is over once one of them was run.
    @Test func theNoteOfAPasteEndsWithARun() async throws {
        let desk = try await AssistedDesk()
        await desk.paste("CREATE TABLE boats AS SELECT 'Aurora' AS name;\nCREATE TABLE ships AS SELECT 1 AS n")
        #expect(desk.assistant.note == "2 statements have not been run yet. ⇧⌘↩ runs all")
        await desk.run(0)
        #expect(desk.assistant.note?.contains("not been run yet. ⇧⌘↩") != true)
        await desk.close()
    }

    @Test func aStatementThatWaitsForOthersMarksThem() async throws {
        let desk = try await AssistedDesk()
        await desk.paste("CREATE TABLE boats AS SELECT 'Aurora' AS name;\nFROM boats")
        #expect(desk.assistant.note == "1 statement has not been run yet. ⇧⌘↩ runs all")
        await desk.pause(1)
        // DuckDB says the table does not exist; the editor says what it waits for, and marks it.
        #expect(desk.assistant.note?.hasPrefix("Depends on a statement above that has not been run yet") == true || desk.assistant.note?.hasPrefix("Depends on statements above") == true)
        #expect(desk.session.liveError == nil)
        let whole = NSRange(location: 0, length: desk.session.length)
        var marks = desk.session.view(of: whole, selection: desk.selection).marks
        #expect(marks == [EditorSession.RunMark(location: 0, isDone: false, isNeeded: true)])
        #expect(desk.assistant.pendingRun?.title == "Run statements above")
        #expect(desk.assistant.pendingRun?.statements.map(\.index) == [0])
        // It is run: the mark is done, nothing waits, and the query is previewed.
        await desk.run(0)
        marks = desk.session.view(of: whole, selection: desk.selection).marks
        #expect(marks == [EditorSession.RunMark(location: 0, isDone: true, isNeeded: false)])
        #expect(desk.assistant.pendingRun == nil)
        guard case .result(let handle, _, _)? = desk.previews.last else { Issue.record("\(desk.previews)"); return }
        #expect(handle.columns.map(\.name) == ["name"])
        await desk.close()
    }
}

/// The cursor's ways through the text, renaming, and what a dropped file writes: the session alone.
@Suite struct EditorSessionNavigationTests {
    private func session(_ text: String) -> EditorSession { EditorSession(text: text, syntax: editorSyntax) }

    /// A closing bracket typed where the partner stands that the editor brought steps over it, also when the
    /// text came a character at a time (as a text box tells it).
    @Test func aBracketThatWasBroughtIsSteppedOver() {
        let session = EditorSession(syntax: editorSyntax)
        session.autoFormat = .never
        var length = 0
        for character in "SELECT (" {
            _ = session.edited(replacing: NSRange(location: length, length: 0), with: String(character), selection: NSRange(location: length + 1, length: 0), origin: .person)
            length += 1
        }
        _ = session.edited(replacing: NSRange(location: 8, length: 0), with: ")", selection: NSRange(location: 8, length: 0), origin: .typed("("))
        _ = session.edited(replacing: NSRange(location: 8, length: 0), with: "1", selection: NSRange(location: 9, length: 0), origin: .person)
        #expect(session.text == "SELECT (1)")
        let step = session.pair(typed: ")", selection: NSRange(location: 9, length: 0))
        #expect(step?.replacement == "" && step?.selection.location == 10)
    }

    @Test func aBracketLeadsToItsPartner() {
        let session = session("SELECT sum(a + (b * 2)) FROM t")
        // Before the opening one: behind the closing one, and back.
        #expect(session.matchingBracket(from: 10) == 23)
        #expect(session.matchingBracket(from: 23) == 10)
        #expect(session.matchingBracket(from: 15) == 22)
        #expect(session.matchingBracket(from: 3) == nil)
    }

    @Test func theSelectionGrowsByStructureAndShrinksBack() {
        let session = session("SELECT sum(a + (b * 2)) FROM t; SELECT 2")
        var selection = NSRange(location: 17, length: 0)
        var steps: [String] = []
        while let wider = session.expandSelection(selection) {
            selection = wider
            steps.append((session.text as NSString).substring(with: wider))
        }
        #expect(steps == ["b", "b * 2", "(b * 2)", "a + (b * 2)", "(a + (b * 2))", "SELECT sum(a + (b * 2)) FROM t", "SELECT sum(a + (b * 2)) FROM t; SELECT 2"])
        // Back, step by step, to the cursor.
        var back: [String] = []
        while let narrower = session.shrinkSelection(selection) {
            selection = narrower
            back.append((session.text as NSString).substring(with: narrower))
        }
        #expect(back == Array(steps.dropLast().reversed()) + [""])
        // A selection made otherwise is not shrunk.
        #expect(session.shrinkSelection(NSRange(location: 0, length: 6)) == nil)
    }

    @Test func aNameOfTheStatementIsRenamedAndFound() {
        let session = session("WITH big AS (SELECT 1 AS n) SELECT b.n FROM big b")
        let use = (session.text as NSString).range(of: "FROM big").location + 6
        #expect(session.renamableName(at: use) == "big")
        #expect(session.definition(at: use) == NSRange(location: 5, length: 3))
        let edit = session.rename(at: use, to: "large")
        #expect(edit?.applied(to: session.text) == "WITH large AS (SELECT 1 AS n) SELECT b.n FROM large b")
        // A table of the database is not the statement's to rename.
        #expect(session.renamableName(at: 2) == nil && session.definition(at: 2) == nil && session.rename(at: 2, to: "x") == nil)
    }

    @Test func aDroppedFileIsWrittenAsTheMacWritesIt() {
        #expect(session("").drop(files: ["C:/data/ships.parquet"], at: 0).replacement == "FROM 'C:/data/ships.parquet'")
        let from = session("SELECT * FROM ")
        #expect(from.drop(files: ["C:/data/it's.csv"], at: 14).applied(to: from.text) == "SELECT * FROM 'C:/data/it''s.csv'")
        let string = session("FROM ''")
        #expect(string.drop(files: ["C:/a.csv"], at: 6).applied(to: string.text) == "FROM 'C:/a.csv'")
        #expect(session("").drop(files: ["C:/a.csv", "C:/b.csv"], at: 0).replacement == "FROM read_csv(['C:/a.csv', 'C:/b.csv'])")
    }
}
