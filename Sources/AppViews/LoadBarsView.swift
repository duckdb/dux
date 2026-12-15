// The load indicator: three thin bars at the trailing end of a status line that say how hard the app itself is
// working (SystemLoad has what is measured and the arithmetic; this file draws it).
//
//   processor   a 36 × 2 pt track; the fill is the app's processor time as a share of all cores
//   memory      the same; the fill is the app's memory as a share of the computer's. It is the only mark that
//               ever has a colour: a warm tint while the app holds most of the memory
//   transfer    two halves of 16 pt, storage on the left and network on the right, each with two hairlines:
//               the upper one grows rightward with what is read (received), the lower one leftward with what
//               is written (sent)
//
// Greys only, which follow the appearance. While the app does no work the three tracks make way for three short
// ticks. A click (or Space, or Return, with the keyboard on it) opens the detail panel (LoadDetailView.swift)
// with the numbers and the last minute.
//
// Nothing here draws on a timer of its own: the monitor (LoadMonitor.swift) hands over a reading four times a
// second while a bar can be seen, and the layers move from one reading to the next in that quarter of a second.
// With Reduce Motion they are set without moving and the change between ticks and bars does not fade; the
// values are smoothed either way.
import AppKit
import QuartzCore
import SystemLoad

/// The indicator's few colours, as sRGB values per appearance.
public enum LoadColours {
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        func colour(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let (inLight, inDark) = (colour(light), colour(dark))
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? inDark : inLight }
    }
    /// The tracks, and the ticks while there is no work.
    public static let track = dynamic(light: 0xABABAB, dark: 0x626262)
    /// The fills, and the lines of the histories.
    public static let fill = dynamic(light: 0x595959, dark: 0xB8B8B8)
    /// The memory mark and its number while the warning is on.
    public static let warning = dynamic(light: 0x9A461D, dark: 0xF0AA70)
}

@MainActor
public final class LoadBarsView: NSView, LoadObserver, NSPopoverDelegate {
    /// The size of the group and where its parts are, in points from its leading edge.
    public static let groupSize = NSSize(width: 128, height: 4)
    public static let lineHeight: CGFloat = 24
    static let barWidth: CGFloat = 36
    static let barOrigins: [CGFloat] = [0, 46]
    static let halfWidth: CGFloat = 16
    static let halfOrigins: [CGFloat] = [92, 112]
    static let tickOrigins: [CGFloat] = [16, 62, 108]
    static let tickWidth: CGFloat = 4
    /// From one reading to the next, and between ticks and bars.
    public static let stepDuration: CFTimeInterval = 0.25
    public static let fadeIn: CFTimeInterval = 0.18
    public static let fadeOut: CFTimeInterval = 0.3

    private let reduceMotion: () -> Bool
    private let canBeSeen: (NSView) -> Bool
    /// Where the readings come from; nil for a view that is shown readings by hand (pictures, tests).
    public weak var monitor: LoadMonitor? {
        didSet {
            guard monitor !== oldValue else { return }
            oldValue?.remove(self)
            monitor?.add(self)
        }
    }

    private let bars = CALayer()
    private let ticks = CALayer()
    private let tracks: [CALayer] = (0..<6).map { _ in CALayer() }
    private let tickMarks: [CALayer] = (0..<3).map { _ in CALayer() }
    private let cpuFill = CALayer(), memoryFill = CALayer()
    /// Storage read and write, network receive and send.
    private let transferFills: [CALayer] = (0..<4).map { _ in CALayer() }
    private let elements: [LoadBarElement]
    private var tips: [NSView.ToolTipTag] = []

    public private(set) var reading = LoadReading()
    private var history: LoadHistory?
    private var popover: NSPopover?
    private var detail: LoadDetailViewController?
    private var mouseWentDownHere = false

