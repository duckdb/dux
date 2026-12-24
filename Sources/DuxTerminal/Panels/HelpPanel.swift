// The built-in help: the Mac app's pages (Resources/Help, read by Workbench's
// `HelpDocument`), with the list of topics and the search at the left and the page at the
// right. Nothing is fetched: the files come with the program. What the pages write in
// braces is filled from the program's own menus and from the constants the code uses, as in
// the Mac app (Sources/DuckDB/Help/HelpFigures.swift).
import Assistant
import AssistantLlama
import DuckDBEngine
import Foundation
import SystemLoad
import TerminalKit
import Workbench

@MainActor
enum HelpFacts {
    /// Where problems with the app are reported.
    static let issues = "https://github.com/duckdb/dux/issues"

    /// The menus of the bar as the help reads them: every command with where it is and its key.
    static func menu(_ menus: [Menu]) -> HelpMenu {
        var items: [HelpMenu.Item] = []
        func walk(_ list: [MenuItem], _ path: [String]) {
            for item in list where !item.isSeparator && !item.title.isEmpty {
                if let submenu = item.submenu {
                    // (Open Recent changes with what was opened.)
                    if item.title == "Open Recent" { continue }
                    walk(submenu, path + [item.title])
                } else {
                    items.append(HelpMenu.Item(path: path + [item.title], keys: item.shortcut.isEmpty ? nil : item.shortcut))
                }
            }
        }
        for menu in menus { walk(menu.items, [menu.title]) }
        return HelpMenu(items: items)
    }

    /// The Mac's key names as this program's: what the pages' own tables of keys write. And the
    /// Mac app's name as this program's, where a page spells it out (in the menu's name, in a
    /// command's and in the words of the window: "DUX > Settings…").
    static func terminalKeys(_ text: String) -> String {
        var out = KeyWords.forTerminal(text).replacingOccurrences(of: "DUX", with: AppEnvironment.name)
        for (mark, word) in [("⌃", "Ctrl+"), ("⌥", "Alt+"), ("⇧", "Shift+"), ("⌘", "Ctrl+"), ("↩", "Return")] {
            out = out.replacingOccurrences(of: mark, with: word)
        }
        return out
    }

    private static func underHome(_ url: URL, home: String) -> String {
        url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path
    }

    /// Every figure the pages name, from the constant the program itself uses.
    static func figures(_ environment: AppEnvironment) -> [String: String] {
        let home = environment.home
        let entries = LlamaCatalogue.models.map(\.entry)
        let memory = UInt64(ModelChoice.minimumTier.rawValue) << 30
        let model = ModelChoice.recommended(among: entries, on: .sharedGraphics(physicalMemory: memory))
        let small = entries.first { ModelChoice.isBelowMinimum($0) }
        let archive = AskArchive.Limits()
        let support = environment.supportDirectory
        let budget = WorkbenchSettings.defaultPreviewTimeBudget
        let kept = WorkbenchSettings.defaultResultCacheMegabytes
        let load = LoadTuning()
        var values: [String: String] = [
            "app": AppEnvironment.name,
            "version": "version " + AppEnvironment.version,
            "issues": issues,
            "model.name": model?.name ?? "",
            "model.download": model.map { ByteText.size($0.downloadBytes) } ?? "",
            "model.memory": model.map { ByteText.size($0.memoryBytes) } ?? "",
            "model.source": model?.source ?? "",
            "model.licence": model?.licence ?? "",
            "model.minimum": ModelChoice.minimumTier.title,
            "model.folder": underHome(support.appendingPathComponent("Models", isDirectory: true), home: home),
            "ask.seconds": String(Int(LlamaAssistant.defaultAgentSeconds)),
            "ask.statement-seconds": String(Int(AskPolicy.timeBudget)),
            "chart.rows": Words.count(AskCharts.maxRows),
            "map.rows": Words.count(AskMaps.maxRows),
            "archive.files": Words.count(archive.files),
            "archive.size": ByteText.size(archive.bytes),
            "recent.count": String(RecentList.limit),
            "preview.rows": Words.count(WorkbenchSettings.defaultPreviewRowLimit),
            "preview.time": budget < 1 ? "\(Int(budget * 1000)) ms" : "\(Int(budget)) s",
            "results.kept": kept >= 1024 ? "\(kept / 1024) GB" : "\(kept) MB",
            // (The Mac app's text sizes: LauncherCore's AppSettings, which is not part of this program.)
            "text.default": "14",
            "text.smallest": "9",
            "text.largest": "32",
            // (The Mac app's limit of cells on one map: its result grid's, which is not part of this program.)
            "map.cells": Words.count(5_000),
            // The load bars, which this window does not draw: the page's figures are the Mac's.
            "load.disk-rate": LoadWords.rate(load.diskReferenceRate),
            "load.minute": "\(Int((Double(load.historyCapacity) * load.sampleInterval).rounded())) seconds",
            "load.per-second": Words.count(Int((1 / load.sampleInterval).rounded())),
            "load.warning": "\(Int((load.warningShare * 100).rounded()))%",
            "folder.support": underHome(support, home: home),
            "folder.caches": underHome(environment.cachesDirectory, home: home),
            "log.quit": underHome(support.appendingPathComponent("Logs/quit.log"), home: home),
            "update.where": "The app's update feed (this copy was built without one and does not look)",
        ]
        var larger: [String] = []
        var offeredBefore = model?.id
        for tier in MemoryTier.allCases where tier > ModelChoice.minimumTier {
            guard let offered = ModelChoice.recommended(among: entries, on: .sharedGraphics(physicalMemory: UInt64(tier.rawValue) << 30)), offered.id != offeredBefore else { continue }
            offeredBefore = offered.id
            larger.append("\(offered.name) from \(tier.title) (a download of \(ByteText.size(offered.downloadBytes)), about \(ByteText.size(offered.memoryBytes)) of memory)")
        }
        if !larger.isEmpty { values["model.larger"] = larger.count > 2 ? larger.dropLast().joined(separator: ", ") + " and " + larger[larger.count - 1] : larger.joined(separator: " and ") }
        if let small {
            values["model.small.name"] = small.name
            values["model.small.download"] = ByteText.size(small.downloadBytes)
        }
        return values
    }

