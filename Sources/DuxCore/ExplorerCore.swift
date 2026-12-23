// The Column Explorer of the window: one card for each column of the editor's result, beside the grid. The
// numbers are the engine's, asked for by the same model as on the Mac (`Workbench.StatisticsModel`: the summary,
// then the histograms of the cards in sight, then the most frequent values), and only while the explorer is in
// sight. What the panel and each card say is made by `ExplorerOutline` and `ColumnCardOutline`, which the Mac's
// view draws too; the window gets them as values and draws. The same cards for a result of an answer, in a
// flyout at its "Columns" button, are at the end of this file.
#if os(Windows)
import DuckDBEngine
import Foundation
import Workbench

@MainActor
final class ExplorerCore {
    private unowned let core: Core
    let model = StatisticsModel()
    /// How wide the window's place for a result is, as the window said last.
    private var areaWidth = 0.0
    private(set) var isShown = false
    private var isDimmed = false
    private var dirty = false
    /// Counts what the model said: the window asks for the cards when it has another number than it has shown.
    private var revision = 0

    init(core: Core) {
        self.core = core
        model.onChange = { [weak self] in
            guard let self else { return }
            self.revision += 1
            self.dirty = true
        }
        answerModel.onChange = { [weak self] in
            guard let self else { return }
            self.answerRevision += 1
            self.answerDirty = true
        }
    }

    /// The person's wish: the setting "Show the Column Explorer beside results", which the button, the key and
    /// the command of the menu switch as well.
    var isWanted: Bool {
        get { Core.outline.workbench.showColumnExplorer }
        set { Core.outline.workbench.showColumnExplorer = newValue }
    }

    private static var keys: String { AppCommands.command("view.columnExplorer")?.windowsKeys.first ?? "" }

    /// The explorer follows what the editor's pane shows: the result (as the statement returned it, whatever
    /// order it is looked at in), whether there is room, and whether it is wanted.
    private func follow() {
        var handle: ResultHandle?
        var waiting = false
        isDimmed = false
        if core.mode == "sql", !core.model.isSummarySelected, let pane = core.model.selectedTab?.paneState() {
            switch pane.body {
            case .grid(let slot): handle = slot.base
            case .running: waiting = true
            default: break
            }
            isDimmed = pane.isDimmed
        }
        model.show(handle)
        // (Beside the Execution side there is no explorer, as on the Mac.)
        let showsExecution = core.mode == "sql" && core.model.selectedTab?.savedPaneMode == "execution"
        isShown = ExplorerOutline.isShown(wanted: isWanted, areaWidth: areaWidth, showsExecution: showsExecution, isWaitingForResult: waiting, wasShown: isShown,
                                          hasResultToExplain: StatisticsModel.describes(handle))
        // (Nothing is computed for an explorer that is not in sight.)
        model.isActive = isShown
    }

    /// The explorer's part of the state: whether it is in sight, how wide, and what its button says.
    func state() -> [String: Any] {
        follow()
        let wanted = isWanted
        return ["wanted": wanted, "shown": isShown, "width": ExplorerOutline.preferredWidth, "least": ExplorerOutline.widthForExplorer, "revision": revision, "dimmed": isDimmed,
                "name": ExplorerOutline.name, "tip": ExplorerOutline.tip(wanted: wanted, keys: Self.keys)]
    }

    /// The panel and its cards, as they are now.
    private func cards() -> [String: Any] {
        var out = ExplorerOutline(model).described()
        out["cards"] = model.cards.map { ColumnCardOutline($0).described() }
        out["revision"] = revision
        out["shown"] = isShown
        return out
    }

    /// What the menu says about the explorer's command.
    func menu(titles: inout [String: String], disabled: inout [String]) {
        titles["view.columnExplorer"] = ExplorerOutline.commandTitle(wanted: isWanted)
        if core.mode != "sql" || core.model.isSummarySelected { disabled.append("view.columnExplorer") }
    }

    /// Statistics arrived (or went): told once, as an event of its own.
    func flush() {
        if dirty {
            dirty = false
            core.emit(["event": "explorer", "revision": revision])
        }
        if answerDirty, let answerTarget {
            answerDirty = false
            core.emit(["event": "explorer", "target": answerTarget, "revision": answerRevision])
        }
    }

