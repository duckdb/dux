import DuckDBEngine
import Foundation

/// A line below an expanded cell. Formatting is deferred until the line scrolls into view.
public struct InlineNestedLine {
    fileprivate let node: NestedNode
    public var id: ObjectIdentifier { ObjectIdentifier(node) }
    public let depth: Int
    fileprivate var summary: String?
    /// Set for the line under the first elements of a long value, which shows more of them when it is
    /// chosen: how many of `node`'s children stand above it, and what it says ("… 1,234 more").
    fileprivate var more: (shown: Int, text: String)?
    public var isMore: Bool { more != nil }
    public var isExpanded: Bool { summary != nil }
    public var label: [NestedRun] {
        if let more { return [NestedRun(more.text, .more)] }
        return node.label
    }
    public var preview: [NestedRun] {
        if more != nil { return [] }
        if let container = summary ?? node.collapsedContainer { return [NestedRun(container, .more)] }
        return node.isNote ? [] : node.preview
    }
    public var text: [NestedRun] {
        guard more == nil, !node.isNote, !label.isEmpty else { return label + preview }
        if label.count == 1, label[0].role == .more {
            return [NestedRun("[\(label[0].text)]  ", .more)] + preview
        }
        return label + [NestedRun(": ", .punctuation)] + preview
    }
    public var hasChildren: Bool { more == nil && node.isContainer }
}

/// What is expanded in the cells of one result. It is remembered by the row of the result (`ResultPage.rowID`),
/// not by the place a row has on screen: the same result in another order (`show`) keeps it with its rows.
/// Every column of a result row shares the space needed by its tallest open cell.
@MainActor public final class InlineNestedGrid {
    private final class Expansion {
        var lines: [InlineNestedLine] = []
        var header: String?
        var root: NestedNode?
        var load: Task<Void, Never>?
        deinit { load?.cancel() }
    }

    private var handle: ResultHandle
    /// By the row of the result, then by column.
    private var cells: [Int: [Int: Expansion]] = [:]
    /// Called with the cell that changed, as it lies in the handle; with `nil` when the place is not known
    /// (a value that arrived after the order changed): then any row on screen may have changed.
    public var onChange: ((GridCell?) -> Void)?
    /// Which row of the result the row at a place of the handle is; `nil` while that is not known (its page
    /// is not there). A handle in the result's own order needs none.
    public var rowID: (Int) -> Int? = { $0 }

    public init(handle: ResultHandle) { self.handle = handle }

    /// The same result through another handle (sorted): what is expanded stays with its rows.
    public func show(_ handle: ResultHandle) { self.handle = handle }

    private func expansion(_ cell: GridCell) -> Expansion? {
        guard !cells.isEmpty, let id = rowID(cell.row) else { return nil }
        return cells[id]?[cell.column]
    }

    public func isExpanded(_ cell: GridCell) -> Bool { expansion(cell) != nil }
    public func lines(_ cell: GridCell) -> [InlineNestedLine] { expansion(cell)?.lines ?? [] }
    private var lineCounts: [Int: Int] = [:]
    public private(set) var extraLineCount = 0

    public func lineCount(row: Int) -> Int {
        guard !lineCounts.isEmpty, let id = rowID(row) else { return 0 }
        return lineCounts[id] ?? 0
    }
    public func header(_ cell: GridCell) -> String? { expansion(cell)?.header }

    /// Of a long list, map or object this many members are shown at first; the line under them shows
    /// `moreItems` more each time it is chosen.
    public nonisolated static let firstItems = 50
    public nonisolated static let moreItems = 200
    /// Expanding every level at once stops opening further levels after about this many lines.
    public static let expandAllLimit = 1_000

    /// Expands or collapses the cell.
    /// - Parameter all: expand, with every level inside open as well (an expanded cell stays expanded).
    public func toggleRoot(_ cell: GridCell, value: NestedValue, isPartial: Bool, all: Bool = false) {
        guard let id = rowID(cell.row) else { return }
        if all, let expansion = expansion(cell) {
            // (A value that is still being read is opened whole when it arrives.)
            guard let root = expansion.root else { return }
            Self.open(root, in: expansion, all: true)
            changed(id, at: cell)
            return
        }
        if isExpanded(cell) {
            cells[id]?.removeValue(forKey: cell.column)
            if cells[id]?.isEmpty == true { cells.removeValue(forKey: id) }
            changed(id, at: cell)
            return
        }
        guard handle.columns.indices.contains(cell.column), (0..<handle.rowCount).contains(cell.row) else { return }
        let column = handle.columns[cell.column]
        let expansion = Expansion()
        expansion.header = column.shortTypeName
        cells[id, default: [:]][cell.column] = expansion
        if isPartial {
            expansion.lines = [Self.message("Loading…")]
            expansion.load = Task { [weak self, weak expansion, handle] in
                let whole = try? await handle.inspectedCell(row: cell.row, column: cell.column)
                guard !Task.isCancelled, let self, let expansion, cells[id]?[cell.column] === expansion else { return }
                if let whole { Self.open(whole, column: column, in: expansion, all: all) }
                else { expansion.lines = [Self.message("Could not read this value")] }
                changed(id, at: self.handle === handle ? cell : nil)
            }
        } else {
            Self.open(value, column: column, in: expansion, all: all)
        }
        changed(id, at: cell)
    }

