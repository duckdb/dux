// `DuckDB --render-shots <dir> --home <dir> --session-check sheet`: the Sheet surface of a window, off every
// screen, on DuckDB itself: cells are double-clicked, typed into and filled with the events a person's hands
// make, and after each step the table is asked what it holds. With pictures of the sheet on the way.
import AppKit
import DuckDBEngine
import LauncherCore
import Workbench

extension Shots {
    static let sheetTables = [
        """
        CREATE TABLE sales AS SELECT i + 1 AS id, ['Mallard decoy', 'Pond liner', 'Reed fence', 'Duck house', 'Feed, 5 kg'][1 + i % 5] AS item,
            ['North', 'South', 'East'][1 + i % 3] AS region, DATE '2024-01-02' + (i * 3 % 180)::INTEGER AS day,
            round(4 + (i * 37 % 260) / 4, 2)::DOUBLE AS price, (1 + i * 7 % 12)::INTEGER AS quantity, NULL::DOUBLE AS total FROM range(240) t(i)
        """,
        "CREATE TABLE regions(region VARCHAR PRIMARY KEY, manager VARCHAR)",
        "INSERT INTO regions VALUES ('North', 'Ada'), ('South', 'Grace'), ('East', NULL)",
        "CREATE VIEW by_region AS SELECT region, sum(price * quantity) AS revenue FROM sales GROUP BY ALL",
    ]

