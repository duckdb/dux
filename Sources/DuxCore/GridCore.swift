// The result grids of the window: for each place a result is shown in (the editor's result, a result of an
// answer, the rows of a table's summary) the grid's side without a view (`Workbench.GridSession`: pages,
// selection, what is folded out, widths), asked by the window for the rows it shows and told what the
// keyboard and the pointer did. The window draws; the rules are the shared ones.
#if os(Windows)
import DuckDBEngine
import Foundation
import Geometry
import WinSDK
import Workbench

/// Text for the clipboard, put there by the core (a copy may be hundreds of megabytes: it does not travel
/// through the window as JSON).
enum Clipboard {
    nonisolated(unsafe) static var put: (String) -> Bool = { text in
        let units = Array(text.utf16) + [0]
        guard OpenClipboard(nil) else { return false }
        defer { CloseClipboard() }
        EmptyClipboard()
        guard let memory = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(units.count * MemoryLayout<UInt16>.size)) else { return false }
        guard let target = GlobalLock(memory) else { GlobalFree(memory); return false }
        units.withUnsafeBytes { target.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        GlobalUnlock(memory)
        // (CF_UNICODETEXT. The clipboard owns the memory from here on.)
        guard SetClipboardData(13, memory) != nil else { GlobalFree(memory); return false }
        return true
    }
}

@MainActor
final class GridCore {
    @MainActor private struct Entry {
        let slot: ResultSlot
        let session: GridSession
        let copy = SelectionCopy()
        var used: Int
        var order = 0
    }

    private unowned let core: Core
    /// The sessions, by the slot they show: a tab that comes back to the front has its grid as it was.
    private var entries: [ObjectIdentifier: Entry] = [:]
    private var targets: [String: ObjectIdentifier] = [:]
    private var clock = 0
    private var dirty: Set<String> = []
    private var widthsChanged: Set<String> = []
    private var inspection: (target: String, inspection: CellInspection)?
    private var mapNumber = 0
    /// What the copy that ended last had to say (too large, failed), by target, until the window has shown it.
    private var copyMessages: [String: [String: String]] = [:]
    /// The maps that are open under rows: their panel's id by target and row of the result.
    private var inlineMaps: [String: [Int: String]] = [:]

    static let metrics: GridMetrics = {
        var metrics = GridMetrics()
        // (Segoe UI at the size of the window's text.)
        metrics.character = 7.6
        metrics.headerCharacter = 8.2
        metrics.padding = 24
        metrics.nestedLead = 20
        metrics.geometryLead = 20 + GeometryCells.sketchWidth + 8
        return metrics
    }()

    init(core: Core) { self.core = core }

    /// The session of what a target shows now; made when the target shows another result.
    func session(_ target: String) -> (slot: ResultSlot, session: GridSession)? {
        guard let slot = core.slot(of: target) else { return nil }
        let id = ObjectIdentifier(slot)
        clock += 1
        if var entry = entries[id], entry.slot === slot {
            entry.used = clock
            if entry.session.handle !== slot.current {
                entry.session.show(slot.current)
                entry.order += 1
            }
            entries[id] = entry
            targets[target] = id
            return (slot, entry.session)
        }
        let session = GridSession(handle: slot.current, metrics: GridCore.metrics)
        session.onChange = { [weak self] _ in self?.dirty.insert(target) }
        session.onWidths = { [weak self] in self?.widthsChanged.insert(target) }
        session.onFailure = { [weak self] why in self?.core.emit(["event": "grid", "target": target, "failure": "The result is no longer available: " + why]) }
        let entry = Entry(slot: slot, session: session, used: clock)
        entry.copy.onChange = { [weak self] in self?.dirty.insert(target) }
        entries[id] = entry
        targets[target] = id
        // (A window has a handful of results in sight; the ones that were not asked about for longest go.)
        if entries.count > 24, let oldest = entries.min(by: { $0.value.used < $1.value.used })?.key, oldest != id {
            entries[oldest] = nil
        }
        return (slot, session)
    }

