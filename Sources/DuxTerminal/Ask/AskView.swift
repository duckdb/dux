// Ask in a terminal: a conversation as a column of text that scrolls, with the field for
// the next question under it. The questions, the query log of each answer, the answer's
// prose, the results it rests on (a table of DuckDB's own rows, or a chart), a proposed
// change with its Run This, and the questions to go on with. Everything it shows is
// Workbench's `AskConversationModel`; the Mac app's counterpart is Sources/DuckDB/Ask.
import Assistant
import DuckDBEngine
import Foundation
import TerminalKit
import VegaLite
import Workbench

/// The conversations of a window: the strip of their tabs (when there are several) and the
/// one in front.
@MainActor
final class AskArea {
    private unowned let window: DatabaseWindow
    private var views: [ObjectIdentifier: AskView] = [:]

    init(window: DatabaseWindow) {
        self.window = window
        let environment = window.environment
        window.model.forEveryConversation { [weak environment] conversation in
            guard let environment else { return }
            conversation.assistant = environment.assistant
            conversation.knowledge = environment.knowledge
            conversation.model = { [weak environment] in environment?.modelSetup?.activeModel }
            conversation.line = environment.line
            conversation.homeDirectory = environment.home
            // (No map is drawn here: the model is not given the tool for one, and says nothing of maps.)
            conversation.drawsMaps = false
            conversation.basePolicy = environment.settings.previewPolicy
        }
        window.model.onConversationsChange = { [weak self] in
            self?.retire()
            TUI.shared.setNeedsDisplay()
        }
    }

    private var model: DatabaseWindowModel { window.model }

    var current: AskView {
        let conversation = model.ask
        if let known = views[ObjectIdentifier(conversation)] { return known }
        let view = AskView(conversation: conversation, window: window)
        views[ObjectIdentifier(conversation)] = view
        return view
    }

    private func retire() {
        let alive = Set(model.conversations.map { ObjectIdentifier($0) })
        for id in views.keys where !alive.contains(id) { views.removeValue(forKey: id) }
    }

    var isBusy: Bool { model.conversations.contains { $0.isRunning } || current.isBusy }

    func draw(_ canvas: Canvas, in rect: Rect, theme: Theme, isFocused: Bool) {
        var area = rect
        if model.conversations.count > 1 {
            TabStrip.draw(canvas, in: area.takeTop(1), theme: theme,
                          items: model.conversations.map { TabStrip.Item(title: $0.title, isRunning: $0.isRunning, isUnseen: $0.hasUnseenAnswer) },
                          selected: model.selectedConversation, canClose: true,
                          select: { [weak self] index in self?.model.selectConversation(index) },
                          close: { [weak self] index in _ = self?.model.closeConversation(at: index) },
                          rename: { [weak self] index in
                              guard let self, self.model.conversations.indices.contains(index) else { return }
                              self.rename(self.model.conversations[index])
                          },
                          add: { [weak self] in self?.newConversation() })
        }
        current.draw(canvas, in: area, theme: theme, isFocused: isFocused)
    }

    func key(_ event: KeyEvent) -> Bool { current.key(event) }
    func paste(_ text: String) { current.paste(text) }

    func newConversation() {
        _ = model.newConversation()
        TUI.shared.setNeedsDisplay()
    }

    @discardableResult
    func closeSelected() -> Bool { model.closeConversation(at: model.selectedConversation) }

    func reopenClosed() { _ = model.reopenClosedConversation() }

    func rename(_ conversation: AskConversationModel? = nil) {
        let conversation = conversation ?? model.ask
        TUI.shared.present(PromptModal(title: "Rename Conversation", text: conversation.title, action: "Rename") { [weak self] name in
            guard let name else { return }
            self?.model.rename(conversation, to: name)
        })
    }
}

@MainActor
final class AskView {
    /// One piece of the column: so many rows high, drawn into the rectangle it is given
    /// (which may lie partly outside what is seen: the canvas clips).
    private struct Element {
        var height: Int
        var draw: (Canvas, Rect) -> Void
    }

    let conversation: AskConversationModel
    private unowned let window: DatabaseWindow
    private var environment: AppEnvironment { window.environment }
    private let field = TextField(wraps: true, placeholder: "Ask about your data")
    private var elements: [Element] = []
    private var builtWidth = 0
    private var isDirty = true
    /// How far the column is scrolled up from its end, in rows (0: the end is in view).
    private var scrollFromEnd = 0
    private var transcriptHeight = 1
    // What was read of the results, by the id of their block.
    private var pages: [String: ResultPage] = [:]
    private var pageTasks: [String: Task<Void, Never>] = [:]
    private var scenes: [String: (columns: Int, rows: Int, spec: String, scene: Result<Scene, Error>)] = [:]
    private var sceneTasks: Set<String> = []
    private var chartNotes: [String: String] = [:]
    // The buttons that are in view, for Tab.
    private var buttons: [(rect: Rect, action: () -> Void)] = []
    private var chosenButton: Int?
    private var startChoice = 0
    private var observer: UUID?

