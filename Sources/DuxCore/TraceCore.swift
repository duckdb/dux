// The Execution side of the editor's result: how the statement that is shown was run. The window asks for a
// description of the picture (the title and its figures, the operators as boxes where the shared layout puts
// them, the lines between them, the list of where the time went) and says what was clicked; what is open and
// what is marked is kept here, per tab (`Workbench.ProfileTreeState`, the same the Mac's view draws by). The
// window draws; the layout, the words and the colours' steps are the shared ones.
#if os(Windows)
import DuckDBEngine
import Foundation
import Workbench

@MainActor
final class TraceCore {
    private unowned let core: Core
    /// The picture of each tab as the person left it, and a number that changes when the plan has another shape.
    private var states: [UUID: ProfileTreeState] = [:]
    private var shapes: [UUID: Int] = [:]

    /// The measures of a box in the window's fonts (Segoe UI and Cascadia Mono at the sizes the view draws with):
    /// a little wider and higher than the Mac's.
    static let metrics: ProfileGraph.Metrics = {
        var metrics = ProfileGraph.Metrics()
        metrics.boxWidth = 256
        metrics.titleHeight = 18
        metrics.metricsHeight = 32
        metrics.summaryHeight = 16
        metrics.detailLineHeight = 15
        metrics.charactersPerLine = 36
        return metrics
    }()

    init(core: Core) { self.core = core }

    /// The words of the Mac say its keys.
    static func here(_ text: String) -> String { text.replacingOccurrences(of: "⌘↩", with: "Ctrl+Enter") }

    private static func hex(_ rgb: UInt32) -> String { "#" + String(format: "%06x", rgb) }

    private func shows(_ tab: QueryTabModel) -> Bool { tab.savedPaneMode == "execution" }

    /// The part of the SQL state: which side of the result the tab shows, what the result is called, whether
    /// there is a trace, and what stands there when there is none.
    func brief(_ tab: QueryTabModel, _ pane: ResultPaneState) -> [String: Any] {
        var state: [String: Any] = ["shown": shows(tab), "title": pane.paneTitle, "has": !pane.isRunning && pane.trace != nil]
        if pane.isRunning {
            state["note"] = ExecutionWords.running(executionIsChosen: true)
        } else if pane.trace == nil {
            state["note"] = pane.traceNote.map(TraceCore.here) ?? ExecutionWords.nothingYet(livePreview: false, runKeys: "Ctrl+Enter")
        }
        return state
    }

    /// The picture of the selected tab's trace, as the person has it.
    private func current() -> (tab: QueryTabModel, pane: ResultPaneState, state: ProfileTreeState)? {
        guard let tab = core.model.selectedTab else { return nil }
        let pane = tab.paneState()
        guard !pane.isRunning, let trace = pane.trace else { return nil }
        var state = states[tab.id] ?? ProfileTreeState(metrics: TraceCore.metrics)
        if state.trace != trace {
            if let before = state.trace, !before.hasSameShape(as: trace) { shapes[tab.id, default: 0] += 1 }
            state.show(trace)
            states[tab.id] = state
        }
        return (tab, pane, state)
    }

    private func change(_ body: (inout ProfileTreeState) -> Void) {
        guard let (tab, _, state) = current() else { return }
        var changed = state
        body(&changed)
        states[tab.id] = changed
    }

    private func rect(_ frame: ProfileRect) -> [Double] { [frame.x, frame.y, frame.width, frame.height] }

