// The Execution side of the results area without a view: what the person did to the picture of a
// trace (which boxes are open, which runs of cheap operators, which box is marked), the words around
// it (the badge beside the title, what stands there when there is no trace), how small a wide plan is
// made to be seen whole, and what a screen reader is told. The Mac's view draws by these; a window on
// another toolkit is described by them.
import DuckDBEngine
import Foundation

extension ExecutionTrace {
    /// A few words in an outline beside the title: "LIMIT 1,000" or "PREVIEW" for a live preview,
    /// "NOT RUN" for a plan; nothing for a run. `isAccent`: in the accent colour (a preview), else quiet.
    public var badge: (text: String, isAccent: Bool)? {
        switch kind {
        case .run: return nil
        case .preview(let limit): return (limit.map { "LIMIT \(Words.count($0))" } ?? "PREVIEW", true)
        case .estimated: return ("NOT RUN", false)
        }
    }

    /// The plan has the shape of another one (the same operators' places): then new numbers change in
    /// place, and what the person opened and where they looked stays.
    public func hasSameShape(as other: ExecutionTrace) -> Bool {
        OperatorTree.rows(of: self).map(\.path) == OperatorTree.rows(of: other).map(\.path)
    }
}

/// The words of the Execution side when it has no picture to show.
public enum ExecutionWords {
    /// While a statement runs: about the side that is chosen, the rows under "Results", the operators under "Execution".
    public static func running(executionIsChosen: Bool) -> String {
        executionIsChosen ? "Running… The operators with their times appear when the statement finishes." : "Running… The rows appear when the statement finishes."
    }

    /// Nothing was run yet. `livePreview`: statements are previewed while they are typed; `runKeys`: the keys that run one.
    public static func nothingYet(livePreview: Bool = true, runKeys: String = "⌘↩") -> String {
        livePreview ? "Nothing to show yet: the execution of a query appears here as you type it or run it with \(runKeys)."
                    : "Nothing to show yet: the execution of a query appears here when you run it with \(runKeys)."
    }
}

extension ProfileGraph {
    /// The width of the list of where the time went, beside the tree.
    public static let rankingWidth = 268.0
    /// The list stands beside the tree only in an area at least this wide.
    public static let widthForRanking = 640.0
    /// A plan is not made smaller than this to be seen whole (the person's own zoom goes further).
    public static let smallestFit = 0.4

    /// The list of where the time went stands beside the tree when there are times and the area is wide enough for both.
    public func showsRanking(areaWidth: Double) -> Bool { isTimed && areaWidth >= ProfileGraph.widthForRanking }

    /// 1 when the plan is no wider than the room there is for it; else what makes it as wide, but not under `smallestFit`.
    public func fittingScale(room: Double) -> Double {
        guard width > 0 else { return 1 }
        return min(1, max(ProfileGraph.smallestFit, room / width))
    }

    /// The figures of the statement in one sentence, for a screen reader.
    public var figuresSpoken: String { figures.map { "\($0.label): \($0.value)" }.joined(separator: ", ") }

    /// The kinds of operators that took time, the one with the most first: "Join (2): 62%".
    public var kindWords: [String] {
        kinds.filter { $0.seconds > 0 }.sorted { $0.seconds > $1.seconds }.map { "\($0.kind.label) (\($0.count)): \(Words.percent($0.fraction))" }
    }
}

extension ProfileHeat {
    /// The outline and the bar of an operator that took time, as 0xRRGGBB for a light and for a dark window:
    /// gold, orange, red (DuckDB's page has the same steps). `nil` under 1%: no colour.
    public func rgb(dark: Bool) -> UInt32? {
        switch self {
        case .none: return nil
        case .moderate: return dark ? 0xd6c72a : 0xc9b900
        case .high: return dark ? 0xff8a3d : 0xff6900
        case .critical: return dark ? 0xff5a52 : 0xcc0000
        }
    }

    /// The same as the colour of a number: dark (or light) enough to read on the box. `nil`: the colour of text.
    public func textRGB(dark: Bool) -> UInt32? {
        switch self {
        case .none: return nil
        case .moderate: return dark ? 0xe6d84a : 0x7a6f00
        case .high: return dark ? 0xff9a57 : 0xc24e00
        case .critical: return dark ? 0xff6a62 : 0xc00000
        }
    }

    /// How much of the heat's colour is mixed into the box.
    public func tint(dark: Bool) -> Double {
        switch self {
        case .none: return 0
        case .moderate: return dark ? 0.10 : 0.09
        case .high: return dark ? 0.14 : 0.10
        case .critical: return dark ? 0.18 : 0.10
        }
    }
}

extension ProfileBox {
    /// The box in a sentence, for a screen reader: the operator and what it reads, its time and rows, what was expected.
    public var spoken: String {
        let lines = description.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.prefix { !$0.contains(": ") || $0.hasPrefix("Estimated: ") }.prefix(3).joined(separator: ", ")
    }
}