    init(conversation: AskConversationModel, window: DatabaseWindow) {
        self.conversation = conversation
        self.window = window
        field.text = conversation.draft
        field.onChange = { [weak self] in
            guard let self else { return }
            self.conversation.draft = self.field.text
        }
        field.onMouseDown = { [weak self] in
            self?.chosenButton = nil
            self?.window.setFocus(.ask)
        }
        conversation.onChange = { [weak self] change in
            guard let self else { return }
            self.isDirty = true
            if case .turns = change { self.scrollFromEnd = 0 }
            TUI.shared.setNeedsDisplay()
        }
        observer = environment.modelSetup?.observe { TUI.shared.setNeedsDisplay() }
        environment.modelSetup?.start()
    }

    var isBusy: Bool {
        if conversation.isRunning { return true }
        if case .downloading(_, _, let paused)? = environment.modelSetup?.rows.first(where: { !$0.state.isReady && $0.state != .notDownloaded })?.state { return !paused }
        return false
    }

    private var isStartPage: Bool { conversation.turns.isEmpty && !conversation.isRunning }
    private var modelIsReady: Bool { environment.modelSetup?.activeModel != nil }

    // MARK: asking

    private func send() {
        let text = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard modelIsReady else {
            TUI.shared.present(ModelsPanel(environment: environment))
            return
        }
        // A path that is typed alone is a file to look into, as a drop is on the Mac.
        let paths = AskFileFacts.paths(in: text, home: environment.home)
        if paths.count == 1, text == paths[0] || text.hasPrefix("/") || text.hasPrefix("~"), FileManager.default.fileExists(atPath: paths[0]),
           !text.contains(" ") || text == paths[0] {
            conversation.investigate([URL(fileURLWithPath: paths[0])])
        } else {
            conversation.ask(text)
        }
        field.text = ""
        scrollFromEnd = 0
    }

    /// Files and folders that were chosen in Open…: looked into, with what is typed as the question about them.
    func give(_ urls: [URL]) {
        guard modelIsReady else {
            TUI.shared.present(ModelsPanel(environment: environment))
            return
        }
        let question = field.text.trimmingCharacters(in: .whitespacesAndNewlines)
        conversation.investigate(urls, question: question.isEmpty ? nil : question)
        field.text = ""
        scrollFromEnd = 0
    }

    private func open() {
        window.app?.openFiles()
    }

    // MARK: keys

    func key(_ event: KeyEvent) -> Bool {
        // A button of the column is chosen: Return presses it, Tab goes on, Esc lets go.
        if let chosen = chosenButton {
            switch event.code {
            case .enter, .character(" "):
                if buttons.indices.contains(chosen) { buttons[chosen].action() }
                return true
            case .tab:
                let step = event.modifiers.contains(.shift) ? -1 : 1
                let next = chosen + step
                chosenButton = buttons.indices.contains(next) ? next : nil
                return true
            case .escape:
                chosenButton = nil
                return true
            case .up, .down, .pageUp, .pageDown: break
            default:
                chosenButton = nil
            }
        }
        switch event.code {
        case .enter where event.modifiers.isEmpty:
            if isStartPage, field.core.isEmpty {
                pressStartChoice()
            } else {
                send()
            }
            return true
        case .escape where event.modifiers.isEmpty:
            if conversation.isRunning { conversation.cancel(); return true }
            return false
        case .tab:
            guard !buttons.isEmpty else { return false }
            chosenButton = event.modifiers.contains(.shift) ? buttons.count - 1 : 0
            return true
        case .pageUp:
            scrollFromEnd += max(1, transcriptHeight - 2)
            return true
        case .pageDown:
            scrollFromEnd = max(0, scrollFromEnd - max(1, transcriptHeight - 2))
            return true
        case .up where field.core.isEmpty || event.modifiers == .ctrl:
            if isStartPage { startChoice = max(0, startChoice - 1) } else { scrollFromEnd += 1 }
            return true
        case .down where field.core.isEmpty || event.modifiers == .ctrl:
            if isStartPage { startChoice += 1 } else { scrollFromEnd = max(0, scrollFromEnd - 1) }
            return true
        case .end where event.modifiers == .ctrl:
            scrollFromEnd = 0
            return true
        case .home where event.modifiers == .ctrl:
            scrollFromEnd = Int.max / 2
            return true
        default:
            return field.key(event)
        }
    }

    func paste(_ text: String) {
        field.paste(text)
    }

    // MARK: drawing