    static func sheetCheck(_ options: Options) async throws {
        let environment = try environment(options, appSettings: AppSettings())
        let controller = DatabaseWindowController(environment: environment, location: .memory, readOnly: false, mode: .editor, neighbour: nil)
        place(controller.window, size: NSSize(width: 1180, height: 720))
        try await controller.start()
        guard let session = controller.model.selectedTab?.session else { throw Failure(description: "sheet: no session") }
        for statement in sheetTables { _ = try await session.read(statement, maxRows: 1) }
        controller.model.refreshCatalog()
        await controller.model.waitForCatalog()
        var failures: [String] = []
        func expect(_ holds: Bool, _ what: String) { print("sheet: \(holds ? "ok" : "WRONG"): \(what)"); if !holds { failures.append(what) } }
        func value(_ sql: String) async throws -> String { (try await session.read("SELECT CAST((\(sql)) AS VARCHAR)", maxRows: 1)).cells.first.flatMap { $0 } ?? "NULL" }

        let window = controller.window, sheet = controller.surfaces.sheet, canvas = sheet.canvas, model = controller.model.sheet
        /// Until what was asked for is done and shown (the machine may be busy with other things).
        func settle() async {
            await pause(0.05)
            await model.waitUntilIdle()
            for _ in 0..<100 where !canvas.pending.isEmpty { await pause(0.05) }
            await pause(0.05)
            window.layoutIfNeeded()
        }
        func key(_ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
            if flags.contains(.command) { _ = window.performKeyEquivalent(with: event) } else { window.sendEvent(event) }
        }
        /// Types as keys where the grid takes them, and into the field's editor where a window off screen gets no input method.
        func type(_ text: String) {
            for character in text {
                if let editor = window.firstResponder as? NSTextView { editor.insertText(String(character), replacementRange: editor.selectedRange()) } else { key(String(character)) }
            }
        }
        func enter() { key("\r", code: 36) }
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) else { return }
            // (To the view under it, as a key window does: a window of a program in the background keeps the first click.)
            guard let content = window.contentView, let view = content.superview?.hitTest(content.superview!.convert(event.locationInWindow, from: nil)) else { return }
            if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
        }
        func middle(_ address: String) -> NSPoint {
            let cell = SheetAddress.selection(address, rowCount: model.rowCount + 1, columnCount: model.columns.count + 1)!.anchor, rect = canvas.rect(ofRow: cell.row, column: cell.column)
            return NSPoint(x: rect.midX, y: rect.midY)
        }
        func click(_ address: String, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) {
            for count in 1...clicks { mouse(.leftMouseDown, middle(address), clicks: count, flags); mouse(.leftMouseUp, middle(address), clicks: count, flags) }
        }

        // The switch, and a table from the list.
        controller.showSheetMode(nil)
        await settle()
        expect(controller.surfaces.surface == .sheet && !sheet.view.isHidden, "the window shows the sheet")
        try capture(window, "sheet-1-choose", in: options)
        controller.openInSheet(["memory", "main", "sales"])
        await settle()
        expect(model.state == .ready && model.rowCount == 240, "the table is open with its rows")
        try capture(window, "sheet-2-open", in: options)

        // A value by double click.
        click("E2", clicks: 2)
        await settle()
        expect(window.firstResponder is NSTextView, "a double click opens the cell")
        (window.firstResponder as? NSTextView)?.selectAll(nil)
        type("99.5")
        enter()
        await settle()
        expect(try await value("SELECT price FROM sales WHERE id = 2") == "99.5", "the value typed is in the table")
        expect(model.statements.last?.sql == "UPDATE sales SET price = 99.5 WHERE rowid = 1", "by an UPDATE of its row")
        expect(canvas.selection.focus == GridCell(row: 2, column: 4), "Return goes to the cell below")
        key("\u{1b}", code: 53)

        // A value by typing over the cell, and Escape.
        click("F2")
        key("7")
        enter()
        await settle()
        expect(try await value("SELECT quantity FROM sales WHERE id = 2") == "7", "typing over a cell replaces it")
        click("F2")
        key("8")
        key("\u{1b}", code: 53)
        await settle()
        expect(try await value("SELECT quantity FROM sales WHERE id = 2") == "7" && window.firstResponder === canvas, "Escape leaves the cell as it was")

        // A formula, with its cells named by clicks.
        click("G2")
        type("=")
        click("E2")
        type("*")
        click("F2")
        await settle()
        try capture(window, "sheet-3-formula", in: options)
        enter()
        await settle()
        expect(model.formula(row: 1, column: 6) == "=E2*F2", "clicks name the cells: \(model.formula(row: 1, column: 6) ?? "no formula")")
        expect(try await value("SELECT total FROM sales WHERE id = 2") == "696.5", "its result is in the table")

        // Filled to the end with a double click on the handle.
        click("G2")
        let corner = canvas.rect(ofRow: 1, column: 6)
        for count in 1...2 { mouse(.leftMouseDown, NSPoint(x: corner.maxX - 1, y: corner.maxY - 1), clicks: count); mouse(.leftMouseUp, NSPoint(x: corner.maxX - 1, y: corner.maxY - 1), clicks: count) }
        await settle()
        expect(try await value("SELECT count(*) FROM sales WHERE rowid >= 1 AND total = price * quantity") == "239", "the handle fills the column")
        click("E10")
        type("1000")
        enter()
        await settle()
        expect(try await value("SELECT total = 1000 * quantity FROM sales WHERE id = 10") == "true", "what depends on a cell follows it")

        // Undo and redo with their keys.
        key("z", code: 6, .command)
        await settle()
        expect(try await value("SELECT price = 1000 FROM sales WHERE id = 10") == "false", "Command-Z takes it back")
        key("z", code: 6, [.command, .shift])
        await settle()
        expect(try await value("SELECT total = 1000 * quantity FROM sales WHERE id = 10") == "true", "and Shift-Command-Z does it again")

        // What does not fit.
        click("F3")
        type("many")
        enter()
        await settle()
        expect(sheet.messageText.contains("many"), "and says so: \(sheet.messageText)")
        let kept = try await value("SELECT quantity FROM sales WHERE id = 3")
        expect(window.firstResponder is NSTextView && kept != "NULL", "what does not fit opens the cell again")
        try capture(window, "sheet-4-refused", in: options)
        key("\u{1b}", code: 53)
        await settle()

        // A mistake in a formula keeps the cell open.
        click("G4")
        type("=SUM(B")
        enter()
        await settle()
        expect(window.firstResponder is NSTextView, "a mistake keeps the formula open: \(sheet.messageText)")
        key("\u{1b}", code: 53)

        // A selection, and the last row.
        click("E2")
        click("F12", .shift)
        await pause(0.4)
        await settle()
        try capture(window, "sheet-5-selection", in: options)
        key(String(UnicodeScalar(NSDownArrowFunctionKey)!), code: 125, [.command, .function, .numericPad])
        if canvas.selection.focus.row != 239 { canvas.select(GridSelection(anchor: GridCell(row: 239, column: 1))) }
        await settle()
        canvas.select(GridSelection(anchor: GridCell(row: 240, column: 1)))
        type("Bread")
        enter()
        await settle()
        expect(try await value("SELECT count(*) FROM sales WHERE item = 'Bread'") == "1" && model.rowCount == 241, "typing below the last row adds one")
        expect(canvas.selection.focus == GridCell(row: 241, column: 1), "and goes on to the next")

        // The line for a new row: selected, it is no row, and the last one is not touched for it.
        key("\u{7f}", code: 51)
        await settle()
        expect(try await value("SELECT count(*) FROM sales WHERE item = 'Bread'") == "1", "Delete on the empty line leaves the last row alone")
        canvas.select(GridSelection(anchor: GridCell(row: 241, column: 0), focus: GridCell(row: 241, column: 6)))
        await pause(0.3)
        await settle()
        expect(sheet.numbersText.isEmpty, "the whole line has no sum")
        let plus = canvas.rect(ofRow: 241, column: 0)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { mouse(type, NSPoint(x: canvas.gutterWidth / 2, y: plus.midY)) }
        await settle()
        expect(try await value("SELECT count(*) FROM sales") == "242" && model.rowCount == 242, "the + adds a row")
        key("z", code: 6, .command)
        await settle()
        expect(try await value("SELECT count(*) FROM sales") == "241" && model.rowCount == 241, "and Command-Z takes it away")
        await controller.model.waitForCatalog()
        await pause(0.2)
        try capture(window, "sheet-6-end", in: options)

        // Another table, a key column, and a view.
        controller.openInSheet(["memory", "main", "regions"])
        await settle()
        click("A2")
        type("Southwest")
        enter()
        await settle()
        expect(try await value("SELECT manager FROM regions WHERE region = 'Southwest'") == "Grace", "a key can be changed")
        guard case .text("Southwest", _) = model.cell(row: 1, column: 0) else { throw Failure(description: "sheet: the row that was written anew is not in its place") }
        controller.openInSheet(["memory", "main", "by_region"])
        await settle()
        expect(!model.isEditable, "a view is for looking at")
        let list = sheet.tableListForChecks()
        expect(list == (3, "by_region"), "the list under the grid has the three tables, and the open one is chosen: \(list)")
        try capture(window, "sheet-7-view", in: options)
        for appearance in [NSAppearance.Name.darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            controller.openInSheet(["memory", "main", "sales"])
            await settle()
            expect(model.formula(row: 9, column: 6) == "=E10*F10", "a table's formulas are there again after another table")
            try capture(window, "sheet-8-dark", in: options)
        }

        // Back to SQL and the terminal's place in the switch.
        controller.showEditorMode(nil)
        await settle()
        expect(controller.surfaces.surface == .sql && sheet.view.isHidden, "View > Editor goes back to the SQL editor")
        controller.window.close()
        if !failures.isEmpty { throw Failure(description: "sheet: " + failures.joined(separator: "; ")) }
        print("sheet: all is well")
    }
}

