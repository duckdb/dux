// Menus: the bar at the top of the screen with its menus under it, and the menu that opens
// where the right mouse button is pressed. An item is a value; what a menu holds is asked
// for when it opens, so that it says how things are at that moment.
import Foundation
import TerminalKit

public struct MenuItem {
    public var title: String
    /// How its key is written beside it ("Ctrl+R").
    public var shortcut: String
    /// The keys that choose it without the menu.
    public var keys: [KeyEvent]
    public var isEnabled: Bool
    public var isChecked: Bool
    public var isSeparator = false
    public var submenu: [MenuItem]?
    public var action: (@MainActor () -> Void)?

    public init(_ title: String, shortcut: String = "", keys: [KeyEvent] = [], isEnabled: Bool = true, isChecked: Bool = false,
                submenu: [MenuItem]? = nil, action: (@MainActor () -> Void)? = nil) {
        self.title = title
        self.shortcut = shortcut
        self.keys = keys
        self.isEnabled = isEnabled && (action != nil || submenu != nil)
        self.isChecked = isChecked
        self.submenu = submenu
        self.action = action
    }

    public static var separator: MenuItem {
        var item = MenuItem("")
        item.isSeparator = true
        item.isEnabled = false
        return item
    }

    /// A line that only says something.
    public static func note(_ title: String) -> MenuItem { MenuItem(title) }
}

public struct Menu {
    public var title: String
    public var items: [MenuItem]
    public init(_ title: String, _ items: [MenuItem]) {
        self.title = title
        self.items = items
    }
}

/// An open menu (and the submenus that open from it). With `bar`, ← and → go to the menus beside it.
@MainActor
public final class MenuModal: Modal {
    private struct Level {
        var items: [MenuItem]
        var selected: Int?
        var origin: Point
        var rect = Rect.zero
    }

    private var levels: [Level]
    /// The menus of the bar, where each title stands, and which is open.
    private let bar: (menus: [Menu], positions: [Int], row: Int)?
    private var barIndex: Int
    private let theme: Theme

    /// A menu that opens at a point (a right click).
    public init(items: [MenuItem], at point: Point) {
        levels = [Level(items: items, selected: nil, origin: point)]
        bar = nil
        barIndex = 0
        theme = TUI.shared.theme
        super.init()
    }

    /// A menu of the bar.
    public init(menus: [Menu], positions: [Int], row: Int, open index: Int, selectFirst: Bool) {
        bar = (menus, positions, row)
        barIndex = index
        theme = TUI.shared.theme
        levels = [Level(items: menus[index].items, selected: nil, origin: Point(positions[index], row + 1))]
        super.init()
        if selectFirst { levels[0].selected = firstEnabled(in: levels[0].items, from: 0, step: 1) }
    }

    private func firstEnabled(in items: [MenuItem], from start: Int, step: Int) -> Int? {
        var index = start
        while items.indices.contains(index) {
            if items[index].isEnabled { return index }
            index += step
        }
        return nil
    }

    private func width(of items: [MenuItem]) -> Int {
        var widest = 12
        for item in items where !item.isSeparator {
            let shortcut = item.submenu != nil ? 2 : (item.shortcut.isEmpty ? 0 : TextWidth.of(item.shortcut) + 3)
            widest = max(widest, TextWidth.of(item.title) + 4 + shortcut + 1)
        }
        return widest
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        // A press anywhere else closes the menu.
        canvas.hit(bounds) { [weak self] event in
            if case .down = event.kind { self?.dismiss() }
            return true
        }
        if let bar {
            // The titles of the bar stay live: a press opens that menu instead.
            for (index, menu) in bar.menus.enumerated() {
                let rect = Rect(x: bar.positions[index], y: bar.row, width: TextWidth.of(menu.title) + 2, height: 1)
                if index == barIndex { canvas.put(" " + menu.title + " ", x: rect.x, y: rect.y, style: theme.selected) }
                canvas.hit(rect) { [weak self] event in
                    guard let self else { return false }
                    switch event.kind {
                    case .down(.left):
                        if index == self.barIndex { self.dismiss() } else { self.openBarMenu(index, selectFirst: false) }
                        return true
                    case .drag(.left), .move:
                        if index != self.barIndex { self.openBarMenu(index, selectFirst: false) }
                        return true
                    default: return true
                    }
                }
            }
        }
        for depth in levels.indices {
            let items = levels[depth].items
            let width = min(width(of: items), bounds.width)
            let height = min(items.count + 2, bounds.height - 1)
            var origin = levels[depth].origin
            origin.x = max(0, min(origin.x, bounds.maxX - width))
            origin.y = max(bounds.y, min(origin.y, bounds.maxY - height))
            let rect = Rect(x: origin.x, y: origin.y, width: width, height: height)
            levels[depth].rect = rect
            let style = Style(fg: theme.text, bg: theme.raised)
            canvas.fill(rect, style)
            canvas.box(rect, style: Style(fg: theme.separator, bg: theme.raised))
            canvas.hit(rect) { _ in true }
            for (index, item) in items.enumerated() {
                let y = rect.y + 1 + index
                guard y < rect.maxY - 1 else { break }
                if item.isSeparator {
                    canvas.hline(x: rect.x + 1, y: y, width: rect.width - 2, style: Style(fg: theme.separator, bg: theme.raised))
                    continue
                }
                let isSelected = levels[depth].selected == index
                let rowStyle = isSelected ? theme.selected : (item.isEnabled ? style : Style(fg: theme.tertiary, bg: theme.raised))
                let row = Rect(x: rect.x + 1, y: y, width: rect.width - 2, height: 1)
                canvas.fill(row, rowStyle)
                canvas.put((item.isChecked ? "✓ " : "  ") + item.title, x: row.x, y: y, style: rowStyle)
                if item.submenu != nil {
                    canvas.put("▸", x: row.maxX - 2, y: y, style: rowStyle)
                } else if !item.shortcut.isEmpty {
                    canvas.putRight(item.shortcut + " ", right: row.maxX, y: y, style: isSelected ? rowStyle : Style(fg: theme.tertiary, bg: theme.raised))
                }
                canvas.hit(row) { [weak self] event in
                    guard let self else { return false }
                    switch event.kind {
                    case .down(.left), .up(.left):
                        guard item.isEnabled else { return true }
                        self.select(index, at: depth)
                        if case .up = event.kind, item.submenu != nil { return true }
                        if case .down = event.kind, item.submenu != nil { self.openSubmenu(); return true }
                        if case .down = event.kind { self.choose() }
                        return true
                    case .move, .drag:
                        if item.isEnabled { self.select(index, at: depth) }
                        return true
                    default: return true
                    }
                }
            }
        }
    }