    private func entry(_ target: String) -> Entry? {
        guard session(target) != nil, let id = targets[target] else { return nil }
        return entries[id]
    }

    /// What changed since the last time is told once.
    func flush() {
        guard !dirty.isEmpty || !widthsChanged.isEmpty else { return }
        let told = dirty.union(widthsChanged), widths = widthsChanged
        dirty = []
        widthsChanged = []
        for target in told { core.emit(["event": "grid", "target": target, "widths": widths.contains(target)]) }
    }

    // MARK: describing

    private func key(_ slot: ResultSlot) -> String { String(UInt(bitPattern: ObjectIdentifier(slot).hashValue), radix: 36) }

    /// The grid of a target: its columns with their widths, the selection, what the status line says.
    func state(_ target: String) -> [String: Any] {
        guard let entry = entry(target) else { return ["gone": true] }
        let slot = entry.slot, session = entry.session
        let columns: [[String: Any]] = session.columns.enumerated().map { index, column in
            let indicator = slot.sort.indicator(for: index)
            var described: [String: Any] = ["name": column.name, "type": column.shortTypeName, "fullType": column.typeName, "right": column.alignment == .trailing,
                                            "sort": indicator == .ascending ? "ascending" : indicator == .descending ? "descending" : "", "width": session.widths[index]]
            if session.geometry.isGeometry(column: index) { described["geometry"] = true }
            if column.typeClass == .nested { described["nested"] = true }
            return described
        }
        var state: [String: Any] = ["key": key(slot), "order": entry.order, "revision": session.revision, "rowCount": session.rowCount, "columns": columns,
                                    "gutter": Double(GridGutter.width(rowCount: session.rowCount)) + 14, "summary": session.selectionSummary,
                                    "hasGeometry": !session.geometry.columns.isEmpty, "onMap": !session.selectedGeometryColumns.isEmpty,
                                    "oneColumn": session.selection.map { $0.columns.count == 1 } ?? false]
        if let selection = session.selection {
            var described: [String: Any] = ["ar": selection.anchor.row, "ac": selection.anchor.column, "fr": selection.focus.row, "fc": selection.focus.column]
            if let child = session.focusedChild { described["child"] = child }
            state["selection"] = described
        }
        if entry.copy.isRunning { state["copy"] = ["text": entry.copy.progressText, "fraction": entry.copy.fraction] as [String: Any] }
        if let message = copyMessages[target] { state["copyMessage"] = message }
        if let notice = slot.sortNotice { state["notice"] = notice }
        return state
    }

    private func rows(_ target: String, first: Int, count: Int, columns: Range<Int>) -> [String: Any] {
        guard let (_, session) = session(target) else { return ["gone": true] }
        let range = max(0, first)..<min(session.rowCount, first + max(0, count))
        session.want(rows: range)
        session.growWidths(rows: range, columns: columns)
        var rows: [Any] = []
        rows.reserveCapacity(range.count)
        for row in range { rows.append(session.row(row, columns: columns) ?? NSNull()) }
        // (Describing a row asks for the sketches of its geometries; what that changed is not news to who asked.)
        return ["first": range.lowerBound, "rows": rows, "revision": session.revision]
    }

    // MARK: commands

