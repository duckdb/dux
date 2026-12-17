// The sidebar and the summary of a table as a window shows them that is not made of the Mac's views (dux for
// Windows): the catalog's tree (CatalogTree) with what is open in it, each row's words, its menu and what each
// item of the menu does, and the summary's parts, as plain values that go through the core's interface as JSON.
// The rules are the ones of the Mac's sidebar (Sources/DuckDB/Window/SidebarViewController.swift): what is open
// at first, what a filter opens, what a row says, what its menu holds.
import DuckDBEngine
import Foundation

@MainActor
public struct SidebarOutline {
    /// A schema with more tables than this is not opened by itself; a table cut down to the columns a filter
    /// matches is opened when it has no more than `matchedColumnLimit` of them.
    public static let openSchemaLimit = 200
    public static let matchedColumnLimit = 12

    public private(set) var filter = ""
    /// The paths of the rows that are open (a database whose one schema has no row of its own: both paths).
    public private(set) var expanded: Set<[String]> = []
    private var seen: Set<String> = []
    private var beforeFilter: Set<[String]>?
    private var current: CurrentNamespace?

    public init() {}

    public mutating func setFilter(_ text: String) {
        let new = text.trimmingCharacters(in: .whitespaces)
        if filter.isEmpty, !new.isEmpty { beforeFilter = expanded }
        if !filter.isEmpty, new.isEmpty, let kept = beforeFilter { expanded = kept; beforeFilter = nil }
        filter = new
    }

    public mutating func setExpanded(_ open: Bool, _ node: CatalogNode) {
        for path in node.expansionPaths { if open { expanded.insert(path) } else { expanded.remove(path) } }
    }

    /// The tree for a catalog, with what is open in it now: every database when it is first there, with every
    /// schema of it that is not huge; under a filter everything that leads to a match; the database and schema
    /// in use whenever they change.
    public mutating func roots(of snapshot: CatalogSnapshot, current: CurrentNamespace?) -> [CatalogNode] {
        let roots = CatalogTree.roots(of: snapshot, filter: filter, current: current)
        if !filter.isEmpty {
            for root in roots {
                expanded.formUnion(root.expansionPaths)
                for schema in CatalogTree.schemaRows(of: root) {
                    expanded.formUnion(schema.expansionPaths)
                    guard schema.children.count <= Self.openSchemaLimit else { continue }
                    let whole = Dictionary(uniqueKeysWithValues: snapshot.databases.first { $0.name == root.name }?.schemas
                        .first { $0.name == (schema.schemaPath?.last ?? "") }?.tables.map { ($0.name, $0.columns.count) } ?? [])
                    for table in schema.children where table.children.count <= Self.matchedColumnLimit && table.children.count < (whole[table.name] ?? 0) {
                        expanded.insert(table.path)
                    }
                }
            }
            return roots
        }
        // (A database is opened once, when it is first there: the ones at the start, and one that is attached or
        // made of dropped files later. What the person closes afterwards stays closed.)
        for root in roots where !seen.contains(root.name) {
            seen.insert(root.name)
            do {
                expanded.formUnion(root.expansionPaths)
                for schema in CatalogTree.schemaRows(of: root) where !schema.children.isEmpty && schema.children.count <= Self.openSchemaLimit {
                    expanded.formUnion(schema.expansionPaths)
                }
            }
        }
        if current != self.current {
            self.current = current
            if let current { expanded.insert([current.database]); expanded.insert([current.database, current.schema]) }
        }
        // A database that is the only one is always open.
        if roots.count == 1, let only = roots.first, only.isMainDatabase { expanded.formUnion(only.expansionPaths) }
        return roots
    }

    /// The row that was asked for from outside the tree (Go to Definition in the editor), and the how-manieth
    /// asking it was: the window selects that row and brings it into sight once for each.
    public private(set) var revealed: (path: [String], count: Int)?

