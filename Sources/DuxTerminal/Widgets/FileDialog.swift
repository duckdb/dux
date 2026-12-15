// Open… and Save As…: a path to type, with the folder it names listed under it. Typing
// narrows the list, Tab completes, the arrows choose, Return opens what is chosen (a folder:
// goes into it). The first row, "../", is the folder above. The files are those of the
// machine the program runs on.
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class FileDialog: Modal {
    public enum Mode {
        /// Files to open; with `folders`, a folder can be the answer as well.
        case open(multiple: Bool, folders: Bool)
        /// A file to write.
        case save
    }

    private struct Entry {
        var name: String
        var isFolder: Bool
        var size: Int?
        /// The row "../": the folder above the one that is listed.
        var isParent: Bool { name == FileDialog.parentName }
    }

    private nonisolated static let parentName = ".."

    /// The folder above `folder`, with nothing of "." and ".." left in it.
    private static func parent(of folder: String) -> String {
        URL(fileURLWithPath: folder).standardizedFileURL.deletingLastPathComponent().path
    }

    /// The full path of a row of the list.
    private func path(of entry: Entry) -> String {
        if entry.isParent { return Self.parent(of: listed) }
        return listed == "/" ? "/" + entry.name : listed + "/" + entry.name
    }

    /// What can be ticked: files, and folders where a folder can be the answer; never "../".
    private func canTick(_ entry: Entry) -> Bool {
        multiple && !entry.isParent && (!entry.isFolder || folderAllowed)
    }

    private let title: String
    private let mode: Mode
    private let action: String
    private let home: String
    private let field: TextField
    private var entries: [Entry] = []
    private var listed = ""            // the folder `entries` are of
    private var problem: String?
    private var selected: Int?
    private var scroll = 0
    private var ticked: Set<String> = []       // full paths
    private var option: (title: String, isOn: Bool)?
    private let completion: ([URL], Bool) -> Void
    private var visibleRows = 10

    /// - Parameters:
    ///   - start: the folder to begin in (or, to save, the file's proposed path).
    ///   - option: a tick box under the list ("Open databases read-only").
    ///   - completion: the files chosen (none: cancelled) and the tick box.
    public init(title: String, mode: Mode, start: String, action: String? = nil, option: (title: String, isOn: Bool)? = nil, home: String = NSHomeDirectory(),
                completion: @escaping ([URL], Bool) -> Void) {
        self.title = title
        self.mode = mode
        self.home = home
        self.option = option
        self.completion = completion
        if let action { self.action = action } else if case .save = mode { self.action = "Save" } else { self.action = "Open" }
        var shown = start
        if case .open = mode, !shown.hasSuffix("/") { shown += "/" }
        field = TextField(Self.abbreviated(shown, home: home))
        super.init()
        reload()
    }

    private static func abbreviated(_ path: String, home: String) -> String {
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private func expanded(_ text: String) -> String {
        var path = text
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst(1) }
        if !path.hasPrefix("/") { path = FileManager.default.currentDirectoryPath + "/" + path }
        return path
    }

    /// The folder the field names, and what is typed behind its last slash.
    private var parts: (folder: String, prefix: String) {
        // (By the text alone: what Foundation makes of a path that ends in ".." differs between systems.)
        let path = expanded(field.text)
        guard let slash = path.lastIndex(of: "/") else { return (FileManager.default.currentDirectoryPath, path) }
        let folder = String(path[..<slash])
        return (folder.isEmpty ? "/" : folder, String(path[path.index(after: slash)...]))
    }

    private func reload() {
        let (folder, prefix) = parts
        if folder != listed {
            listed = folder
            problem = nil
            var found: [Entry] = []
            do {
                for name in try FileManager.default.contentsOfDirectory(atPath: folder) {
                    var isDirectory: ObjCBool = false
                    let path = folder + "/" + name
                    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
                    let size = isDirectory.boolValue ? nil : (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.intValue
                    found.append(Entry(name: name, isFolder: isDirectory.boolValue, size: size))
                }
            } catch {
                problem = FileManager.default.fileExists(atPath: folder) ? "This folder cannot be read." : "There is no such folder."
            }
            all = found.sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        let wanted = prefix.lowercased()
        entries = all.filter { entry in
            if entry.name.hasPrefix("."), !wanted.hasPrefix(".") { return false }
            return wanted.isEmpty || entry.name.lowercased().hasPrefix(wanted)
        }
        // What starts with the words comes first; what only contains them follows.
        if !wanted.isEmpty {
            entries += all.filter { !$0.name.lowercased().hasPrefix(wanted) && $0.name.lowercased().contains(wanted) && (!$0.name.hasPrefix(".") || wanted.hasPrefix(".")) }
        }
        // The folder above, first: everywhere but at the top, and while what is typed could become "..".
        if problem == nil, URL(fileURLWithPath: folder).standardizedFileURL.path != "/", Self.parentName.hasPrefix(prefix) {
            entries.insert(Entry(name: Self.parentName, isFolder: true, size: nil), at: 0)
        }
        selected = prefix.isEmpty || entries.isEmpty ? nil : 0
        scroll = 0
    }
    private var all: [Entry] = []

    private var folderAllowed: Bool {
        if case .open(_, let folders) = mode { return folders }
        return false
    }
    private var multiple: Bool {
        if case .open(let multiple, _) = mode { return multiple }
        return false
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let width = min(bounds.width - 4, 84)
        let height = min(bounds.height - 2, 26)
        let inner = Panel.draw(canvas, in: bounds, width: width, height: height, title: title, theme: theme)
        let raised = Style(fg: theme.text, bg: theme.raised)
        let quiet = Style(fg: theme.tertiary, bg: theme.raised)
        field.draw(canvas, in: Rect(x: inner.x, y: inner.y, width: inner.width, height: 1), style: Style(fg: theme.text, bg: theme.background), isFocused: true, theme: theme)
        var list = Rect(x: inner.x, y: inner.y + 2, width: inner.width, height: inner.height - 4 - (option == nil ? 0 : 1))
        visibleRows = list.height
        if let problem {
            canvas.put(problem, x: list.x, y: list.y, style: Style(fg: theme.error, bg: theme.raised))
        } else if !entries.contains(where: { !$0.isParent }) {
            canvas.put(all.isEmpty ? "This folder is empty." : "Nothing here begins with that.", x: list.x, y: list.y + entries.count, style: quiet)
        }
        if let selected {
            if selected < scroll { scroll = selected }
            if selected >= scroll + list.height { scroll = selected - list.height + 1 }
        }
        scroll = max(0, min(scroll, max(0, entries.count - list.height)))
        for line in 0..<list.height {
            let index = scroll + line
            guard index < entries.count else { break }
            let entry = entries[index]
            let path = self.path(of: entry)
            let isSelected = selected == index
            let style = isSelected ? theme.selected : raised
            let row = Rect(x: list.x, y: list.y + line, width: list.width, height: 1)
            canvas.fill(row, style)
            let mark = ticked.contains(path) ? "✓ " : "  "
            let name = entry.name + (entry.isFolder ? "/" : "")
            canvas.put(mark + TextWidth.truncatedMiddle(name, to: row.width - 14), x: row.x, y: row.y,
                       style: entry.isFolder && !isSelected ? Style(fg: theme.accent, bg: theme.raised) : style)
            if let size = entry.size { canvas.putRight(Words.bytes(size) + " ", right: row.maxX, y: row.y, style: isSelected ? style : quiet) }
            if entry.isParent { canvas.putRight("the folder above ", right: row.maxX, y: row.y, style: isSelected ? style : quiet) }
            canvas.hit(row) { [weak self] event in
                guard case .down(.left) = event.kind, let self else { return false }
                self.selected = index
                if event.clicks >= 2 { self.accept() } else if event.position.x < row.x + 2, self.canTick(entry) { self.toggle(path) }
                return true
            }
        }
        canvas.hit(list) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self else { return false }
            self.scroll = max(0, min(max(0, self.entries.count - list.height), self.scroll + dy * 3))
            return true
        }
        var footer = inner.maxY - 1
        if let option {
            let rect = Rect(x: inner.x, y: footer - 1, width: TextWidth.of(option.title) + 4, height: 1)
            canvas.put((option.isOn ? "[✓] " : "[ ] ") + option.title, x: rect.x, y: rect.y, style: raised)
            canvas.onClick(rect) { [weak self] in self?.option?.isOn.toggle() }
            list.height -= 0
        }
        footer = inner.maxY - 1
        let hint: String
        switch mode {
        case .save: hint = "Tab completes"
        case .open(let multiple, let folders):
            hint = ["Tab completes", multiple ? "Ctrl+Space ticks" : nil, folders ? "Return without a choice opens this folder" : nil, option != nil ? "Ctrl+T ticks the box" : nil]
                .compactMap { $0 }.joined(separator: " · ")
        }
        canvas.put(TextWidth.truncated(hint, to: inner.width - 22), x: inner.x, y: footer, style: quiet)
        Panel.buttons(canvas, [action, "Cancel"], selected: nil, defaultIndex: 0, right: inner.maxX, y: footer, theme: theme) { [weak self] index in
            if index == 0 { self?.accept() } else { self?.finish([]) }
        }
    }

    private func toggle(_ path: String) {
        if ticked.contains(path) { ticked.remove(path) } else { ticked.insert(path) }
    }

    private func finish(_ urls: [URL]) {
        dismiss()
        completion(urls, option?.isOn ?? false)
    }

    private func enter(_ folder: String) {
        field.text = Self.abbreviated(folder, home: home) + (folder == "/" ? "" : "/")
        reload()
    }

    /// What the field says now (for the tests).
    var typedPath: String { field.text }

    private func accept() {
        if case .save = mode {
            let path = expanded(field.text)
            guard !path.hasSuffix("/"), !URL(fileURLWithPath: path).lastPathComponent.isEmpty else { return }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
                if isDirectory.boolValue { return enter(path) }
                let name = URL(fileURLWithPath: path).lastPathComponent
                TUI.shared.present(AlertModal(title: "“\(name)” already exists. Do you want to replace it?", message: "Replacing it overwrites what it holds now.",
                                              buttons: ["Replace", "Cancel"], defaultIndex: 1) { [weak self] choice in
                    if choice == 0 { self?.finish([URL(fileURLWithPath: path)]) }
                })
                return
            }
            return finish([URL(fileURLWithPath: path)])
        }
        if let selected, entries.indices.contains(selected) {
            let entry = entries[selected]
            let path = self.path(of: entry)
            if entry.isParent || (entry.isFolder && ticked.isEmpty) { return enter(path) }
            var paths = ticked
            paths.insert(path)
            return finish(paths.sorted().map { URL(fileURLWithPath: $0) })
        }
        if !ticked.isEmpty { return finish(ticked.sorted().map { URL(fileURLWithPath: $0) }) }
        // What was typed in full, when it is there.
        let path = expanded(field.text)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue, !folderAllowed { return }
        finish([URL(fileURLWithPath: path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path)])
    }

    private func complete() {
        let (folder, prefix) = parts
        if let selected, entries.indices.contains(selected) {
            let entry = entries[selected]
            if entry.isParent { return enter(path(of: entry)) }
            field.text = Self.abbreviated(folder == "/" ? "/" + entry.name : folder + "/" + entry.name, home: home) + (entry.isFolder ? "/" : "")
            reload()
            return
        }
        // The longest beginning all candidates share.
        let names = entries.filter { !$0.isParent }.map(\.name).filter { $0.lowercased().hasPrefix(prefix.lowercased()) }
        guard var common = names.first else { return }
        for name in names.dropFirst() { common = String(common.commonPrefix(with: name, options: .caseInsensitive)) }
        guard common.count > prefix.count || names.count == 1 else { return }
        let isFolder = names.count == 1 && (entries.first { $0.name == common }?.isFolder ?? false)
        field.text = Self.abbreviated(folder == "/" ? "/" + common : folder + "/" + common, home: home) + (isFolder ? "/" : "")
        reload()
    }

    public override func key(_ event: KeyEvent) -> Bool {
        switch event.code {
        case .escape: finish([])
        case .enter: accept()
        case .tab: complete()
        case .up:
            // At the first row Up stays there (it does not go round to the last one).
            if let selected { self.selected = max(0, selected - 1) }
        case .down:
            if !entries.isEmpty { selected = min(entries.count - 1, (selected ?? -1) + 1) }
        case .pageUp: if !entries.isEmpty { selected = max(0, (selected ?? 0) - visibleRows) }
        case .pageDown: if !entries.isEmpty { selected = min(entries.count - 1, (selected ?? -1) + visibleRows) }
        case .character(" ") where event.modifiers == .ctrl, .insert:
            if let selected, entries.indices.contains(selected), canTick(entries[selected]) {
                toggle(path(of: entries[selected]))
                self.selected = min(entries.count - 1, selected + 1)
            }
        case .character("t") where event.modifiers == .ctrl:
            option?.isOn.toggle()
        case .backspace where field.text.hasSuffix("/") && field.core.head == field.core.length && !field.core.hasSelection && event.modifiers.isEmpty:
            // One Backspace behind a folder's slash goes up to the folder above.
            enter(Self.parent(of: parts.folder))
        default:
            let before = field.text
            _ = field.key(event)
            if field.text != before { reload() }
        }
        return true
    }

    public override func paste(_ text: String) {
        // A path that is pasted (or dragged into the terminal's window) takes the field's place.
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\\ ", with: " ")
        if cleaned.hasPrefix("/") || cleaned.hasPrefix("~") { field.text = cleaned } else { field.paste(cleaned) }
        reload()
    }
}