    func command(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        func number(_ key: String) -> Int { (command[key] as? NSNumber)?.intValue ?? 0 }
        func real(_ key: String) -> Double { (command[key] as? NSNumber)?.doubleValue ?? 0 }
        func flag(_ key: String) -> Bool { (command[key] as? NSNumber)?.boolValue ?? false }
        let target = text("target")
        switch name {
        case "gridState":
            return state(target)
        case "gridRows":
            let from = number("c0")
            return rows(target, first: number("first"), count: number("count"), columns: from..<max(from, number("c1")))
        case "gridPointer":
            guard let (_, session) = session(target) else { return [:] }
            switch text("kind") {
            case "down": session.pointerDown(row: number("row"), column: number("column"), child: command["child"] == nil ? nil : number("child"), extending: flag("shift"))
            case "drag": session.pointerDragged(row: number("row"), column: number("column"))
            case "context": session.contextClick(row: number("row"), column: number("column"))
            case "clear": session.clearSelection()
            default: break
            }
            return state(target)
        case "gridKey":
            guard let entry = entry(target) else { return [:] }
            var outcome = entry.session.key(text("key"), shift: flag("shift"), command: flag("ctrl"), option: flag("alt"), pageRows: max(1, number("pageRows")), firstVisibleRow: number("first"))
            if outcome == .escape, entry.copy.isRunning {
                entry.copy.cancel()
                outcome = .done
            }
            closeMapsThatWereShut(target, entry.session)
            var answer = state(target)
            answer["outcome"] = outcome.rawValue
            return answer
        case "gridToggle":
            guard let (_, session) = session(target) else { return [:] }
            let done = session.toggle(GridCell(row: number("row"), column: number("column")), child: command["child"] == nil ? nil : number("child"), all: flag("all"))
            closeMapsThatWereShut(target, session)
            return ["done": done]
        case "gridSelectAll":
            session(target)?.session.selectAll()
            return state(target)
        case "gridSelectColumn":
            session(target)?.session.select(column: number("column"))
            return state(target)
        case "gridWidth":
            session(target)?.session.setWidth(real("width"), column: number("column"))
        case "gridFit":
            let first = number("first")
            session(target)?.session.fitWidth(column: number("column"), rows: first..<(first + max(0, number("count"))))
        case "gridCopy":
            copy(target, format: text("format"))
        case "gridCopyCancel":
            entry(target)?.copy.cancel()
        case "gridCopySeen":
            copyMessages[target] = nil
        case "gridInspect":
            return inspect(target)
        case "inspectToggle":
            // (With no line, the inspection as it is now.)
            if number("line") >= 0 { inspection?.inspection.toggle(number("line")) }
            return inspectionState()
        case "inspectCopy":
            guard let inspection = inspection?.inspection else { return [:] }
            let line: Int? = command["line"] == nil ? nil : number("line")
            if text("what") == "path" { _ = Clipboard.put(inspection.copyPath(line: line)) } else {
                Task { @MainActor in _ = Clipboard.put(await inspection.copyValue(line: line)) }
            }
        case "inspectClose":
            inspection = nil
        case "gridMap":
            return inlineMap(target, row: number("row"))
        case "gridMapHeight":
            session(target)?.session.setMapHeight(real("height"), row: number("row"))
        case "gridMapWindow":
            mapWindow(target, cell: GridCell(row: number("row"), column: number("column")))
        case "gridShowOnMap":
            showOnMap(target)
        default:
            return nil
        }
        return [:]
    }

    // MARK: copying

    private func copy(_ target: String, format name: String) {
        guard let entry = entry(target), let selection = entry.session.selection else { return }
        let format: ExportFormat, header: Bool
        switch name {
        case "header": (format, header) = (.tsv, true)
        case "csv": (format, header) = (.csv, true)
        case "markdown": (format, header) = (.markdown, true)
        case "sqlInsert": (format, header) = (.sqlInsert, false)
        case "inList": (format, header) = (.inList, false)
        default: (format, header) = (.tsv, false)
        }
        guard format != .inList || selection.columns.count == 1 else { return }
        copyMessages[target] = nil
        entry.copy.start(selection, of: entry.session.handle, as: format, includeHeader: header) { [weak self] outcome in
            guard let self else { return }
            if case .text(let text) = outcome {
                if !Clipboard.put(text) { self.copyMessages[target] = ["title": "The selection could not be copied", "detail": "The clipboard could not be opened."] }
            } else if let message = outcome.message {
                self.copyMessages[target] = ["title": message.title, "detail": message.detail]
            }
            self.dirty.insert(target)
        }
    }

    // MARK: a value whole

    private func inspect(_ target: String) -> [String: Any] {
        guard let (_, session) = session(target), let cell = session.selection?.focus, let source = session.valueForInspection(at: cell) else { return ["none": true] }
        let made = CellInspection(column: session.columns[cell.column], columnIndex: cell.column, row: cell.row, value: source.value, isPartial: source.isPartial, handle: session.handle)
        made.onChange = { [weak self, weak made] in
            guard let self, let made, self.inspection?.inspection === made else { return }
            self.core.emit(["event": "inspect", "target": target])
        }
        inspection = (target, made)
        return inspectionState()
    }