    /// Every topic as it is shown.
    static func documents(_ environment: AppEnvironment) -> [HelpTopic: HelpDocument] {
        let values = HelpValues(menu: menu(environment.menusProvider()), values: figures(environment))
        let directory = environment.helpDirectory
        return Dictionary(uniqueKeysWithValues: HelpTopic.allCases.map { topic in
            guard let directory, let file = HelpContent.file(topic, in: directory) else {
                var missing = HelpDocument()
                missing.title = topic.title
                missing.pieces = [.init(block: .paragraph([.text("This copy of the program has no help files. They come with it, in the folder Help beside the program.")]))]
                missing.problems = ["no file for \(topic.rawValue)"]
                return (topic, missing)
            }
            return (topic, HelpDocument.parse(terminalKeys(file), values: values))
        })
    }
}

@MainActor
public final class HelpPanel: Modal {
    private enum Focus { case list, page }

    private let environment: AppEnvironment
    private let documents: [HelpTopic: HelpDocument]
    public private(set) var topic: HelpTopic
    private var scroll = 0
    private var focus = Focus.list
    private let search = TextField(placeholder: "Search")
    private var hits: [HelpSearch.Hit] = []
    private var selectedHit = 0
    private var listScroll = 0
    /// The piece of the page to scroll to as soon as the page is laid out.
    private var pendingPiece: Int?
    private var laidOut: (topic: HelpTopic, width: Int, isDark: Bool, lines: [ProseLine])?
    private var pageHeight = 10
    private var lineCount = 0
    private var note: String?
    /// Where the links that were followed came from, to go back.
    private var trail: [(topic: HelpTopic, scroll: Int)] = []

    public init(environment: AppEnvironment, link: HelpLink? = nil) {
        self.environment = environment
        documents = HelpFacts.documents(environment)
        topic = link?.topic ?? .gettingStarted
        super.init()
        if let anchor = link?.anchor { pendingPiece = documents[topic]?.anchors[anchor] }
        if link != nil { focus = .page }
    }

    /// The first row of the page that is on screen (for the tests).
    var firstVisibleLine: Int { scroll }

    private func show(_ new: HelpTopic, piece: Int? = nil, remember: Bool = false) {
        if remember { trail.append((topic, scroll)) }
        topic = new
        scroll = 0
        pendingPiece = piece
        note = nil
    }

    /// Follows a link of a page.
    public func open(_ target: String) {
        if let link = HelpLink(target) {
            show(link.topic, piece: link.anchor.flatMap { documents[link.topic]?.anchors[$0] }, remember: true)
            focus = .page
        } else {
            // A web address: this program opens no browser (it may run on another machine than the person sits at).
            TUI.shared.copy(target)
            note = "Copied the address: \(target)"
        }
    }

