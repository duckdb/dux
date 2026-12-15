// The Column Explorer of the window: one card for each column of the editor's result, beside the grid. The
// numbers are the engine's, asked for by the same model as on the Mac (`Workbench.StatisticsModel`: the summary,
// then the histograms of the cards in sight, then the most frequent values), and only while the explorer is in
// sight. What the panel and each card say is made by `ExplorerOutline` and `ColumnCardOutline`, which the Mac's
// view draws too; the window gets them as values and draws.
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
        guard dirty else { return }
        dirty = false
        core.emit(["event": "explorer", "revision": revision])
    }

    func command(_ name: String, _ command: [String: Any]) -> [String: Any]? {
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
