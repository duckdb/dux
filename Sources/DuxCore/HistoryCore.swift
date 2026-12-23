// The earlier results of the tab in front, for the strip over the result grid: one card for each (newest first),
// "Latest" before them, and the list of all. The entries, what they are called and what can be done with them are
// the tab's history (Workbench.ResultHistory, ResultStrip); here they are described for the window, which draws
// the cards the strip has room for and tells what was chosen.
#if os(Windows)
import DuckDBEngine
import Foundation
import Workbench

extension Core {
    /// How wide a card is drawn: its longer line in the window's text sizes, as the Mac measures its own.
    private static func cardWidth(title: String, detail: String, pinned: Bool) -> Double {
        min(220, (max(Double(title.count) * 6.6, Double(detail.count) * 5.8)).rounded(.up) + 44 + (pinned ? 16 : 0))
    }

    private static func buttonWidth(hidden: Int) -> Double { 40 + Double(ResultStrip.buttonTitle(hidden: hidden).count) * 7 }

    /// The kept results use as much memory as Settings allows.
    func applyResultBudget() {
        model.resultBudget.limit = WorkbenchSettings(store: Preferences.store).resultCacheLimit
    }

    /// The strip for a width in pixels; `nil` while the tab has no earlier result (there is no strip then).
    func historyState(width: Double) -> [String: Any]? {
        guard mode == "sql", !model.isSummarySelected, let tab = model.selectedTab else { return nil }
        let history = tab.history
        guard !history.entries.isEmpty else { return nil }
        let rows = history.listRows()
        let viewed = history.entries.firstIndex { $0 === history.viewed }
        var widths: [Double] = []
        var entries: [[String: Any]] = []
        for (index, (entry, row)) in zip(history.entries, rows).enumerated() {
            let detail = "\(row.summary) · \(row.time)"
            let width = Core.cardWidth(title: row.title, detail: detail, pinned: row.isPinned)
            widths.append(width)
            let actions: [[String: Any]] = ResultStrip.actions(for: entry).map {
                ["title": $0.title, "action": $0.action.rawValue, "enabled": $0.isEnabled, "group": $0.startsGroup]
            }
            entries.append(["index": index, "title": row.title, "detail": detail, "line": row.text, "spoken": row.spoken, "pinned": row.isPinned, "expired": row.isExpired,
                            "viewed": row.isViewed, "mark": ResultStrip.mark(of: entry).rawValue, "width": width, "actions": actions,
                            // (The statement as the card's tip: its beginning says which one it was.)
                            "sql": entry.sql.count > 1200 ? String(entry.sql.prefix(1200)) + "…" : entry.sql])
        }
        let latestWidth = Core.cardWidth(title: ResultStrip.latestTitle, detail: ResultStrip.latestDetail(hasNewerPreview: true), pinned: false)
        let warns = model.resultBudget.pinsExceedLimit
        let room = width - 8 - latestWidth - 4 - (warns ? 28 : 0)
        let fit = ResultStrip.fit(width: room, cards: widths, viewed: viewed, spacing: 6, button: Core.buttonWidth)
        var state: [String: Any] = [
            "entries": entries, "shown": fit.shown, "hidden": fit.hidden, "viewedIsHidden": fit.viewedIsHidden, "viewed": viewed ?? -1,
            "latest": ["title": ResultStrip.latestTitle, "detail": ResultStrip.latestDetail(hasNewerPreview: history.hasNewerPreview), "help": ResultStrip.latestHelp,
                       "spoken": ResultStrip.latestSpoken(hasNewerPreview: history.hasNewerPreview), "newer": history.hasNewerPreview, "width": latestWidth],
            "list": ["title": ResultStrip.listTitle, "button": ResultStrip.buttonTitle(hidden: fit.hidden), "help": ResultStrip.listHelp(fit), "width": Core.buttonWidth(hidden: fit.hidden)],
            "clear": ["Clear Results", "Clear All Including Pinned"],
            "canClear": history.entries.contains { !$0.isPinned }, "canClearAll": true,
        ]
        if warns { state["warning"] = ResultStrip.pinsWarning }
        return state
    }

