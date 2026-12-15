// DuckDB > Extensions…: DuckDB's extensions for the database of the window in front, with
// which are built in, installed and loaded, and installing, loading and updating them
// (`ExtensionsModel`, as the Mac app's Extensions window).
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class ExtensionsPanel: Modal {
    private let environment: AppEnvironment
    private let model = ExtensionsModel()
    private let databaseName: String
    private let search = TextField(placeholder: "Search extensions")
    private var selectedName: String?
    private var scroll = 0
    private var visibleRows = 1
    /// An extension to offer as soon as the list is there ("Install …" under an error).
    private var pendingInstall: String?

    public init(environment: AppEnvironment, instance: Instance, databaseName: String, install: String? = nil) {
        self.environment = environment
        self.databaseName = databaseName
        pendingInstall = install
        super.init()
        model.onChange = { [weak self] in
            self?.listChanged()
            TUI.shared.setNeedsDisplay()
        }
        model.attach(instance.extensions)
    }

    public override func didDismiss() {
        model.onChange = nil
        model.attach(nil)
    }

    private var rows: [ExtensionRow] { model.visibleRows }
    private var selectedIndex: Int? { selectedName.flatMap { name in rows.firstIndex { $0.info.name == name } } }

    private func listChanged() {
        guard model.phase == .ready else { return }
        if let wanted = pendingInstall, let row = model.rows.first(where: { $0.info.name == wanted || $0.info.aliases.contains(wanted) }) {
            pendingInstall = nil
            selectedName = row.info.name
            guard row.canInstall || row.canLoad else { return }
            let name = row.info.name
            let installs = row.canInstall
            TUI.shared.present(AlertModal(title: installs ? "Install the extension “\(name)”?" : "Load the extension “\(name)”?",
                                          message: installs ? "It is downloaded from DuckDB’s extension repository and loaded. Installed extensions are shared with the duckdb command line client."
                                                            : "It is installed already.",
                                          buttons: [installs ? "Install" : "Load", "Cancel"]) { [weak self] choice in
                guard choice == 0 else { return }
                if installs { self?.model.install(name) } else { self?.model.load(name) }
            })
        }
        if selectedIndex == nil { selectedName = rows.first?.info.name }
    }

    /// What Return does with a row: Install, Load, or (for one that is here) Update.
    private func action(for row: ExtensionRow) -> (title: String, run: () -> Void)? {
        let name = row.info.name
        if row.canInstall { return ("Install", { [weak self] in self?.model.install(name) }) }
        if row.canLoad { return ("Load", { [weak self] in self?.model.load(name) }) }
        if row.canUpdate { return ("Update", { [weak self] in self?.model.update(name) }) }
        return nil
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let raised = Style(fg: theme.text, bg: theme.raised)
        let quiet = Style(fg: theme.secondary, bg: theme.raised)
        let faint = Style(fg: theme.tertiary, bg: theme.raised)
        var inner = Panel.draw(canvas, in: bounds, width: min(bounds.width - 4, 110), height: bounds.height - 2, title: "Extensions — \(databaseName)", theme: theme)
        let top = inner.takeTop(1)
        canvas.put("⌕ ", x: top.x, y: top.y, style: faint)
        search.draw(canvas, in: Rect(x: top.x + 2, y: top.y, width: min(40, top.width - 2), height: 1), style: Style(fg: theme.text, bg: theme.background), isFocused: true, theme: theme)
        if model.isBusy { canvas.putRight(TUI.shared.spinner + " Working…", right: top.maxX, y: top.y, style: Style(fg: theme.accent, bg: theme.raised)) }
        _ = inner.takeTop(1)
        let foot = inner.takeBottom(1)
        let detail = inner.takeBottom(3)
        let nameWidth = min(26, max(12, inner.width / 4)), stateWidth = 18, versionWidth = 10, sourceWidth = 10
        let head = inner.takeTop(1)
        canvas.put(TextWidth.padded("Extension", to: nameWidth + 1) + TextWidth.padded("Version", to: versionWidth + 1) + TextWidth.padded("Source", to: sourceWidth + 1)
                   + TextWidth.padded("State", to: stateWidth), x: head.x + 1, y: head.y, style: faint)

        let rows = self.rows
        switch model.phase {
        case .idle: canvas.put("The database is not open in the editor.", x: inner.x + 1, y: inner.y, style: quiet)
        case .loading: canvas.put(TUI.shared.spinner + " Loading…", x: inner.x + 1, y: inner.y, style: quiet)
        case .unavailable(let text): canvas.put(TextWidth.truncated(text, to: inner.width - 2), x: inner.x + 1, y: inner.y, style: quiet)
        case .failed(let text):
            canvas.put("The extensions could not be listed.", x: inner.x + 1, y: inner.y, style: Style(fg: theme.error, bg: theme.raised))
            canvas.put(TextWidth.truncated(text, to: inner.width - 2), x: inner.x + 1, y: inner.y + 1, style: quiet)
        case .ready:
            if rows.isEmpty { canvas.put(TextWidth.truncated("No extension matches “\(model.filter)”.", to: inner.width - 2), x: inner.x + 1, y: inner.y, style: quiet) }
        }
        visibleRows = max(1, inner.height)
        let selected = selectedIndex
        if let selected {
            if selected < scroll { scroll = selected }
            if selected >= scroll + visibleRows { scroll = selected - visibleRows + 1 }
        }
        scroll = max(0, min(scroll, max(0, rows.count - visibleRows)))
        for line in 0..<inner.height {
            let index = scroll + line
            guard index < rows.count else { break }
            let row = rows[index]
            let isSelected = index == selected
            let rect = Rect(x: inner.x, y: inner.y + line, width: inner.width, height: 1)
            let style = isSelected ? theme.selected : raised
            let dim = isSelected ? style : quiet
            canvas.fill(rect, style)
            var x = rect.x + 1
            canvas.put(TextWidth.truncated(row.info.name, to: nameWidth), x: x, y: rect.y, style: style.bold)
            x += nameWidth + 1
            canvas.put(TextWidth.truncated(row.info.version ?? "", to: versionWidth), x: x, y: rect.y, style: dim)
            x += versionWidth + 1
            canvas.put(TextWidth.truncated(row.sourceText, to: sourceWidth), x: x, y: rect.y, style: dim)
            x += sourceWidth + 1
            let stateStyle: Style
            if isSelected { stateStyle = style } else if row.error != nil { stateStyle = Style(fg: theme.error, bg: theme.raised) }
            else if row.info.state == .loaded || row.info.state == .builtIn { stateStyle = Style(fg: theme.success, bg: theme.raised) } else { stateStyle = quiet }
            let state = (row.activity != .none ? TUI.shared.spinner + " " : "") + (row.error != nil ? "Failed" : row.note ?? row.stateText)
            canvas.put(TextWidth.truncated(state, to: stateWidth), x: x, y: rect.y, style: stateStyle)
            x += stateWidth + 1
            // The row's button, at the right; the description takes what is left.
            var right = rect.maxX
            if let action = action(for: row) {
                let label = " " + action.title + " "
                right -= TextWidth.of(label)
                canvas.put(label, x: right, y: rect.y, style: theme.button(isDefault: action.title != "Update", isFocused: false))
                canvas.hit(rect) { [weak self] event in
                    guard case .down(.left) = event.kind, let self else { return false }
                    self.selectedName = row.info.name
                    if event.position.x >= right, !self.model.isBusy { action.run() }
                    return true
                }
                right -= 1
            } else {
                canvas.hit(rect) { [weak self] event in
                    guard case .down(.left) = event.kind, let self else { return false }
                    self.selectedName = row.info.name
                    return true
                }
            }
            if right - x > 8 { canvas.put(TextWidth.truncated(row.info.description, to: right - x), x: x, y: rect.y, style: isSelected ? style : faint) }
        }
        canvas.hit(inner) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self else { return false }
            self.scroll = max(0, self.scroll + dy * 3)
            return true
        }

        // The chosen extension, in full: what it is, and what went wrong with it.
        canvas.hline(x: detail.x, y: detail.y, width: detail.width, style: Style(fg: theme.separator, bg: theme.raised))
        if let selected, rows.indices.contains(selected) {
            let row = rows[selected]
            let aliases = row.info.aliases.isEmpty ? "" : " (also: \(row.info.aliases.joined(separator: ", ")))"
            canvas.put(TextWidth.truncated(row.info.description + aliases, to: detail.width - 2), x: detail.x + 1, y: detail.y + 1, style: quiet)
            if let error = row.error {
                canvas.put(TextWidth.truncated(error, to: detail.width - 2), x: detail.x + 1, y: detail.y + 2, style: Style(fg: theme.error, bg: theme.raised))
            } else if let summary = model.summary {
                canvas.put(TextWidth.truncated(summary, to: detail.width - 2), x: detail.x + 1, y: detail.y + 2, style: quiet)
            }
        } else if let summary = model.summary {
            canvas.put(TextWidth.truncated(summary, to: detail.width - 2), x: detail.x + 1, y: detail.y + 2, style: quiet)
        }
        var hints = ["Type to search", "↑↓"]
        if let selected, rows.indices.contains(selected), let action = action(for: rows[selected]) { hints.append("Return: \(action.title)") }
        hints += ["Ctrl+U: Update", "Esc closes"]
        canvas.put(TextWidth.truncated(hints.joined(separator: " · "), to: foot.width - 26), x: foot.x, y: foot.y, style: faint)
        Panel.buttons(canvas, ["Update All", "Close"], selected: nil, defaultIndex: 1, right: foot.maxX, y: foot.y, theme: theme) { [weak self] index in
            guard let self else { return }
            if index == 0 { self.model.updateAll() } else { self.dismiss() }
        }
    }

    private func moveSelection(_ step: Int) {
        let rows = self.rows
        guard !rows.isEmpty else { return }
        let index = max(0, min(rows.count - 1, (selectedIndex ?? (step > 0 ? -1 : rows.count)) + step))
        selectedName = rows[index].info.name
    }

    public override func key(_ event: KeyEvent) -> Bool {
        let rows = self.rows
        switch event.code {
        case .escape:
            if search.text.isEmpty {
                // (What is being installed is given up with the panel.)
                if model.isBusy { model.cancel() }
                dismiss()
            } else {
                search.text = ""
                model.filter = ""
            }
        case .up: moveSelection(-1)
        case .down: moveSelection(1)
        case .pageUp: moveSelection(-visibleRows)
        case .pageDown: moveSelection(visibleRows)
        case .enter:
            if let index = selectedIndex, !model.isBusy, let action = action(for: rows[index]) { action.run() }
        case .character("u") where event.modifiers == .ctrl:
            if let index = selectedIndex, rows[index].canUpdate { model.update(rows[index].info.name) }
        case .character("r") where event.modifiers == .ctrl:
            model.reload()
        default:
            let before = search.text
            _ = search.key(event)
            if search.text != before {
                model.filter = search.text
                scroll = 0
                selectedName = self.rows.first?.info.name
            }
        }
        return true
    }

    public override func paste(_ text: String) {
        search.paste(text.trimmingCharacters(in: .whitespacesAndNewlines))
        model.filter = search.text
        selectedName = rows.first?.info.name
    }
}