    private func inspectionState() -> [String: Any] {
        guard let (target, inspection) = inspection else { return ["none": true] }
        var state: [String: Any] = ["target": target, "title": inspection.title, "detail": inspection.detail, "row": inspection.row, "column": inspection.columnIndex, "null": inspection.isNull]
        if inspection.isOutline {
            state["lines"] = inspection.lines.map { line -> [String: Any] in
                ["d": line.depth, "runs": line.runs.map { [$0.role.rawValue, $0.text] }, "c": line.node.isContainer, "e": line.isOpen, "path": line.node.path]
            }
        } else {
            // (A text box of the window is not asked to lay out megabytes.)
            let text = inspection.text
            let head = CellText.head(text, limit: 200_000)
            state["text"] = head.isWhole ? text : String(head.text) + "…"
        }
        return state
    }

    // MARK: maps

    private func open(_ content: GridSession.MapContent, id: String) {
        core.openMap(id: id, items: content.items, crs: content.crs, title: content.title)
    }

    /// The map under a row: read the geometry of the row's open map and hand it to the map's side. Answers
    /// with the panel's id; when the value is there the window hears `gridMap` with it (or with a note).
    private func inlineMap(_ target: String, row: Int) -> [String: Any] {
        guard let (_, session) = session(target), let map = session.geometry.map(row: row), let rowID = session.cache.rowID(row: row) else { return ["none": true] }
        if let id = inlineMaps[target]?[rowID], id.hasSuffix(".c\(map.column)") { return ["id": id, "known": true] }
        mapNumber += 1
        let id = "map\(mapNumber).\(target).c\(map.column)"
        inlineMaps[target, default: [:]][rowID] = id
        let cell = GridCell(row: row, column: map.column)
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch await session.geometryForMap(cell) {
            case .geometry(let content):
                self.open(content, id: id)
                self.core.emit(["event": "gridMap", "target": target, "id": id, "title": content.title])
            case .note(let note):
                self.core.emit(["event": "gridMap", "target": target, "id": id, "note": note])
            }
        }
        return ["id": id, "note": "Reading the geometry…"]
    }

    /// The panels of maps that are no longer open under their rows are given back.
    private func closeMapsThatWereShut(_ target: String, _ session: GridSession) {
        guard let open = inlineMaps[target], !open.isEmpty else { return }
        for (rowID, id) in open where !session.geometry.isMapOpen(rowID: rowID) {
            core.closeMap(id: id)
            inlineMaps[target]?[rowID] = nil
        }
    }

    private func mapWindow(_ target: String, cell: GridCell) {
        guard let (_, session) = session(target) else { return }
        mapNumber += 1
        let id = "mapwindow\(mapNumber)"
        Task { @MainActor [weak self] in
            guard let self, case .geometry(let content) = await session.geometryForMap(cell) else { return }
            self.open(content, id: id)
            self.core.emit(["event": "mapWindow", "id": id, "title": content.title])
        }
    }

    private func showOnMap(_ target: String) {
        guard let (_, session) = session(target) else { return }
        mapNumber += 1
        let id = "mapwindow\(mapNumber)"
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard let content = await session.selectedGeometries() else {
                self.core.emit(["event": "grid", "target": target, "beep": true])
                return
            }
            self.open(content, id: id)
            self.core.emit(["event": "mapWindow", "id": id, "title": content.title])
        }
    }
}

extension Core {
    /// Hands geometries to the map's side (MapCore.swift) under a panel's id.
    func openMap(id: String, items: [(geometry: Geometry, title: String)], crs: String?, title: String) {
        maps.open(id: id, items: items.map { MapItem(geometry: $0.geometry, title: $0.title) }, crs: crs, title: title)
    }

    func closeMap(id: String) {
        maps.close(id: id)
    }
}
#endif