    // MARK: the explorer of an answer's result
    //
    // "Columns" under a result of an answer opens the same cards in a flyout at the button, as the Mac's popover
    // does: one at a time, computed for the result it was opened on and only while it is open.
    //
    //   {"cmd":"explorerOpen","target":"ask:r3"}  → the panel and its cards (as `explorer` gives them), with "width" and
    //       "height" (ExplorerOutline's measures of the popover) and "target"; {"gone":true} for a result whose rows
    //       are not kept. From here on `explorer`, `explorerVisible` and `explorerRetry` with the same "target" are
    //       about this explorer, and the event `explorer` with that "target" says that its numbers changed.
    //   {"cmd":"explorerClose","target":"ask:r3"} → nothing is computed any more.
    // A result that was run again is held by another handle: the open explorer is about that one from then on. A
    // result whose rows went, or whose conversation is no longer in front, answers `explorer` with "gone".

    /// The cards of the answer's result whose explorer is open.
    let answerModel = StatisticsModel()
    private(set) var answerTarget: String?
    private var answerSlot: ResultSlot?
    private var answerRevision = 0
    private var answerDirty = false

    /// The result of the conversation in front that a target names, when its rows are kept.
    private func answerSlot(of target: String) -> ResultSlot? {
        guard core.askBlock(of: target) != nil else { return nil }
        return core.model.ask.slot(for: String(target.dropFirst(4)))
    }

    private func answerCards(_ target: String) -> [String: Any] {
        guard target == answerTarget, let slot = answerSlot(of: target) else {
            if target == answerTarget { closeAnswer() }
            return ["gone": true, "target": target]
        }
        // (The same result, kept anew: the explorer is about the rows that are there now.)
        if slot !== answerSlot {
            answerSlot = slot
            answerModel.show(slot.base)
        }
        var out = ExplorerOutline(answerModel).described()
        out["cards"] = answerModel.cards.map { ColumnCardOutline($0).described() }
        out["revision"] = answerRevision
        out["target"] = target
        out["width"] = ExplorerOutline.popoverWidth
        out["height"] = ExplorerOutline.popoverHeight(columns: slot.base.columns.count)
        return out
    }

    private func openAnswer(_ target: String) -> [String: Any] {
        guard let slot = answerSlot(of: target) else { return ["gone": true, "target": target] }
        answerTarget = target
        answerSlot = slot
        answerModel.show(slot.base)
        // (Nothing is computed for an explorer that is not on screen: this one is, until it is closed.)
        answerModel.isActive = true
        return answerCards(target)
    }

    private func closeAnswer() {
        answerModel.isActive = false
        answerModel.show(nil)
        answerTarget = nil
        answerSlot = nil
        answerDirty = false
    }

    /// The commands that name an answer's result; `nil` for the ones about the editor's result.
    private func answerCommand(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        guard let target = command["target"] as? String, target.hasPrefix("ask:") else { return nil }
        func number(_ key: String) -> Int { (command[key] as? NSNumber)?.intValue ?? 0 }
        switch name {
        case "explorerOpen":
            return openAnswer(target)
        case "explorer":
            return answerCards(target)
        case "explorerClose":
            if target == answerTarget { closeAnswer() }
        case "explorerVisible":
            if target == answerTarget, let wanted = ExplorerOutline.columnsWanted(first: number("first"), count: number("count"), of: answerModel.cards.count) { answerModel.visibleColumns = wanted }
        case "explorerRetry":
            if target == answerTarget { answerModel.retry() }
        default:
            return nil
        }
        return [:]
    }

    func command(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        if let answer = answerCommand(name, command) { return answer }
        func number(_ key: String) -> Int { (command[key] as? NSNumber)?.intValue ?? 0 }
        switch name {
        case "explorer":
            follow()
            return cards()
        case "explorerToggle":
            isWanted = command["wanted"] == nil ? !isWanted : (command["wanted"] as? NSNumber)?.boolValue ?? false
            core.changed()
            return state()
        case "explorerArea":
            // The window's place for a result is so wide: below the least width the explorer goes, and comes back above it.
            let width = (command["width"] as? NSNumber)?.doubleValue ?? 0
            guard width != areaWidth else { return [:] }
            areaWidth = width
            let before = isShown
            follow()
            if isShown != before { core.changed() }
        case "explorerVisible":
            // The cards in sight: their histograms are computed, and those of a few beside them.
            if let wanted = ExplorerOutline.columnsWanted(first: number("first"), count: number("count"), of: model.cards.count) { model.visibleColumns = wanted }
        case "explorerRetry":
            model.retry()
        default:
            return nil
        }
        return [:]
    }
}
#endif