    /// Which of the Query menu's commands for earlier results cannot be used now.
    func historyDisabled() -> [String] {
        let all = ["query.keep", "query.older", "query.newer", "query.latest", "query.clearResults", "query.clearAll"]
        guard mode == "sql", !model.isSummarySelected, let tab = model.selectedTab else { return all }
        let history = tab.history
        var disabled: [String] = []
        // (Keep Result is for a live preview that is not kept yet: the result of a run is kept as it is.)
        if tab.previewSlot.map({ !history.owns($0) }) != true { disabled.append("query.keep") }
        if history.entries.isEmpty || history.viewed === history.entries.last { disabled.append("query.older") }
        if history.viewed == nil { disabled += ["query.newer", "query.latest"] }
        // (Also with nothing kept: the live result goes, and the tab is its editor again.)
        let shown = tab.resultsArea.isShown && !tab.isRunning
        if !(shown && (history.entries.isEmpty || history.entries.contains { !$0.isPinned })) { disabled.append("query.clearResults") }
        if !shown { disabled.append("query.clearAll") }
        return disabled
    }

    /// A command of the Query menu for the earlier results; `nil` when it is none of them.
    func historyPerform(_ id: String) -> Bool? {
        guard ["query.keep", "query.older", "query.newer", "query.latest", "query.clearResults", "query.clearAll"].contains(id) else { return nil }
        guard !historyDisabled().contains(id), let tab = model.selectedTab else { return false }
        switch id {
        case "query.keep":
            // The preview on screen is kept in the strip, pinned, under the statement the cursor is in.
            // (As many pinned results as the tab keeps: said in the status line.)
            guard tab.history.canPin else { editing.note = tab.history.pinRefusal; return true }
            let statement = engine.syntax.statement(at: tab.selection.lowerBound, in: tab.text)
            return tab.keepPreview(sql: statement?.text ?? tab.text)
        case "query.older": tab.history.step(1)
        case "query.newer": tab.history.step(-1)
        case "query.latest": tab.history.view(nil)
        default: tab.clearResults(includingPinned: id == "query.clearAll")
        }
        return true
    }

    func historyCommand(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func number(_ key: String) -> Int { (command[key] as? NSNumber)?.intValue ?? 0 }
        switch name {
        case "history":
            return historyState(width: (command["width"] as? NSNumber)?.doubleValue ?? 0) ?? ["none": true]
        case "historyView":
            // (An index below zero: the latest, as Escape and the first card.)
            guard let tab = model.selectedTab else { return ["done": false] }
            let index = number("index")
            guard index < 0 || tab.history.entries.indices.contains(index) else { return ["done": false] }
            tab.history.view(index < 0 ? nil : tab.history.entries[index])
            changed()
            return ["done": true]
        case "historyAction":
            guard let tab = model.selectedTab, tab.history.entries.indices.contains(number("index")),
                  let action = ResultEntryAction(rawValue: command["action"] as? String ?? "") else { return ["done": false] }
            let entry = tab.history.entries[number("index")]
            guard ResultStrip.actions(for: entry).contains(where: { $0.action == action && $0.isEnabled }) else { return ["done": false] }
            var answer: [String: Any] = ["done": true]
            switch action {
            case .rerun:
                guard model.phase == .open, !tab.isRunning else { return ["done": false] }
                tab.run([StatementSpan(index: 0, range: 0..<(entry.sql as NSString).length, text: entry.sql)])
            case .copySQL:
                answer["done"] = Clipboard.put(entry.sql)
            case .insertSQL:
                // In place of the selection, or at the cursor on a line of its own: the window's text box does it,
                // told what to put there.
                answer["insert"] = ResultStrip.insertion(of: entry, into: tab.text, at: number("start"), length: number("length"))
            case .togglePin:
                if model.setPinned(entry, !entry.isPinned) == false {
                    answer["done"] = false
                    answer["note"] = tab.history.pinRefusal
                }
            case .remove:
                model.remove(entry)
            }
            changed()
            return answer
        case "historyClear":
            model.selectedTab?.clearResults(includingPinned: (command["all"] as? NSNumber)?.boolValue ?? false)
            changed()
            return ["done": true]
        default:
            return nil
        }
    }
}
#endif
