// The Column Explorer: one card per column of the result beside the grid, with the share of
// NULLs, the number of distinct values, a histogram for numbers and dates, and the most
// frequent values for text. Cards are rows of a table view (so a result with hundreds of
// columns makes only the cards on screen) and draw themselves. What the panel and a card say
// is Workbench's (`ExplorerOutline`, `ColumnCardOutline`); here is where it is drawn.
import AppKit
import DuckDBEngine
import Workbench

@MainActor
protocol ColumnExplorerDelegate: AnyObject {
    /// A card was clicked: show that column in the grid.
    func columnExplorer(_ explorer: ColumnExplorerViewController, didChoose column: Int)
}

final class ColumnExplorerViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    static let minimumWidth = CGFloat(ExplorerOutline.minimumWidth)
    static let preferredWidth = CGFloat(ExplorerOutline.preferredWidth)

    weak var delegate: ColumnExplorerDelegate?
    let model = StatisticsModel()
    private let tableView = NSTableView()
    private let scrollView = NSScrollView()
    private let titleLabel = WorkbenchTheme.label(ExplorerOutline.title, size: 11, weight: .semibold, color: .secondaryLabelColor)
    private let basisLabel = WorkbenchTheme.label("", size: 10.5, color: .tertiaryLabelColor)
    private let spinner = WorkbenchTheme.progress(ExplorerOutline.reading)
    private let notice = WorkbenchTheme.label("", size: 12, color: .secondaryLabelColor)
    /// After a failure: asks for the statistics again.
    private let retryButton = NSButton(title: ExplorerOutline.retry, target: nil, action: nil)
    private var cards: [ColumnCard] = []
    /// What each card shows, in step with `cards`.
    private var outlines: [ColumnCardOutline] = []
    private(set) var highlighted: Int?

    override func loadView() {
        let root = NSView()
        root.setAccessibilityLabel(ExplorerOutline.name)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        basisLabel.alignment = .right
        basisLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("card"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.setAccessibilityLabel(ExplorerOutline.listName)
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        notice.alignment = .center
        notice.lineBreakMode = .byWordWrapping
        notice.maximumNumberOfLines = 0
        notice.isHidden = true

        retryButton.target = self
        retryButton.action = #selector(tryAgain(_:))
        retryButton.bezelStyle = .rounded
        retryButton.controlSize = .small
        retryButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.isHidden = true

        for sub in [titleLabel, basisLabel, spinner, scrollView, notice, retryButton] { root.addSubview(sub) }
        NSLayoutConstraint.activate([
            retryButton.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            retryButton.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            basisLabel.leadingAnchor.constraint(greaterThanOrEqualTo: retryButton.trailingAnchor, constant: 6),
            titleLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 9),
            titleLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            spinner.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            spinner.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 6),
            basisLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),
            basisLabel.leadingAnchor.constraint(greaterThanOrEqualTo: spinner.trailingAnchor, constant: 6),
            basisLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            scrollView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 7),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            notice.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            notice.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 20),
            notice.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -20),
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumWidth),
        ])
        view = root
        model.onChange = { [weak self] in self?.refresh() }
        // Histograms are computed for the cards on screen: the model hears which those are.
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(visibleCardsChanged(_:)), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(visibleCardsChanged(_:)), name: NSView.frameDidChangeNotification, object: scrollView)
        scrollView.postsFrameChangedNotifications = true
    }

    @objc private func visibleCardsChanged(_ notification: Notification) { reportVisibleCards() }

    @objc private func tryAgain(_ sender: Any?) { model.retry() }

    /// The cards on screen and a few beside them (so that a slow scroll finds them filled).
    private func reportVisibleCards() {
        guard !cards.isEmpty, tableView.numberOfRows == cards.count else { return }
        let rows = tableView.rows(in: tableView.visibleRect)
        guard rows.length > 0 else { return }
        model.visibleColumns = ExplorerOutline.columnsWanted(first: rows.location, count: rows.length, of: cards.count)
    }

    /// The result whose columns are shown; `nil` empties the explorer.
    func show(_ handle: ResultHandle?) {
        _ = view
        if handle == nil { highlighted = nil }
        model.show(handle)
    }

    private func refresh() {
        let old = cards
        cards = model.cards
        outlines = cards.enumerated().map { index, card in old.indices.contains(index) && outlines.indices.contains(index) && old[index] == card ? outlines[index] : ColumnCardOutline(card) }
        let outline = ExplorerOutline(model)
        if outline.isLoading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        notice.stringValue = outline.notice ?? ""
        notice.isHidden = outline.notice == nil
        scrollView.isHidden = !outline.showsCards
        basisLabel.stringValue = outline.basis
        basisLabel.toolTip = outline.basisTip
        retryButton.isHidden = !outline.canRetry
        if old.map(\.index) == cards.map(\.index), old.map(\.column) == cards.map(\.column) {
            // The same columns with more numbers: heights change, the scroll position stays.
            let changed = IndexSet(cards.indices.filter { old[$0] != cards[$0] })
            guard !changed.isEmpty else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                tableView.noteHeightOfRows(withIndexesChanged: changed)
            }
            for row in changed {
                (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ColumnCardView)?.card = outlines[row]
            }
        } else {
            tableView.reloadData()
        }
        reportVisibleCards()
    }

    /// The grid's selection moved to a column: its card is marked and scrolled to.
    func highlight(column: Int?) {
        guard column != highlighted else { return }
        let old = highlighted
        highlighted = column
        for row in [old, column].compactMap({ $0 }) where cards.indices.contains(row) {
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? ColumnCardView)?.isHighlighted = row == column
        }
        if let column, cards.indices.contains(column) { tableView.scrollRowToVisible(column) }
    }

    /// For pictures and their checks: what the cards on screen say, each in the words it has for somebody who cannot see it.
    var cardTextsForShots: [String] {
        let rows = tableView.rows(in: tableView.visibleRect)
        return (rows.location..<rows.location + rows.length).compactMap { (tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) as? ColumnCardView)?.accessibilityLabel() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { cards.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        ColumnCardView.height(for: outlines[row])
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("card")
        let view = (tableView.makeView(withIdentifier: identifier, owner: nil) as? ColumnCardView) ?? {
            let view = ColumnCardView()
            view.identifier = identifier
            return view
        }()
        view.card = outlines[row]
        view.isHighlighted = row == highlighted
        view.chosen = { [weak self] in
            guard let self else { return }
            self.delegate?.columnExplorer(self, didChoose: row)
        }
        return view
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
}

/// One card, drawn by hand: crisp at any scale and cheap to scroll.
final class ColumnCardView: NSView {
    var card: ColumnCardOutline? { didSet { if card != oldValue { needsDisplay = true; updateAccessibility() } } }
    var isHighlighted = false { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    /// A click anywhere on the card.
    var chosen: (() -> Void)?

    private static let nameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let badgeFont = NSFont.monospacedSystemFont(ofSize: 9, weight: .medium)
    private static let smallFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    private static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let outer = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
    private static let padding: CGFloat = 10
    private static let histogramHeight: CGFloat = 42
    private static let valueRowHeight: CGFloat = 19

    override var isFlipped: Bool { true }

    /// The height of the card with what it has so far; it grows as the stages arrive.
    static func height(for card: ColumnCardOutline) -> CGFloat {
        var height = outer.top + outer.bottom + padding * 2 + 18        // name and badge
        height += 6 + 4 + 5 + 14                                        // null bar and its line
        guard !card.isWaiting else { return height }
        if card.hasNumbersLine { height += 16 }
        switch card.detail {
        case .histogram: height += 6 + histogramHeight + 14
        case .values(let rows): height += 6 + CGFloat(rows.count) * valueRowHeight
        case .none: break
        }
        return height
    }

    private func text(_ string: String, _ font: NSFont, _ color: NSColor, in rect: NSRect, alignment: NSTextAlignment = .left, truncation: NSLineBreakMode = .byTruncatingTail) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = truncation
        (string as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                  attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let card else { return }
        let frame = NSRect(x: Self.outer.left, y: Self.outer.top, width: bounds.width - Self.outer.left - Self.outer.right, height: bounds.height - Self.outer.top - Self.outer.bottom)
        let shape = NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8)
        NSColor.controlBackgroundColor.setFill()
        shape.fill()
        (isHighlighted ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        shape.lineWidth = isHighlighted ? 1.5 : 0.5
        shape.stroke()

        let inner = frame.insetBy(dx: Self.padding, dy: Self.padding)
        var y = inner.minY

        // The name, and the type as a badge at the right.
        let badge = card.badge
        let badgeWidth = min(ceil((badge as NSString).size(withAttributes: [.font: Self.badgeFont]).width) + 10, inner.width * 0.55)
        let badgeRect = NSRect(x: inner.maxX - badgeWidth, y: y + 1, width: badgeWidth, height: 15)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 4, yRadius: 4).fill()
        text(badge, Self.badgeFont, .secondaryLabelColor, in: badgeRect.insetBy(dx: 5, dy: 1.5), alignment: .center, truncation: .byTruncatingMiddle)
        text(card.name, Self.nameFont, .labelColor, in: NSRect(x: inner.minX, y: y, width: inner.width - badgeWidth - 8, height: 16))
        y += 18 + 6

        // The share of NULLs: a thin bar, filled for the values that are there.
        let track = NSRect(x: inner.minX, y: y, width: inner.width, height: 4)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: track, xRadius: 2, yRadius: 2).fill()
        guard !card.isWaiting else {
            // Not computed yet: a placeholder line.
            NSBezierPath(roundedRect: NSRect(x: inner.minX, y: y + 11, width: inner.width * 0.6, height: 7), xRadius: 3.5, yRadius: 3.5).fill()
            return
        }
        if card.presentFraction > 0 {
            NSColor.controlAccentColor.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: max(4, track.width * card.presentFraction), height: 4), xRadius: 2, yRadius: 2).fill()
        }
        y += 4 + 5
        text(card.nulls, Self.smallFont, card.hasNulls ? .secondaryLabelColor : .tertiaryLabelColor, in: NSRect(x: inner.minX, y: y, width: inner.width / 2, height: 14))
        text(card.distinct, Self.smallFont, .secondaryLabelColor, in: NSRect(x: inner.midX, y: y, width: inner.width / 2, height: 14), alignment: .right)
        y += 14

        if let mean = card.mean {
            text(mean, Self.smallFont, .secondaryLabelColor, in: NSRect(x: inner.minX, y: y + 2, width: inner.width, height: 14))
            if let range = card.range {
                text(range, Self.smallFont, .secondaryLabelColor, in: NSRect(x: inner.midX - 20, y: y + 2, width: inner.width / 2 + 20, height: 14), alignment: .right, truncation: .byTruncatingMiddle)
            }
            y += 16
        } else if let range = card.range {
            text(range, Self.smallFont, .secondaryLabelColor, in: NSRect(x: inner.minX, y: y + 2, width: inner.width, height: 14), truncation: .byTruncatingMiddle)
            y += 16
        }

        switch card.detail {
        case .histogram(let bars, let low, let high):
            y += 6
            let area = NSRect(x: inner.minX, y: y, width: inner.width, height: Self.histogramHeight)
            let step = area.width / CGFloat(bars.count)
            let gap: CGFloat = step > 4 ? 1.5 : 0.5
            for (index, share) in bars.enumerated() {
                let height = share == 0 ? 0 : max(1.5, area.height * share)
                let bar = NSRect(x: area.minX + CGFloat(index) * step, y: area.maxY - height, width: max(1, step - gap), height: height)
                NSColor.controlAccentColor.withAlphaComponent(0.8).setFill()
                NSBezierPath(roundedRect: bar, xRadius: min(1.5, bar.width / 2), yRadius: min(1.5, bar.width / 2)).fill()
            }
            NSColor.separatorColor.setFill()
            NSRect(x: area.minX, y: area.maxY, width: area.width, height: 0.5).fill()
            y += Self.histogramHeight + 2
            text(low, Self.smallFont, .tertiaryLabelColor, in: NSRect(x: inner.minX, y: y, width: inner.width / 2 - 4, height: 13))
            text(high, Self.smallFont, .tertiaryLabelColor, in: NSRect(x: inner.midX + 4, y: y, width: inner.width / 2 - 4, height: 13), alignment: .right)
        case .values(let rows):
            y += 6
            for value in rows {
                let row = NSRect(x: inner.minX, y: y, width: inner.width, height: Self.valueRowHeight - 3)
                let width = max(3, row.width * value.fraction)
                (value.isMuted ? NSColor.quaternaryLabelColor : NSColor.controlAccentColor.withAlphaComponent(0.2)).setFill()
                NSBezierPath(roundedRect: NSRect(x: row.minX, y: row.minY, width: width, height: row.height), xRadius: 3, yRadius: 3).fill()
                let countWidth = ceil((value.count as NSString).size(withAttributes: [.font: Self.smallFont]).width)
                text(value.count, Self.smallFont, .secondaryLabelColor, in: NSRect(x: row.maxX - countWidth - 5, y: row.minY + 1.5, width: countWidth, height: 13), alignment: .right)
                text(value.label, Self.valueFont, value.isMuted ? .secondaryLabelColor : .labelColor, in: NSRect(x: row.minX + 6, y: row.minY + 1, width: row.width - countWidth - 18, height: 14))
                y += Self.valueRowHeight
            }
        case .none:
            break
        }
    }

    override func mouseDown(with event: NSEvent) {
        chosen?()
    }

    private func updateAccessibility() {
        guard let card else { return }
        setAccessibilityLabel(card.spoken)
    }

    override func isAccessibilityElement() -> Bool { true }
    // A click on the card shows its column in the grid: pressed without a mouse it does the same.
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool {
        chosen?()
        return chosen != nil
    }
}
