// The Execution side of a result as the core describes it to the window: the boxes of a real statement's
// operators where the shared layout puts them, the lines, the list of where the time went, what a click does,
// the size the tree is first seen at, and the copy as text; against the real engine, without a window.
#if os(Windows)
import Foundation
import Testing
@testable import DuxCore
import Workbench

// (In the suite that has the one core of the tests: its tests run one after another.)
extension CoreTests {
@MainActor
struct TraceCoreTests {
    static func brief(_ core: Core) -> [String: Any] { Fixture.sql(core)["execution"] as? [String: Any] ?? [:] }
    static func call(_ core: Core, _ command: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        var all = arguments
        all["cmd"] = command
        return core.call(all)
    }
    static func boxes(_ picture: [String: Any]) -> [[String: Any]] { picture["boxes"] as? [[String: Any]] ?? [] }
    static func frame(_ box: [String: Any]) -> [Double] { box["at"] as? [Double] ?? [] }

    @Test func theExecutionOfAStatementIsDescribedAsBoxesLinesAndTimes() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        // A tab of its own: nothing was run in it, and it shows its rows.
        _ = Self.call(core, "newTab")
        var brief = Self.brief(core)
        #expect(brief["shown"] as? Bool == false && brief["has"] as? Bool == false)
        #expect(brief["note"] as? String == "Nothing to show yet: the execution of a query appears here when you run it with Ctrl+Enter.")
        #expect(Self.call(core, "execution")["boxes"] == nil && Self.call(core, "executionCopy")["copied"] as? Bool == false)

        try await Fixture.run(core, "SELECT a.i % 7 AS k, count(*) AS n FROM range(300000) a(i) JOIN range(300000) b(i) ON a.i = b.i GROUP BY ALL;")
        brief = Self.brief(core)
        #expect(brief["has"] as? Bool == true && brief["note"] == nil && brief["title"] as? String == "Result of the run" && brief["shown"] as? Bool == false)
        // Which side is shown is the tab's.
        _ = Self.call(core, "executionShow", ["shown": true])
        #expect(Self.brief(core)["shown"] as? Bool == true)

        var picture = Self.call(core, "execution", ["dark": false])
        #expect(picture["title"] as? String == "Execution of the run" && picture["badge"] == nil && picture["timed"] as? Bool == true)
        let figures = picture["figures"] as? [[String: String]] ?? []
        #expect(figures.first?["label"] == "Total time" && figures.contains { $0["label"] == "Result rows" && $0["value"] == "7" })
        var boxes = Self.boxes(picture)
        let names = boxes.compactMap { $0["name"] as? String }
        #expect(names.contains { $0.hasSuffix("HASH_GROUP_BY") } && names.contains("HASH_JOIN"))
        // Every box is where the shared layout puts it: inside the picture, as wide as the window's boxes are, none on another.
        let width = try #require(picture["width"] as? Double), height = try #require(picture["height"] as? Double)
        for box in boxes {
            let at = Self.frame(box)
            #expect(at.count == 4 && at[0] >= 0 && at[1] >= 0 && at[0] + at[2] <= width && at[1] + at[3] <= height && at[2] == TraceCore.metrics.boxWidth)
            #expect(((box["parts"] as? [[String: Any]])?.first?["t"] as? String) == "heading")
            let metrics = (box["metrics"] as? [[String: Any]] ?? []).compactMap { $0["role"] as? String }
            #expect(metrics.prefix(2) == ["rows", "time"])
            #expect((box["spoken"] as? String ?? "").hasPrefix(box["name"] as? String ?? "?") && (box["kind"] as? String ?? "").hasPrefix("#"))
        }
        for (index, box) in boxes.enumerated() {
            for other in boxes[(index + 1)...] {
                let a = Self.frame(box), b = Self.frame(other)
                #expect(!(a[0] < b[0] + b[2] && b[0] < a[0] + a[2] && a[1] < b[1] + b[3] && b[1] < a[1] + a[3]))
            }
        }
        // A line from every box and every closed run but the top one, up to what it feeds.
        let runs = picture["runs"] as? [[String: Any]] ?? []
        let edges = picture["edges"] as? [[String: Double]] ?? []
        #expect(edges.count == boxes.count + runs.filter { $0["open"] as? Bool == false }.count - 1)
        #expect(edges.allSatisfy { ($0["y1"] ?? 0) > ($0["y0"] ?? 0) && ($0["w"] ?? 0) >= 1.5 })
        // Where the time went: every operator, the slowest first, with its share of the slowest's time.
        let ranking = picture["ranking"] as? [[String: Any]] ?? []
        #expect(ranking.count >= boxes.count && ranking.first?["share"] as? Double == 1)
        #expect(ranking.allSatisfy { ($0["time"] as? String)?.isEmpty == false && ($0["percent"] as? String)?.hasSuffix("%") == true && ($0["spoken"] as? String)?.contains(": ") == true })
        let kinds = picture["kinds"] as? [[String: Any]] ?? []
        #expect(!kinds.isEmpty && abs(kinds.reduce(0) { $0 + ($1["fraction"] as? Double ?? 0) } - 1) < 0.001)
        #expect((picture["kindWords"] as? String ?? "").contains("%"))
        // The operator that took most has the colour of its step, another one on the dark window.
        let slowest = try #require(ranking.first), hot = try #require(slowest["line"] as? String)
        let darkRanking = Self.call(core, "execution", ["dark": true])["ranking"] as? [[String: Any]] ?? []
        #expect(hot.count == 7 && darkRanking.first?["line"] as? String != hot)