    func draw(_ canvas: Canvas, in rect: Rect, theme: Theme, isFocused: Bool) {
        canvas.fill(rect, theme.base)
        buttons = []
        guard rect.height > 5, rect.width > 20 else { return }
        var area = rect
        // The column is as wide as text reads well, in the middle.
        let width = min(area.width - 4, 116)
        let x = area.x + (area.width - width) / 2
        // The field, with what stands over it: the files the conversation is about, what waits, what is being done.
        let fieldHeight = min(6, field.height(width: width - 4))
        let fieldBox = area.takeBottom(fieldHeight + 2)
        let hint = area.takeBottom(0)
        _ = hint
        var above: [(Canvas, Int) -> Void] = []
        if !conversation.subjects.isEmpty { above.append { [weak self] canvas, y in self?.drawSubjects(canvas, x: x, y: y, width: width, theme: theme) } }
        for queued in conversation.queue.prefix(4) {
            above.append { [weak self] canvas, y in self?.drawQueued(queued, canvas, x: x, y: y, width: width, theme: theme) }
        }
        if !conversation.queue.isEmpty {
            above.insert({ [weak self] canvas, y in
                guard let self else { return }
                let held = self.conversation.queueWaitsForThePerson && !self.conversation.isRunning
                canvas.put(held ? "Not sent" : "Next, when \(AppEnvironment.name) is ready", x: x, y: y, style: theme.faint)
                if held {
                    self.button(canvas, "Send", x: x + 12, y: y, theme: theme, isDefault: true) { [weak self] in self?.conversation.sendQueued() }
                }
            }, at: conversation.subjects.isEmpty ? 0 : 1)
        }
        if conversation.isRunning {
            above.append { [weak self] canvas, y in
                guard let self else { return }
                let words = self.conversation.isWaitingInLine ? "Waiting for another conversation's answer…" : (self.conversation.progressText ?? "Working…")
                let used = canvas.put(TUI.shared.spinner + " " + words, x: x, y: y, style: Style(fg: theme.accent, bg: theme.background))
                self.button(canvas, "Cancel", x: x + used + 2, y: y, theme: theme) { [weak self] in self?.conversation.cancel() }
            }
        }
        let aboveRect = area.takeBottom(above.count)
        for (index, draw) in above.enumerated() { draw(canvas, aboveRect.y + index) }

        // The field.
        let boxStyle = Style(fg: isFocused && chosenButton == nil ? theme.accent : theme.separator, bg: theme.background)
        let box = Rect(x: x, y: fieldBox.y, width: width, height: fieldBox.height)
        canvas.box(box, style: boxStyle)
        field.placeholder = modelIsReady ? (conversation.turns.isEmpty ? "Ask about your data, or type the path of a file" : "Ask a follow-up question") : "Asking needs a model: press Return to get one"
        field.draw(canvas, in: box.inset(2, 1), style: theme.base, isFocused: isFocused && chosenButton == nil, theme: theme)
        let keys = conversation.isRunning ? " Return queues · Esc stops " : " Return sends · Shift+Return new line "
        canvas.putRight(keys, right: box.maxX - 2, y: box.maxY - 1, style: Style(fg: theme.tertiary, bg: theme.background))

        // The column.
        transcriptHeight = area.height
        if isStartPage {
            drawStartPage(canvas, in: Rect(x: x, y: area.y, width: width, height: area.height), theme: theme)
        } else {
            if isDirty || builtWidth != width { build(width: width, theme: theme) }
            let total = elements.reduce(0) { $0 + $1.height }
            let most = max(0, total - area.height)
            scrollFromEnd = max(0, min(scrollFromEnd, most))
            var y = area.y - (most - scrollFromEnd)
            if total < area.height { y = area.y }
            let clip = canvas.clipped(to: area)
            for element in elements {
                if y + element.height > area.y, y < area.maxY { element.draw(clip, Rect(x: x, y: y, width: width, height: element.height)) }
                y += element.height
            }
            if scrollFromEnd > 0 {
                canvas.putRight(" ↓ \(scrollFromEnd) more ", right: area.maxX - 1, y: area.maxY - 1, style: Style(fg: theme.accentText, bg: theme.selection))
            }
            canvas.hit(area) { [weak self] event in
                guard let self else { return false }
                if case .wheel(_, let dy) = event.kind {
                    self.scrollFromEnd = max(0, self.scrollFromEnd - dy * 3)
                    return true
                }
                return false
            }
        }
        // The button Tab chose stands out.
        if let chosen = chosenButton, buttons.indices.contains(chosen) {
            canvas.restyle(buttons[chosen].rect) { $0 = theme.selected.bold }
        } else if chosenButton != nil {
            chosenButton = nil
        }
    }

    /// A button in the column: answers a click, and is one of those Tab goes through.
    @discardableResult
    private func button(_ canvas: Canvas, _ title: String, x: Int, y: Int, theme: Theme, isDefault: Bool = false, action: @escaping () -> Void) -> Int {
        let label = " " + title + " "
        let rect = Rect(x: x, y: y, width: TextWidth.of(label), height: 1)
        canvas.put(label, x: x, y: y, style: theme.button(isDefault: isDefault, isFocused: false))
        if canvas.clip.contains(Point(x, y)) {
            canvas.onClick(rect, action)
            buttons.append((rect, action))
        }
        return rect.width
    }

    private func drawSubjects(_ canvas: Canvas, x: Int, y: Int, width: Int, theme: Theme) {
        var column = x
        for subject in conversation.subjects {
            let label = " " + (subject.isFolder ? "▸ " : "▤ ") + TextWidth.truncatedMiddle(subject.name, to: 30) + " × "
            guard column + TextWidth.of(label) < x + width else { break }
            canvas.put(label, x: column, y: y, style: Style(fg: theme.text, bg: theme.selectionQuiet))
            let cross = Rect(x: column + TextWidth.of(label) - 3, y: y, width: 3, height: 1)
            canvas.onClick(cross) { [weak self] in self?.conversation.removeSubject(subject) }
            column += TextWidth.of(label) + 1
        }
    }

