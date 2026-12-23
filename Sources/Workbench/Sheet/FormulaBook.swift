// Which cells of a sheet hold a formula, what each of them reads, and in what order they have to
// be calculated after a change. A table has no place for formulas (a cell is its value), so
// they are kept here, by the window, and never in the person's database.
import Foundation

/// Cells of one column with the same formula, each seen from its own row.
public struct FormulaRegion: Equatable, Sendable {
    public var column: Int
    public var node: FormulaNode
    public var rows: IndexSet
    /// Why cells are empty although they have a formula: it could not be calculated.
    public var error: String?
    /// All of them are, also those that could have a result: the table refused one of them, and they are written together.
    public var isEmptied: Bool

    public init(column: Int, node: FormulaNode, rows: IndexSet, error: String? = nil, isEmptied: Bool = false) {
        self.column = column
        self.node = node
        self.rows = rows
        self.error = error
        self.isEmptied = isEmptied
    }

    /// The rows of the region that read any of `changes` (rows by column).
    func reading(_ changes: [Int: IndexSet]) -> IndexSet {
        var found = IndexSet()
        for reference in node.references {
            for column in reference.columns {
                guard let changed = changes[column], !changed.isEmpty else { continue }
                found.formUnion(reading(changed, through: reference.rows))
                if found == rows { return found }
            }
        }
        return found
    }

    /// The same for one of the formula's references and one column.
    func reading(_ changed: IndexSet, through reference: FormulaReference.Rows) -> IndexSet {
        guard let first = rows.first, let last = rows.last else { return [] }
        var found = IndexSet()
        switch reference {
        case .all: return changed.isEmpty ? [] : rows
        case .span(.pinned(let one), .pinned(let other)): return changed.intersects(integersIn: min(one, other)...max(one, other)) ? rows : []
        case .span(.offset(let one), .offset(let other)):
            for range in changed.rangeView {
                let from = max(first, range.lowerBound - max(one, other)), to = min(last, range.upperBound - 1 - min(one, other))
                if from <= to { found.insert(integersIn: from...to) }
            }
        case .span(.pinned(let pinned), .offset(let distance)), .span(.offset(let distance), .pinned(let pinned)):
            if let below = changed.integerGreaterThanOrEqualTo(pinned) {
                let from = max(first, below - distance)
                if from <= last { found.insert(integersIn: from...last) }
            }
            if let above = changed.integerLessThanOrEqualTo(pinned) {
                let to = min(last, above - distance)
                if to >= first { found.insert(integersIn: first...to) }
            }
        }
        return found.intersection(rows)
    }

    /// Reads other rows than its own (or did, until they were deleted): the formula depends on where rows are.
    var readsOtherRows: Bool { node.hasLost || node.references.contains { $0.rows != .span(.offset(0), .offset(0)) } || node.usesPlace }
}

extension FormulaNode {
    /// Gives something else each time it is calculated.
    var isVolatile: Bool {
        if case .call(let name, _) = self, ["NOW", "TODAY", "RAND", "RANDBETWEEN"].contains(name) { return true }
        return children.contains(where: \.isVolatile)
    }
    /// ROW() and its kin.
    var usesPlace: Bool {
        if case .call("ROW", _) = self { return true }
        if case .call("ROWS", _) = self { return true }
        return children.contains(where: \.usesPlace)
    }
}

/// What has to be calculated together, in the order in which it has to be.
struct FormulaStep: Equatable {
    /// Places in `FormulaBook.regions`; more than one when columns take turns, row by row, in the order given.
    var regions: [Int]
    /// The rows of each region.
    var rows: [IndexSet]
    /// -1: every row needs the one above it first; 1: the one below; `nil`: rows do not need each other.
    var direction: Int?
}

public struct FormulaBook: Equatable, Sendable {
    public private(set) var regions: [FormulaRegion] = []

    public init(regions: [FormulaRegion] = []) { self.regions = regions }

    public var isEmpty: Bool { regions.isEmpty }

    public func index(row: Int, column: Int) -> Int? {
        regions.firstIndex { $0.column == column && $0.rows.contains(row) }
    }
    public func region(row: Int, column: Int) -> FormulaRegion? { index(row: row, column: column).map { regions[$0] } }

    /// The cells hold values from now on.
    public mutating func clear(column: Int, rows: IndexSet) {
        for index in regions.indices where regions[index].column == column { regions[index].rows.subtract(rows) }
        regions.removeAll { $0.rows.isEmpty }
    }