    /// Shows the table or view at this path (database, schema, name), as asked for from the editor: what it stands
    /// in is opened; a filter that hides it is cleared (the person asked for this table, not for the filter).
    /// The Mac's `SidebarViewController.reveal(path:)`. False, and nothing changed: the catalog has no such table.
    public mutating func reveal(_ path: [String], in snapshot: CatalogSnapshot, current: CurrentNamespace?) -> Bool {
        // (A row knows the row it stands in only while the tree is held: `roots` stays until the end.)
        var roots = CatalogTree.roots(of: snapshot, filter: filter, current: current)
        if node(at: path, in: roots) == nil, !filter.isEmpty {
            let whole = CatalogTree.roots(of: snapshot, filter: "", current: current)
            guard node(at: path, in: whole)?.isTableOrView == true else { return false }
            setFilter("")
            roots = whole
        }
        guard let found = node(at: path, in: roots), found.isTableOrView else { return false }
        var above = found.parent
        while let row = above {
            expanded.formUnion(row.expansionPaths)
            above = row.parent
        }
        revealed = (path, (revealed?.count ?? 0) + 1)
        return true
    }

    public func node(at path: [String], in roots: [CatalogNode]) -> CatalogNode? {
        func find(_ nodes: [CatalogNode]) -> CatalogNode? {
            for node in nodes {
                if node.path == path { return node }
                if path.starts(with: node.path), node.isExpandable, let found = find(node.children) { return found }
            }
            return nil
        }
        return find(roots)
    }

    // MARK: rows

    public static func kindName(_ node: CatalogNode) -> String {
        switch node.kind {
        case .database: return "database"
        case .schema: return "schema"
        case .table: return "table"
        case .view: return "view"
        case .column: return "column"
        }
    }

    /// What the row says at its right end: a count, a type, or that the database is the one in use.
    public static func detail(of node: CatalogNode) -> String {
        if case .database(_, let readOnly, _) = node.kind, node.isCurrent { return readOnly ? "in use · read-only" : "in use" }
        return node.detail ?? ""
    }

    /// What a screen reader says for the row.
    public static func label(of node: CatalogNode) -> String {
        var description = ""
        switch node.kind {
        case .database: description = (node.isCurrent ? "Current database" : "Database")
        case .schema: description = node.isCurrent ? "Current schema" : "Schema"
        case .table: description = "Table"
        case .view: description = "View"
        case .column: description = "Column"
        }
        var label = "\(description) \(node.name)"
        if let folded = node.foldedSchema { label += ", schema \(folded)," }
        let detail = detail(of: node)
        if !detail.isEmpty { label += ", \(detail)" }
        return label
    }

    public static func tooltip(of node: CatalogNode) -> String {
        switch node.kind {
        case .table, .view: return node.path.joined(separator: ".") + (node.table?.comment.map { "\n" + $0 } ?? "")
        default: return ""
        }
    }

    private func row(_ node: CatalogNode) -> [String: Any] {
        var out: [String: Any] = ["path": node.path, "kind": Self.kindName(node), "name": node.name, "detail": Self.detail(of: node), "current": node.isCurrent,
                                  "label": Self.label(of: node), "tooltip": Self.tooltip(of: node), "expandable": node.isExpandable]
        if let folded = node.foldedSchema { out["schema"] = folded }
        if case .column(let kind) = node.kind { out["class"] = "\(kind)" }
        let open = node.isExpandable && expanded.contains(node.path)
        out["expanded"] = open
        // (What is shut is not sent: a table's columns arrive when it is opened.)
        out["children"] = open ? node.children.map(row) : []
        out["hasChildren"] = node.isExpandable && (open ? true : Self.hasChildren(node))
        return out
    }

    private static func hasChildren(_ node: CatalogNode) -> Bool {
        if let table = node.table { return !table.columns.isEmpty }
        return !node.children.isEmpty
    }

    /// The rows of the tree, those of open rows inside them, and what is said when a filter leaves nothing.
    public func rows(_ roots: [CatalogNode]) -> [String: Any] {
        var out: [String: Any] = ["filter": filter, "nodes": roots.map(row)]
        if roots.isEmpty, !filter.isEmpty { out["notice"] = "No table or column matches “\(filter)”." }
        if let revealed { out["select"] = ["path": revealed.path, "count": revealed.count] as [String: Any] }
        return out
    }

    // MARK: the menu of a row

    public enum Action: String, Sendable { case query, preview, summarize, insert, copyName, copySelect, definition, detach, attach }