    private func drawQueued(_ queued: AskQueued, _ canvas: Canvas, x: Int, y: Int, width: Int, theme: Theme) {
        canvas.put(" × ", x: x, y: y, style: Style(fg: theme.tertiary, bg: theme.background))
        canvas.onClick(Rect(x: x, y: y, width: 3, height: 1)) { [weak self] in self?.conversation.removeQueued(queued.id) }
        canvas.put(TextWidth.truncated(queued.words.replacingOccurrences(of: "\n", with: " "), to: width - 4), x: x + 3, y: y, style: theme.quiet)
    }

    // MARK: the start page

    private var startChoices: [(title: String, detail: String, action: () -> Void)] {
        var choices: [(String, String, () -> Void)] = []
        if !modelIsReady {
            if let offer = environment.modelSetup?.offer ?? environment.modelSetup?.recommended {
                switch offer.state {
                case .notDownloaded, .failed:
                    choices.append(("Download \(offer.entry.name)", offer.facts, { [weak self] in self?.environment.modelSetup?.download(offer.id) }))
                case .downloading(_, _, let isPaused):
                    choices.append((isPaused ? "Resume the download of \(offer.entry.name)" : "Downloading \(offer.entry.name)…", offer.status, { [weak self] in
                        guard let self else { return }
                        if isPaused { self.environment.modelSetup?.download(offer.id) } else { TUI.shared.present(ModelsPanel(environment: self.environment)) }
                    }))
                case .verifying, .ready:
                    choices.append(("\(offer.entry.name)", offer.status, {}))
                }
            }
            choices.append(("Get a Model…", "The list of models: download one, or import a GGUF file you have", { [weak self] in
                guard let self else { return }
                TUI.shared.present(ModelsPanel(environment: self.environment))
            }))
        }
        choices.append(("Open…", "Files, a folder or a database to ask about (Ctrl+O)", { [weak self] in self?.open() }))
        if let sample = environment.sample, modelIsReady {
            choices.append((sample.title, sample.about, { [weak self] in
                guard let self else { return }
                self.conversation.trySample(sample)
            }))
        }
        for path in environment.settings.recentDatabases.prefix(4) where FileManager.default.fileExists(atPath: path) {
            let shown = path.hasPrefix(environment.home + "/") ? "~" + path.dropFirst(environment.home.count) : path
            choices.append(("Open \((path as NSString).lastPathComponent)", shown, { [weak self] in self?.window.app?.open([URL(fileURLWithPath: path)]) }))
        }
        return choices.map { (title: $0.0, detail: $0.1, action: $0.2) }
    }

    private func pressStartChoice() {
        let choices = startChoices
        guard !choices.isEmpty else { return }
        choices[min(startChoice, choices.count - 1)].action()
    }

    private func drawStartPage(_ canvas: Canvas, in rect: Rect, theme: Theme) {
        let choices = startChoices
        startChoice = max(0, min(startChoice, choices.count - 1))
        let lines = 5 + choices.count * 2 + 3
        var y = rect.y + max(1, (rect.height - lines) / 2)
        canvas.putCentered("Ask about your data", in: rect, y: y, style: theme.base.bold)
        y += 1
        let about = modelIsReady ? "A model on this computer answers with DuckDB queries. Nothing leaves this computer."
            : (environment.assistant == nil ? "Asking is not in this build: the model's helper (llama-server) is missing." : "Asking in plain language needs a model file, which is a download you start yourself.")
        for line in TextWidth.wrapped(about, to: rect.width - 4) {
            canvas.putCentered(line, in: rect, y: y, style: theme.quiet)
            y += 1
        }
        if let note = environment.modelSetup?.smallMacNote, !modelIsReady {
            for line in TextWidth.wrapped(note.replacingOccurrences(of: "this Mac", with: "this computer").replacingOccurrences(of: "Mac", with: "computer"), to: rect.width - 4) {
                canvas.putCentered(line, in: rect, y: y, style: Style(fg: theme.warning, bg: theme.background))
                y += 1
            }
        }
        y += 1
        let width = min(rect.width, 76)
        let x = rect.x + (rect.width - width) / 2
        for (index, choice) in choices.enumerated() {
            guard y + 1 < rect.maxY else { break }
            let isChosen = index == startChoice && field.core.isEmpty
            let row = Rect(x: x, y: y, width: width, height: 2)
            let background = isChosen ? theme.selectionQuiet : theme.background
            canvas.fill(row, Style(fg: theme.text, bg: background))
            canvas.put((isChosen ? " ❯ " : "   ") + TextWidth.truncated(choice.title, to: width - 4), x: x, y: y, style: Style(fg: isChosen ? theme.accent : theme.text, bg: background, .bold))
            canvas.put("   " + TextWidth.truncated(choice.detail, to: width - 4), x: x, y: y + 1, style: Style(fg: theme.tertiary, bg: background))
            canvas.hit(row) { [weak self] event in
                guard case .down(.left) = event.kind else { return false }
                self?.startChoice = index
                choice.action()
                return true
            }
            y += 2
        }
        if y + 1 < rect.maxY, field.core.isEmpty {
            canvas.putCentered("↑↓ choose · Return opens · or type a question", in: rect, y: min(rect.maxY - 1, y + 1), style: theme.faint)
        }
    }

    // MARK: the column's pieces