    /// The cells hold this formula from now on.
    public mutating func set(_ node: FormulaNode, column: Int, rows: IndexSet) {
        guard !rows.isEmpty else { return }
        clear(column: column, rows: rows)
        // (Cells that are empty because of others stay on their own: these may well have a result.)
        if let same = regions.firstIndex(where: { $0.column == column && $0.node == node && !$0.isEmptied }) { regions[same].rows.formUnion(rows) } else { regions.append(FormulaRegion(column: column, node: node, rows: rows)) }
    }

    mutating func setError(_ error: String?, at index: Int) {
        regions[index].error = error
        regions[index].isEmptied = false
    }

    /// Cells of a region are empty, because the table refused what they would have. (The others keep what they have, and
    /// their place in `regions`.)
    mutating func giveUp(_ rows: IndexSet, at index: Int, _ error: String) {
        let region = regions[index]
        if region.rows.subtracting(rows).isEmpty {
            regions[index].error = error
            regions[index].isEmptied = true
            return
        }
        regions[index].rows.subtract(rows)
        if let same = regions.firstIndex(where: { $0.column == region.column && $0.isEmptied && $0.node == region.node }) {
            regions[same].rows.formUnion(rows)
            regions[same].error = error
        } else { regions.append(FormulaRegion(column: region.column, node: region.node, rows: rows, error: error, isEmptied: true)) }
    }

    /// Cells with the same formula are together again, when they have been calculated.
    mutating func join() {
        var joined: [FormulaRegion] = []
        for region in regions {
            guard let same = joined.firstIndex(where: { $0.column == region.column && $0.isEmptied == region.isEmptied && $0.node == region.node }) else { joined.append(region); continue }
            joined[same].rows.formUnion(region.rows)
            joined[same].error = joined[same].error ?? region.error
        }
        if joined.count < regions.count { regions = joined }
    }

    /// Rows were added at the end: columns that are calculated in every row are calculated in them too.
    mutating func extend(to added: Range<Int>, except given: Set<Int>) {
        guard added.lowerBound > 0 else { return }
        for region in regions where !given.contains(region.column) && !region.rows.contains(added.lowerBound) {
            let same = regions.filter { $0.column == region.column && $0.node == region.node }
            if same.reduce(0, { $0 + $1.rows.count }) == added.lowerBound { set(region.node, column: region.column, rows: IndexSet(integersIn: added)) }
        }
    }

    /// Rows are gone; those below move up. A formula that pointed at a row that is gone has lost it.
    ///
    /// Of a formula that many rows share, "the row above" stays the row above, whichever that is now: a balance goes on.
    /// What is farther away is the same cell as before, for each of the rows.
    mutating func delete(rows deleted: IndexSet) {
        let gone = GoneRows(deleted)
        var result: [FormulaRegion] = []
        for region in regions {
            let left = region.rows.subtracting(deleted)
            guard !left.isEmpty else { continue }
            let sharesNeighbour = region.rows.count > 1 && region.node.readsNeighbours
            var places: [FormulaNode: Int] = [:]
            for ranges in sharesNeighbour ? [Array(left.rangeView)] : region.node.alike(left, gone: gone) {
                let node = region.node.after(deleting: gone, own: ranges[0].lowerBound, sharesNeighbour: sharesNeighbour)
                let place = places[node] ?? result.count
                if place == result.count {
                    places[node] = place
                    result.append(FormulaRegion(column: region.column, node: node, rows: [], error: region.error, isEmptied: region.isEmptied))
                }
                for range in ranges {
                    let start = gone.moved(range.lowerBound)
                    result[place].rows.insert(integersIn: start..<(start + range.count))
                }
            }
        }
        regions = result
    }

    // MARK: order

    /// Everything that has to be calculated after `changes` (rows by column), with the rows of `fresh`
    /// (rows by region: formulas that are new), in order.
    func steps(after changes: [Int: IndexSet], fresh: [Int: IndexSet] = [:]) throws -> [FormulaStep] {
        var changes = changes
        var steps: [FormulaStep] = []
        for group in groups() {
            let direction = try self.direction(of: group)
            var rows = group.map { regions[$0].reading(changes).union(fresh[$0] ?? []) }
            guard rows.contains(where: { !$0.isEmpty }) else { continue }
            // (All of its cells are empty because of some: when one is calculated again the others may have a result too.)
            for (index, region) in group.enumerated() where regions[region].isEmptied && !rows[index].isEmpty { rows[index] = regions[region].rows }
            if let direction {
                // From the first row that changes, everything that hangs on it.
                let ends = rows.compactMap { direction < 0 ? $0.first : $0.last }
                let start = direction < 0 ? ends.min()! : ends.max()!
                rows = group.map { direction < 0 ? regions[$0].rows.intersection(IndexSet(integersIn: start..<Int.max - 1)) : regions[$0].rows.intersection(IndexSet(integersIn: 0...start)) }
            }
            for (index, region) in group.enumerated() { changes[regions[region].column, default: []].formUnion(rows[index]) }
            steps.append(FormulaStep(regions: group, rows: rows, direction: direction))
        }
        return steps
    }