    private func searchChanged() {
        hits = HelpSearch.hits(for: search.text, in: documents)
        selectedHit = 0
        listScroll = 0
        focus = .list
        if let first = hits.first { show(first.topic, piece: first.piece) }
    }

    private func lines(width: Int, theme: Theme) -> [ProseLine] {
        if let laidOut, laidOut.topic == topic, laidOut.width == width, laidOut.isDark == theme.isDark { return laidOut.lines }
        let blocks = (documents[topic]?.pieces ?? []).map(\.block)
        let lines = ProseLayout.lines(blocks, width: width, theme: theme, background: theme.raised)
        laidOut = (topic, width, theme.isDark, lines)
        return lines
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let raised = Style(fg: theme.text, bg: theme.raised)
        let quiet = Style(fg: theme.tertiary, bg: theme.raised)
        var inner = Panel.draw(canvas, in: bounds, width: bounds.width - 4, height: bounds.height - 2, title: "\(AppEnvironment.name) Help", theme: theme)
        let foot = inner.takeBottom(1)
        _ = inner.takeBottom(1)
        var left = inner.takeLeft(min(30, max(18, inner.width * 3 / 10)))
        canvas.vline(x: inner.x, y: inner.y, height: inner.height, style: Style(fg: theme.separator, bg: theme.raised))
        _ = inner.takeLeft(2)

        // The search, and under it the topics or the places found.
        let top = left.takeTop(1)
        canvas.put("⌕ ", x: top.x, y: top.y, style: quiet)
        search.onMouseDown = { [weak self] in self?.focus = .list }
        search.draw(canvas, in: Rect(x: top.x + 2, y: top.y, width: top.width - 3, height: 1), style: Style(fg: theme.text, bg: theme.background), isFocused: focus == .list, theme: theme)
        _ = left.takeTop(1)
        let isSearching = !search.text.isEmpty
        if isSearching {
            if hits.isEmpty { canvas.put(TextWidth.truncated("Nothing has every word", to: left.width - 1), x: left.x, y: left.y, style: quiet) }
            // Two lines for each place: where it is, and the words around it.
            let visible = max(1, left.height / 3)
            if selectedHit < listScroll { listScroll = selectedHit }
            if selectedHit >= listScroll + visible { listScroll = selectedHit - visible + 1 }
            for line in 0..<visible {
                let index = listScroll + line
                guard index < hits.count else { break }
                let hit = hits[index]
                let isSelected = index == selectedHit
                let rect = Rect(x: left.x, y: left.y + line * 3, width: left.width - 1, height: 2)
                let style = isSelected ? (focus == .list ? theme.selected : Style(fg: theme.text, bg: theme.selectionQuiet)) : raised
                canvas.fill(rect, style)
                canvas.put(TextWidth.truncated(hit.heading ?? hit.topic.title, to: rect.width - 1), x: rect.x + 1, y: rect.y, style: style.bold)
                let under = hit.heading == nil ? hit.snippet : hit.topic.title + " · " + hit.snippet
                canvas.put(TextWidth.truncated(under.replacingOccurrences(of: "\n", with: " "), to: rect.width - 1), x: rect.x + 1, y: rect.y + 1,
                           style: isSelected && focus == .list ? style : Style(fg: theme.tertiary, bg: style.bg))
                canvas.hit(rect) { [weak self] event in
                    guard case .down(.left) = event.kind, let self else { return false }
                    self.selectedHit = index
                    self.show(hit.topic, piece: hit.piece)
                    self.focus = .list
                    return true
                }
            }
        } else {
            for (index, item) in HelpTopic.allCases.enumerated() where index < left.height {
                let isSelected = item == topic
                let rect = Rect(x: left.x, y: left.y + index, width: left.width - 1, height: 1)
                let style = isSelected ? (focus == .list ? theme.selected : Style(fg: theme.text, bg: theme.selectionQuiet)) : raised
                canvas.fill(rect, style)
                canvas.put(TextWidth.truncated(item.title, to: rect.width - 2), x: rect.x + 1, y: rect.y, style: style)
                canvas.hit(rect) { [weak self] event in
                    guard case .down(.left) = event.kind, let self else { return false }
                    self.show(item)
                    self.focus = .list
                    return true
                }
            }
        }

        // The page: its title, then its text from where it is scrolled to.
        var page = inner
        let head = page.takeTop(2)
        let document = documents[topic]
        canvas.put(TextWidth.truncated(document?.title.isEmpty == false ? document?.title ?? topic.title : topic.title, to: head.width), x: head.x, y: head.y,
                   style: Style(fg: theme.text, bg: theme.raised, [.bold, .underline]))
        let lines = lines(width: max(20, page.width - 2), theme: theme)
        lineCount = lines.count
        pageHeight = max(1, page.height)
        if let piece = pendingPiece {
            pendingPiece = nil
            if let line = lines.firstIndex(where: { $0.block == piece }) { scroll = line }
        }
        scroll = max(0, min(scroll, max(0, lines.count - pageHeight)))
        // (Under the links of the page: a press beside them gives the page the keyboard.)
        canvas.hit(page) { [weak self] event in
            guard let self else { return false }
            switch event.kind {
            case .wheel(_, let dy):
                self.scroll += dy * 3
                return true
            case .down(.left):
                self.focus = .page
                return true
            default: return false
            }
        }
        let clip = canvas.clipped(to: page)
        for row in 0..<page.height {
            let index = scroll + row
            guard index < lines.count else { break }
            ProseLayout.draw(lines[index], on: clip, x: page.x, y: page.y + row) { [weak self] target in self?.open(target) }
        }
        if lines.count > page.height, page.height > 2 {
            let position = page.y + Int(Double(scroll) / Double(max(1, lines.count - page.height)) * Double(page.height - 1))
            canvas.put("┃", x: page.maxX - 1, y: position, style: Style(fg: focus == .page ? theme.accent : theme.tertiary, bg: theme.raised))
        }
        canvas.hit(left) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self, isSearching, !self.hits.isEmpty else { return false }
            self.selectedHit = max(0, min(self.hits.count - 1, self.selectedHit + dy))
            return true
        }