    private func build(width: Int, theme: Theme) {
        builtWidth = width
        isDirty = false
        var built: [Element] = []
        func blank(_ rows: Int = 1) { built.append(Element(height: rows) { _, _ in }) }
        func lines(_ lines: [ProseLine], indent: Int = 0) {
            guard !lines.isEmpty else { return }
            built.append(Element(height: lines.count) { [weak self] canvas, rect in
                for (index, line) in lines.enumerated() where rect.y + index >= canvas.clip.y && rect.y + index < canvas.clip.maxY {
                    ProseLayout.draw(line, on: canvas, x: rect.x + indent, y: rect.y + index) { link in self?.follow(link) }
                }
            })
        }
        let hidesLog = environment.askSettings.hidesQueryLog
        let turns = conversation.turns
        for (number, turn) in turns.enumerated() {
            blank()
            // The question.
            let question = TextWidth.wrapped(turn.question, to: width - 4)
            built.append(Element(height: question.count) { [weak self] canvas, rect in
                for (index, line) in question.enumerated() {
                    canvas.put(index == 0 ? "❯ " : "  ", x: rect.x, y: rect.y + index, style: Style(fg: theme.accent, bg: theme.background, .bold))
                    canvas.put(line, x: rect.x + 2, y: rect.y + index, style: theme.base.bold)
                }
                // The pencil beside a question puts it back into the field.
                if !turn.isRunning, let self, rect.width > 12 {
                    let pencil = Rect(x: rect.maxX - 3, y: rect.y, width: 3, height: 1)
                    canvas.put(" ✎ ", x: pencil.x, y: pencil.y, style: theme.faint)
                    canvas.onClick(pencil) { [weak self] in self?.edit(turn) }
                }
                _ = self
            })
            // The query log.
            let steps = turn.listedSteps(withFailedAttempts: turn.attemptsShown == true).filter { $0.kind != .thought }
            if !steps.isEmpty {
                let isOpen = turn.showsLog(hiddenBySetting: hidesLog)
                let summary = turn.traceSummary
                built.append(Element(height: 1) { [weak self] canvas, rect in
                    let label = (isOpen ? "▾ " : "▸ ") + (summary.isEmpty ? "Query log" : summary)
                    let used = canvas.put(TextWidth.truncated(label, to: rect.width - 2), x: rect.x + 2, y: rect.y, style: theme.quiet)
                    let area = Rect(x: rect.x + 2, y: rect.y, width: used, height: 1)
                    let toggle: () -> Void = { [weak self] in self?.conversation.setTraceExpanded(!isOpen, for: turn.id) }
                    if canvas.clip.contains(Point(area.x, area.y)) {
                        canvas.onClick(area, toggle)
                        self?.buttons.append((area, toggle))
                    }
                })
                if isOpen {
                    for step in steps {
                        var rows: [ProseLine] = []
                        let mark = step.isRunning ? TUI.shared.spinner : (step.isError ? "✗" : "✓")
                        rows.append(ProseLine([.init("  " + mark + " ", Style(fg: step.isError ? theme.error : theme.success, bg: theme.background)),
                                               .init(TextWidth.truncated(step.title, to: width - 8), theme.quiet)]))
                        if let sql = step.sql {
                            let code = sql.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
                            for line in code.prefix(12) {
                                rows.append(ProseLine([.init("      " + TextWidth.truncated(line.replacingOccurrences(of: "\t", with: "    "), to: width - 8), Style(fg: theme.comment, bg: theme.background))]))
                            }
                            if code.count > 12 { rows.append(ProseLine([.init("      … \(code.count - 12) more lines", theme.faint)])) }
                        }
                        if let outcome = step.outcome, !outcome.isEmpty {
                            let first = outcome.split(separator: "\n").first.map(String.init) ?? ""
                            rows.append(ProseLine([.init("      → " + TextWidth.truncated(first, to: width - 10), Style(fg: step.isError ? theme.error : theme.tertiary, bg: theme.background))]))
                        }
                        lines(rows)
                    }
                    if let note = turn.failedAttemptsNote, turn.attemptsShown != true {
                        built.append(Element(height: 1) { [weak self] canvas, rect in
                            let used = canvas.put("    " + note, x: rect.x, y: rect.y, style: theme.faint)
                            let area = Rect(x: rect.x + 4, y: rect.y, width: used - 4, height: 1)
                            canvas.onClick(area) { [weak self] in self?.conversation.setAttemptsShown(true, for: turn.id) }
                        })
                    }
                }
            }
            blank()
            // The answer: prose, results, proposals, in their order.
            let citations = turn.citations.map(\.id)
            for block in turn.blocks {
                switch block {
                case .prose(let text):
                    let prose = ProseLayout.lines(AnswerText.blocks(of: text, citations: citations), width: width - 2, theme: theme, background: theme.background)
                    lines(prose, indent: 2)
                    blank()
                case .data(let data):
                    built += result(data, of: turn, width: width - 2, theme: theme)
                    blank()
                case .proposal(let proposal):
                    built.append(self.proposal(proposal, width: width - 2, theme: theme))
                    blank()
                }
            }
            if turn.isRunning, turn.blocks.isEmpty, !turn.answer.isEmpty {
                // The answer as it is being written.
                lines(ProseLayout.lines(AnswerText.blocks(of: AnswerText.plainText(turn.answer)), width: width - 2, theme: theme, background: theme.background), indent: 2)
            }
            if let failure = turn.failure {
                let failureLines = TextWidth.wrapped(failure.replacingOccurrences(of: "this Mac", with: "this computer").replacingOccurrences(of: "Mac’s", with: "computer’s"), to: width - 4)
                lines(failureLines.map { ProseLine([.init($0, Style(fg: theme.error, bg: theme.background))]) }, indent: 2)
            } else if turn.state == .cancelled {
                lines([ProseLine([.init("Cancelled.", theme.faint)])], indent: 2)
            } else if turn.state == .interrupted {
                lines([ProseLine([.init("This answer was not finished: the program ended while it was being written.", theme.faint)])], indent: 2)
            }
            if !turn.citations.isEmpty {
                var rows = [ProseLine([.init("Sources", theme.faint)])]
                for (index, citation) in turn.citations.enumerated() {
                    rows.append(ProseLine([.init("[\(index + 1)] ", Style(fg: theme.accent, bg: theme.background)), .init(TextWidth.truncated(citation.heading, to: width - 10), theme.quiet)]))
                }
                lines(rows, indent: 2)
            }
            // What the answer took, quietly.
            if !turn.isRunning, let seconds = turn.seconds {
                let facts = [turn.model, Words.elapsed(seconds)].compactMap { $0 }.joined(separator: " · ")
                lines([ProseLine([.init(facts, theme.faint)])], indent: 2)
            }
            // Under the last answer: questions to go on with.
            if number == turns.count - 1, !turn.isRunning, let suggestions = turn.suggestions, !suggestions.isEmpty {
                blank()
                for suggestion in suggestions.prefix(3) {
                    built.append(Element(height: 1) { [weak self] canvas, rect in
                        let label = "→ " + TextWidth.truncated(suggestion, to: rect.width - 6)
                        let used = canvas.put(label, x: rect.x + 2, y: rect.y, style: Style(fg: theme.accent, bg: theme.background))
                        let area = Rect(x: rect.x + 2, y: rect.y, width: used, height: 1)
                        let ask: () -> Void = { [weak self] in
                            self?.conversation.ask(suggestion)
                            self?.scrollFromEnd = 0
                        }
                        if canvas.clip.contains(Point(area.x, area.y)) {
                            canvas.onClick(area, ask)
                            self?.buttons.append((area, ask))
                        }
                    })
                }
            }
        }
        blank()
        elements = built
    }

