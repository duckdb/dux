// The load indicator's detail panel: what the three bars stand for, in numbers, with the last minute of each.
// Four rows (processor, memory, storage, network), each with its value at the last reading, a line that says
// what is measured, and a small history. Shown in a popover over the bars (LoadBarsView.swift).
import AppKit
import SystemLoad

/// The last minute of one or two series as lines: the first solid, the second dashed.
@MainActor
final class LoadHistoryView: NSView {
    static let size = NSSize(width: 130, height: 32)
    private var series: [[Double]] = []
    private var scale = 1.0
    private var capacity = 240

    init(name: String) {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(name)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize { Self.size }

    /// `scale`: the value at the top of the picture. `capacity`: how many values a full minute has.
    func show(_ series: [[Double]], scale: Double, capacity: Int) {
        self.series = series
        self.scale = scale > 0 ? scale : 1
        self.capacity = max(capacity, 2)
        needsDisplay = true
    }

    /// The points of a series in the view: the newest value at the right edge, a full minute across the width.
    func points(_ values: [Double]) -> [NSPoint] {
        let inset: CGFloat = 2
        let step = (bounds.width - 1) / CGFloat(capacity - 1)
        let offset = capacity - values.count
        return values.enumerated().map { index, value in
            let share = CGFloat(min(max(value / scale, 0), 1))
            return NSPoint(x: 0.5 + CGFloat(offset + index) * step, y: inset + share * (bounds.height - 2 * inset))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The minute's beginning, middle and end.
        NSColor.separatorColor.setFill()
        for x in [0, (bounds.width / 2).rounded(), bounds.width - 1] { NSRect(x: x, y: 0, width: 1, height: bounds.height).fill() }
        LoadColours.fill.setStroke()
        for (index, values) in series.enumerated().reversed() where values.count > 1 {
            let path = NSBezierPath()
            let points = points(values)
            path.move(to: points[0])
            for point in points.dropFirst() { path.line(to: point) }
            path.lineJoinStyle = .round
            if index == 0 {
                path.lineWidth = 1.5
            } else {
                path.lineWidth = 1
                path.setLineDash([2, 2], count: 2, phase: 0)
            }
            path.stroke()
        }
    }
}

@MainActor
public final class LoadDetailViewController: NSViewController {
    public static let size = NSSize(width: 396, height: 365)
    static let inset: CGFloat = 16
    static let rowHeight: CGFloat = 73

    private struct Row {
        let title: String
        let value = NSTextField(labelWithString: "")
        let note = NSTextField(labelWithString: "")
        let history: LoadHistoryView
    }
    private let rows: [Row] = [
        Row(title: "Processor", history: LoadHistoryView(name: "Processor, last 60 seconds")),
        Row(title: "Memory", history: LoadHistoryView(name: "Memory, last 60 seconds")),
        Row(title: "Disk", history: LoadHistoryView(name: "Disk transfer, last 60 seconds")),
        Row(title: "Network", history: LoadHistoryView(name: "Network transfer, last 60 seconds")),
    ]

    private static func label(_ text: String, size: CGFloat, colour: NSColor = .labelColor, weight: NSFont.Weight = .regular) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = colour
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    private static func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    public override func loadView() {
        let root = NSView(frame: NSRect(origin: .zero, size: Self.size))
        let inset = Self.inset
        let title = Self.label(LoadWords.title, size: 13, weight: .medium)
        let window = Self.label(LoadWords.window, size: 11, colour: .secondaryLabelColor)
        root.addSubview(title)
        root.addSubview(window)
        var constraints = [
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: inset - 2),
            window.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
            window.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
        ]
        let top = inset + 22
        for (index, row) in rows.enumerated() {
            let line = Self.separator()
            let name = Self.label(row.title, size: 13)
            for field in [row.value, row.note] {
                field.translatesAutoresizingMaskIntoConstraints = false
                field.lineBreakMode = .byTruncatingTail
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            }
            row.value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            row.note.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            row.note.textColor = .secondaryLabelColor
            for view in [line, name, row.value, row.note, row.history] as [NSView] { root.addSubview(view) }
            let y = top + CGFloat(index) * Self.rowHeight
            constraints += [
                line.topAnchor.constraint(equalTo: root.topAnchor, constant: y),
                line.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
                line.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
                line.heightAnchor.constraint(equalToConstant: 1),
                name.topAnchor.constraint(equalTo: root.topAnchor, constant: y + 9),
                name.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
                row.value.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 4),
                row.value.leadingAnchor.constraint(equalTo: name.leadingAnchor),
                row.note.topAnchor.constraint(equalTo: row.value.bottomAnchor, constant: 4),
                row.note.leadingAnchor.constraint(equalTo: name.leadingAnchor),
                row.history.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -inset),
                row.history.topAnchor.constraint(equalTo: root.topAnchor, constant: y + 15),
                row.history.widthAnchor.constraint(equalToConstant: LoadHistoryView.size.width),
                row.history.heightAnchor.constraint(equalToConstant: LoadHistoryView.size.height),
                name.trailingAnchor.constraint(lessThanOrEqualTo: row.history.leadingAnchor, constant: -12),
                row.value.trailingAnchor.constraint(lessThanOrEqualTo: row.history.leadingAnchor, constant: -12),
                row.note.trailingAnchor.constraint(lessThanOrEqualTo: row.history.leadingAnchor, constant: -12),
            ]
        }
        // Under the histories: their time axis, and what a dashed line is.
        let legend = Self.label(LoadWords.legend, size: 11, colour: .secondaryLabelColor)
        let before = Self.label("−60 s", size: 11, colour: .secondaryLabelColor)
        let now = Self.label("Now", size: 11, colour: .secondaryLabelColor)
        for view in [legend, before, now] { root.addSubview(view) }
        let foot = top + CGFloat(rows.count) * Self.rowHeight + 4
        constraints += [
            legend.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: inset),
            legend.topAnchor.constraint(equalTo: root.topAnchor, constant: foot),
            before.leadingAnchor.constraint(equalTo: rows[0].history.leadingAnchor),
            before.topAnchor.constraint(equalTo: legend.topAnchor),
            now.trailingAnchor.constraint(equalTo: rows[0].history.trailingAnchor),
            now.topAnchor.constraint(equalTo: legend.topAnchor),
            legend.trailingAnchor.constraint(lessThanOrEqualTo: before.leadingAnchor, constant: -12),
        ]
        NSLayoutConstraint.activate(constraints)
        view = root
        preferredContentSize = Self.size
    }

    /// The lines of the panel as they read now, row by row: name, value, note.
    public var lines: [[String]] { rows.map { [$0.title, $0.value.stringValue, $0.note.stringValue] } }
    var memoryIsWarned: Bool { rows[1].value.textColor == LoadColours.warning }

    public func show(_ reading: LoadReading, history: LoadHistory) {
        _ = view
        let values = [LoadWords.cpuValue(reading), LoadWords.memoryValue(reading), LoadWords.diskValue(reading), LoadWords.networkValue(reading)]
        let notes = [LoadWords.cpuNote, LoadWords.memoryNote(reading), LoadWords.diskNote, LoadWords.networkNote]
        for (index, row) in rows.enumerated() {
            row.value.stringValue = values[index]
            row.note.stringValue = notes[index]
            row.note.toolTip = notes[index]
        }
        // The warning is a colour and words: the memory's number in the warm tint, its note saying why.
        rows[1].value.textColor = reading.memoryWarning ? LoadColours.warning : .labelColor
        let capacity = history.cpuShare.capacity
        rows[0].history.show([history.cpuShare.elements], scale: 1, capacity: capacity)
        rows[1].history.show([history.memoryShare.elements], scale: 1, capacity: capacity)
        // Transfers are drawn against the minute's own peak (and at least 1 MB/s, so that nothing looks like much).
        func peak(_ series: [[Double]]) -> Double { max(series.joined().max() ?? 0, 1_000_000) }
        let disk = [history.diskRead.elements, history.diskWrite.elements], network = [history.networkReceive.elements, history.networkSend.elements]
        rows[2].history.show(disk, scale: peak(disk), capacity: capacity)
        rows[3].history.show(network, scale: peak(network), capacity: capacity)
    }
}