        let hint = note ?? (isSearching ? "↑↓ the place found · Return opens it · Esc clears the search"
                                        : "Type to search · ↑↓ topics · Tab to the page · PageUp/PageDown scroll" + (trail.isEmpty ? "" : " · Backspace goes back") + " · Esc closes")
        canvas.put(TextWidth.truncated(hint, to: foot.width - 10), x: foot.x, y: foot.y, style: note == nil ? quiet : Style(fg: theme.secondary, bg: theme.raised))
        Panel.buttons(canvas, ["Close"], selected: nil, defaultIndex: 0, right: foot.maxX, y: foot.y, theme: theme) { [weak self] _ in self?.dismiss() }
    }

    public override func key(_ event: KeyEvent) -> Bool {
        let isSearching = !search.text.isEmpty
        note = nil
        switch event.code {
        case .escape:
            if isSearching {
                search.text = ""
                hits = []
            } else {
                dismiss()
            }
        case .tab:
            focus = focus == .list ? .page : .list
        case .pageUp: scroll -= max(1, pageHeight - 1)
        case .pageDown: scroll += max(1, pageHeight - 1)
        case .home where event.modifiers.contains(.ctrl) || focus == .page: scroll = 0
        case .end where event.modifiers.contains(.ctrl) || focus == .page: scroll = lineCount
        case .up, .down:
            let step = event.code == .up ? -1 : 1
            if focus == .page {
                scroll += step
            } else if isSearching {
                guard !hits.isEmpty else { break }
                selectedHit = max(0, min(hits.count - 1, selectedHit + step))
                show(hits[selectedHit].topic, piece: hits[selectedHit].piece)
            } else {
                let all = HelpTopic.allCases
                let index = (all.firstIndex(of: topic) ?? 0) + step
                if all.indices.contains(index) { show(all[index]) }
            }
        case .enter:
            if isSearching, hits.indices.contains(selectedHit) { show(hits[selectedHit].topic, piece: hits[selectedHit].piece) }
            focus = .page
        case .character("f") where event.modifiers == .ctrl:
            focus = .list
        case .backspace where !isSearching:
            if let last = trail.popLast() {
                show(last.topic)
                scroll = last.scroll
            }
        case .left where focus == .page && !isSearching:
            focus = .list
        case .right where focus == .list && !isSearching:
            focus = .page
        default:
            // Any letter searches.
            let before = search.text
            _ = search.key(event)
            if search.text != before { searchChanged() }
        }
        return true
    }

    public override func paste(_ text: String) {
        search.paste(text.trimmingCharacters(in: .whitespacesAndNewlines))
        searchChanged()
    }
}