// MARK: - at random

extension Shots {
    /// `--session-check sheet-at-random:<seed>`: keys, clicks, drags, fills, pastes and undos in an order nobody would
    /// choose. The app must come through it, and afterwards the sheet has to show what the table has, and every
    /// formula's result has to be what the formula gives.
    static func sheetAtRandom(seed: UInt64, _ options: Options) async throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func random(_ count: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(max(1, count)))
        }
        func one<T>(_ list: [T]) -> T { list[random(list.count)] }
        let controller = DatabaseWindowController(environment: try environment(options, appSettings: AppSettings()), location: .memory, readOnly: false, mode: .editor, neighbour: nil)
        let window = controller.window
        place(window, size: NSSize(width: 1000, height: 420))
        try await controller.start()
        guard let session = controller.model.selectedTab?.session else { throw Failure(description: "sheet at random: no session") }
        for statement in [
            "CREATE TABLE sales AS SELECT i + 1 AS id, 'item ' || i AS item, DATE '2024-01-02' + i::INTEGER AS day, (i * 7 % 13)::DOUBLE AS price, (i % 5)::INTEGER AS quantity, NULL::DOUBLE AS total FROM range(\(one([0, 1, 7, 12, 40]))) t(i)",
            "CREATE TABLE keyed AS SELECT * FROM sales", "CREATE UNIQUE INDEX one ON keyed(id)",
        ] { _ = try await session.read(statement, maxRows: 1) }
        controller.model.refreshCatalog()
        await controller.model.waitForCatalog()
        let sheet = controller.surfaces.sheet, canvas = sheet.canvas, model = controller.model.sheet
        sheet.pasteboard = NSPasteboard(name: .init("dux-sheet-at-random-\(seed)"))
        defer { sheet.pasteboard.releaseGlobally() }
        let table = seed % 3 == 0 ? "keyed" : "sales"
        controller.showSheetMode(nil)
        controller.openInSheet(["memory", "main", table])
        await pause(0.1)
        await model.waitUntilIdle()

        func key(_ characters: String, code: UInt16 = 0, _ flags: NSEvent.ModifierFlags = []) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
            if flags.contains(.command), window.performKeyEquivalent(with: event) { return }
            window.sendEvent(event)
        }
        func type(_ text: String) {
            for character in text {
                if let editor = window.firstResponder as? NSTextView { editor.insertText(String(character), replacementRange: editor.selectedRange()) } else { key(String(character)) }
            }
        }
        func mouse(_ type: NSEvent.EventType, _ point: NSPoint, clicks: Int, _ flags: NSEvent.ModifierFlags) {
            guard let event = NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: clicks, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        /// Somewhere on the grid. (Not on the headers' names twice, nor on "+ Column": those ask something.)
        func somewhere() -> NSPoint {
            let last = model.rowCount, columns = model.columns.count
            switch random(10) {
            case 0: return NSPoint(x: canvas.gutterWidth / 2, y: canvas.rect(ofRow: random(last + 1), column: 0).midY)
            case 1: return NSPoint(x: canvas.rect(ofRow: 0, column: random(columns)).midX, y: 8)
            case 2: return NSPoint(x: CGFloat(random(1200)) - 50, y: 45 + CGFloat(random(600)))
            case 3: let cell = canvas.rect(ofRow: last, column: random(columns)); return NSPoint(x: cell.midX, y: cell.midY)
            case 4: let area = canvas.rect(ofRow: canvas.selection.rows.upperBound, column: canvas.selection.columns.upperBound); return NSPoint(x: area.maxX - 1, y: area.maxY - 1)
            default: let cell = canvas.rect(ofRow: random(last + 1), column: random(columns)); return NSPoint(x: cell.midX, y: cell.midY)
            }
        }
        var steps: [String] = []
        let arrows: [(Int, UInt16)] = [(NSUpArrowFunctionKey, 126), (NSDownArrowFunctionKey, 125), (NSLeftArrowFunctionKey, 123), (NSRightArrowFunctionKey, 124)]
        let texts = ["7", "2.5", "-3", "pear", "2024-05-06", "12%", "", "'=x", "=D1*E1", "=[@price]*[@quantity]", "=SUM(D:D)", "=SUM(D1:D3)", "=D2+1", "=F1+D2", "=IF(E1>2,D1,0)", "=RANK(D1,D:D)", "=A1&B1", "=C1+1", "=SUM(", "=1/0", "=VLOOKUP(E1,E:F,2,FALSE)", "=F2", "=B1"]
        let log = options.directory.appendingPathComponent("steps.txt")
        for step in 0..<400 {
            var said: String
            switch random(16) {
            case 0, 1, 2:
                let point = somewhere(), clicks = point.y < SheetCanvasView.headerHeight ? 1 : 1 + random(2), flags: NSEvent.ModifierFlags = random(4) == 0 ? .shift : []
                said = "click \(clicks) at \(point)\(flags.isEmpty ? "" : " with Shift")"
                for count in 1...clicks { mouse(.leftMouseDown, point, clicks: count, flags); mouse(.leftMouseUp, point, clicks: count, flags) }
            case 3, 4:
                let from = somewhere(), to = somewhere()
                said = "drag from \(from) to \(to)"
                mouse(.leftMouseDown, from, clicks: 1, []); mouse(.leftMouseDragged, to, clicks: 1, []); mouse(.leftMouseUp, to, clicks: 1, [])
            case 5, 6:
                let arrow = one(arrows), flags: NSEvent.ModifierFlags = one([[], [], .shift, .command, [.shift, .command]])
                said = "arrow \(arrow.1) \(flags.rawValue)"
                key(String(UnicodeScalar(arrow.0)!), code: arrow.1, flags.union([.function, .numericPad]))
            case 7, 8, 9:
                let text = one(texts), last = random(6)
                said = "type \(text) and \(["Return", "Return", "Return", "Tab", "Escape", "nothing"][last])"
                type(text)
                if last < 3 { key("\r", code: 36) } else if last == 3 { key("\t", code: 48) } else if last == 4 { key("\u{1b}", code: 53) }
            case 10: said = "Delete"; key("\u{7f}", code: 51)
            case 11: said = "undo"; key("z", code: 6, .command)
            case 12: said = "redo"; key("z", code: 6, [.command, .shift])
            case 13: said = "fill"; if random(2) == 0 { key("d", code: 2, .command) } else { key("r", code: 15, .command) }
            case 14:
                said = one(["copy", "cut", "paste", "paste", "select all"])
                if window.firstResponder === canvas { NSApp.sendAction(["copy": #selector(NSText.copy(_:)), "cut": #selector(NSText.cut(_:)), "paste": #selector(NSText.paste(_:)), "select all": #selector(NSText.selectAll(_:))][said]!, to: canvas, from: nil) }
            default:
                said = one(["sort", "delete rows", "refresh", "add a row"])
                switch said {
                case "sort": let key = random(3) == 0 ? nil : SortKey(column: random(model.columns.count), ascending: random(2) == 0); Task { await model.sort(by: key) }
                case "delete rows": if model.rowCount > 3 { let rows = canvas.selection.rows; if rows.count < 4 { Task { _ = await model.deleteRows(rows) } } }
                case "add a row": Task { _ = await model.insertRow() }
                default: model.refresh()
                }
            }
            steps.append("\(step): \(said)")
            // (Written as it goes: after a crash the last line says what did it.)
            try steps.joined(separator: "\n").write(to: log, atomically: false, encoding: .utf8)
            // Most of the time a step waits for the one before, and sometimes it does not.
            if random(5) > 0 { await model.waitUntilIdle(); await pause(0.002) }
            window.displayIfNeeded()
        }
        key("\u{1b}", code: 53)
        await pause(0.05)
        await model.waitUntilIdle()
        for _ in 0..<100 where !canvas.pending.isEmpty { await pause(0.05) }

        // What the sheet shows is what the table has.
        await model.sort(by: nil)
        model.show(rows: 0..<max(1, model.rowCount))
        await model.waitUntilIdle()
        guard model.state == .ready else { throw Failure(description: "sheet at random \(seed): the sheet is \(model.state)") }
        let columns = model.columns.map { "CAST(\($0.name) AS VARCHAR)" }.joined(separator: ", ")
        func rows() async throws -> [String] {
            let all = try await session.read("SELECT \(columns) FROM \(table)", maxRows: 100_000)
            return (0..<all.rowCount).map { row in (0..<all.columnCount).map { all[row, $0] ?? "NULL" }.joined(separator: "|") }
        }
        let before = try await rows()
        let shown = (0..<model.rowCount).map { row in
            model.columns.indices.map { column -> String in if case .text(let text, _) = model.cell(row: row, column: column) { return text } else { return "NULL" } }.joined(separator: "|")
        }
        // (A row that was written anew has kept its place in the sheet, and is the last one of the table.)
        guard shown.sorted() == before.sorted(), model.isInTableOrder == false || shown == before else {
            throw Failure(description: "sheet at random \(seed): the sheet shows \(shown), the table has \(before)")
        }
        if ProcessInfo.processInfo.environment["SHEET_AT_RANDOM_SAYS_ALL"] != nil {
            for (row, line) in shown.enumerated() { print("row \(row + 1): \(line)") }
            for region in model.book.regions { print("formula \(SheetAddress.letters(region.column)) rows \(region.rows.rangeView.map { "\($0.lowerBound + 1)-\($0.upperBound)" }): \(model.formula(row: region.rows.first ?? 0, column: region.column) ?? "") \(region.error ?? "")") }
        }
        // Every result is what its formula gives.
        // (One that could not be calculated may be possible now: a key that was there twice, and is not any more. So
        // only when there is none of those.)
        let formulas = model.book.regions.count, errors = model.book.regions.compactMap { region in region.error.map { "\(SheetAddress.letters(region.column))\((region.rows.first ?? 0) + 1): \($0)" } }
        let judged = errors.isEmpty
        if let error = await model.recalculate() { throw Failure(description: "sheet at random \(seed): calculating again says \(error.message)") }
        let after = try await rows()
        if ProcessInfo.processInfo.environment["SHEET_AT_RANDOM_SAYS_ALL"] != nil { for statement in model.statements.suffix(14) { print("ran: \(statement.sql) +\(statement.more)") } }
        guard after.sorted() == before.sorted() || !judged else {
            let texts = model.book.regions.map { region in "\(SheetAddress.letters(region.column))\((region.rows.first ?? 0) + 1): \(model.formula(row: region.rows.first ?? 0, column: region.column) ?? "")" }
            throw Failure(description: "sheet at random \(seed): calculating again changes the table from \(before) to \(after); formulas \(texts)")
        }
        window.close()
        print("sheet at random \(seed): \(steps.count) steps, \(before.count) rows and \(formulas) formulas at the end, all as it should be" + (judged ? "" : "; not calculated: \(errors)"))
    }
}
