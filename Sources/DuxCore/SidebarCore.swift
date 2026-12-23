// The sidebar and the summary of a table, as the window of dux for Windows shows them: the tree of the catalog
// with what is open in it (Workbench's SidebarOutline: the Mac sidebar's rules), whether the sidebar shows itself
// (SidebarVisibility: by itself when there is something to list, until the person decides), and the commands of
// its rows and of their menus. The catalog is the window model's; nothing is queried here.
#if os(Windows)
import DuckDBEngine
import Foundation
import Workbench

@MainActor
struct SidebarCore {
    var outline = SidebarOutline()
    var rule = SidebarVisibility()
    var roots: [CatalogNode] = []
    var lastCheck = Date()
}

extension Core {
    private var sidebarCurrent: CurrentNamespace? { model.selectedTab?.current }

    /// The catalog was read and is another than before.
    func catalogChanged() {
        _ = sidebar.rule.contentChanged(model.hasSidebarContent)
        changed()
    }

    /// Every two seconds the catalog is looked at for a change made elsewhere (another tab, the conversation), as the Mac's window does.
    func sidebarTick() {
        guard Date().timeIntervalSince(sidebar.lastCheck) > 2 else { return }
        sidebar.lastCheck = Date()
        if model.phase == .open, mode != "terminal" { model.checkCatalog() }
    }

    /// Go to Definition on a table or a view: the sidebar shows it, selected and in sight, and comes for it when it
    /// was hidden (not as the person's word on how the window is to stay). No summary follows, as on the Mac.
    func revealInSidebar(_ path: [String]) -> Bool {
        guard mode != "terminal", sidebar.outline.reveal(path, in: model.catalog, current: sidebarCurrent) else { return false }
        if sidebar.rule.isCollapsed { sidebar.rule.shownForAReveal() }
        changed()
        return true
    }

    func sidebarState() -> [String: Any] {
        sidebar.roots = sidebar.outline.roots(of: model.catalog, current: sidebarCurrent)
        var state = sidebar.outline.rows(sidebar.roots)
        // (Terminal mode has no sidebar: the client has the database.)
        state["allowed"] = mode != "terminal"
        state["shown"] = mode != "terminal" && !sidebar.rule.isCollapsed
        state["decided"] = sidebar.rule.userDecided
        state["hasContent"] = model.hasSidebarContent
        return state
    }

    func summaryState() -> Any {
        SummaryOutline.summary(model.summary, selected: model.isSummarySelected) { [unowned self] slot in describe(slot) } ?? NSNull()
    }

    private func alert(_ title: String, _ error: Error) {
        emit(["event": "alert", "title": title, "text": (error as? SQLError)?.message ?? error.localizedDescription])
    }

    /// The commands of the sidebar and of the summary; `nil` for a name that is not one of them.
    func sidebarCommand(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        func flag(_ key: String) -> Bool { (command[key] as? NSNumber)?.boolValue ?? false }
        let path = command["path"] as? [String]
        let node = path.flatMap { sidebar.outline.node(at: $0, in: sidebar.roots) }
        let syntax = engine.syntax
        var answer: [String: Any] = [:]
        func showSQL() { if mode == "ask" { mode = "sql" } }
        switch name {
        case "sidebarToggle":
            guard mode != "terminal" else { break }
            sidebar.rule.userChose(collapsed: !sidebar.rule.isCollapsed)
        case "sidebarRestore":
            // (How the person left it the last time.)
            if flag("decided") { sidebar.rule = SidebarVisibility(isCollapsed: flag("collapsed"), userDecided: true) }
        case "sidebarFilter":
            sidebar.outline.setFilter(text("text"))
        case "sidebarExpand":
            if let node { sidebar.outline.setExpanded(flag("open"), node) }
        case "sidebarSelect":
            // A click on a table or view (or the arrow keys, once they rest): its summary in the window's one transient tab.
            guard let node, node.isTableOrView, mode != "terminal" else { break }
            if flag("debounced") { model.showSummary(of: node.path, after: 0.15) } else { model.showSummary(of: node.path); showSQL() }
        case "sidebarOpen":
            // A double click or Return: a query tab on a table or view; a column's name goes into the editor.
            guard let node, mode != "terminal" else { break }
            if node.isTableOrView {
                if model.openQuery(onObject: node.path) != nil { showSQL(); answer["focus"] = "editor" }
            } else if case .column = node.kind {
                if model.isSummarySelected { model.select(model.selectedIndex) }
                showSQL()
                answer["insert"] = SidebarOutline.name(of: node, syntax: syntax, current: sidebarCurrent)
            }
        case "sidebarDragName":
            // What a row writes where it is dragged to: its name, as "Insert Name into Editor" writes it.
            guard let node else { break }
            answer["text"] = SidebarOutline.name(of: node, syntax: syntax, current: sidebarCurrent)
        case "sidebarMenu":
            return ["items": SidebarOutline.menu(of: node)]
        case "sidebarAction":
            guard let action = SidebarOutline.Action(rawValue: text("id")) else { break }
            if action == .attach { return ["attach": true, "message": "Attach a database file to \(model.title)", "prompt": "Attach", "readOnly": "Attach read-only"] }
            guard let node else { break }
            switch action {
            case .query:
                if model.openQuery(onObject: node.path) != nil { showSQL(); answer["focus"] = "editor" }
            case .preview, .definition:
                if model.showSummary(of: node.path) { showSQL(); answer["reveal"] = action == .preview ? "rows" : "definition" }
            case .summarize:
                let made = SidebarOutline.summarize(node, syntax: syntax, current: sidebarCurrent)
                _ = model.newTab(showing: made.text, title: made.title, .run)
                showSQL()
            case .insert:
                if model.isSummarySelected { model.select(model.selectedIndex) }
                showSQL()
                answer["insert"] = SidebarOutline.name(of: node, syntax: syntax, current: sidebarCurrent)
            case .copyName:
                answer["copy"] = SidebarOutline.name(of: node, syntax: syntax, current: sidebarCurrent)
            case .copySelect:
                if let select = SidebarOutline.select(of: node, syntax: syntax, current: sidebarCurrent) { answer["copy"] = select }
            case .detach:
                let name = node.name
                Task { @MainActor in
                    do { try await model.detach(name) } catch { alert("“\(name)” could not be detached", error) }
                    changed()
                }
            case .attach: break
            }
        case "sidebarAttach":
            let file = URL(fileURLWithPath: text("file"))
            let readOnly = flag("readOnly")
            Task { @MainActor in
                do { try await model.attach(file, readOnly: readOnly) } catch { alert("The database could not be attached", error) }
                changed()
            }
        case "summarySelect": model.selectSummary()
        case "summaryClose": model.closeSummary()
        case "summaryKeep": if model.keepSummary() != nil { answer["focus"] = "editor" }
        case "summaryQuery":
            if let object = model.summaryTab, model.openQuery(onObject: object.path, keeping: false) != nil { answer["focus"] = "editor" }
        case "summarySummarize":
            if let object = model.summaryTab { _ = model.newTab(showing: "SUMMARIZE \(object.sqlName(syntax: syntax));", title: "Summary of \(object.name)", .run) }
        case "summaryCopyName":
            if let object = model.summaryTab { answer["copy"] = object.sqlName(syntax: syntax) }
        case "summaryCopySelect":
            if let object = model.summaryTab { answer["copy"] = SQLText.select(columns: object.columns.map(\.name), from: object.sqlName(syntax: syntax), syntax: syntax) }
        case "summaryRun": model.summary.runAnyway()
        default:
            return nil
        }
        changed()
        return answer
    }
}
#endif