    /// The menu of a row (`nil`: of the empty space under the rows): titles as the Mac's, "-" for a separator.
    public static func menu(of node: CatalogNode?) -> [[String: Any]] {
        func item(_ action: Action, _ title: String) -> [String: Any] { ["id": action.rawValue, "title": title] }
        let separator: [String: Any] = ["id": "-", "title": ""]
        var items: [[String: Any]] = []
        if let node {
            if node.isTableOrView {
                items += [item(.query, "Query in New Tab"), item(.preview, "Preview Data"), item(.summarize, "Summarize"), separator,
                          item(.insert, "Insert Name into Editor"), item(.copyName, "Copy Name"), item(.copySelect, "Copy SELECT Statement"), item(.definition, "Show Definition"), separator]
            } else {
                items += [item(.insert, "Insert Name into Editor"), item(.copyName, "Copy Name"), separator]
            }
            if case .database(let isMain, _, _) = node.kind, !isMain { items.append(item(.detach, "Detach “\(node.name)”")) }
        }
        items.append(item(.attach, "Attach Database…"))
        return items
    }

    /// The name of a row as a statement writes it: a table or view from where the tab stands, anything else quoted.
    public static func name(of node: CatalogNode, syntax: SQLSyntax?, current: CurrentNamespace?) -> String {
        node.isTableOrView ? node.sqlName(syntax: syntax, current: current) : SQLText.quoted(node.name, syntax: syntax)
    }

    /// "Copy SELECT Statement": every column by name.
    public static func select(of node: CatalogNode, syntax: SQLSyntax?, current: CurrentNamespace?) -> String? {
        guard let table = node.table else { return nil }
        return SQLText.select(columns: table.columns.map(\.name), from: node.sqlName(syntax: syntax, current: current), syntax: syntax)
    }

    /// "Summarize": the statement of the new tab, and its title.
    public static func summarize(_ node: CatalogNode, syntax: SQLSyntax?, current: CurrentNamespace?) -> (text: String, title: String) {
        ("SUMMARIZE \(node.sqlName(syntax: syntax, current: current));", "Summary of \(node.name)")
    }
}

/// The small drawing at the end of a column's line in a table's summary: how its values are spread. Of a number
/// or a date the histogram; of anything else the most frequent values as shares of one bar, where some value occurs
/// more than once. The Mac's view and the window of Windows draw what this says.
public struct ColumnSpread: Equatable {
    public enum Kind: Equatable {
        /// Each bin's height, 1 for the fullest.
        case bars([Double])
        /// The most frequent values (five at most), each as its share of the rows; the rest of the bar is all others.
        case shares([Double])
    }
    public var kind: Kind
    /// What the drawing says, in words (for a screen reader, and as its tooltip).
    public var spoken: String

    public init?(_ card: ColumnCard) {
        guard let summary = card.summary else { return nil }
        if let histogram = card.histogram, !histogram.bins.isEmpty {
            let most = max(1, histogram.bins.map(\.count).max() ?? 1)
            kind = .bars(histogram.bins.map { Double($0.count) / Double(most) })
            let ends = card.histogramEnds
            let peak = histogram.bins.firstIndex { $0.count == most } ?? 0
            spoken = "Histogram from \(ends[0]) to \(ends[1]); most values in bin \(peak + 1) of \(histogram.bins.count)"
        } else if card.column.typeClass != .number, card.column.typeClass != .temporal, let top = card.topValues, ColumnCardOutline.isTelling(top), summary.rowCount > 0 {
            let entries = top.entries.prefix(5)
            kind = .shares(entries.map { Double($0.count) / Double(summary.rowCount) })
            spoken = "Most frequent: " + entries.map { "\(CellText.oneLine($0.value ?? "NULL")) \(Words.percent(Double($0.count) / Double(summary.rowCount)))" }.joined(separator: ", ")
        } else {
            return nil
        }
    }
}

/// The summary of a table or view (TableSummaryModel), in the words of the Mac's view of it.
@MainActor
public enum SummaryOutline {
    public static func facts(_ model: TableSummaryModel, target: TableSummaryTarget) -> String {
        var facts = [target.kind == .view ? "View" : "Table"]
        if let files = model.fileCount { facts.append(Words.files(files)) }
        switch model.rowCount {
        case .exact(let count): facts.append(Words.rows(count))
        case .estimate(let count), .counting(let count?): facts.append("about " + Words.rows(count))
        case .unknown, .counting(nil): break
        }
        facts.append(Words.columns(target.columns.count))
        if target.databasePath == nil, !target.isMainDatabase { facts.append("in memory") }
        return facts.joined(separator: " · ")
    }