    private func follow(_ link: String) {
        if link.hasPrefix("cite:") { return }
        if let help = HelpLink(link) { return TUI.shared.present(HelpPanel(environment: environment, link: help)) }
        TUI.shared.copy(link)
        window.note("Copied \(link)")
    }

    /// The pencil: the question goes back into the field; asking again replaces that answer and the ones after it.
    private func edit(_ turn: AskTurn) {
        guard !conversation.isRunning else { return }
        TUI.shared.present(PromptModal(title: "Ask again", message: "Asking again replaces this answer and the ones after it.", text: turn.question, action: "Ask Again") { [weak self] text in
            guard let self, let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
            self.conversation.reask(turn.id, text)
            self.scrollFromEnd = 0
        })
    }

    // MARK: a result in an answer

    private static let shownRows = 10

    private func page(for block: AskDataBlock) -> ResultPage? {
        if let page = pages[block.id] { return page }
        guard pageTasks[block.id] == nil, let handle = conversation.slot(for: block.id)?.current else { return nil }
        pageTasks[block.id] = Task { [weak self] in
            let page = try? await handle.page(offset: 0, count: min(handle.rowCount, Self.shownRows), structured: false, textLimit: 200)
            guard let self else { return }
            self.pageTasks[block.id] = nil
            if let page {
                self.pages[block.id] = page
                self.isDirty = true
                TUI.shared.setNeedsDisplay()
            }
        }
        return nil
    }