    /// Everything the window draws of the Execution side.
    func describe(dark: Bool) -> [String: Any] {
        // (The pictures of tabs that were closed are forgotten.)
        let open = Set(core.model.tabs.map(\.id))
        states = states.filter { open.contains($0.key) }
        shapes = shapes.filter { open.contains($0.key) }
        guard let tab = core.model.selectedTab else { return ["note": ExecutionWords.nothingYet(livePreview: false, runKeys: "Ctrl+Enter")] }
        guard let (_, pane, state) = current(), let trace = state.trace, let graph = state.graph else { return brief(tab, tab.paneState()) }
        var answer = brief(tab, pane)
        let m = state.metrics
        answer["view"] = tab.id.uuidString + "/\(shapes[tab.id] ?? 0)"
        answer["title"] = trace.title
        if let badge = trace.badge { answer["badge"] = ["text": badge.text, "accent": badge.isAccent] as [String: Any] }
        answer["figures"] = graph.figures.map { ["label": $0.label, "value": $0.value, "detail": $0.detail] }
        answer["figuresSpoken"] = graph.figuresSpoken
        if let notice = graph.notice { answer["notice"] = TraceCore.here(notice) }
        answer["width"] = graph.width
        answer["height"] = graph.height
        answer["timed"] = graph.isTimed
        answer["m"] = ["leading": m.leading, "trailing": m.trailing, "title": m.titleHeight, "subtitle": m.subtitleHeight]
        answer["spoken"] = OperatorTree.text(of: trace)
        answer["edges"] = graph.edges.map { ["x0": $0.startX, "y0": $0.startY, "x1": $0.endX, "y1": $0.endY, "bend": $0.bend, "w": $0.width] }
        answer["runs"] = graph.runs.enumerated().map { index, run -> [String: Any] in
            var described: [String: Any] = ["i": index, "at": rect(run.frame), "open": run.isOpen, "title": run.title, "time": Words.elapsed(run.seconds),
                                            "kinds": run.kinds.prefix(8).map { TraceCore.hex($0.rgb) }, "tip": run.hint,
                                            "spoken": run.description.replacingOccurrences(of: "\n", with: "; ")]
            if let outline = run.outline { described["outline"] = rect(outline) }
            return described
        }
        let selected = state.selectedIndex
        answer["boxes"] = graph.boxes.enumerated().filter { !$0.element.isHidden }.map { index, box -> [String: Any] in
            var described: [String: Any] = ["i": index, "at": rect(box.frame), "name": box.name, "title": box.title, "kind": TraceCore.hex(box.kind.rgb),
                                            "tint": box.heat.tint(dark: dark), "fraction": box.fraction, "percent": Words.percent(box.fraction),
                                            "selected": index == selected, "details": box.hasDetails, "open": box.isOpen, "tip": box.description, "spoken": box.spoken]
            if let subtitle = box.subtitle { described["subtitle"] = subtitle }
            if let line = box.heat.rgb(dark: dark) { described["line"] = TraceCore.hex(line) }
            if let ink = box.heat.textRGB(dark: dark) { described["ink"] = TraceCore.hex(ink) }
            described["metrics"] = box.metrics.map { metric -> [String: Any] in
                let role: String
                switch metric.role {
                case .rows: role = "rows"
                case .time: role = "time"
                case .scanned: role = "scanned"
                case .estimate: role = "estimate"
                }
                return ["role": role, "label": metric.label, "value": metric.value, "full": metric.full, "x": metric.x, "w": metric.width]
            }
            described["parts"] = box.parts.map { part -> [String: Any] in
                var one: [String: Any] = ["y": part.y, "h": part.height]
                switch part.content {
                case .heading: one["t"] = "heading"
                case .metrics: one["t"] = "metrics"
                case .bar: one["t"] = "bar"
                case .note(let note): one["t"] = "note"; one["v"] = note
                case .separator: one["t"] = "separator"
                case .summary(let key, let value): one["t"] = "summary"; one["k"] = key; one["v"] = value
                case .detailKey(let key): one["t"] = "key"; one["v"] = key
                case .detailLine(let line): one["t"] = "line"; one["v"] = line
                }
                return one
            }
            return described
        }
        answer["ranking"] = graph.ranking.map { rank -> [String: Any] in
            var described: [String: Any] = ["box": rank.box, "title": rank.title, "kind": TraceCore.hex(rank.kind.rgb), "time": Words.elapsed(rank.seconds),
                                            "percent": Words.percent(rank.fraction), "share": rank.share, "selected": rank.box == selected, "spoken": rank.spoken]
            if let subtitle = rank.subtitle { described["subtitle"] = subtitle }
            if let line = rank.heat.rgb(dark: dark) { described["line"] = TraceCore.hex(line) }
            if let ink = rank.heat.textRGB(dark: dark) { described["ink"] = TraceCore.hex(ink) }
            return described
        }
        answer["kinds"] = graph.kinds.filter { $0.fraction > 0 }.map { ["color": TraceCore.hex($0.kind.rgb), "fraction": $0.fraction] as [String: Any] }
        answer["kindWords"] = graph.kindWords.joined(separator: ", ")
        return answer
    }

    /// How the plan is first seen and what "Fit" makes of it, in an area of this width: whether the list of where
    /// the time went stands beside the tree, and how small the tree is made to be seen whole in the rest.
    private func fit(area: Double, scroller: Double) -> [String: Any] {
        guard let graph = current()?.state.graph else { return ["ranking": false, "scale": 1.0, "rankingWidth": ProfileGraph.rankingWidth] }
        let ranking = graph.showsRanking(areaWidth: area)
        let room = area - (ranking ? ProfileGraph.rankingWidth + 1 : 0) - scroller
        return ["ranking": ranking, "scale": graph.fittingScale(room: room), "rankingWidth": ProfileGraph.rankingWidth]
    }

    func command(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func number(_ key: String) -> Int { (command[key] as? NSNumber)?.intValue ?? 0 }
        func real(_ key: String) -> Double { (command[key] as? NSNumber)?.doubleValue ?? 0 }
        func flag(_ key: String) -> Bool { (command[key] as? NSNumber)?.boolValue ?? false }
        switch name {
        case "executionShow":
            // (Which side a tab shows is the tab's, as on the Mac: it is kept with it.)
            core.model.selectedTab?.savedPaneMode = flag("shown") ? "execution" : nil
            core.changed()
            return [:]
        case "execution":
            return describe(dark: flag("dark"))
        case "executionFit":
            return fit(area: real("area"), scroller: real("scroller"))
        case "executionBox":
            change { $0.toggle(box: number("index")) }
        case "executionRun":
            change { $0.toggle(run: number("index")) }
        case "executionRank":
            // A row of the list: its box is marked and comes into sight (a run it is hidden in opens).
            change { $0.select(box: number("box")) }
            var answer = describe(dark: flag("dark"))
            if let state = current()?.state, let index = state.selectedIndex, let graph = state.graph { answer["reveal"] = rect(graph.boxes[index].frame) }
            return answer
        case "executionClear":
            change { $0.select(box: nil) }
        case "executionCopy":
            guard let trace = current()?.state.trace else { return ["copied": false] }
            return ["copied": Clipboard.put(TraceCore.here(OperatorTree.text(of: trace)))]
        default:
            return nil
        }
        return describe(dark: flag("dark"))
    }
}
#endif
