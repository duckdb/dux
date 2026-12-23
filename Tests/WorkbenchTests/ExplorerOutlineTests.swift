// The Column Explorer as values: what a card says and how long its bars are, what the panel says above the
// cards, and when it is beside a result at all. The Mac's view draws these and the window for Windows gets them
// as JSON, so the words and the numbers are held here, once.
import DuckDBEngine
import Foundation
import Testing
@testable import Workbench

@Suite struct TheColumnExplorerAsValues {
    private let number = ResultColumn(name: "amount", typeName: "DOUBLE", typeClass: .number)
    private let text = ResultColumn(name: "kind", typeName: "VARCHAR", typeClass: .text)
    private let day = ResultColumn(name: "day", typeName: "TIMESTAMP WITH TIME ZONE", typeClass: .temporal)

    @Test func aCardThatWaitsHasItsNameAndNothingElse() {
        let card = ColumnCardOutline(ColumnCard(index: 2, column: number))
        #expect(card.isWaiting && card.index == 2 && card.name == "amount" && card.badge == "DOUBLE" && card.detail == .none && !card.hasNumbersLine)
        #expect(card.spoken == "amount, DOUBLE")
        let described = card.described()
        #expect(described["waiting"] as? Bool == true && described["nulls"] == nil && described["present"] == nil && described["spoken"] as? String == "amount, DOUBLE")
    }

    @Test func aNumberSaysItsNullsItsDistinctValuesItsMeanAndItsRange() {
        var card = ColumnCard(index: 0, column: number)
        card.summary = ColumnSummary(column: 0, rowCount: 5000, nullCount: 1250, approximateDistinctCount: 3750, minimum: "0.5", maximum: "2499.5", mean: 1250.25, isDistinctCountExact: true)
        var outline = ColumnCardOutline(card)
        #expect(!outline.isWaiting && outline.presentFraction == 0.75 && outline.hasNulls && outline.nulls == "25% NULL" && outline.distinct == "3.8K distinct")
        // Without a histogram the range stands beside the mean.
        #expect(outline.mean == "mean 1,250" && outline.range == "0.5 – 2,499.5" && outline.detail == .none && outline.hasNumbersLine)
        #expect(outline.spoken == "amount, DOUBLE; 25% NULL, 3,750 distinct values; from 0.5 – 2,499.5")
        // With one, its ends say the range, and the bars are as high as their share of the fullest bin.
        card.histogram = ColumnHistogram(column: 0, bins: [.init(upperBound: 1000, label: "1000.0", count: 10), .init(upperBound: 2000, label: "2000.0", count: 40), .init(upperBound: 2499.5, label: "2499.5", count: 0)])
        outline = ColumnCardOutline(card)
        #expect(outline.range == nil && outline.mean == "mean 1,250" && outline.detail == .histogram(bars: [0.25, 1, 0], low: "0.5", high: "2,499.5"))
        let described = outline.described()
        #expect(described["bars"] as? [Double] == [0.25, 1, 0] && described["low"] as? String == "0.5" && described["high"] as? String == "2,499.5" && described["range"] == nil)
        #expect(described["nulls"] as? String == "25% NULL" && described["present"] as? Double == 0.75 && described["mean"] as? String == "mean 1,250")
        // A count that is an estimate says so; a column without NULLs says that, quietly.
        card.summary?.isDistinctCountExact = false
        card.summary?.nullCount = 0
        outline = ColumnCardOutline(card)
        #expect(outline.distinct == "≈ 3.8K distinct" && outline.nulls == "no NULLs" && !outline.hasNulls && outline.presentFraction == 1)
    }

