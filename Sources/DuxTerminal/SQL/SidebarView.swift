// The sidebar of a database window: the databases with their schemas, tables, views and
// columns as a list that opens and closes, with a line to narrow it by typing.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public protocol SidebarDelegate: AnyObject {
    /// A table or view was chosen: show its summary.
    func sidebar(_ sidebar: SidebarView, summarize path: [String])
    /// Open a query on it in a tab of its own.
    func sidebar(_ sidebar: SidebarView, query path: [String])
    func sidebar(_ sidebar: SidebarView, insert text: String)
    func sidebar(_ sidebar: SidebarView, detach database: String)
    func sidebarAttachDatabase(_ sidebar: SidebarView)
    func sidebarRefresh(_ sidebar: SidebarView)
    func sidebarWantsFocus(_ sidebar: SidebarView)
    /// Esc: the keyboard goes back to where the work is.
    func sidebarDidFinish(_ sidebar: SidebarView)
}

@MainActor
public final class SidebarView {
    public weak var delegate: SidebarDelegate?
    private var snapshot = CatalogSnapshot.empty
    private var current: CurrentNamespace?
    private var roots: [CatalogNode] = []
    private var expanded: Set<[String]> = []
    private var knownDatabases: Set<String> = []
    private var rows: [(node: CatalogNode, depth: Int)] = []
    private var selectedPath: [String]?
    private var scroll = 0
    private var visibleRows = 1
    private let filter = TextField(placeholder: "Filter")
    private var isFiltering = false
    private let syntax: SQLSyntax?
    public var isFocused = false
    /// Which rows are open and which is chosen, to be kept with the window.
    public var onStateChange: (() -> Void)?
    public var note: String?

    public init(syntax: SQLSyntax?) {
        self.syntax = syntax
    }

    public var expandedPaths: [[String]] { expanded.sorted { $0.joined(separator: "\u{1}") < $1.joined(separator: "\u{1}") } }
    public var selection: [String]? { selectedPath }

    public func restore(expanded paths: [[String]]?, selection: [String]?) {
        if let paths {
            expanded = Set(paths)
            knownDatabases = Set(paths.compactMap(\.first))
        }
        selectedPath = selection
        rebuild()
    }

    public func show(_ snapshot: CatalogSnapshot, current: CurrentNamespace?, opening: [[String]] = []) {
        self.snapshot = snapshot
        self.current = current
        for path in opening { expanded.insert(path) }
        rebuild()
    }

    private func rebuild() {
        roots = CatalogTree.roots(of: snapshot, filter: filter.text, current: current)
        // A database that is new to the list is shown open, down to its tables.
        for root in roots where !knownDatabases.contains(root.name) {
            knownDatabases.insert(root.name)
            for path in root.expansionPaths { expanded.insert(path) }
            for child in root.children where child.kind == .schema && root.children.count == 1 {
                for path in child.expansionPaths { expanded.insert(path) }
            }
        }
        var flat: [(CatalogNode, Int)] = []
        let narrowing = !filter.text.isEmpty
        func add(_ node: CatalogNode, _ depth: Int) {
            flat.append((node, depth))
            // While narrowing, everything that is left is shown open (but not the columns).
            let open = narrowing ? !node.isTableOrView || expanded.contains(node.path) : expanded.contains(node.path)
            guard node.isExpandable, open else { return }
            for child in node.children { add(child, depth + 1) }
        }
        for root in roots { add(root, 0) }
        rows = flat.map { (node: $0.0, depth: $0.1) }
    }

    private var selectedIndex: Int? {
        guard let selectedPath else { return nil }
        return rows.firstIndex { $0.node.path == selectedPath }
    }

    /// Shows a table in the list: opens what is above it and chooses it.
    public func reveal(path: [String]) {
        for length in 1..<max(1, path.count) { expanded.insert(Array(path.prefix(length))) }
        if !filter.text.isEmpty { filter.text = "" }
        rebuild()
        selectedPath = path
        if let index = selectedIndex { scrollTo(index) }
        onStateChange?()
    }

    private func scrollTo(_ index: Int) {
        if index < scroll { scroll = index }
        if index >= scroll + visibleRows { scroll = index - visibleRows + 1 }
    }

    // MARK: drawing

    private static func symbol(for node: CatalogNode) -> String {
        switch node.kind {
        case .database: return "◈"
        case .schema: return "§"
        case .table: return "▦"
        case .view: return "◫"
        case .column(let type):
            switch type {
            case .number: return "#"
            case .text: return "a"
            case .boolean: return "✓"
            case .temporal: return "◷"
            case .nested: return "{"
            case .binary: return "0"
            case .other: return "·"
            }
        }
    }

