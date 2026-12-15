// The strip of a tab's earlier results has room for some cards and not for others: which ones
// it shows, and what the list beside it says of every entry. Both are here, apart from the
// views, so that they can be tested without a window.
import Foundation

/// Which cards of the strip are drawn. A card is drawn whole or not at all.
public struct ResultStripFit: Equatable, Sendable {
    /// The entries whose cards are shown (indices, newest first), in the order they stand in.
    public var shown: [Int]
    /// How many entries have no card: the list is the way to them.
    public var hidden: Int
    /// The entry on screen is one of those without a card (the strip is too narrow for it).
    public var viewedIsHidden: Bool

    public init(shown: [Int], hidden: Int, viewedIsHidden: Bool) {
        self.shown = shown
        self.hidden = hidden
        self.viewedIsHidden = viewedIsHidden
    }
}

public enum ResultStrip {
    /// The cards that fit into `width`, which is what is left of the strip after its margins
    /// and the "Latest" card. Every card takes its width and `spacing` before it; the button
    /// that opens the list stands at the end and is as wide as `button` says for the number of
    /// entries without a card (it shows that number).
    ///
    /// The newest entries come first, as many as fit. The entry on screen always has a card
    /// while there is room for one: when it is older than the ones that fit, it takes the last
    /// place, after the newest ones.
    public static func fit(width: Double, cards: [Double], viewed: Int?, spacing: Double, button: (Int) -> Double) -> ResultStripFit {
        let viewed = viewed.flatMap { cards.indices.contains($0) ? $0 : nil }
        var count = cards.count
        while count > 0 {
            var shown = Array(0..<count)
            if let viewed, viewed >= count { shown[count - 1] = viewed }
            let needed = shown.reduce(0) { $0 + spacing + cards[$1] } + spacing + button(cards.count - count)
            if needed <= width { return ResultStripFit(shown: shown, hidden: cards.count - count, viewedIsHidden: false) }
            count -= 1
        }
        return ResultStripFit(shown: [], hidden: cards.count, viewedIsHidden: viewed != nil)
    }
}

/// One line of the list of a tab's earlier results.
public struct ResultListRow: Equatable, Sendable {
    /// As on the card: "SELECT orders".
    public var title: String
    /// "1M rows", "42 rows inserted", "error", "5K rows, expired".
    public var summary: String
    /// "14:02", "yesterday 14:02", "12 Nov 14:02".
    public var time: String
    public var isPinned: Bool
    /// The rows were given back to stay within the budget.
    public var isExpired: Bool
    /// The entry that is on screen.
    public var isViewed: Bool

    /// The line as the menu shows it.
    public var text: String { "\(title) — \(summary) · \(time)" }

    /// The line as it is read out: the marks of the menu in words.
    public var spoken: String {
        "\(title), \(summary), \(time)" + (isPinned ? ", pinned" : "") + (isViewed ? ", shown" : "")
    }
}

public extension ResultHistory {
    /// The list of all entries, newest first.
    func listRows(timeZone: TimeZone = .current) -> [ResultListRow] {
        let now = currentDate
        return entries.map { entry in
            ResultListRow(title: entry.title, summary: entry.summary, time: ResultHistory.dated(entry.date, now: now, timeZone: timeZone),
                          isPinned: entry.isPinned, isExpired: entry.isExpired, isViewed: entry === viewed)
        }
    }
}

/// What can be done with an entry of the strip, from its card's menu or its line in the list.
public enum ResultEntryAction: String, Sendable, CaseIterable {
    case rerun, copySQL, insertSQL, togglePin, remove
}

/// What a card shows before its title.
public enum ResultEntryMark: String, Sendable {
    case rows, preview, message, failed, expired
}

public extension ResultStrip {
    /// What the button at the end of the strip is called, and the list in the Query menu.
    static let listTitle = "Earlier Results"
    static let pinsWarning = "Pinned results exceed the limit for kept results"
    static let latestTitle = "Latest"
    static let latestHelp = "The live result: previews as you type, and the last run"

    static func latestDetail(hasNewerPreview: Bool) -> String { hasNewerPreview ? "new preview" : "live" }
    static func latestSpoken(hasNewerPreview: Bool) -> String { "Latest result" + (hasNewerPreview ? ", a new preview is available" : "") }

    /// The button at the end of the strip says how many entries have no card.
    static func buttonTitle(hidden: Int) -> String { hidden > 0 ? "+\(hidden)" : "" }

    static func listHelp(_ fit: ResultStripFit) -> String {
        var help = fit.hidden == 0 ? "All earlier results of this tab" : fit.hidden == 1 ? "All earlier results of this tab: 1 has no card here" : "All earlier results of this tab: \(fit.hidden) have no card here"
        if fit.viewedIsHidden { help += ", the one shown among them" }
        return help
    }

    /// What can be done with an entry, in the order of a card's menu, with the title each has in a menu.
    @MainActor static func actions(for entry: ResultEntry) -> [(title: String, action: ResultEntryAction, isEnabled: Bool, startsGroup: Bool)] {
        [("Run Again", .rerun, true, false), ("Copy SQL", .copySQL, true, false), ("Insert SQL into Editor", .insertSQL, true, false),
         (entry.isPinned ? "Unpin" : "Pin", .togglePin, !entry.isExpired, true), ("Remove", .remove, true, false)]
    }

    @MainActor static func mark(of entry: ResultEntry) -> ResultEntryMark {
        switch entry.content {
        case .failed: return .failed
        case .expired: return .expired
        case .message: return .message
        case .rows: return entry.origin == .preview ? .preview : .rows
        }
    }

    /// What is put into the editor for "Insert SQL into Editor": the statement, ended.
    @MainActor static func insertion(of entry: ResultEntry) -> String { entry.sql + (entry.sql.hasSuffix(";") ? "" : ";") }

    /// The same for an editor that holds `text` with its selection at `location`: in place of the selection, or,
    /// with nothing selected, on a line of its own (a line break first when the cursor is not at a line's start).
    @MainActor static func insertion(of entry: ResultEntry, into text: String, at location: Int, length: Int) -> String {
        let text = text as NSString
        let location = min(max(0, location), text.length)
        let before: unichar = location > 0 ? text.character(at: location - 1) : 10
        return (length == 0 && before != 10 ? "\n" : "") + insertion(of: entry)
    }
}
