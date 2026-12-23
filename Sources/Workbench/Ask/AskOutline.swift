// A conversation as a window shows it that is not made of the Mac's views (dux for Windows): the same things in
// the same order with the same words, as plain values that go through the core's interface as JSON. The rules
// are the ones of the Mac's views (Sources/DuckDB/Ask): what the start page offers, when the query log is open,
// which statement stands unfolded over its result, when "Chart", "Columns" and "Run Again" are offered, what a
// proposal says in each of its states, how the queue is headed.
import Assistant
import DuckDBEngine
import Foundation

@MainActor
public enum AskOutline {
    /// What is behind a result that has its rows: how the window asks for them (the core's own description of a result).
    public typealias ResultDescription = (ResultSlot) -> [String: Any]

    // MARK: the start page

    public static func start(hasData: Bool, sample: AskSample?) -> [String: Any] {
        let offer = AskStart(hasData: hasData, sample: sample)
        var page: [String: Any] = ["heading": AskStart.heading, "words": AskStart.words, "drop": AskStart.dropWords, "kinds": AskStart.dropKinds,
                                   "open": AskStart.openTitle, "questions": offer.questions]
        if let sample = offer.sample { page["sample"] = ["title": sample.title, "about": sample.about] }
        return page
    }

    // MARK: the queue

    /// `nil` when nothing waits.
    public static func queue(of conversation: AskConversationModel, appName: String) -> [String: Any]? {
        guard !conversation.queue.isEmpty else { return nil }
        let held = conversation.queueWaitsForThePerson
        return ["held": held, "title": held ? "Not sent" : "Next, when \(appName) is ready",
                "items": conversation.queue.map { ["id": $0.id.uuidString, "words": $0.words, "dropped": $0.dropped != nil] }]
    }

    // MARK: prose

    private static func runs(_ inline: [ProseInline]) -> [[String: Any]] {
        inline.map { piece in
            switch piece {
            case .text(let text): return ["k": "text", "s": text]
            case .code(let text): return ["k": "code", "s": text]
            case .bold(let text): return ["k": "bold", "s": text]
            case .italic(let text): return ["k": "italic", "s": text]
            case .citation(_, let number): return ["k": "cite", "s": "\(number)"]
            case .link(let words, let to): return ["k": "link", "s": words, "to": to]
            }
        }
    }

    private static func plain(_ inline: [ProseInline]) -> String {
        inline.map { piece -> String in
            switch piece {
            case .text(let text), .code(let text), .bold(let text), .italic(let text): return text
            case .citation(_, let number): return "[\(number)]"
            case .link(let words, _): return words
            }
        }.joined()
    }

    public static func prose(_ text: String, citations: [String] = []) -> [[String: Any]] {
        AnswerText.blocks(of: text, citations: citations).map { block in
            switch block {
            case .paragraph(let inline): return ["kind": "p", "runs": runs(inline)]
            case .heading(let level, let inline): return ["kind": "h", "level": level, "runs": runs(inline)]
            case .list(let ordered, let items, let start): return ["kind": "list", "ordered": ordered, "start": start, "items": items.map(runs)]
            case .code(let language, let text): return ["kind": "code", "text": text, "sql": AskSQL.isSQL(language: language)]
            case .table(let table):
                var described: [String: Any] = ["kind": "table", "rows": table.rows.map { $0.map(plain) }, "numeric": table.isNumeric]
                if let header = table.header { described["header"] = header.map(plain) }
                return described
            }
        }
    }

    // MARK: a turn

