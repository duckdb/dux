// The result grid's side of the core: what the window asks (the grid's state, the rows in sight) and tells (keys,
// the pointer, folding, widths, copying, a value whole), against the real engine, without a window.
#if os(Windows)
import Foundation
import Testing
@testable import DuxCore
import Workbench

// (In the suite that has the one core of the tests: its tests run one after another.)
extension CoreTests {
@MainActor
struct GridCoreTests {
    static func call(_ core: Core, _ command: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        var all = arguments
        all["cmd"] = command
        if all["target"] == nil { all["target"] = "sql" }
        return core.call(all)
    }

    static func rows(_ core: Core, first: Int = 0, count: Int = 30, columns: Range<Int> = 0..<8) -> [Any] {
        call(core, "gridRows", ["first": first, "count": count, "c0": columns.lowerBound, "c1": columns.upperBound])["rows"] as? [Any] ?? []
    }

    static func loaded(_ core: Core, row: Int = 0) async throws {
        try await Fixture.wait("row \(row + 1) of the grid") { (rows(core, first: row, count: 1).first as? [String: Any]) != nil }
    }

    @Test func theGridIsDescribedFoldedSortedAndCopied() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        try await Fixture.run(core, "SELECT i AS id, 'name ' || i AS name, [i, i + 1] AS list, {'a': i, 'b': ['x', NULL]} AS s, i * 1.5 AS amount FROM range(5000) t(i);")
        var state = Self.call(core, "gridState")
        #expect(state["rowCount"] as? Int == 5000 && (state["columns"] as? [[String: Any]])?.count == 5 && state["selection"] == nil)
        try await Self.loaded(core)
        // The widths were fitted to the first rows, and the window heard of it.
        state = Self.call(core, "gridState")
        let columns = state["columns"] as? [[String: Any]] ?? []
        #expect(columns[0]["right"] as? Bool == true && columns[2]["nested"] as? Bool == true && (columns[1]["width"] as? Double ?? 0) > 80)
        let row = try #require(Self.rows(core)[2] as? [String: Any])
        let cells = row["cells"] as? [Any] ?? []
        #expect(row["n"] as? String == "3" && cells[1] as? String == "name 2" && (cells[2] as? [String: Any])?["x"] as? Bool == true)
        // Only the columns in sight are described.
        #expect(((Self.rows(core, columns: 1..<3)[0] as? [String: Any])?["cells"] as? [Any])?.count == 2)

        // The pointer and the keys: the selection is the core's, and comes back with every answer.
        state = Self.call(core, "gridPointer", ["kind": "down", "row": 1, "column": 3, "shift": false])
        #expect((state["selection"] as? [String: Any])?["fc"] as? Int == 3 && state["summary"] as? String == "row 2")
        state = Self.call(core, "gridKey", ["key": "Right", "pageRows": 20])
        #expect(state["outcome"] as? String == "done")
        var open = try #require((Self.rows(core)[1] as? [String: Any]))
        #expect(open["extra"] as? Int == 2 && ((open["cells"] as? [Any])?[3] as? [String: Any])?["head"] as? String == "{2 fields}")
        #expect(Self.call(core, "gridToggle", ["row": 1, "column": 3, "child": 1])["done"] as? Bool == true)
        open = try #require((Self.rows(core)[1] as? [String: Any]))
        #expect(open["extra"] as? Int == 4)
        // What changed is told once, as an event for the grid.
        core.flush()
        #expect(Fixture.sawEvent { $0["event"] as? String == "grid" && $0["target"] as? String == "sql" })

        // Sorting is the engine's; the row that was folded out is still folded out where it now is.
        _ = core.call(["cmd": "sort", "target": "sql", "column": 0])
        try await Fixture.wait("the order") { ((Self.call(core, "gridState")["columns"] as? [[String: Any]])?[0]["sort"] as? String) == "ascending" }
        _ = core.call(["cmd": "sort", "target": "sql", "column": 0])
        try await Fixture.wait("the other order") { ((Self.call(core, "gridState")["columns"] as? [[String: Any]])?[0]["sort"] as? String) == "descending" }
        #expect(Self.call(core, "gridState")["order"] as? Int ?? 0 >= 1)
        try await Self.loaded(core, row: 4998)
        let moved = try #require(Self.rows(core, first: 4998, count: 1)[0] as? [String: Any])
        #expect((moved["cells"] as? [Any])?[0] as? String == "1" && moved["extra"] as? Int == 4)