    private static func open(_ value: NestedValue, column: ResultColumn, in expansion: Expansion, all: Bool) {
        open(NestedNode(label: [], value: value, path: SQLText.quoted(column.name), childLimit: NestedOutline.childLimit), in: expansion, all: all)
    }

    private static func open(_ root: NestedNode, in expansion: Expansion, all: Bool) {
        expansion.root = root
        var budget = all ? expandAllLimit : 0
        let (lines, summary) = rows(of: root, depth: 0, budget: &budget)
        if lines.isEmpty {
            // A VARIANT can hold a scalar or an empty container.
            expansion.lines = [InlineNestedLine(node: root, depth: 0)]
        } else {
            expansion.header = summary
            expansion.lines = lines
        }
    }

    /// The lines for the children of a container from the `start`th on, at most `take` of them and then a
    /// line that offers more; and what the container says of itself when it is open ("[3 items]").
    /// While `budget` lasts, the containers among them are open as well, and theirs.
    private static func rows(of node: NestedNode, depth: Int, from start: Int = 0, take: Int = firstItems, budget: inout Int) -> (lines: [InlineNestedLine], summary: String) {
        let children = node.children(folding: false)
        // (Beyond what a node lists at all, its last child is a note that says so.)
        let listed = children.last?.isNote == true ? children.count - 1 : children.count
        let end = min(listed, start + take)
        var lines: [InlineNestedLine] = []
        for child in children[min(start, end)..<end] {
            var line = InlineNestedLine(node: child, depth: depth)
            budget -= 1
            guard budget > 0, child.isContainer else { lines.append(line); continue }
            let inner = rows(of: child, depth: depth + 1, budget: &budget)
            line.summary = inner.summary
            lines.append(line)
            lines += inner.lines
        }
        if end < listed {
            let count = node.childCount ?? listed
            let text = "… " + Words.count(count - end) + (node.childCount == nil && listed < children.count ? "+" : "") + " more"
            lines.append(InlineNestedLine(node: node, depth: depth, more: (end, text)))
        } else if listed < children.count {
            lines.append(InlineNestedLine(node: children[listed], depth: depth))
        }
        return (lines, node.summary(children: children))
    }

    private static func message(_ text: String) -> InlineNestedLine {
        InlineNestedLine(node: NestedNode(label: [NestedRun(text, .more)], value: .truncated, path: "", childLimit: 0, isNote: true), depth: 0)
    }

    /// Expands or collapses the line; a line that offers more of a long value shows more of it.
    /// - Parameter all: expand, with every level inside open as well.
    public func toggleChild(_ cell: GridCell, at index: Int, all: Bool = false) {
        guard let id = rowID(cell.row), let expansion = cells[id]?[cell.column], expansion.lines.indices.contains(index) else { return }
        let line = expansion.lines[index]
        var budget = all ? Self.expandAllLimit : 0
        if let more = line.more {
            expansion.lines.replaceSubrange(index...index, with: Self.rows(of: line.node, depth: line.depth, from: more.shown, take: Self.moreItems, budget: &budget).lines)
            changed(id, at: cell)
            return
        }
        guard line.hasChildren else { return }
        let start = index + 1
        if line.isExpanded {
            var end = start
            while end < expansion.lines.count, expansion.lines[end].depth > line.depth { end += 1 }
            expansion.lines.removeSubrange(start..<end)
            expansion.lines[index].summary = nil
        }
        if all || !line.isExpanded {
            let inner = Self.rows(of: line.node, depth: line.depth + 1, budget: &budget)
            expansion.lines[index].summary = inner.summary
            expansion.lines.insert(contentsOf: inner.lines, at: start)
        }
        changed(id, at: cell)
    }

    private func changed(_ id: Int, at cell: GridCell?) {
        let lines = cells[id]?.values.lazy.map { $0.lines.count }.max() ?? 0
        extraLineCount += lines - (lineCounts[id] ?? 0)
        lineCounts[id] = lines == 0 ? nil : lines
        onChange?(cell)
    }
}