    /// `reduceMotion`: the system's setting (asked at every reading). `canBeSeen`: whether the view's window is on
    /// screen and not covered. Both are given by tests.
    public init(monitor: LoadMonitor? = nil,
                reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion },
                canBeSeen: @escaping (NSView) -> Bool = { $0.window?.occlusionState.contains(.visible) ?? false }) {
        self.reduceMotion = reduceMotion
        self.canBeSeen = canBeSeen
        elements = LoadWords.Bar.allCases.map { LoadBarElement(bar: $0) }
        super.init(frame: NSRect(x: 0, y: 0, width: Self.groupSize.width, height: Self.lineHeight))
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        wantsLayer = true
        layer?.addSublayer(ticks)
        layer?.addSublayer(bars)
        for layer in tracks + [cpuFill, memoryFill] + transferFills { bars.addSublayer(layer) }
        for layer in tickMarks { ticks.addSublayer(layer) }
        bars.opacity = 0
        for element in elements {
            element.group = self
            addSubview(element)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(LoadWords.title)
        NotificationCenter.default.addObserver(self, selector: #selector(surroundingsChanged(_:)), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        place(animated: false)
        colour()
        say()
        // (A property's observer is not called from its own initializer.)
        self.monitor = monitor
        monitor?.add(self)
    }
    public required init?(coder: NSCoder) { fatalError() }

    public override var intrinsicContentSize: NSSize { NSSize(width: Self.groupSize.width, height: Self.lineHeight) }

    // MARK: readings

    /// Whether readings are of use: the view is in a window that can be seen, and neither it nor a view above it is hidden.
    public var wantsLoad: Bool { window != nil && !isHiddenOrHasHiddenAncestor && (canBeSeen(self) || popover != nil) }

    public func loadDidChange(_ reading: LoadReading, history: LoadHistory) {
        show(reading, history: history)
    }

    /// Shows a reading: the bars move to it, the words follow, and so does the detail panel when it is open.
    public func show(_ reading: LoadReading, history: LoadHistory? = nil) {
        let wasActive = self.reading.isActive
        self.reading = reading
        if let history { self.history = history }
        place(animated: movesBetweenReadings, activityChanged: wasActive != reading.isActive)
        say()
        if let detail, let history = self.history { detail.show(reading, history: history) }
    }

    /// Whether the layers move from one reading to the next (and fade between ticks and bars): in a window, and
    /// not with Reduce Motion.
    var movesBetweenReadings: Bool { window != nil && !reduceMotion() }

    /// The fills' lengths in points as they are set now: processor, memory, storage read and write, network receive and send.
    var fillWidths: [CGFloat] { ([cpuFill, memoryFill] + transferFills).map { $0.frame.width } }
    var showsBars: Bool { bars.opacity == 1 }
    var showsWarning: Bool { memoryFill.backgroundColor == resolved(LoadColours.warning) }
    var movingLayers: [CALayer] { [bars, ticks, cpuFill, memoryFill] + transferFills }

    private func place(animated: Bool, activityChanged: Bool = false) {
        // The group is in the middle of the line's height; in it, the bars are 2 pt in the middle of its 4 pt and
        // the hairlines are its first and its last.
        let bottom = ((bounds.height > 0 ? bounds.height : Self.lineHeight) - Self.groupSize.height) / 2
        let group = CGRect(x: 0, y: bottom.rounded(), width: Self.groupSize.width, height: Self.groupSize.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.frame = group
        ticks.frame = group
        for (index, origin) in Self.barOrigins.enumerated() { tracks[index].frame = CGRect(x: origin, y: 1, width: Self.barWidth, height: 2) }
        for (index, origin) in Self.halfOrigins.enumerated() {
            // (Not flipped: the upper hairline is the one with the larger y.)
            tracks[2 + index * 2].frame = CGRect(x: origin, y: 3, width: Self.halfWidth, height: 1)
            tracks[3 + index * 2].frame = CGRect(x: origin, y: 0, width: Self.halfWidth, height: 1)
        }
        for (index, origin) in Self.tickOrigins.enumerated() { tickMarks[index].frame = CGRect(x: origin, y: 2, width: Self.tickWidth, height: 1) }
        CATransaction.commit()

        func share(_ value: Double) -> CGFloat { CGFloat(min(max(value, 0), 1)) }
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(Self.stepDuration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1))
        } else {
            CATransaction.setDisableActions(true)
        }
        cpuFill.frame = CGRect(x: Self.barOrigins[0], y: 1, width: Self.barWidth * share(reading.cpuShare), height: 2)
        memoryFill.frame = CGRect(x: Self.barOrigins[1], y: 1, width: Self.barWidth * share(reading.memoryShare), height: 2)
        let transfers = [reading.diskRead, reading.diskWrite, reading.networkReceive, reading.networkSend]
        for (index, transfer) in transfers.enumerated() {
            let origin = Self.halfOrigins[index / 2], width = Self.halfWidth * share(transfer.share)
            // Read and received grow rightward on the upper line, written and sent leftward on the lower one.
            transferFills[index].frame = index % 2 == 0 ? CGRect(x: origin, y: 3, width: width, height: 1) : CGRect(x: origin + Self.halfWidth - width, y: 0, width: width, height: 1)
        }
        memoryFill.backgroundColor = resolved(reading.memoryWarning ? LoadColours.warning : LoadColours.fill)
        CATransaction.commit()

        if activityChanged || !animated {
            CATransaction.begin()
            if animated { CATransaction.setAnimationDuration(reading.isActive ? Self.fadeIn : Self.fadeOut) } else { CATransaction.setDisableActions(true) }
            bars.opacity = reading.isActive ? 1 : 0
            ticks.opacity = reading.isActive ? 0 : 1
            CATransaction.commit()
        }
    }

    private func resolved(_ colour: NSColor) -> CGColor {
        var result = colour.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance { result = colour.cgColor }
        return result
    }

    private func colour() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let track = resolved(LoadColours.track), fill = resolved(LoadColours.fill)
        for layer in tracks + tickMarks { layer.backgroundColor = track }
        for layer in [cpuFill] + transferFills { layer.backgroundColor = fill }
        memoryFill.backgroundColor = reading.memoryWarning ? resolved(LoadColours.warning) : fill
        CATransaction.commit()
    }

    /// The bars in words, for somebody who cannot see them.
    private func say() {
        for element in elements {
            element.setAccessibilityValue(LoadWords.value(element.bar, reading))
        }
    }

    // MARK: where the view is

    public override func layout() {
        super.layout()
        place(animated: false)
        let third = [NSRect(x: 0, y: 0, width: 41, height: bounds.height), NSRect(x: 41, y: 0, width: 46, height: bounds.height), NSRect(x: 87, y: 0, width: 41, height: bounds.height)]
        for (element, frame) in zip(elements, third) { element.frame = frame }
        for tag in tips { removeToolTip(tag) }
        tips = third.enumerated().map { addToolTip($0.element, owner: self, userData: UnsafeMutableRawPointer(bitPattern: $0.offset + 1)) }
    }

    @objc public func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let bar = LoadWords.Bar(rawValue: (data.map { Int(bitPattern: $0) } ?? 1) - 1) ?? .cpu
        return LoadWords.tip(bar, reading)
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        colour()
    }
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        colour()
        monitor?.observersChanged()
    }
    public override func viewDidHide() { super.viewDidHide(); monitor?.observersChanged() }
    public override func viewDidUnhide() { super.viewDidUnhide(); monitor?.observersChanged() }
    @objc func surroundingsChanged(_ notification: Notification? = nil) {
        guard notification == nil || (notification?.object as? NSWindow) === window else { return }
        monitor?.observersChanged()
    }

    // MARK: the detail panel

    public var detailIsShown: Bool { popover != nil }
    /// The panel's view controller while the panel is up.
    public var detailController: LoadDetailViewController? { detail }

    /// Opens the detail panel over the bars, or closes it when it is open.
    public func toggleDetail() {
        if let popover {
            popover.close()
            // (The panel is gone for this view at once; the system says so only when it has faded.)
            closed(popover)
            return
        }
        let detail = LoadDetailViewController()
        detail.show(reading, history: history ?? LoadModel().history)
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !reduceMotion()
        popover.contentViewController = detail
        popover.contentSize = LoadDetailViewController.size
        popover.delegate = self
        self.detail = detail
        self.popover = popover
        popover.show(relativeTo: bounds.insetBy(dx: 0, dy: 6), of: self, preferredEdge: .maxY)
        monitor?.observersChanged()
    }

    public func popoverDidClose(_ notification: Notification) {
        if let closing = notification.object as? NSPopover { closed(closing) }
    }

    private func closed(_ closing: NSPopover) {
        guard closing === popover else { return }
        popover = nil
        detail = nil
        monitor?.observersChanged()
    }

    public override func mouseDown(with event: NSEvent) { mouseWentDownHere = true }
    public override func mouseUp(with event: NSEvent) {
        defer { mouseWentDownHere = false }
        if mouseWentDownHere, bounds.contains(convert(event.locationInWindow, from: nil)) { toggleDetail() }
    }

    // With the keyboard: the bars are a stop of the Tab key where the keyboard reaches every control (the
    // system's setting), and never take the keyboard from the editor because they were clicked.
    public override var acceptsFirstResponder: Bool {
        guard NSApp?.isFullKeyboardAccessEnabled ?? false else { return false }
        if let type = NSApp.currentEvent?.type, type == .leftMouseDown || type == .leftMouseUp { return false }
        return true
    }
    public override func keyDown(with event: NSEvent) {
        switch event.charactersIgnoringModifiers {
        case " ", "\r": toggleDetail()
        default: super.keyDown(with: event)
        }
    }
    public override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: -4, dy: 4) }
    public override func drawFocusRingMask() { NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 4, yRadius: 4).fill() }
    public override func accessibilityPerformPress() -> Bool {
        toggleDetail()
        return true
    }
}

/// One bar for somebody who cannot see it: a level with a name and its value in words. Pressing it opens the
/// detail panel. It draws nothing and takes no click (the group does).
@MainActor
final class LoadBarElement: NSView {
    let bar: LoadWords.Bar
    weak var group: LoadBarsView?

    init(bar: LoadWords.Bar) {
        self.bar = bar
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel(LoadWords.label(bar))
        setAccessibilityHelp("Shows the details and the last minute")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityPerformPress() -> Bool { group?.accessibilityPerformPress() ?? false }
}