    @Test func aDateHasItsRangeOnALineOfItsOwnAboveItsHistogram() {
        var card = ColumnCard(index: 1, column: day)
        card.summary = ColumnSummary(column: 1, rowCount: 10, nullCount: 0, approximateDistinctCount: 10, minimum: "2024-01-01", maximum: "2024-12-30")
        card.histogram = ColumnHistogram(column: 1, bins: [.init(upperBound: 1, label: "2024-06-30", count: 4), .init(upperBound: 2, label: "2024-12-30", count: 6)])
        let outline = ColumnCardOutline(card)
        #expect(outline.badge == "TIMESTAMPTZ" && outline.typeName == "TIMESTAMP WITH TIME ZONE" && outline.mean == nil && outline.range == "2024-01-01 – 2024-12-30")
        guard case .histogram(let bars, let low, let high) = outline.detail else { Issue.record("no histogram: \(outline.detail)"); return }
        #expect(bars.count == 2 && abs(bars[0] - 4.0 / 6.0) < 1e-9 && bars[1] == 1 && low == "2024-01-01" && high == "2024-12-30")
    }

    @Test func aTextHasItsMostFrequentValuesWhenOneOccursMoreThanOnce() {
        var card = ColumnCard(index: 1, column: text)
        card.summary = ColumnSummary(column: 1, rowCount: 5000, nullCount: 10, approximateDistinctCount: 7, minimum: "duck 0", maximum: "duck 6", isDistinctCountExact: true)
        card.topValues = ColumnTopValues(column: 1, entries: [.init(value: "duck 0", count: 1500), .init(value: nil, count: 10), .init(value: "two\nlines", count: 5)], otherCount: 3000)
        let outline = ColumnCardOutline(card)
        // The longest bar is the largest count, also when that is the rest.
        #expect(outline.detail == .values([
            .init(label: "duck 0", count: "1.5K", fraction: 0.5, isMuted: false),
            .init(label: "NULL", count: "10", fraction: 10.0 / 3000.0, isMuted: true),
            .init(label: "two⏎lines", count: "5", fraction: 5.0 / 3000.0, isMuted: false),
            .init(label: "other values", count: "3K", fraction: 1, isMuted: true),
        ]))
        #expect(outline.mean == nil && outline.range == "duck 0 – duck 6" && outline.nulls == "0.2% NULL")
        let values = outline.described()["values"] as? [[String: Any]] ?? []
        #expect(values.count == 4 && values[0]["label"] as? String == "duck 0" && values[0]["count"] as? String == "1.5K" && values[3]["muted"] as? Bool == true && values[3]["fraction"] as? Double == 1)
        // Values that all occur once say nothing: the card has none.
        card.topValues = ColumnTopValues(column: 1, entries: [.init(value: "a", count: 1), .init(value: "b", count: 1)], otherCount: 4998)
        #expect(ColumnCardOutline(card).detail == .none && !ColumnCardOutline.isTelling(card.topValues!))
    }

    @Test func thePanelSaysWhatItWaitsForAndWhatWentWrong() {
        typealias Outline = ExplorerOutline
        // No result: words in the place of the cards.
        var panel = Outline(phase: .idle, hasCards: false, hasSummaries: false, basis: "")
        #expect(panel.notice == "The columns of a result appear here." && panel.showsCards && !panel.isLoading && !panel.canRetry && panel.basis.isEmpty)
        // While the numbers are read, the cards are there and say so.
        panel = Outline(phase: .loading(stage: 1), hasCards: true, hasSummaries: false, basis: "")
        #expect(panel.notice == nil && panel.showsCards && panel.isLoading)
        panel = Outline(phase: .complete, hasCards: true, hasSummaries: true, basis: "exact, 5,000 rows")
        #expect(panel.notice == nil && panel.showsCards && !panel.isLoading && panel.basis == "exact, 5,000 rows" && panel.basisTip == nil)
        // No statistics, and a failure before anything was computed: words, no cards. After something was computed
        // the cards stay and say less; both can be asked again.
        panel = Outline(phase: .unavailable("Column statistics are not available yet."), hasCards: true, hasSummaries: false, basis: "")
        #expect(panel.notice == "Column statistics are not available yet." && !panel.showsCards && !panel.canRetry)
        panel = Outline(phase: .failed("Out of memory"), hasCards: true, hasSummaries: false, basis: "")
        #expect(panel.notice == "The statistics could not be computed.\nOut of memory" && !panel.showsCards && panel.canRetry)
        panel = Outline(phase: .failed("Out of memory"), hasCards: true, hasSummaries: true, basis: "exact, 5,000 rows")
        #expect(panel.notice == nil && panel.showsCards && panel.canRetry && panel.basis == "Not everything could be computed" && panel.basisTip == "Out of memory")
        let described = panel.described()
        #expect(described["title"] as? String == "Columns" && described["canRetry"] as? Bool == true && described["retry"] as? String == "Try Again" && described["basisTip"] as? String == "Out of memory")
        #expect(described["notice"] == nil && described["name"] as? String == "Column Explorer" && described["reading"] as? String == "Reading the columns")
    }

    /// The explorer of an answer's result opens at its button: as high as its cards, to a limit.
    @Test func theExplorerOfAnAnswersResultIsAsHighAsItsCardsToALimit() {
        #expect(ExplorerOutline.popoverWidth == 290)
        #expect(ExplorerOutline.popoverHeight(columns: 1) == 230 && ExplorerOutline.popoverHeight(columns: 2) == 350)
        #expect(ExplorerOutline.popoverHeight(columns: 3) == 460 && ExplorerOutline.popoverHeight(columns: 200) == 460 && ExplorerOutline.popoverHeight(columns: 0) == 110)
        #expect(ExplorerOutline.answerButton == "Columns" && ExplorerOutline.answerTip == "Show the Column Explorer of this result")
    }

    @Test func itIsBesideAResultWhenItIsWantedThereIsRoomAndThereAreRows() {
        func shown(wanted: Bool = true, width: Double = 900, waiting: Bool = false, was: Bool = false, result: Bool = true) -> Bool {
            ExplorerOutline.isShown(wanted: wanted, areaWidth: width, isWaitingForResult: waiting, wasShown: was, hasResultToExplain: result)
        }
        #expect(shown() && !shown(wanted: false) && !shown(result: false))
        // Room: at least 640 wide.
        #expect(shown(width: 640) && !shown(width: 639))
        // While a statement runs it stays as it was: it neither comes for the wait nor goes with it.
        #expect(shown(waiting: true, was: true, result: false) && !shown(waiting: true, was: false, result: true))
        #expect(!ExplorerOutline.isShown(wanted: true, areaWidth: 900, showsExecution: true, isWaitingForResult: false, wasShown: true, hasResultToExplain: true))
        #expect(ExplorerOutline.widthForExplorer == 640 && ExplorerOutline.preferredWidth == 264 && ExplorerOutline.minimumWidth == 220)
        // The cards in sight and three beside them have their histograms computed.
        #expect(ExplorerOutline.columnsWanted(first: 0, count: 4, of: 200) == 0..<7 && ExplorerOutline.columnsWanted(first: 10, count: 5, of: 200) == 7..<18)
        #expect(ExplorerOutline.columnsWanted(first: 196, count: 4, of: 200) == 193..<200 && ExplorerOutline.columnsWanted(first: 0, count: 0, of: 200) == nil && ExplorerOutline.columnsWanted(first: 0, count: 3, of: 0) == nil)
        // The command says what it does now.
        #expect(ExplorerOutline.commandTitle(wanted: true) == "Hide Column Explorer" && ExplorerOutline.commandTitle(wanted: false) == "Show Column Explorer")
        #expect(ExplorerOutline.tip(wanted: false, keys: "Ctrl+I") == "Show the Column Explorer (Ctrl+I)" && ExplorerOutline.tip(wanted: true, keys: "⌘I") == "Hide the Column Explorer (⌘I)")
    }
}
