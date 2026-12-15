// The Execution side without a view (Workbench/ExecutionOutline.swift): what is open and what is marked in the
// picture of a trace, the words around it, how small a wide plan is made, and what is said of it.
import DuckDBEngine
import Foundation
import Testing
@testable import Workbench

@Suite struct ExecutionOutlines {
    /// ORDER_BY over three cheap operators in a row over a scan: the three are a run.
    static func chain(scanSeconds: Double = 0.5) -> ExecutionTrace {
        let scan = OperatorProfile(name: "SEQ_SCAN", seconds: scanSeconds, rows: 1000, details: ["Table": "memory.main.t", "Filters": "a > 1"])
        let inner = OperatorProfile(name: "PROJECTION", seconds: 0, rows: 1000, details: ["Projections": "#0"], children: [scan])
        let filter = OperatorProfile(name: "FILTER", seconds: 0.0001, rows: 1000, details: ["Filters": "b"], children: [inner])
        let outer = OperatorProfile(name: "PROJECTION", seconds: 0, rows: 1000, details: ["Projections": "#1"], children: [filter])
        return ExecutionTrace(kind: .run, operators: OperatorProfile(name: "ORDER_BY", seconds: 0.5, rows: 1000, details: ["Order By": "a"], children: [outer]),
                              statistics: RunStatistics(seconds: 1, cpuSeconds: nil, rowsReturned: 1000, metrics: [:]))
    }

    @Test func theBadgeSaysWhatThePlanIsOf() {
        let plan = ProfileGraphs.plan
        #expect(ExecutionTrace(kind: .run, operators: plan).badge == nil)
        let limited = ExecutionTrace(kind: .preview(rowLimit: 1000), operators: plan).badge
        #expect(limited?.text == "LIMIT 1,000" && limited?.isAccent == true)
        #expect(ExecutionTrace(kind: .preview(rowLimit: nil), operators: plan).badge?.text == "PREVIEW")
        let estimated = ExecutionTrace(kind: .estimated, operators: plan).badge
        #expect(estimated?.text == "NOT RUN" && estimated?.isAccent == false)
    }

    @Test func aPlanHasTheShapeOfAnotherWhenItsOperatorsStandInTheSamePlaces() {
        #expect(Self.chain().hasSameShape(as: Self.chain(scanSeconds: 2)))
        #expect(!Self.chain().hasSameShape(as: ProfileGraphs.trace))
    }

    @Test func theWordsWithoutAPictureNameTheSideAndTheKeys() {
        #expect(ExecutionWords.running(executionIsChosen: true) == "Running… The operators with their times appear when the statement finishes.")
        #expect(ExecutionWords.running(executionIsChosen: false) == "Running… The rows appear when the statement finishes.")
        #expect(ExecutionWords.nothingYet() == "Nothing to show yet: the execution of a query appears here as you type it or run it with ⌘↩.")
        #expect(ExecutionWords.nothingYet(livePreview: false, runKeys: "Ctrl+Enter") == "Nothing to show yet: the execution of a query appears here when you run it with Ctrl+Enter.")
    }

    @Test func aWidePlanIsMadeSmallerToBeSeenWholeButNotTooSmall() {
        let graph = ProfileGraph(ProfileGraphs.trace)
        #expect(graph.fittingScale(room: graph.width + 100) == 1 && graph.fittingScale(room: graph.width) == 1)
        #expect(abs(graph.fittingScale(room: graph.width / 2) - 0.5) < 0.0001)
        #expect(graph.fittingScale(room: graph.width / 10) == ProfileGraph.smallestFit && graph.fittingScale(room: 0) == ProfileGraph.smallestFit)
        // The list of where the time went stands beside a timed plan in an area that is wide enough.
        #expect(graph.showsRanking(areaWidth: 640) && !graph.showsRanking(areaWidth: 639))
        #expect(!ProfileGraph(ExecutionTrace(kind: .estimated, operators: ProfileGraphs.plan)).showsRanking(areaWidth: 2000))
    }

    @Test func whatIsOpenedAndMarkedStaysWhileThePlanKeepsItsShape() throws {
        var state = ProfileTreeState()
        #expect(state.graph == nil && state.selectedIndex == nil)
        state.toggle(box: 0)
        state.click(x: 0, y: 0)
        #expect(state.graph == nil)

        state.show(ProfileGraphs.trace)
        let join = try #require(state.graph?.boxes.firstIndex { $0.name == "HASH_JOIN" })
        #expect(state.graph == ProfileGraph(ProfileGraphs.trace))
        // A click on a box marks it and opens its details; another one closes them, and it stays marked.
        state.toggle(box: join)
        #expect(state.selectedIndex == join && state.graph?.boxes[join].isOpen == true)
        #expect(state.graph == ProfileGraph(ProfileGraphs.trace, open: ["0.0.0/HASH_JOIN"]))
        state.toggle(box: join)
        #expect(state.selectedIndex == join && state.graph?.boxes[join].isOpen == false && state.open.isEmpty)
        state.toggle(box: join)

        // The same plan with other numbers: open and marked as before.
        var slower = ProfileGraphs.plan
        slower.seconds = 0.5
        state.show(ExecutionTrace(kind: .run, operators: slower))
        #expect(state.selectedIndex == join && state.graph?.boxes[join].isOpen == true && state.graph?.boxes[0].seconds == 0.5)
        // A click at a point: on the box, and beside every box.
        let frame = try #require(state.graph?.boxes[0].frame)
        state.click(x: frame.midX, y: frame.y + 2)
        #expect(state.selectedIndex == 0 && state.open == ["0.0.0/HASH_JOIN", "/ORDER_BY"])
        state.click(x: 1, y: 1)
        #expect(state.selectedIndex == nil && state.open.count == 2)
        state.select(box: 1)
        #expect(state.selectedKey == "0/PROJECTION")
        state.select(box: 99)
        #expect(state.selectedIndex == nil)

        // A plan of another shape: what is not in it is forgotten.
        state.select(box: join)
        state.show(Self.chain())
        #expect(state.open == ["/ORDER_BY"] && state.selectedIndex == nil && state.graph?.boxes[0].isOpen == true)
    }