    private func select(_ index: Int, at depth: Int) {
        if levels.count > depth + 1, levels[depth].selected != index { levels.removeSubrange((depth + 1)...) }
        levels[depth].selected = index
    }

    private func openBarMenu(_ index: Int, selectFirst: Bool) {
        guard let bar else { return }
        let count = bar.menus.count
        barIndex = ((index % count) + count) % count
        levels = [Level(items: bar.menus[barIndex].items, selected: nil, origin: Point(bar.positions[barIndex], bar.row + 1))]
        if selectFirst { levels[0].selected = firstEnabled(in: levels[0].items, from: 0, step: 1) }
    }

    private func openSubmenu() {
        guard let level = levels.last, let selected = level.selected, let items = level.items[selected].submenu, level.items[selected].isEnabled else { return }
        levels.append(Level(items: items, selected: firstEnabled(in: items, from: 0, step: 1),
                            origin: Point(level.rect.maxX - 1, level.rect.y + selected)))
    }

    private func choose() {
        guard let level = levels.last, let selected = level.selected else { return }
        let item = level.items[selected]
        guard item.isEnabled else { return }
        if item.submenu != nil { return openSubmenu() }
        dismiss()
        item.action?()
    }

    public override func key(_ event: KeyEvent) -> Bool {
        let depth = levels.count - 1
        let items = levels[depth].items
        switch event.code {
        case .escape:
            if levels.count > 1 { levels.removeLast() } else { dismiss() }
        case .function(10): dismiss()
        case .up:
            let start = (levels[depth].selected ?? items.count) - 1
            levels[depth].selected = firstEnabled(in: items, from: start, step: -1) ?? firstEnabled(in: items, from: items.count - 1, step: -1)
        case .down:
            let start = (levels[depth].selected ?? -1) + 1
            levels[depth].selected = firstEnabled(in: items, from: start, step: 1) ?? firstEnabled(in: items, from: 0, step: 1)
        case .home, .pageUp: levels[depth].selected = firstEnabled(in: items, from: 0, step: 1)
        case .end, .pageDown: levels[depth].selected = firstEnabled(in: items, from: items.count - 1, step: -1)
        case .left:
            if levels.count > 1 { levels.removeLast() } else if bar != nil { openBarMenu(barIndex - 1, selectFirst: true) }
        case .right:
            if let selected = levels[depth].selected, items[selected].submenu != nil, items[selected].isEnabled {
                openSubmenu()
            } else if bar != nil {
                openBarMenu(barIndex + 1, selectFirst: true)
            }
        case .enter: choose()
        case .character(let character) where event.modifiers.subtracting(.shift).isEmpty:
            if character == " " { choose(); break }
            // The first letter of an item goes to it (the next one with that letter).
            let wanted = String(character).lowercased()
            let start = (levels[depth].selected ?? -1) + 1
            let order = Array(start..<items.count) + Array(0..<min(start, items.count))
            if let found = order.first(where: { items[$0].isEnabled && items[$0].title.lowercased().hasPrefix(wanted) }) {
                levels[depth].selected = found
            }
        default: break
        }
        return true
    }
}