        // Copying puts the text on the clipboard (here: into a variable), in the format asked for.
        try await Self.loaded(core)
        var copied: [String] = []
        let put = Clipboard.put
        Clipboard.put = { copied.append($0); return true }
        defer { Clipboard.put = put }
        _ = Self.call(core, "gridPointer", ["kind": "down", "row": 0, "column": 0, "shift": false])
        state = Self.call(core, "gridPointer", ["kind": "down", "row": 1, "column": 1, "shift": true])
        #expect((state["summary"] as? String ?? "").hasPrefix("2 × 2 cells · count 4"))
        for format in ["tsv", "header", "csv", "markdown", "sqlInsert"] {
            let before = copied.count
            _ = Self.call(core, "gridCopy", ["format": format])
            try await Fixture.wait("the copy as \(format)") { copied.count > before }
        }
        #expect(copied[0] == "4999\tname 4999\n4998\tname 4998")
        #expect(copied[1] == "id\tname\n4999\tname 4999\n4998\tname 4998")
        #expect(copied[2] == "id,name\r\n4999,name 4999\r\n4998,name 4998")
        #expect(copied[3].hasPrefix("| id | name |\n| ---: | --- |\n| 4999 | name 4999 |"))
        #expect(copied[4] == "INSERT INTO table_name (id, name) VALUES\n  (4999, 'name 4999'),\n  (4998, 'name 4998');")
        // The list for IN takes one column.
        _ = Self.call(core, "gridCopy", ["format": "inList"])
        _ = Self.call(core, "gridPointer", ["kind": "down", "row": 0, "column": 0, "shift": false])
        _ = Self.call(core, "gridPointer", ["kind": "down", "row": 2, "column": 0, "shift": true])
        _ = Self.call(core, "gridCopy", ["format": "inList"])
        try await Fixture.wait("the list") { copied.count == 6 }
        #expect(copied.last == "(4999, 4998, 4997)")

        // A value whole: the struct as an outline, its lines fold, and what its buttons copy.
        _ = Self.call(core, "gridPointer", ["kind": "down", "row": 0, "column": 3, "shift": false])
        var shown = Self.call(core, "gridInspect")
        #expect(shown["title"] as? String == "s" && shown["detail"] as? String == "STRUCT(a BIGINT, b VARCHAR[]) · row 1 · 2 fields")
        #expect((shown["lines"] as? [[String: Any]])?.count == 4)
        shown = Self.call(core, "inspectToggle", ["line": 1])
        #expect((shown["lines"] as? [[String: Any]])?.count == 2)
        _ = Self.call(core, "inspectCopy", ["what": "path", "line": 0])
        #expect(copied.last == "s.a")
        _ = Self.call(core, "inspectCopy", ["what": "value"])
        try await Fixture.wait("the value") { copied.last == "{'a': 4999, 'b': ['x', NULL]}" }
        _ = Self.call(core, "inspectClose")
        _ = Self.call(core, "gridPointer", ["kind": "down", "row": 0, "column": 1, "shift": false])
        shown = Self.call(core, "gridInspect")
        #expect(shown["text"] as? String == "name 4999" && shown["lines"] == nil)

        // A width set by hand stays; a fit by hand takes the rows in sight.
        _ = Self.call(core, "gridWidth", ["column": 1, "width": 300])
        #expect(((Self.call(core, "gridState")["columns"] as? [[String: Any]])?[1]["width"] as? Double) == 300)
        _ = Self.call(core, "gridFit", ["column": 1, "first": 0, "count": 30])
        #expect(((Self.call(core, "gridState")["columns"] as? [[String: Any]])?[1]["width"] as? Double ?? 300) < 200)
    }
}
}
#endif
