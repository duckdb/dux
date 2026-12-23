// The Column Explorer as values, for a window of any kind: what the panel says above its cards (the basis of the
// numbers, that they are being read, that they could not be), and what each card shows: its words, its numbers
// as text, how full its bars are. The Mac's view draws these (Sources/DuckDB/Window/ColumnExplorerViewController.swift),
// the window for Windows gets them as JSON; the numbers and the rules are `StatisticsModel`'s and the ones here.
import DuckDBEngine
import Foundation

/// One card: a column of the result with what is known about it so far.
public struct ColumnCardOutline: Equatable, Sendable {
    /// One of the most frequent values, with a bar as long as its share of the longest.
    public struct ValueRow: Equatable, Sendable {
        public var label: String
        /// How often, in few characters ("12.3K").
        public var count: String
        /// The bar's length: 1 for the most frequent.
        public var fraction: Double
        /// NULL, and "other values": no values of the column, and drawn so.
        public var isMuted: Bool
    }

    /// What the card has under its lines.
    public enum Detail: Equatable, Sendable {
        case none
        /// The histogram of a number or a date: each bar's height (1 for the fullest bin), and what stands under its two ends.
        case histogram(bars: [Double], low: String, high: String)
        /// The most frequent values of a text, most frequent first, then "other values".
        case values([ValueRow])
    }

    public var index: Int
    public var name: String
    public var typeName: String
    /// The type as the badge has it ("STRUCT", "TIMESTAMPTZ").
    public var badge: String
    /// Nothing is computed yet: the card has its name and a placeholder.
    public var isWaiting: Bool
    /// The share of values that are there (not NULL): the bar under the name.
    public var presentFraction: Double
    /// "no NULLs", "12% NULL".
    public var nulls: String
    public var hasNulls: Bool
    /// "5K distinct", "≈ 1.2M distinct".
    public var distinct: String
    /// "mean 12.5", for numbers.
    public var mean: String?
    /// "1 – 5,000": beside the mean, or on a line of its own where there is no mean. Not there when the ends
    /// stand under a histogram already (a number's).
    public var range: String?
    public var detail: Detail
    /// The card in words, for somebody who cannot see it.
    public var spoken: String

    public init(_ card: ColumnCard) {
        index = card.index
        name = card.column.name
        typeName = card.column.typeName
        badge = CatalogTree.shortType(card.column.typeName)
        var parts = ["\(card.column.name), \(card.column.typeName)"]
        guard let summary = card.summary else {
            (isWaiting, presentFraction, nulls, hasNulls, distinct, detail) = (true, 0, "", false, "", .none)
            spoken = parts[0]
            return
        }
        isWaiting = false
        presentFraction = 1 - summary.nullFraction
        hasNulls = summary.nullCount != 0
        nulls = hasNulls ? "\(Words.percent(summary.nullFraction)) NULL" : "no NULLs"
        distinct = "\(summary.isDistinctCountExact ? "" : "≈ ")\(Words.compact(summary.approximateDistinctCount)) distinct"
        let bins = card.histogram?.bins ?? []
        mean = summary.mean.map { "mean \(Words.number($0))" }
        range = mean != nil && !bins.isEmpty ? nil : card.rangeText
        if !bins.isEmpty {
            let most = max(1, bins.map(\.count).max() ?? 1)
            let ends = card.histogramEnds
            detail = .histogram(bars: bins.map { Double($0.count) / Double(most) }, low: ends[0], high: ends[1])
        } else if let top = card.topValues, Self.isTelling(top) {
            let most = max(1, top.entries.map(\.count).max() ?? 1, top.otherCount)
            var rows = top.entries.map { ValueRow(label: CellText.oneLine($0.value ?? "NULL"), count: Words.compact($0.count), fraction: Double($0.count) / Double(most), isMuted: $0.value == nil) }
            if top.otherCount > 0 { rows.append(ValueRow(label: Self.otherValues, count: Words.compact(top.otherCount), fraction: Double(top.otherCount) / Double(most), isMuted: true)) }
            detail = .values(rows)
        } else {
            detail = .none
        }
        parts.append("\(Words.percent(summary.nullFraction)) NULL, \(Words.count(summary.approximateDistinctCount)) distinct values")
        if let range = card.rangeText { parts.append("from \(range)") }
        spoken = parts.joined(separator: "; ")
    }

    public static let otherValues = "other values"

    /// Most frequent values are shown when some value occurs more than once.
    public static func isTelling(_ top: ColumnTopValues) -> Bool {
        (top.entries.map(\.count).max() ?? 0) > 1
    }

    /// The card has a line for the mean, the range, or both.
    public var hasNumbersLine: Bool { mean != nil || range != nil }

