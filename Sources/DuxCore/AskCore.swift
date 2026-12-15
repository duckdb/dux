// Ask, as the window of dux for Windows shows it: the conversation in front (Workbench's AskOutline: the same
// things, words and rules as the Mac's views), the start page, the models while none answers, and the commands
// of everything that can be clicked in an answer.
#if os(Windows)
import Assistant
import DuckDBEngine
import Foundation
import Workbench

extension Core {
    func askState() -> [String: Any] {
        let conversation = model.ask
        var state = AskOutline.conversation(conversation, chips: chips, hidesLog: Core.outline.ask.hidesQueryLog, appName: Core.appName) { [unowned self] slot in describe(slot) }
        // (The words about the computer are the Mac's: "this Mac" is this computer here.)
        if var turns = state["turns"] as? [[String: Any]] {
            for index in turns.indices {
                if var failure = turns[index]["failure"] as? [String: Any], let text = failure["text"] as? String {
                    failure["text"] = Core.here(text)
                    turns[index]["failure"] = failure
                }
                if let note = turns[index]["note"] as? String { turns[index]["note"] = Core.here(note) }
            }
            state["turns"] = turns
        }
        state["progress"] = conversation.isRunning ? (conversation.progressText ?? "Working…") : ""
        state["placeholder"] = "Ask about your data"
        if let unavailable { state["unavailable"] = unavailable }
        if let models = modelsState() {
            state["models"] = models
            state["memory"] = setup.map { Core.here($0.memoryLine) } ?? ""
        }
        let ready = unavailable == nil && conversation.assistant != nil
        state["ready"] = ready
        if ready, let entry = conversation.model() { state["model"] = "\(entry.name) · on this computer" }
        if ready, state["models"] == nil, conversation.turns.isEmpty {
            state["start"] = AskOutline.start(hasData: model.hasTables || !conversation.subjects.isEmpty, sample: sample)
        }
        state["conversations"] = model.conversations.enumerated().map { index, one in
            ["title": one.title, "current": index == model.selectedConversation, "running": one.isRunning] as [String: Any]
        }
        return state
    }

    /// The result of an answer that a target names ("ask:r3"), with the question it answers.
    func askBlock(of target: String) -> (block: AskDataBlock, question: String)? {
        guard target.hasPrefix("ask:") else { return nil }
        let id = String(target.dropFirst(4))
        for turn in model.ask.turns {
            if let block = turn.dataBlocks.first(where: { $0.id == id }) { return (block, turn.question) }
        }
        return nil
    }

    /// The commands of the conversation; `nil` for a name that is not one of them.
    func askCommand(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        func flag(_ key: String) -> Bool { (command[key] as? NSNumber)?.boolValue ?? false }
        let conversation = model.ask
        let turn = UUID(uuidString: text("turn"))
        switch name {
        case "askSample":
            guard let sample, unavailable == nil, conversation.assistant != nil else { return ["asked": false] }
            conversation.trySample(sample)
        case "askLog":
            if let turn { conversation.setTraceExpanded(flag("expanded"), for: turn) }
        case "askAttempts":
            if let turn { conversation.setAttemptsShown(flag("shown"), for: turn) }
        case "askRows":
            if let turn { conversation.setRowsOpen(flag("open"), ofStep: text("step"), in: turn) }
        case "askStatement":
            if let turn { conversation.setStatementShown(flag("shown"), of: text("place"), in: turn) }
        case "askChart":
            let id = text("id")
            if let block = askBlock(of: "ask:" + id)?.block { conversation.setChart(AskChart(spec: block.chart?.spec ?? "auto", isShown: flag("on")), for: id) }
        case "askRerun":
            let id = text("id")
            Task { @MainActor in
                await conversation.rerun(id)
                changed()
            }
        case "askRunProposal":
            let id = text("id")
            Task { @MainActor in
                await conversation.runProposal(id)
                model.refreshCatalog()
                changed()
            }
        case "askDismissProposal":
            conversation.dismissProposal(text("id"))
        case "askQueueRemove":
            if let id = UUID(uuidString: text("id")) { conversation.removeQueued(id) }
        case "askQueueSend":
            conversation.sendQueued()
        case "askRemoveSubject":
            if let subject = conversation.subjects.first(where: { $0.path == text("path") }) { conversation.removeSubject(subject) }
        case "askReask":
            guard let turn, !conversation.isRunning else { return ["asked": false] }
            conversation.reask(turn, text("text"))
        case "askOpenInEditor":
            _ = model.openInEditor(text("sql"))
            if mode == "ask" { mode = "sql" }
        case "askNew":
            // (An empty conversation in front is the new one already.)
            if !conversation.turns.isEmpty { _ = model.newConversation() }
        case "askSelect":
            model.selectConversation((command["index"] as? NSNumber)?.intValue ?? -1)
        case "askClose":
            _ = model.closeConversation(at: model.selectedConversation)
        default:
            return nil
        }
        changed()
        return [:]
    }
}
#endif