    private func reads(_ reader: Int, _ source: Int) -> Bool { !regions[reader].reading([regions[source].column: regions[source].rows]).isEmpty }

    /// The regions in the order of their dependencies; those that depend on each other are together (Tarjan's algorithm).
    private func groups() -> [[Int]] {
        let sources = regions.indices.map { reader in regions.indices.filter { reads(reader, $0) } }
        var number = [Int?](repeating: nil, count: regions.count), low = [Int](repeating: 0, count: regions.count)
        var onStack = [Bool](repeating: false, count: regions.count), stack: [Int] = [], groups: [[Int]] = [], next = 0
        func visit(_ region: Int) {
            number[region] = next
            low[region] = next
            next += 1
            stack.append(region)
            onStack[region] = true
            for source in sources[region] {
                if number[source] == nil { visit(source); low[region] = min(low[region], low[source]) } else if onStack[source] { low[region] = min(low[region], number[source]!) }
            }
            guard low[region] == number[region] else { return }
            var group: [Int] = []
            while let last = stack.popLast() {
                onStack[last] = false
                group.append(last)
                if last == region { break }
            }
            groups.append(group.sorted())
        }
        for region in regions.indices where number[region] == nil { visit(region) }
        // (A group comes out after everything it reads: that is the order to calculate in.)
        return groups.map { group in group.count == 1 ? group : withinRow(group) }
    }

    /// The order in which regions that take turns are calculated within one row.
    private func withinRow(_ group: [Int]) -> [Int] {
        var left = group, order: [Int] = []
        func sameRow(_ reader: Int, _ source: Int) -> Bool {
            reader != source && regions[reader].node.references.contains { reference in
                guard reference.columns.contains(regions[source].column), case .span(let first, let last) = reference.rows else { return false }
                return first == .offset(0) || last == .offset(0)
            }
        }
        while !left.isEmpty {
            guard let next = left.first(where: { reader in !left.contains { sameRow(reader, $0) } }) else { return group }
            order.append(next)
            left.removeAll { $0 == next }
        }
        return order
    }

    /// Whether the rows of regions that read themselves can be calculated one after the other, and which way.
    private func direction(of group: [Int]) throws -> Int? {
        var direction: Int?
        for (turn, reader) in group.enumerated() {
            for source in group where reads(reader, source) {
                let column = regions[source].column, isEarlier = (group.firstIndex(of: source) ?? 0) < turn
                for reference in regions[reader].node.references where reference.columns.contains(column) {
                    guard case .span(let first, let last) = reference.rows else { throw circular(reader) }
                    // (What holds for the first and the last of the rows that do read it holds for those between them.)
                    let readers = regions[reader].reading(regions[source].rows, through: reference.rows)
                    for row in [readers.first, readers.last].compactMap({ $0 }) {
                        let one = first.row(from: row), other = last.row(from: row)
                        let low = min(one, other), high = max(one, other)
                        if low == row, high == row, isEarlier { continue }
                        let way = high < row || (high == row && isEarlier) ? -1 : low > row || (low == row && isEarlier) ? 1 : 0
                        guard way != 0, direction == nil || direction == way else { throw circular(reader) }
                        direction = way
                    }
                }
            }
        }
        return direction
    }

    private func circular(_ region: Int) -> FormulaError {
        let cell = SheetAddress.cell(row: regions[region].rows.first ?? 0, column: regions[region].column)
        return FormulaError("The formula depends on its own result (at \(cell)).")
    }
}

// MARK: - Rows that go

/// Rows that are deleted, and where that leaves the others.
private struct GoneRows {
    let ranges: [Range<Int>]
    /// How many are gone before each of the ranges.
    private let before: [Int]

    init(_ rows: IndexSet) {
        ranges = Array(rows.rangeView)
        var count = 0
        before = ranges.map { range in
            defer { count += range.count }
            return count
        }
    }