    private static func words(_ state: TableSummaryModel.SectionState) -> (name: String, message: String) {
        switch state {
        case .idle: return ("idle", "")
        case .loading: return ("loading", "")
        case .ready: return ("ready", "")
        case .notPreviewed(let why): return ("notPreviewed", why)
        case .failed(let why): return ("failed", why)
        }
    }

    /// `nil` when no summary is shown. `describe`: the core's description of the first rows' result.
    public static func summary(_ model: TableSummaryModel, selected: Bool, describe: (ResultSlot) -> [String: Any]) -> [String: Any]? {
        guard let target = model.target else { return nil }
        var out: [String: Any] = ["name": target.name, "title": target.qualifiedName, "kind": target.kind == .view ? "view" : "table", "path": target.path,
                                  "facts": facts(model, target: target), "selected": selected, "tooltip": "Summary of \(target.name): the next table or view clicked takes this tab.",
                                  "label": "Summary of \(target.name)"]
        if case .counting = model.rowCount { out["counting"] = true }
        if let comment = model.comment { out["comment"] = comment }

        // The columns: from the catalog at once, their profile as it arrives.
        let cards = model.statistics.cards
        let hasComments = target.columns.contains { $0.comment != nil }
        out["columns"] = target.columns.enumerated().map { index, column -> [String: Any] in
            let card = cards.indices.contains(index) && cards[index].column.name == column.name ? cards[index] : cards.first { $0.column.name == column.name }
            var row: [String: Any] = ["name": column.name, "type": CatalogTree.shortType(column.typeName), "fullType": column.typeName + (column.isNullable ? "" : " NOT NULL"),
                                      "comment": column.comment ?? ""]
            if let summary = card?.summary {
                row["nulls"] = summary.nullCount == 0 ? "none" : Words.percent(summary.nullFraction)
                row["present"] = 1 - summary.nullFraction
                row["distinct"] = model.exactDistinct[column.name].map(Words.compact) ?? (summary.isDistinctCountExact ? "" : "≈ ") + Words.compact(summary.approximateDistinctCount)
                if let low = card?.minimumText, let high = card?.maximumText { row["values"] = low == high ? low : "\(low) – \(high)" }
            }
            if let spread = card.flatMap(ColumnSpread.init) {
                switch spread.kind {
                case .bars(let bars): row["bars"] = bars
                case .shares(let shares): row["shares"] = shares
                }
                row["spread"] = spread.spoken
            }
            return row
        }
        out["captions"] = ["Name", "Type"] + (hasComments ? ["Comment"] : []) + ["NULLs", "Distinct", "Values", "Distribution"]
        switch model.profileState {
        case .ready: out["basis"] = "profile of " + model.profileBasis
        case .loading: out["basis"] = "reading…"
        case .notPreviewed: out["basis"] = "not profiled"
        case .failed, .idle: out["basis"] = ""
        }

        // The rows.
        let rows = words(model.rowsState)
        out["rowsState"] = rows.name
        switch model.rowsState {
        case .ready:
            let count = model.rows?.current.rowCount ?? 0
            let complete = model.rows?.current.isComplete ?? true
            out["rowsTitle"] = count == 0 ? "No rows" : complete && count <= TableSummaryModel.rowLimit ? "All \(Words.rows(count))" : "First \(Words.rows(count))"
            if let slot = model.rows, count > 0 {
                var result = describe(slot)
                result["target"] = "summary"
                out["result"] = result
            }
        case .loading, .idle:
            out["rowsTitle"] = "First rows"
            out["rowsMessage"] = "Reading the first rows…"
        case .notPreviewed, .failed:
            out["rowsTitle"] = "First rows"
            out["rowsMessage"] = rows.message
            if case .notPreviewed = model.rowsState { out["runAnyway"] = "Run" }
        }

        if let definition = model.definition { out["definition"] = definition }
        out["definitionOpen"] = target.kind == .view
        return out
    }
}