    private static func normal(_ sql: String) -> String {
        sql.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == ";" }).joined(separator: " ")
    }

    private static func proposal(_ proposal: AskProposal) -> [String: Any] {
        var status = ""
        switch proposal.state {
        case .pending: status = proposal.message ?? ""
        case .running: status = "Running…"
        case .done: status = "You ran this. " + (proposal.message ?? "")
        case .failed: status = proposal.message ?? "It failed."
        case .dismissed: status = "Dismissed. It was not run."
        }
        let open = proposal.state == .pending || proposal.state == .failed
        return ["kind": "proposal", "id": proposal.id, "sql": proposal.sql, "reason": proposal.reason, "state": proposal.state.rawValue, "status": status,
                "run": open ? (proposal.state == .failed ? "Run Again" : "Run This") : "", "dismiss": open ? "Dismiss" : ""]
    }

    private static func data(_ block: AskDataBlock, place: String, in turn: AskTurn, logOpen: Bool, compact: Bool, conversation: AskConversationModel,
                             describe: ResultDescription) -> [String: Any] {
        let slot = conversation.slot(for: block.id)
        let rows = "\(block.isComplete ? "" : "first ")\(Words.count(block.rowCount)) \(block.rowCount == 1 ? "row" : "rows")"
        var out: [String: Any] = ["kind": "data", "id": block.id, "place": place, "style": block.style.rawValue, "sql": block.sql, "compact": compact]
        var caption = rows
        var showsGrid = false
        switch block.style {
        case .value:
            out["value"] = block.valueText.map { AskCharts.grouped(AskCharts.shownDouble($0)) } ?? "…"
            caption = block.columnNames.first ?? ""
        case .summary:
            caption = rows + " · " + block.columnNames.prefix(6).joined(separator: ", ") + (block.columnNames.count > 6 ? ", …" : "")
        case .table, .chart, .map:
            // A chart or a map that was asked for stands for its rows: they are behind the "Chart" or the "Map" switch.
            showsGrid = slot != nil && !(block.style == .chart && block.chart?.isShown == true) && !(block.style == .map && block.map?.isShown == true)
            if slot == nil { caption = "\(rows) · the rows are no longer kept" }
        }
        out["caption"] = caption
        let charted = block.style == .table || block.style == .chart
        let showsChart = charted && block.chart?.isShown == true && slot != nil
        let mapped = block.style == .table || block.style == .map
        let showsMap = mapped && block.map?.isShown == true && slot != nil
        if let slot, showsGrid || showsChart || showsMap {
            var result = describe(slot)
            result["target"] = "ask:" + block.id
            out["result"] = result
        }
        out["grid"] = showsGrid
        out["chart"] = showsChart
        out["chartOffered"] = charted && slot != nil && (block.chart != nil || slot.map(AskCharts.mayHaveChart) == true)
        // The result on the map of the world: `AskMaps.scene` of the result (with `map`, the columns it is drawn from) is what to draw.
        out["map"] = showsMap
        out["mapOffered"] = mapped && slot != nil && (block.map != nil || slot.map(AskMaps.mayHaveMap) == true)
        if showsMap, let map = block.map {
            out["mapColumns"] = AskMaps.Request(geometry: map.geometry, longitude: map.longitude, latitude: map.latitude, label: map.label, size: map.size).arguments
        }
        out["columnsOffered"] = slot != nil && block.style != .value
        if slot != nil, block.style != .value {
            out["columnsTitle"] = ExplorerOutline.answerButton
            out["columnsTip"] = ExplorerOutline.answerTip
        }
        out["rerunOffered"] = !(slot != nil || block.style == .value && block.valueText != nil)
        // The statement: in sight over a table (it folds away), unless the open query log ends with it already; as the person left it.
        var showsSQL = block.style == .table
        if logOpen, let last = turn.steps.last(where: { $0.kind == .query && !$0.isError })?.sql, normal(last) == normal(block.sql) { showsSQL = false }
        if let kept = turn.viewState?.statements?[place] { showsSQL = kept }
        out["showsSQL"] = showsSQL
        return out
    }

    private static func step(_ step: AskStep, in turn: AskTurn) -> [String: Any] {
        var title = step.kind == .thought || turn.pipeline == true ? step.title : (step.isRepair ? "Repaired the query and ran it again" : step.title)
        if let outcome = step.outcome, !step.isError { title += "  ·  " + outcome }
        var out: [String: Any] = ["id": step.id, "kind": step.isError ? "error" : step.isRepair && step.kind == .query ? "repair" : step.kind.rawValue,
                                  "title": title, "running": step.isRunning]
        if let sql = step.sql { out["sql"] = sql }
        if step.isError, let outcome = step.outcome { out["error"] = outcome }
        // The rows the model read of a result: one line, opened by its disclosure.
        if !step.isError, let seen = step.seen, seen.contains("\n") {
            out["rows"] = seen
            out["rowsOpen"] = turn.viewState?.openRows?.contains(step.id) ?? false
        }
        return out
    }

    public static func turn(_ turn: AskTurn, in conversation: AskConversationModel, hidesLog: Bool = false, appName: String, describe: ResultDescription) -> [String: Any] {
        var out: [String: Any] = ["id": turn.id.uuidString, "question": turn.question, "state": turn.state.rawValue, "editable": !turn.isRunning]

        // The trace: one line when closed, its steps when open; not there when nothing was done.
        let summary = turn.traceSummary
        let working = turn.isRunning && summary.isEmpty && turn.pipeline != true
        let expanded = turn.showsLog(hiddenBySetting: hidesLog)
        if !turn.steps.isEmpty || working {
            out["trace"] = ["title": working ? "Working…" : (summary.isEmpty ? "Query log" : summary), "expanded": expanded, "working": working]
        }
        if let sql = turn.pendingStatement { out["pending"] = sql }
        let attemptsShown = turn.attemptsShown == true
        out["steps"] = expanded ? turn.listedSteps(withFailedAttempts: attemptsShown).map { step($0, in: turn) } : []
        if expanded, let note = turn.failedAttemptsNote { out["attempts"] = ["title": attemptsShown ? "Hide the attempts that failed" : note, "shown": attemptsShown] }

        // The answer.
        var blocks: [[String: Any]] = []
        var places: [String] = []
        let compact = turn.dataBlocks.filter { $0.style == .table }.count > 1
        let unbound = turn.state == .failed && turn.failureKind == "unbound" && turn.steps.contains { $0.kind == .query && $0.sql != nil }
        for block in unbound ? [] : turn.blocks {
            switch block {
            case .prose(let text): blocks.append(["kind": "prose", "blocks": prose(text, citations: turn.citations.map(\.id))])
            case .data(let block):
                // (An answer may name one result more than once, as a number and then as its rows: each is a view of its own.)
                let again = places.filter { $0 == block.id || $0.hasPrefix(block.id + "#") }.count
                let place = block.id + (again > 0 ? "#\(again + 1)" : "")
                places.append(place)
                blocks.append(data(block, place: place, in: turn, logOpen: expanded, compact: compact, conversation: conversation, describe: describe))
            case .proposal(let known): blocks.append(proposal(known))
            }
        }
        out["blocks"] = blocks
        out["sources"] = turn.citations.enumerated().map { ["id": $1.id, "title": "\($0 + 1)  \($1.heading)"] }
        out["suggestions"] = turn.state == .finished ? turn.suggestions ?? [] : []

        // What went wrong, said where it happened.
        if turn.state == .failed {
            var failure: [String: Any] = ["text": turn.failure ?? "Something went wrong.", "models": turn.failureKind == "noModel" || turn.failureKind == "outOfMemory"]
            if unbound, let sql = turn.steps.last(where: { $0.kind == .query })?.sql {
                failure["said"] = "The model could not write a query that DuckDB accepts. Its last attempt:"
                failure["sql"] = sql
            }
            out["failure"] = failure
        }
        switch turn.state {
        case .cancelled: out["note"] = "Cancelled."
        case .interrupted: out["note"] = "This answer was not finished: \(appName) was quit while it was working."
        default: break
        }
        return out
    }

    /// The conversation: what it is about, its turns, what waits.
    /// (`hidesLog`: the setting "Hide the query log in Ask".)
    public static func conversation(_ conversation: AskConversationModel, chips: AskChipDetails, hidesLog: Bool = false, appName: String, describe: ResultDescription) -> [String: Any] {
        var out: [String: Any] = ["running": conversation.isRunning,
                                  "turns": conversation.turns.map { turn($0, in: conversation, hidesLog: hidesLog, appName: appName, describe: describe) }]
        chips.keep(only: conversation.subjects)
        out["subjects"] = conversation.subjects.map { subject -> [String: Any] in
            let detail = chips.detail(of: subject)
            return ["path": subject.path, "name": subject.name, "detail": detail, "folder": subject.isFolder, "missing": detail == "not found"]
        }
        if let queue = queue(of: conversation, appName: appName) { out["queue"] = queue }
        return out
    }

    // MARK: a source of an answer

    /// Where a passage is from, under its text: which documentation, that it is read on this computer, its licence.
    public static func passageSource(_ info: KnowledgePackInfo?) -> String {
        "DuckDB \(info?.duckdbVersion ?? "") documentation, on this Mac" + ((info?.licence).map { " · \($0)" } ?? "")
    }

    /// A passage of the documentation as a source of an answer opens it: its heading, its text as prose, where it
    /// is from (the Mac's popover of a source: the same three things in the same order).
    public static func passage(_ passage: DocPassage, info: KnowledgePackInfo?) -> [String: Any] {
        ["heading": passage.heading, "blocks": prose(passage.text), "source": passageSource(info)]
    }

    /// The passage a source names, read from the documentation on this computer; `nil` when it has none of that id
    /// (or there is no documentation): the source then opens nothing.
    public static func passage(_ id: String, in knowledge: KnowledgeSource?) async -> [String: Any]? {
        guard let knowledge, let found = await knowledge.read(id) else { return nil }
        return passage(found, info: await knowledge.info())
    }

    // MARK: the window's conversations

    public static let renameTitle = "Rename Conversation"
    /// Under the name's field: what the Mac's tab does with an empty name.
    public static let renameWords = "Leave the name empty to call it after its first question again."

    /// The window's conversations as a list, for a window that has no strip of tabs: each with its name, which one is
    /// in front, which one works; and what can be done with the one in front, in the order of the list's menu.
    /// (The Mac's strip renames by a double click and reorders by dragging; a list moves a place at a time.)
    public static func conversations(of window: DatabaseWindowModel) -> [String: Any] {
        let count = window.conversations.count, front = window.selectedConversation
        let list = window.conversations.enumerated().map { index, one in
            ["title": one.title, "current": index == front, "running": one.isRunning, "named": one.customTitle != nil] as [String: Any]
        }
        let menu: [[String: Any]] = [
            ["id": "rename", "title": "Rename…", "enabled": true],
            ["id": "moveUp", "title": "Move Up", "enabled": front > 0],
            ["id": "moveDown", "title": "Move Down", "enabled": front < count - 1],
            ["id": "close", "title": "Close This Conversation", "enabled": count > 1],
        ]
        return ["list": list, "menu": menu]
    }
}