extension ProfileRank {
    /// The row in a sentence, for a screen reader: "big Seq Scan: 600 ms, 59%".
    public var spoken: String { "\(title)\(subtitle.map { " " + $0 } ?? ""): \(Words.elapsed(seconds)), \(Words.percent(fraction))" }
}

extension ProfileRun {
    /// The tooltip of the run: its members, and what a click does.
    public var hint: String { description + "\n" + (isOpen ? "Click to show them as one again." : "Click to show each of them.") }
}

/// The picture of a trace as the person has it: the boxes whose details are open, the runs of cheap
/// operators that are opened into their boxes, the box that is marked. They are kept by place in the
/// tree and name, so they stay while the plan keeps its shape, from one trace to the next.
public struct ProfileTreeState: Equatable, Sendable {
    public private(set) var trace: ExecutionTrace?
    public private(set) var graph: ProfileGraph?
    public let metrics: ProfileGraph.Metrics
    public private(set) var open: Set<String> = []
    public private(set) var openRuns: Set<String> = []
    public private(set) var selectedKey: String?

    public init(metrics: ProfileGraph.Metrics = ProfileGraph.Metrics()) { self.metrics = metrics }

    /// The box that is marked (its index), or `nil` when none is.
    public var selectedIndex: Int? { selectedKey.flatMap { key in graph?.boxes.firstIndex { $0.key == key } } }

    public mutating func show(_ trace: ExecutionTrace) {
        self.trace = trace
        rebuild()
    }

    private mutating func rebuild() {
        guard let trace else { return }
        var graph = ProfileGraph(trace, open: open, openRuns: openRuns, metrics: metrics)
        let keys = Set(graph.boxes.map(\.key)), runKeys = Set(graph.runs.map(\.key))
        if !open.isSubset(of: keys) || !openRuns.isSubset(of: runKeys) {
            open.formIntersection(keys)
            openRuns.formIntersection(runKeys)
            graph = ProfileGraph(trace, open: open, openRuns: openRuns, metrics: metrics)
        }
        if let selectedKey, !keys.contains(selectedKey) { self.selectedKey = nil }
        self.graph = graph
    }

    /// Opens the details of the operators at these places (counted from the top of the plan, an operator before its inputs).
    public mutating func open(boxes indexes: [Int]) {
        guard let graph else { return }
        for index in indexes where graph.boxes.indices.contains(index) && graph.boxes[index].hasDetails {
            open.insert(graph.boxes[index].key)
            if let run = graph.boxes[index].run { openRuns.insert(graph.runs[run].key) }
        }
        rebuild()
    }

    /// Opens or closes the run of cheap operators at this place (counted from the top of the plan).
    public mutating func setRun(_ place: Int, open isOpen: Bool) {
        guard let graph, graph.runs.indices.contains(place) else { return }
        if isOpen { openRuns.insert(graph.runs[place].key) } else { openRuns.remove(graph.runs[place].key) }
        rebuild()
    }

    /// Marks a box (`nil`: none). One that is inside a closed run of cheap operators is shown first: the run
    /// opens, and the picture is another one (the answer says so).
    @discardableResult
    public mutating func select(box index: Int?) -> Bool {
        guard let graph else { return false }
        selectedKey = index.flatMap { graph.boxes.indices.contains($0) ? graph.boxes[$0].key : nil }
        guard let index = selectedIndex, graph.boxes[index].isHidden, let run = graph.boxes[index].run else { return false }
        openRuns.insert(graph.runs[run].key)
        rebuild()
        return true
    }

    /// A click on a run of cheap operators opens it into its boxes; one on its header closes it.
    public mutating func toggle(run: Int) {
        guard let graph, graph.runs.indices.contains(run) else { return }
        let key = graph.runs[run].key
        if openRuns.contains(key) { openRuns.remove(key) } else { openRuns.insert(key) }
        // (A box that goes out of sight with its run is not the marked one any more.)
        if let selected = selectedIndex, graph.boxes[selected].run == run, graph.runs[run].isOpen { selectedKey = nil }
        rebuild()
    }

    /// A click on a box marks it and opens what DuckDB says about the operator, or closes it again.
    public mutating func toggle(box index: Int) {
        guard let graph, graph.boxes.indices.contains(index) else { return }
        let box = graph.boxes[index]
        selectedKey = box.key
        if box.hasDetails {
            if open.contains(box.key) { open.remove(box.key) } else { open.insert(box.key) }
        }
        rebuild()
    }

    /// A click at a point of the picture: on a run, on a box, or beside them (then nothing is marked).
    public mutating func click(x: Double, y: Double) {
        guard let graph else { return }
        if let run = graph.run(atX: x, y: y) { toggle(run: run) }
        else if let index = graph.box(atX: x, y: y) { toggle(box: index) }
        else { selectedKey = nil }
    }
}
