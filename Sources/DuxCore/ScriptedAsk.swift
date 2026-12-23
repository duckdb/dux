// For pictures and checks of the window: answers that are played from a file in place of a model, as the Mac
// app's pictures are made (Assistant/Mock). `DUX_ASK_SCRIPT` names a JSON file:
//
//   {"model": "slide-rule-12b", "pace": 0.02,
//    "rules": [{"words": ["heaviest"], "steps": [{"call": "run_query", "arguments": {"sql": "…"}}, {"say": "… {{result:$last}} …"}]}],
//    "fallback": [{"say": "…"}]}
//
// A step is one of: {"call": tool, "arguments": {…}}, {"write": tool, "arguments": {…}} (a call whose statement is seen
// while it is written), {"say": text}, {"status": text}, {"think": text},
// {"wait": seconds}, {"repair": sql, "thought": text}, {"fail": "outOfMemory" | "noModel" | "contextFull" | words}, {"hang": true}. The statements
// are run by the engine and the tables and charts are their results; only the sentences come from the file.
// Nothing of this is reached without the variable.
#if os(Windows)
import Assistant
import Foundation

struct ScriptedAsk {
    let assistant: MockAssistant
    let entry: ModelEntry

    init?(environment: [String: String]) {
        guard let path = environment["DUX_ASK_SCRIPT"], !path.isEmpty, let data = FileManager.default.contents(atPath: path),
              let file = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let wanted = file["model"] as? String ?? "slide-rule-12b"
        guard let entry = MockModelLibrary.catalogue.first(where: { $0.id == wanted }) ?? MockModelLibrary.catalogue.first else { return nil }
        self.entry = entry
        let rules = (file["rules"] as? [[String: Any]] ?? []).map { rule -> MockAssistant.Rule in
            let words = (rule["words"] as? [String] ?? []).map { $0.lowercased() }
            return MockAssistant.Rule(matches: { question in words.allSatisfy { question.lowercased().contains($0) } }, script: Self.script(rule["steps"]))
        }
        let fallback = file["fallback"] == nil ? MockScript([.say("I do not have a script for that question.")]) : Self.script(file["fallback"])
        assistant = MockAssistant(library: MockModelLibrary(physicalMemory: 32 << 30, ready: [entry.id]), rules: rules, fallback: fallback,
                                  pace: (file["pace"] as? NSNumber)?.doubleValue ?? 0)
    }

    private static func script(_ value: Any?) -> MockScript {
        MockScript((value as? [[String: Any]] ?? []).compactMap { step -> MockStep? in
            if let tool = step["call"] as? String { return .call(tool, step["arguments"] as? [String: String] ?? [:]) }
            if let tool = step["write"] as? String { return .write(tool, step["arguments"] as? [String: String] ?? [:]) }
            if let text = step["say"] as? String { return .say(text) }
            if let text = step["status"] as? String { return .status(text) }
            if let text = step["think"] as? String { return .think(text) }
            if let seconds = step["wait"] as? NSNumber { return .wait(seconds.doubleValue) }
            if let sql = step["repair"] as? String { return .repair(thought: step["thought"] as? String ?? "", sql: sql) }
            if step["hang"] != nil { return .hang }
            if let why = step["fail"] as? String {
                switch why {
                case "outOfMemory": return .fail(.outOfMemory)
                case "noModel": return .fail(.noModel)
                case "contextFull": return .fail(.contextFull)
                default: return .fail(.runtime(why))
                }
            }
            return nil
        })
    }
}
#endif