        // How the plan is first seen: beside the list where the area is wide, as small as makes it fit, never under the smallest.
        var fit = Self.call(core, "executionFit", ["area": 1200, "scroller": 0])
        #expect(fit["ranking"] as? Bool == true && fit["scale"] as? Double == min(1, max(ProfileGraph.smallestFit, (1200 - ProfileGraph.rankingWidth - 1) / width)))
        fit = Self.call(core, "executionFit", ["area": 500, "scroller": 0])
        #expect(fit["ranking"] as? Bool == false && fit["scale"] as? Double == min(1, max(ProfileGraph.smallestFit, 500 / width)))

        // A click on a box marks it and opens what DuckDB says about it: the box is higher and has the lines.
        let join = try #require(boxes.first { $0["name"] as? String == "HASH_JOIN" }), index = try #require(join["i"] as? Int)
        #expect(join["details"] as? Bool == true && join["open"] as? Bool == false && join["selected"] as? Bool == false)
        picture = Self.call(core, "executionBox", ["index": index])
        boxes = Self.boxes(picture)
        var opened = try #require(boxes.first { $0["i"] as? Int == index })
        #expect(opened["open"] as? Bool == true && opened["selected"] as? Bool == true && Self.frame(opened)[3] > Self.frame(join)[3])
        #expect((opened["parts"] as? [[String: Any]] ?? []).contains { $0["t"] as? String == "key" })
        #expect(((picture["ranking"] as? [[String: Any]])?.first { $0["box"] as? Int == index })?["selected"] as? Bool == true)
        // A row of the list marks its box and says where it is; a click beside the boxes marks none.
        let other = try #require(ranking.first { $0["box"] as? Int != index }?["box"] as? Int)
        picture = Self.call(core, "executionRank", ["box": other])
        let chosen = try #require(Self.boxes(picture).first { $0["selected"] as? Bool == true })
        #expect(chosen["i"] as? Int == other && picture["reveal"] as? [Double] == Self.frame(chosen))
        picture = Self.call(core, "executionClear")
        #expect(!Self.boxes(picture).contains { $0["selected"] as? Bool == true })
        opened = try #require(Self.boxes(picture).first { $0["i"] as? Int == index })
        #expect(opened["open"] as? Bool == true)

        // The copy: the operators with their numbers, one a line, put on the clipboard by the core.
        var copied: [String] = []
        let put = Clipboard.put
        Clipboard.put = { copied.append($0); return true }
        defer { Clipboard.put = put }
        #expect(Self.call(core, "executionCopy")["copied"] as? Bool == true)
        let text = try #require(copied.first)
        #expect(text.hasPrefix("Execution of the run: ") && text.contains("GROUP_BY  ") && text.contains("HASH_JOIN  ") && text.contains(" rows") && !text.contains("⌘"))
        #expect(picture["spoken"] as? String == text)

        // A statement that fails has no trace: the side says so, and has no picture.
        try await Fixture.run(core, "SELECT * FROM no_such_table_for_the_trace;")
        brief = Self.brief(core)
        #expect(brief["has"] as? Bool == false && brief["shown"] as? Bool == true && (brief["note"] as? String ?? "").hasPrefix("Nothing to show yet"))
        #expect(Self.call(core, "execution")["boxes"] == nil)
        // Another tab shows its rows; back in this one the Execution side is still chosen.
        let here = core.state()["selected"] as? Int ?? 0
        _ = Self.call(core, "newTab")
        #expect(Self.brief(core)["shown"] as? Bool == false)
        _ = Self.call(core, "selectTab", ["index": here])
        #expect(Self.brief(core)["shown"] as? Bool == true)
        _ = Self.call(core, "executionShow", ["shown": false])
        #expect(Self.brief(core)["shown"] as? Bool == false)
    }
}
}
#endif