    public func draw(_ canvas: Canvas, in rect: Rect, theme: Theme) {
        let chrome = Style(fg: theme.text, bg: theme.chrome)
        canvas.fill(rect, chrome)
        guard rect.height > 2, rect.width > 6 else { return }
        var area = rect
        // The line to narrow the list.
        let top = area.takeTop(1)
        canvas.put(" ⌕ ", x: top.x, y: top.y, style: Style(fg: theme.tertiary, bg: theme.chrome))
        filter.onMouseDown = { [weak self] in
            guard let self else { return }
            self.isFiltering = true
            self.delegate?.sidebarWantsFocus(self)
        }
        filter.draw(canvas, in: Rect(x: top.x + 3, y: top.y, width: top.width - 4, height: 1), style: chrome, isFocused: isFocused && isFiltering, theme: theme)
        let footer = note != nil && area.height > 4 ? area.takeBottom(1) : .zero
        visibleRows = max(1, area.height)
        scroll = max(0, min(scroll, max(0, rows.count - visibleRows)))
        if rows.isEmpty {
            canvas.put(filter.text.isEmpty ? " No tables yet" : " Nothing has that name", x: area.x, y: area.y, style: Style(fg: theme.tertiary, bg: theme.chrome))
        }
        // The list as a whole: the wheel, and a press where no row is. (Before the rows: what
        // is drawn later is asked first, and a row answers its own presses.)
        canvas.hit(area) { [weak self] event in
            guard let self else { return false }
            switch event.kind {
            case .wheel(_, let dy):
                self.scroll = max(0, min(max(0, self.rows.count - self.visibleRows), self.scroll + dy * 3))
                return true
            case .down(.right):
                TUI.shared.present(MenuModal(items: self.menuItems(for: nil), at: event.position))
                return true
            case .down:
                self.isFiltering = false
                self.delegate?.sidebarWantsFocus(self)
                return true
            default: return false
            }
        }
        let selected = selectedIndex
        for line in 0..<area.height {
            let index = scroll + line
            guard index < rows.count else { break }
            let (node, depth) = rows[index]
            let isSelected = index == selected
            let rowRect = Rect(x: area.x, y: area.y + line, width: area.width, height: 1)
            let style = isSelected ? (isFocused && !isFiltering ? theme.selected : Style(fg: theme.text, bg: theme.selectionQuiet)) : chrome
            let quiet = isSelected && isFocused && !isFiltering ? style : Style(fg: theme.tertiary, bg: style.bg)
            canvas.fill(rowRect, style)
            var x = rowRect.x + 1 + depth * 2
            let isOpen = expanded.contains(node.path) || (!filter.text.isEmpty && !node.isTableOrView)
            let arrow = node.isExpandable ? (isOpen ? "▾" : "▸") : " "
            canvas.put(arrow, x: x, y: rowRect.y, style: quiet)
            x += 2
            let symbolColor: Color
            switch node.kind {
            case .database: symbolColor = theme.warning
            case .table, .view: symbolColor = theme.accent
            default: symbolColor = theme.tertiary
            }
            canvas.put(Self.symbol(for: node), x: x, y: rowRect.y, style: isSelected && isFocused && !isFiltering ? style : Style(fg: symbolColor, bg: style.bg))
            x += 2
            let room = rowRect.maxX - x - 1
            guard room > 0 else { continue }
            let detail = node.detail ?? ""
            let nameWidth = TextWidth.of(node.name)
            let name = TextWidth.truncated(node.name, to: room)
            canvas.put(name, x: x, y: rowRect.y, style: node.isCurrent ? style.bold : style)
            if !detail.isEmpty, room - nameWidth > 5 {
                canvas.putRight(TextWidth.truncated(detail, to: room - nameWidth - 2) + " ", right: rowRect.maxX, y: rowRect.y, style: quiet)
            }
            canvas.hit(rowRect) { [weak self] event in
                guard let self else { return false }
                switch event.kind {
                case .down(.left):
                    self.isFiltering = false
                    self.delegate?.sidebarWantsFocus(self)
                    self.selectedPath = node.path
                    if event.clicks >= 2, node.isTableOrView {
                        self.delegate?.sidebar(self, query: node.path)
                    } else if node.isTableOrView, event.position.x >= rowRect.x + 3 + depth * 2 {
                        self.delegate?.sidebar(self, summarize: node.path)
                    } else {
                        self.toggle(node)
                    }
                    self.onStateChange?()
                    return true
                case .down(.right):
                    self.isFiltering = false
                    self.delegate?.sidebarWantsFocus(self)
                    self.selectedPath = node.path
                    TUI.shared.present(MenuModal(items: self.menuItems(for: node), at: event.position))
                    return true
                default: return false
                }
            }
        }
        if let note, !footer.isEmpty {
            canvas.put(" " + TextWidth.truncated(note, to: footer.width - 2), x: footer.x, y: footer.y, style: Style(fg: theme.secondary, bg: theme.chrome))
        }
    }

    private func toggle(_ node: CatalogNode) {
        guard node.isExpandable else { return }
        let paths = node.expansionPaths
        if expanded.contains(node.path) { for path in paths { expanded.remove(path) } } else { for path in paths { expanded.insert(path) } }
        rebuild()
    }

