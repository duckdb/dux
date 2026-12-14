// The line of a cell that is not expanded: a nested value in short, by depth, by count, then by room.
import Foundation
import Testing
import DuckDBEngine
@testable import Workbench

@Suite struct NestedValuesInShort {
    typealias V = NestedValuesOnOneLine
    func short(_ value: NestedValue, _ budget: Int = 300) -> String { NestedFormatter.standard.summary(value, budget: budget).plainText }
    func json(_ text: String, _ budget: Int = 300, kind: ScalarKind = .json) -> String { short(.scalar(text: text, kind: kind), budget) }

    @Test func aSmallValueIsWrittenWhole() {
        #expect(short(V.fields([("a", V.number(1)), ("b", V.list([V.number(2), V.number(3)])), ("c", .null)])) == "{a: 1, b: [2, 3], c: NULL}")
        #expect(short(V.list([V.fields([("x", V.number(1))]), V.fields([("x", V.number(2))])])) == "[{x: 1}, {x: 2}]")
        #expect(short(V.list([])) == "[]" && short(V.fields([])) == "{}" && short(.null) == "NULL")
        #expect(short(V.text("plain")) == "plain")
    }

    @Test func aLargerValueSaysItsFirstLevelsAndLeavesTheRestOut() {
        let site = V.fields([("name", V.text("Canal bend")), ("gps", V.fields([("lat", .scalar(text: "52.38", kind: .number)), ("lon", .scalar(text: "4.90", kind: .number))])),
                             ("tags", V.list([V.text("urban")]))])
        #expect(short(site) == "{name: Canal bend, gps: {lat: 52.38, …}, …}")
        // Two fields of the value, one of a value inside it; what lies deeper is not written.
        let deep = V.fields([("first", V.fields([("inner", V.fields([("x", V.number(1)), ("y", V.number(2))])), ("more", V.number(3))])), ("second", V.list([V.list([V.number(1)]), V.number(2)])), ("third", V.number(3))])
        #expect(short(deep) == "{first: {inner: {…}, …}, second: [[…], … +1], …}")
        // An empty value that lies deep is still itself.
        #expect(short(V.fields([("a", V.fields([("b", V.fields([])), ("c", V.list([]))])), ("long name of a field", V.text("some text to make it long"))])) == "{a: {b: {}, …}, long name of a field: some text to make it long}")
        // A map and a union.
        let map = NestedValue.map((1...5).map { NestedEntry(key: V.text("key\($0)"), value: V.list([V.number($0), V.number($0 + 1)])) }, count: 5)
        #expect(short(map) == "{key1=[1, … +1], key2=[2, … +1], … +3}")
    }

    @Test func aListOfPlainValuesGoesOnAsFarAsTheRoomDoes() {
        let list = NestedValue.list((0..<200).map(V.number), count: 5_000)
        #expect(short(list, 40) == "[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, … +4,990]")
        // A list of values that have parts says two of them.
        let rows = V.list((1...4).map { V.fields([("id", V.number($0)), ("name", V.text("a name that is long enough"))]) })
        #expect(short(rows) == "[{id: 1, …}, {id: 2, …}, … +2]")
    }

    @Test func thenItIsCutToTheRoomThereIs() {
        let site = V.fields([("name", V.text("Canal bend near the old lock")), ("gps", V.fields([("lat", .scalar(text: "52.38", kind: .number)), ("lon", .scalar(text: "4.90", kind: .number))])), ("tags", V.list([]))])
        #expect(short(site, 80) == "{name: Canal bend near the old lock, gps: {lat: 52.38, …}, …}")
        let narrow = short(site, 24)
        #expect(narrow.hasPrefix("{name: Canal bend") && narrow.hasSuffix("…}") && narrow.count <= 26, "\(narrow)")
    }

    @Test func aDocumentIsReadForItsFirstLevels() {
        // Keys without their quotes, texts with the quotes JSON gives them, null in small letters.
        #expect(json(#"{"a": 1, "b": "x", "c": null}"#) == #"{a: 1, b: "x", c: null}"#)
        #expect(json(#"{"species":"Grey heron","behaviour":["preening","feeding"],"ring":null}"#) == #"{species: "Grey heron", behaviour: ["preening", … +1], …}"#)
        #expect(json(#"[{"count":3,"species":"Avocet"},{"count":8,"species":"Redshank"},{"count":1,"species":"Knot"}]"#, kind: .variant) == "[{count: 3, …}, {count: 8, …}, … +1]")
        #expect(json(#"{"clips":[{"calls":["quack","whistle"],"seconds":12}],"recorder":"A7 with a long name"}"#) == #"{clips: [{…}], recorder: "A7 with a long name"}"#)
        #expect(json("[" + (0..<3000).map(String.init).joined(separator: ",") + "]", 30) == "[0, 1, 2, 3, 4, 5, 6, … +2,993]")
        // A value that is no container, and containers with nothing in them.
        #expect(json("42") == "42" && json(#""text""#) == #""text""# && json("null") == "null" && json("{}") == "{}" && json("[]") == "[]")
        #expect(json(#"{"a": {}, "b": [], "this key makes the document long": {"x": {"y": {}}}}"#) == "{a: {}, b: [], …}")
        // Roles as in a typed value.
        let runs = NestedFormatter.standard.summary(.scalar(text: #"{"a": null}"#, kind: .json))
        #expect(runs == [NestedRun("{", .punctuation), NestedRun("a", .fieldName), NestedRun(": ", .punctuation), NestedRun("null", .null), NestedRun("}", .punctuation)])
    }

    @Test func aDocumentThatWasCutSaysWhatIsWholeOfIt() {
        // The page carries the beginning of a long text, ending in "…".
        let cut = #"{"id": 7, "name": "a long name to fill the line", "rows": [{"a": 1}, {"a": 2}, {"a"…"#
        #expect(json(cut) == #"{id: 7, name: "a long name to fill the line", …}"#)
        #expect(json(#"{"only": [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16…"#) == "{only: [1, …], …}")
        #expect(json("[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 2…") == "[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, …]")
        // Nesting far deeper than is written costs nothing and overflows nothing.
        #expect(json(String(repeating: "[", count: 50_000) + String(repeating: "]", count: 50_000)) == "[[[…]]]")
    }
}
