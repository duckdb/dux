// Ask, as the window of dux for Windows shows it: the conversation in front (Workbench's AskOutline: the same
// things, words and rules as the Mac's views), the start page, the models while none answers, and the commands
// of everything that can be clicked in an answer.
#if os(Windows)
import Assistant
import DuckDBEngine
import Foundation
import Geometry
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
            var start = AskOutline.start(hasData: model.hasTables || !conversation.subjects.isEmpty, sample: sample)
            // (What was opened last, as on the Mac's page: at most four, each with what it is and where.)
            let recent = recentForStart()
            if !recent.isEmpty {
                start["recent"] = recent
                start["recentHeading"] = "Recent"
            }
            state["start"] = start
        }
        closeAskMapsThatWereShut()
        // (The list, and what its menu offers for the one in front: a name, a place up or down, closing.)
        let conversations = AskOutline.conversations(of: model)
        state["conversations"] = conversations["list"]
        state["conversationMenu"] = conversations["menu"]
        state["renameTitle"] = AskOutline.renameTitle
        state["renameWords"] = AskOutline.renameWords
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

    // MARK: the map of a result
    //
    //   {"cmd":"askMapPanel","id":"r3"}   → {"panel":…} and, while the rows are read, "reading":true; the map is a
    //       panel of MapCore.swift (the same that shows the geometries of a grid: `mapView`, `mapReadout`), drawn
    //       from `AskMaps.scene` of the result: the shapes with their names, radii and colours. When it is read:
    //       {"event":"askMapPanel","id":"r3","panel":…,"title":…,"summary":…,"notes":[…]}, or with "problem": the
    //       sentence that says why there is no map. Asked again for the same rows and columns, the answer is the
    //       panel that is there ("known":true). {"none":true} for a result without a map that is shown.
    //   {"cmd":"askMapWindow","id":"r3"}  → the same shapes as a panel of their own, announced as the event
    //       "mapWindow" (as a grid's "Open in a Window" is): the window closes it with `mapClose`.
    // The panel of a result whose map is no longer shown (the switch, another conversation in front, a
    // conversation that was closed) is closed with the next state.

    /// What a panel of a result's map was made from: asked again for the same, it is the same panel.
    struct AskMapPanel {
        var panel: String
        var conversation: ObjectIdentifier
        var map: AskMap
        var slot: ObjectIdentifier
        var isCut: Bool
        var problem: String?
    }

    /// The result's shapes as the map's side takes them (the Mac's `AskMapBox.items`).
    static func mapItems(of scene: AskMapScene) -> [MapItem] {
        scene.shapes.map { shape in
            MapItem(geometry: shape.geometry, title: shape.label ?? "row \(Words.count(shape.row + 1))", label: shape.label, radius: shape.radius, colorIndex: shape.colorIndex)
        }
    }

    private func askMapPanel(of id: String) -> [String: Any] {
        let conversation = model.ask
        guard let block = askBlock(of: "ask:" + id)?.block, var map = block.map, map.isShown, let slot = conversation.slot(for: id) else { return ["none": true] }
        map.isShown = true
        let isCut = !block.isComplete
        if let known = askMapPanels[id], known.conversation == ObjectIdentifier(conversation), known.map == map, known.slot == ObjectIdentifier(slot), known.isCut == isCut {
            var answer: [String: Any] = ["panel": known.panel, "known": true]
            if let problem = known.problem { answer["problem"] = problem }
            return answer
        }
        if let old = askMapPanels[id] { maps.close(id: old.panel) }
        askMapNumber += 1
        let panel = "askmap\(askMapNumber).\(id)"
        askMapPanels[id] = AskMapPanel(panel: panel, conversation: ObjectIdentifier(conversation), map: map, slot: ObjectIdentifier(slot), isCut: isCut)
        let handle = slot.base
        Task { @MainActor [weak self] in
            let read: Result<AskMapScene, any Error>
            do { read = .success(try await AskMaps.scene(of: handle, map: map, isCut: isCut)) } catch { read = .failure(error) }
            // (Shut, or asked for other columns, while the rows were read: this one is nobody's.)
            guard let self, self.askMapPanels[id]?.panel == panel else { return }
            var event: [String: Any] = ["event": "askMapPanel", "id": id, "panel": panel]
            switch read {
            case .success(let scene):
                self.maps.open(id: panel, items: Core.mapItems(of: scene), crs: scene.crs, title: scene.title)
                event["title"] = scene.title
                event["summary"] = scene.summary
                event["notes"] = scene.notes
            case .failure(let error):
                let problem = (error as? AskMaps.Failure)?.sentence ?? "No map was drawn: \(error.localizedDescription)"
                self.askMapPanels[id]?.problem = problem
                event["problem"] = problem
            }
            self.emit(event)
        }
        return ["panel": panel, "reading": true]
    }

    private func askMapWindow(of id: String) {
        let conversation = model.ask
        guard let block = askBlock(of: "ask:" + id)?.block, let map = block.map, let slot = conversation.slot(for: id) else { return }
        askMapNumber += 1
        let panel = "mapwindow.ask\(askMapNumber)"
        let handle = slot.base, isCut = !block.isComplete
        Task { @MainActor [weak self] in
            guard let self, let scene = try? await AskMaps.scene(of: handle, map: map, isCut: isCut) else { return }
            self.maps.open(id: panel, items: Core.mapItems(of: scene), crs: scene.crs, title: scene.title)
            self.emit(["event": "mapWindow", "id": panel, "title": scene.title])
        }
    }

    /// Gives back the panels of results whose map is not shown in the conversation in front (any more).
    func closeAskMapsThatWereShut() {
        guard !askMapPanels.isEmpty else { return }
        let conversation = model.ask
        var shown: Set<String> = []
        for turn in conversation.turns {
            for block in turn.dataBlocks where block.map?.isShown == true && conversation.slot(for: block.id) != nil { shown.insert(block.id) }
        }
        for (id, known) in askMapPanels where known.conversation != ObjectIdentifier(conversation) || !shown.contains(id) {
            maps.close(id: known.panel)
            askMapPanels[id] = nil
        }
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
        case "askMap":
            // The "Map" switch of a result: its map is decided on the first time (AskMaps.plan), then shown or hidden.
            // What keeps it from being drawn comes as an event with the sentence to show beside the rows' count.
            let id = text("id"), on = flag("on")
            Task { @MainActor in
                if let problem = await conversation.showMap(on, for: id) { self.emit(["event": "askMap", "id": id, "problem": problem]) }
                changed()
            }
        case "askMapPanel":
            return askMapPanel(of: text("id"))
        case "askMapWindow":
            askMapWindow(of: text("id"))
            return [:]
        case "askMapScene":
            // What the map of a result shows, in words, for the view that has it: its title, what it is drawn from, the
            // lines under it, how many shapes and names it has and whether it is on the world (AskMapScene.outline).
            // Without a map, the sentence that says why. (The shapes themselves are AskMaps.scene's, for a map panel.)
            let id = text("id")
            Task { @MainActor in
                var event: [String: Any] = ["event": "askMapScene", "id": id]
                if let block = self.askBlock(of: "ask:" + id)?.block, let map = block.map, let slot = conversation.slot(for: id) {
                    do {
                        let scene = try await AskMaps.scene(of: slot.base, map: map, isCut: !block.isComplete)
                        event.merge(scene.outline) { known, _ in known }
                    } catch {
                        event["problem"] = (error as? AskMaps.Failure)?.sentence ?? "No map was drawn: \(error.localizedDescription)"
                    }
                } else {
                    event["problem"] = "No map was drawn: the rows are no longer kept."
                }
                self.emit(event)
            }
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
        case "askSource":
            // A source of an answer is opened: its passage of the documentation on this computer, as an event with
            // the heading, the text as prose and where it is from (AskOutline.passage); "missing" when the
            // documentation has no such passage, and then nothing opens (as on the Mac).
            let id = text("id"), asked = text("turn"), knowledge = conversation.knowledge
            Task { @MainActor in
                var event: [String: Any] = ["event": "askSource", "id": id, "turn": asked]
                if var passage = await AskOutline.passage(id, in: knowledge) {
                    passage["source"] = Core.here(passage["source"] as? String ?? "")
                    event.merge(passage) { known, _ in known }
                } else {
                    event["missing"] = true
                }
                self.emit(event)
            }
            return [:]
        case "askRename":
            // The name of the conversation in front; an empty one gives it its first question back (the Mac's rule).
            model.rename(conversation, to: text("title"))
        case "askMove":
            // The conversation in front a place up (-1) or down (1) in the list; it stays in front.
            guard model.moveConversationInFront(by: (command["by"] as? NSNumber)?.intValue ?? 0) else { return ["moved": false] }
        default:
            return nil
        }
        changed()
        return [:]
    }
}
#endif