    public func menuItems(for node: CatalogNode?) -> [MenuItem] {
        var items: [MenuItem] = []
        if let node {
            let name = node.sqlName(syntax: syntax, current: current)
            if node.isTableOrView {
                items.append(MenuItem("Show Summary") { [weak self] in
                    guard let self else { return }
                    self.delegate?.sidebar(self, summarize: node.path)
                })
                items.append(MenuItem("Query in New Tab") { [weak self] in
                    guard let self else { return }
                    self.delegate?.sidebar(self, query: node.path)
                })
            }
            items.append(MenuItem("Insert Name into Editor") { [weak self] in
                guard let self else { return }
                self.delegate?.sidebar(self, insert: name)
            })
            items.append(MenuItem("Copy Name") { TUI.shared.copy(name) })
            if case .database(let isMain, _, _) = node.kind, !isMain {
                items.append(.separator)
                items.append(MenuItem("Detach “\(node.name)”") { [weak self] in
                    guard let self else { return }
                    self.delegate?.sidebar(self, detach: node.name)
                })
            }
            items.append(.separator)
        }
        items.append(MenuItem("Attach Database…") { [weak self] in
            guard let self else { return }
            self.delegate?.sidebarAttachDatabase(self)
        })
        items.append(MenuItem("Refresh") { [weak self] in
            guard let self else { return }
            self.delegate?.sidebarRefresh(self)
        })
        return items
    }

    // MARK: keys

    public func key(_ event: KeyEvent) -> Bool {
        if isFiltering {
            switch event.code {
            case .escape:
                if filter.text.isEmpty { isFiltering = false } else { filter.text = ""; rebuild() }
                return true
            case .enter, .down:
                isFiltering = false
                if selectedIndex == nil, let first = rows.first { selectedPath = first.node.path }
                return true
            case .tab: return false
            default:
                let before = filter.text
                let taken = filter.key(event)
                if filter.text != before {
                    rebuild()
                    scroll = 0
                    // The first table or view that is left is chosen.
                    selectedPath = (rows.first { $0.node.isTableOrView } ?? rows.first)?.node.path
                }
                return taken
            }
        }
        let index = selectedIndex
        switch event.code {
        case .up:
            guard !rows.isEmpty else { return true }
            if let index, index == 0 { isFiltering = true; return true }
            let next = max(0, (index ?? rows.count) - 1)
            selectedPath = rows[next].node.path
            scrollTo(next)
        case .down:
            guard !rows.isEmpty else { return true }
            let next = min(rows.count - 1, (index ?? -1) + 1)
            selectedPath = rows[next].node.path
            scrollTo(next)
        case .pageUp, .pageDown:
            guard !rows.isEmpty else { return true }
            let step = event.code == .pageUp ? -visibleRows : visibleRows
            let next = max(0, min(rows.count - 1, (index ?? 0) + step))
            selectedPath = rows[next].node.path
            scrollTo(next)
        case .home:
            if let first = rows.first { selectedPath = first.node.path; scroll = 0 }
        case .end:
            if let last = rows.last { selectedPath = last.node.path; scrollTo(rows.count - 1) }
        case .right:
            guard let index else { return true }
            let node = rows[index].node
            if node.isExpandable, !expanded.contains(node.path) { toggle(node) } else if index + 1 < rows.count, rows[index + 1].depth > rows[index].depth {
                selectedPath = rows[index + 1].node.path
                scrollTo(index + 1)
            }
        case .left:
            guard let index else { return true }
            let node = rows[index].node
            if node.isExpandable, expanded.contains(node.path) { toggle(node) } else if let parent = node.parent {
                selectedPath = parent.path
                if let at = selectedIndex { scrollTo(at) }
            }
        case .enter:
            guard let index else { return true }
            let node = rows[index].node
            if node.isTableOrView {
                if event.modifiers.isEmpty { delegate?.sidebar(self, summarize: node.path) } else { delegate?.sidebar(self, query: node.path) }
            } else if case .column = node.kind {
                delegate?.sidebar(self, insert: node.sqlName(syntax: syntax, current: current))
            } else {
                toggle(node)
            }
        case .character(" ") where event.modifiers.isEmpty:
            if let index { toggle(rows[index].node) }
        case .escape:
            delegate?.sidebarDidFinish(self)
        case .character("/") where event.modifiers.isEmpty:
            isFiltering = true
        case .character(let character) where event.modifiers.subtracting(.shift).isEmpty && (character.isLetter || character.isNumber || character == "_"):
            // Typing narrows the list.
            isFiltering = true
            _ = filter.key(event)
            rebuild()
            selectedPath = (rows.first { $0.node.isTableOrView } ?? rows.first)?.node.path
        default: return false
        }
        onStateChange?()
        return true
    }

    public func paste(_ text: String) {
        isFiltering = true
        filter.paste(text)
        rebuild()
    }

    /// The node that is chosen, for the menu's commands.
    public var selectedNode: CatalogNode? { selectedIndex.map { rows[$0].node } }
}