    private func result(_ block: AskDataBlock, of turn: AskTurn, width: Int, theme: Theme) -> [Element] {
        var built: [Element] = []
        let slot = conversation.slot(for: block.id)
        let handle = slot?.current
        // One value stands in the text as itself.
        if block.style == .value, let value = block.valueText {
            built.append(Element(height: 1) { canvas, rect in
                canvas.put("  " + TextWidth.truncated(value, to: rect.width - 4), x: rect.x, y: rect.y, style: Style(fg: theme.text, bg: theme.background, .bold))
            })
            return built
        }
        let showsChart = block.chart?.isShown == true
        let rowsWord = block.isComplete ? Words.rows(block.rowCount) : "the first \(Words.rows(block.rowCount))"
        // Over the result: what it is, and what can be done with its statement.
        built.append(Element(height: 1) { [weak self] canvas, rect in
            guard let self else { return }
            var x = rect.x + 2
            x += canvas.put(showsChart ? "Chart" : "Result", x: x, y: rect.y, style: theme.base.bold)
            x += canvas.put(" · " + rowsWord + (handle == nil ? " · no longer kept" : ""), x: x, y: rect.y, style: theme.faint) + 2
            x += self.button(canvas, "Copy SQL", x: x, y: rect.y, theme: theme) { [weak self] in
                TUI.shared.copy(block.sql)
                self?.window.note("Copied the statement")
            } + 1
            x += self.button(canvas, "Open in SQL Editor", x: x, y: rect.y, theme: theme) { [weak self] in
                self?.window.openQuery(block.sql + (block.sql.hasSuffix(";") ? "" : ";"))
            } + 1
            if handle == nil {
                self.button(canvas, "Run Again", x: x, y: rect.y, theme: theme) { [weak self] in
                    Task { await self?.conversation.rerun(block.id) }
                }
            }
        })
        guard let handle else { return built }
        if showsChart, let chart = block.chart {
            let columns = max(20, width - 2)
            let rows = ChartCanvas.rows(forColumns: columns)
            built.append(Element(height: rows) { [weak self] canvas, rect in
                guard let self else { return }
                let area = Rect(x: rect.x + 2, y: rect.y, width: columns, height: rows)
                switch self.scene(for: block.id, spec: chart.spec, handle: handle, columns: columns, rows: rows) {
                case .success(let scene)?: ChartCanvas.draw(scene, on: canvas, in: area, theme: theme)
                case .failure(let error)?:
                    canvas.put(TextWidth.truncated("The chart could not be drawn: \(error.localizedDescription)", to: area.width), x: area.x, y: area.y, style: Style(fg: theme.warning, bg: theme.background))
                case nil:
                    canvas.put(TUI.shared.spinner + " Drawing the chart…", x: area.x, y: area.y, style: theme.faint)
                }
            })
        } else {
            built.append(table(block, handle: handle, width: width, theme: theme))
        }
        // Under it: all rows, the columns' statistics, the chart.
        built.append(Element(height: 1) { [weak self] canvas, rect in
            guard let self else { return }
            var x = rect.x + 2
            x += self.button(canvas, showsChart ? "Rows" : "Chart", x: x, y: rect.y, theme: theme) { [weak self] in self?.toggleChart(block, slot: slot) } + 1
            x += self.button(canvas, "All Rows and Columns…", x: x, y: rect.y, theme: theme) {
                guard let slot else { return }
                TUI.shared.present(ResultModal(slot: slot, title: turn.question, sql: block.sql))
            } + 1
            if let note = self.chartNotes[block.id] { canvas.put(TextWidth.truncated(note, to: rect.maxX - x), x: x, y: rect.y, style: theme.faint) }
        })
        return built
    }

    private func table(_ block: AskDataBlock, handle: ResultHandle, width: Int, theme: Theme) -> Element {
        let columns = handle.columns
        guard let page = page(for: block) else {
            return Element(height: 1) { canvas, rect in canvas.put("  " + TUI.shared.spinner + " Reading the rows…", x: rect.x, y: rect.y, style: theme.faint) }
        }
        // The widths the columns need, within the column of text; the columns that do not fit are counted.
        var widths: [Int] = []
        var used = 0
        for (index, column) in columns.enumerated() {
            var widest = TextWidth.of(column.name)
            for row in 0..<page.rowCount { widest = max(widest, TextWidth.of(CellText.oneLine(page.text(row: row, column: index) ?? "NULL", limit: 40))) }
            widest = min(widest, 36)
            if used + widest + 2 > width - 4, !widths.isEmpty { break }
            widths.append(min(widest, max(4, width - 4 - used)))
            used += widest + 2
        }
        let hiddenColumns = columns.count - widths.count
        let more = handle.rowCount - page.rowCount
        let height = 2 + page.rowCount + (more > 0 || hiddenColumns > 0 ? 1 : 0)
        return Element(height: height) { canvas, rect in
            var x = rect.x + 2
            for (index, columnWidth) in widths.enumerated() {
                let column = columns[index]
                let trailing = column.alignment == .trailing
                canvas.put(TextWidth.padded(column.name, to: columnWidth, trailing: trailing), x: x, y: rect.y, style: theme.base.bold)
                canvas.put(String(repeating: "─", count: columnWidth), x: x, y: rect.y + 1, style: theme.line)
                for row in 0..<page.rowCount {
                    let value = page.text(row: row, column: index)
                    let text = value.map { CellText.oneLine($0, limit: 40) } ?? "NULL"
                    canvas.put(TextWidth.padded(text, to: columnWidth, trailing: trailing), x: x, y: rect.y + 2 + row,
                               style: value == nil ? Style(fg: theme.tertiary, bg: theme.background, .italic) : theme.base)
                }
                x += columnWidth + 2
            }
            if more > 0 || hiddenColumns > 0 {
                let parts = [more > 0 ? "\(Words.rows(more)) more" : nil, hiddenColumns > 0 ? "\(Words.columns(hiddenColumns)) more" : nil].compactMap { $0 }
                canvas.put("… " + parts.joined(separator: ", "), x: rect.x + 2, y: rect.y + 2 + page.rowCount, style: theme.faint)
            }
        }
    }

    private func scene(for id: String, spec: String, handle: ResultHandle, columns: Int, rows: Int) -> Result<Scene, Error>? {
        if let known = scenes[id], known.columns == columns, known.rows == rows, known.spec == spec { return known.scene }
        guard !sceneTasks.contains(id) else { return nil }
        sceneTasks.insert(id)
        Task { [weak self] in
            let made: Result<Scene, Error>
            do {
                let table = try await AskCharts.table(of: handle)
                made = .success(try ChartCanvas.scene(spec: spec, table: table, columns: columns, rows: rows))
            } catch {
                made = .failure(error)
            }
            guard let self else { return }
            self.sceneTasks.remove(id)
            self.scenes[id] = (columns, rows, spec, made)
            TUI.shared.setNeedsDisplay()
        }
        return nil
    }