    /// The last range that starts at the row or above it.
    private func index(_ row: Int) -> Int? {
        var low = 0, high = ranges.count
        while low < high {
            let middle = (low + high) / 2
            if ranges[middle].lowerBound <= row { low = middle + 1 } else { high = middle }
        }
        return low == 0 ? nil : low - 1
    }
    func contains(_ row: Int) -> Bool { index(row).map { ranges[$0].contains(row) } ?? false }
    /// Where the row is afterwards; for one that is gone, where the next one is that is not.
    func moved(_ row: Int) -> Int {
        guard let index = index(row) else { return row }
        return row - before[index] - min(ranges[index].count, row - ranges[index].lowerBound)
    }
}

private extension FormulaNode {
    /// The rows of the cells and ranges a formula refers to.
    var rowReferences: [(FormulaRow, FormulaRow)] {
        references.compactMap { if case .span(let first, let last) = $0.rows { return (first, last) } else { return nil } }
    }

    /// Everything that goes along with the row is next to it: the row itself, the one above or below, a stretch that ends there.
    var readsNeighbours: Bool {
        rowReferences.allSatisfy { first, last in
            switch (first, last) {
            case (.pinned, .pinned): return true
            case (.offset(let distance), .pinned), (.pinned, .offset(let distance)): return abs(distance) <= 1
            case (.offset(let one), .offset(let other)): return min(one, other) <= 1 && max(one, other) >= -1
            }
        }
    }

    /// The rows in parts for each of which the formula changes in the same way when rows are gone.
    func alike(_ rows: IndexSet, gone: GoneRows) -> [[Range<Int>]] {
        var starts = Set(gone.ranges.map(\.lowerBound))
        for (first, last) in rowReferences {
            for case .offset(let distance) in [first, last] {
                starts.insert(-distance)
                for range in gone.ranges {
                    // (An end of a range that is gone gives way to the nearest row that is not: that is another distance from each row.)
                    if first == last { starts.formUnion([range.lowerBound - distance, range.upperBound - distance]) } else { starts.formUnion((range.lowerBound...range.upperBound).map { $0 - distance }) }
                }
                for case .pinned(let pinned) in [first, last] { starts.formUnion([pinned - distance, pinned + 1 - distance]) }
            }
        }
        let sorted = starts.sorted()
        var parts: [[Range<Int>]] = [], next = 0, isNew = true
        for range in rows.rangeView {
            var from = range.lowerBound
            while from < range.upperBound {
                while next < sorted.count, sorted[next] <= from { next += 1; isNew = true }
                let to = next < sorted.count ? min(sorted[next], range.upperBound) : range.upperBound
                if isNew { parts.append([from..<to]) } else { parts[parts.count - 1].append(from..<to) }
                isNew = false
                from = to
            }
        }
        return parts
    }

    /// The formula of row `own` when the rows are gone.
    func after(deleting gone: GoneRows, own: Int, sharesNeighbour: Bool) -> FormulaNode {
        let place = gone.moved(own)
        func cell(_ row: FormulaRow) -> FormulaRow? {
            switch row {
            case .pinned(let pinned): return gone.contains(pinned) ? nil : .pinned(gone.moved(pinned))
            case .offset(let distance):
                let target = own + distance
                if sharesNeighbour || distance == 0 || target < 0 { return row }
                return gone.contains(target) ? nil : .offset(gone.moved(target) - place)
            }
        }
        /// An end that is gone gives way to the nearest row inside.
        func end(_ row: FormulaRow, isTop: Bool) -> (row: FormulaRow, place: Int) {
            let target = row.row(from: own), moved = target < 0 ? target : isTop ? gone.moved(target) : gone.moved(target + 1) - 1
            switch row {
            case .pinned: return (.pinned(max(0, moved)), moved)
            case .offset: return (sharesNeighbour || target < 0 ? row : .offset(moved - place), moved)
            }
        }
        func range(_ first: FormulaRow, _ last: FormulaRow) -> (FormulaRow, FormulaRow)? {
            let isDown = first.row(from: own) <= last.row(from: own)
            let one = end(first, isTop: isDown), other = end(last, isTop: !isDown)
            // (None of its rows is left. When an end goes along with the row, other rows may have some.)
            var isFixed = !sharesNeighbour
            if case .pinned = first, case .pinned = last { isFixed = true }
            guard !isFixed || (isDown ? one.place <= other.place : other.place <= one.place) else { return nil }
            return (one.row, other.row)
        }
        return mapped { node in
            switch node {
            case .cell(let column, let row): return cell(row).map { .cell(column, $0) } ?? .lost
            case .range(let first, let top, let last, let bottom): return range(top, bottom).map { .range(first, $0.0, last, $0.1) } ?? .lost
            default: return node
            }
        }
    }
}