    /// The card as JSON values: `{index, name, type, badge, spoken, waiting}` and, once computed, `present`,
    /// `nulls`, `hasNulls`, `distinct`, `mean`, `range`, and `bars` with `low` and `high`, or `values`
    /// (`{label, count, fraction, muted}`).
    public func described() -> [String: Any] {
        var out: [String: Any] = ["index": index, "name": name, "type": typeName, "badge": badge, "spoken": spoken, "waiting": isWaiting]
        guard !isWaiting else { return out }
        out["present"] = presentFraction
        out["nulls"] = nulls
        out["hasNulls"] = hasNulls
        out["distinct"] = distinct
        if let mean { out["mean"] = mean }
        if let range { out["range"] = range }
        switch detail {
        case .none: break
        case .histogram(let bars, let low, let high):
            out["bars"] = bars
            out["low"] = low
            out["high"] = high
        case .values(let rows):
            out["values"] = rows.map { ["label": $0.label, "count": $0.count, "fraction": $0.fraction, "muted": $0.isMuted] as [String: Any] }
        }
        return out
    }
}

/// The panel around the cards.
public struct ExplorerOutline: Equatable, Sendable {
    public static let title = "Columns"
    public static let name = "Column Explorer"
    public static let listName = "Column statistics"
    public static let reading = "Reading the columns"
    public static let retry = "Try Again"
    /// The explorer is only shown when the results area is at least this wide.
    public static let widthForExplorer: Double = 640
    public static let minimumWidth: Double = 220
    public static let preferredWidth: Double = 264
    /// The cards on screen and so many beside them have their histograms computed (a slow scroll finds them filled).
    public static let cardsAround = 3

    /// Words in the place of the cards: no result, no statistics, a failure before anything was computed.
    public var notice: String?
    public var showsCards: Bool
    public var isLoading: Bool
    /// What the numbers are computed over ("exact, 5,000 rows"), at the right of the title.
    public var basis: String
    /// Why not everything could be computed, where the basis says so.
    public var basisTip: String?
    public var canRetry: Bool

    public init(phase: StatisticsModel.Phase, hasCards: Bool, hasSummaries: Bool, basis: String) {
        var message: String?
        switch phase {
        case .unavailable(let text): message = text
        // (A failure after the counts and ranges were there takes nothing of them away: the cards stay, and say less.)
        case .failed(let text) where !hasSummaries: message = "The statistics could not be computed.\n\(text)"
        case .idle where !hasCards: message = "The columns of a result appear here."
        default: break
        }
        notice = message
        showsCards = message == nil || phase == .idle
        if case .loading = phase { isLoading = true } else { isLoading = false }
        self.basis = basis
        basisTip = nil
        canRetry = false
        if case .failed(let text) = phase {
            canRetry = true
            if hasSummaries {
                self.basis = "Not everything could be computed"
                basisTip = text
            }
        }
    }

    @MainActor public init(_ model: StatisticsModel) {
        self.init(phase: model.phase, hasCards: !model.cards.isEmpty, hasSummaries: model.hasSummaries, basis: model.basis)
    }

    /// Whether the explorer is beside the result: when it is wanted, there is room, and there is a result with
    /// rows to explain. Beside an error or a message there is nothing for it to explain (the wish is kept);
    /// while a statement runs it stays as it is: it neither comes for the wait nor goes with it.
    public static func isShown(wanted: Bool, areaWidth: Double, showsExecution: Bool = false, isWaitingForResult: Bool, wasShown: Bool, hasResultToExplain: Bool) -> Bool {
        wanted && areaWidth >= widthForExplorer && !showsExecution && (isWaitingForResult ? wasShown : hasResultToExplain)
    }

    /// The explorer of an answer's result, which opens at the result's "Columns" button: so wide, and as high as
    /// its cards are, to a limit.
    public static let popoverWidth: Double = 290
    public static func popoverHeight(columns: Int) -> Double { min(460, Double(110 + max(0, columns) * 120)) }
    /// What the button under an answer's result says, and what it is for.
    public static let answerButton = "Columns"
    public static let answerTip = "Show the Column Explorer of this result"

    /// The columns whose histograms are wanted when these cards are on screen.
    public static func columnsWanted(first: Int, count: Int, of cards: Int) -> Range<Int>? {
        guard cards > 0, count > 0, first >= 0, first < cards else { return nil }
        return max(0, first - cardsAround)..<min(cards, first + count + cardsAround)
    }

    /// What the button and the command say, by whether the explorer is wanted now.
    public static func commandTitle(wanted: Bool) -> String { wanted ? "Hide Column Explorer" : "Show Column Explorer" }
    public static func tip(wanted: Bool, keys: String) -> String { "\(wanted ? "Hide" : "Show") the Column Explorer (\(keys))" }

    public func described() -> [String: Any] {
        var out: [String: Any] = ["title": Self.title, "name": Self.name, "listName": Self.listName, "showsCards": showsCards, "loading": isLoading, "reading": Self.reading,
                                  "basis": basis, "canRetry": canRetry, "retry": Self.retry]
        if let notice { out["notice"] = notice }
        if let basisTip { out["basisTip"] = basisTip }
        return out
    }
}