    /// The Chart switch under a result: the chart the model described, or the one the columns suggest.
    private func toggleChart(_ block: AskDataBlock, slot: ResultSlot?) {
        if let chart = block.chart {
            conversation.setChart(AskChart(spec: chart.spec, isShown: !chart.isShown), for: block.id)
            return
        }
        guard let slot else { return }
        Task { [weak self] in
            do {
                let table = try await AskCharts.table(of: slot.base)
                guard let choice = AskCharts.choose(for: table, sql: block.sql) else {
                    self?.chartNotes[block.id] = "No chart suggests itself for these columns."
                    self?.isDirty = true
                    TUI.shared.setNeedsDisplay()
                    return
                }
                self?.conversation.setChart(AskChart(spec: choice.json, isShown: true), for: block.id)
            } catch {
                self?.chartNotes[block.id] = error.localizedDescription
                self?.isDirty = true
            }
            TUI.shared.setNeedsDisplay()
        }
    }

    // MARK: a proposed change

    private func proposal(_ proposal: AskProposal, width: Int, theme: Theme) -> Element {
        let code = proposal.sql.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).replacingOccurrences(of: "\t", with: "    ") }
        let reason = proposal.reason.isEmpty ? [] : TextWidth.wrapped(proposal.reason, to: width - 6)
        let message = proposal.message.map { TextWidth.wrapped($0, to: width - 6) } ?? []
        let height = 2 + 1 + reason.count + code.count + 1 + message.count + 1
        return Element(height: height) { [weak self] canvas, rect in
            guard let self else { return }
            let box = Rect(x: rect.x + 2, y: rect.y, width: rect.width - 2, height: height)
            let color: Color = proposal.state == .failed ? theme.error : (proposal.state == .done ? theme.success : theme.warning)
            canvas.box(box, style: Style(fg: color, bg: theme.background))
            var y = box.y + 1
            let heading: String
            switch proposal.state {
            case .pending: heading = "\(AppEnvironment.name) proposes a change. Nothing has been run."
            case .running: heading = "Running the statement…"
            case .done: heading = "The statement was run."
            case .failed: heading = "The statement failed. Nothing was changed."
            case .dismissed: heading = "Dismissed. Nothing was run."
            }
            canvas.put(TextWidth.truncated(heading, to: box.width - 4), x: box.x + 2, y: y, style: Style(fg: color, bg: theme.background, .bold))
            y += 1
            for line in reason {
                canvas.put(line, x: box.x + 2, y: y, style: theme.quiet)
                y += 1
            }
            for line in code {
                canvas.put(TextWidth.truncated(line, to: box.width - 4), x: box.x + 2, y: y, style: Style(fg: theme.codeText, bg: theme.background))
                y += 1
            }
            for line in message {
                canvas.put(line, x: box.x + 2, y: y, style: Style(fg: proposal.state == .failed ? theme.error : theme.secondary, bg: theme.background))
                y += 1
            }
            if proposal.state == .pending {
                var x = box.x + 2
                // (Return does not press it: it has to be chosen.)
                x += self.button(canvas, "Run This", x: x, y: y, theme: theme, isDefault: true) { [weak self] in
                    Task { await self?.conversation.runProposal(proposal.id) }
                } + 2
                self.button(canvas, "Dismiss", x: x, y: y, theme: theme) { [weak self] in self?.conversation.dismissProposal(proposal.id) }
            }
        }
    }
}

/// A result of an answer in full: the grid with every row, and the statistics of its columns.
@MainActor
final class ResultModal: Modal {
    private let pane = ResultsPane()
    private let title: String
    private let sql: String

    init(slot: ResultSlot, title: String, sql: String) {
        self.title = title
        self.sql = sql
        super.init()
        var state = ResultPaneState(body: .grid(slot))
        let handle = slot.current
        state.source = .run
        state.status = "\(handle.isComplete ? Words.rows(handle.rowCount) : "first \(Words.rows(handle.rowCount))") · \(Words.columns(handle.columns.count)) · Esc closes"
        pane.show(state, progress: nil, history: nil)
        pane.isFocused = true
        pane.grid.onEscape = { [weak self] in self?.dismiss() }
    }

    override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let rect = bounds.inset(2, 1)
        canvas.fill(rect, theme.base)
        canvas.box(rect, style: Style(fg: theme.tertiary, bg: theme.background), title: TextWidth.truncated(title, to: rect.width - 10), titleStyle: theme.base.bold)
        canvas.hit(rect) { _ in true }
        pane.draw(canvas, in: rect.inset(1, 1), theme: theme)
    }

    override func key(_ event: KeyEvent) -> Bool {
        if event.isCharacter("c", .ctrl) { pane.grid.copy(); return true }
        if event.isCharacter("a", .ctrl) { pane.grid.selectAll(); return true }
        if !pane.key(event), event.is(.escape) { dismiss() }
        return true
    }

    override func didDismiss() {
        pane.explorer.model.isActive = false
    }
}