    @Test func aRunOfCheapOperatorsOpensByAClickAndForTheBoxThatIsChosenInIt() throws {
        var state = ProfileTreeState()
        state.show(Self.chain())
        var graph = try #require(state.graph)
        #expect(graph.runs.count == 1 && graph.runs[0].members == [1, 2, 3] && !graph.runs[0].isOpen && graph.boxes[2].isHidden)
        #expect(graph.runs[0].hint.hasSuffix("\nClick to show each of them."))
        // Choosing a box that is inside the closed run opens the run: the picture is another one.
        #expect(state.select(box: 2) == true)
        graph = try #require(state.graph)
        #expect(graph.runs[0].isOpen && !graph.boxes[2].isHidden && state.selectedIndex == 2 && state.openRuns == ["0/PROJECTION"])
        #expect(graph.runs[0].hint.hasSuffix("\nClick to show them as one again."))
        // Choosing one that is in sight changes no picture.
        #expect(state.select(box: 0) == false && state.selectedIndex == 0)
        // Closing the run takes the mark from a box that goes out of sight with it, not from another.
        state.toggle(run: 0)
        #expect(state.selectedIndex == 0 && state.graph?.runs[0].isOpen == false)
        state.select(box: 3)
        state.toggle(run: 0)
        #expect(state.selectedIndex == nil && state.openRuns.isEmpty)
        // A click at the run's node opens it; the details of a box inside it open the run with them.
        let node = try #require(state.graph?.runs[0].frame)
        state.click(x: node.midX, y: node.y + 1)
        #expect(state.graph?.runs[0].isOpen == true)
        state.setRun(0, open: false)
        #expect(state.graph?.runs[0].isOpen == false)
        state.open(boxes: [2, 99])
        #expect(state.graph?.runs[0].isOpen == true && state.graph?.boxes[2].isOpen == true)
        state.toggle(run: 7)
        state.setRun(7, open: true)
        #expect(state.openRuns == ["0/PROJECTION"])
    }

    @Test func theStepsOfTheTimeHaveTheirColoursOnLightAndOnDark() {
        #expect(ProfileHeat.none.rgb(dark: false) == nil && ProfileHeat.none.textRGB(dark: true) == nil && ProfileHeat.none.tint(dark: true) == 0)
        #expect(ProfileHeat.moderate.rgb(dark: false) == 0xc9b900 && ProfileHeat.moderate.rgb(dark: true) == 0xd6c72a)
        #expect(ProfileHeat.high.rgb(dark: false) == 0xff6900 && ProfileHeat.high.textRGB(dark: false) == 0xc24e00 && ProfileHeat.high.textRGB(dark: true) == 0xff9a57)
        #expect(ProfileHeat.critical.rgb(dark: false) == 0xcc0000 && ProfileHeat.critical.rgb(dark: true) == 0xff5a52 && ProfileHeat.critical.textRGB(dark: false) == 0xc00000)
        #expect(ProfileHeat.moderate.tint(dark: false) == 0.09 && ProfileHeat.high.tint(dark: true) == 0.14 && ProfileHeat.critical.tint(dark: true) == 0.18 && ProfileHeat.critical.tint(dark: false) == 0.10)
    }

    @Test func thePictureIsSaidInWords() throws {
        let graph = ProfileGraph(ProfileGraphs.trace)
        #expect(graph.figuresSpoken.hasPrefix("Total time: 400 ms, CPU time: 1.20 s, Result rows: 5,000, Rows scanned: 2,000,313"))
        // The kinds that took time, the one with the most first.
        #expect(graph.kindWords.first?.hasPrefix("Scan (4): ") == true && graph.kindWords.contains { $0.hasPrefix("Join (2): ") })
        #expect(!graph.kindWords.contains { $0.hasPrefix("Projection") })
        let slowest = try #require(graph.ranking.first)
        #expect(slowest.spoken == "big Seq Scan: \(Words.elapsed(0.6)), \(Words.percent(slowest.fraction))")
        #expect(graph.ranking.first { $0.title == "Order By" }?.spoken.hasPrefix("Order By: ") == true)
        // A box: the operator and what it reads, its time and rows, what was expected; not its details.
        let big = try #require(graph.boxes.first { $0.title == "big" })
        #expect(big.spoken.hasPrefix("SEQ_SCAN big, \(Words.elapsed(0.6)) (\(Words.percent(big.fraction))), 1,000,000 rows, 2,000,000 scanned, Estimated: 1,000 rows ("))
        #expect(big.spoken.hasSuffix("more than estimated)") && !big.spoken.contains("Table") && !big.spoken.contains("Filters"))
        #expect(graph.boxes[0].spoken == "ORDER_BY, \(Words.elapsed(0.01)) (\(Words.percent(graph.boxes[0].fraction))), 5,000 rows")
    }
}
