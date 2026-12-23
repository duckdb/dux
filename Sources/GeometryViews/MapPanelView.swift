// The map panel: one or several geometries on the world's outlines, to be panned and zoomed.
//
// What the hands do:
//   drag, or scroll                          moves the map
//   pinch; scroll with ⌘, ⌥ or ⌃ held        zooms, around the pointer
//   double click (with ⌥ or ⇧: out)          zooms by two, around the pointer
//   + and −                                  zoom, around the middle;  arrows move
//   0, or the button                         back to all geometries with a margin
// Under the pointer the coordinate is read out, as fine as the zoom can tell apart.
//
// The view asks nobody for anything: the outlines are the app's own file (`WorldMapFile`).
import AppKit
import Geometry

/// Where the app's map file is.
public enum WorldMapFile {
    public static let name = "world.duxmap"

    /// The file in the running app's bundle (Contents/Resources/Map), or, in a build that is
    /// not a bundle, where scripts/build-map-data.sh leaves it (build/map, in a folder above
    /// the executable); `DUCKDB_APP_MAP_FILE` names another.
    public static func url(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        let files = FileManager.default
        if let path = environment["DUCKDB_APP_MAP_FILE"], !path.isEmpty { return URL(fileURLWithPath: path) }
        if let resources = Bundle.main.resourceURL {
            let inBundle = resources.appendingPathComponent("Map").appendingPathComponent(name)
            if files.fileExists(atPath: inBundle.path) { return inBundle }
        }
        var folder = URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<8 {
            let candidate = folder.appendingPathComponent("build/map").appendingPathComponent(name)
            if files.fileExists(atPath: candidate.path) { return candidate }
            folder.deleteLastPathComponent()
        }
        return nil
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var loaded: WorldMap?

    /// The app's map, opened once; `nil` when the file is missing or damaged (the panel then
    /// shows geometries on water with a graticule, which still places them).
    public static var shared: WorldMap? {
        lock.lock()
        defer { lock.unlock() }
        if let loaded { return loaded }
        guard let url = url(), let map = try? WorldMap(contentsOf: url) else { return nil }
        loaded = map
        return map
    }
}

public final class MapPanelView: NSView {
    public let renderer: MapRenderer
    public private(set) var viewport: MapViewport
    /// Whether the view still shows what "zoom to fit" shows: then it keeps doing so when it is resized.
    private var followsFit = true
    private let readout = MapReadoutLabel()
    private let buttons = NSStackView()
    private var tracking: NSTrackingArea?
    private var dragStart: (point: NSPoint, viewport: MapViewport)?
    /// True while a gesture moves the map: the world is then shown from the picture of the
    /// last full drawing (`MapRenderer.draw(in:viewport:moving:)`), and drawn anew when the
    /// gesture has ended.
    public private(set) var isMoving = false
    private var settle: DispatchWorkItem?
    /// How long after the last step of a gesture the map is drawn in full again.
    public static let settleDelay = 0.18

    /// Whether scrolling without a modifier moves the map. A map of its own does; a map
    /// inside something that scrolls (a row of a table) leaves plain scrolling to that, and
    /// is moved by dragging.
    public var scrollPans = true
    /// When set, the map has a button that opens it large (a window of its own).
    public var onOpenLarge: (() -> Void)? { didSet { largeButton?.isHidden = onOpenLarge == nil } }
    private var largeButton: MapControlButton?
    /// How far the buttons and the read-out stay from the right edge (more where a scroller lies over that edge).
    public var trailingInset: CGFloat = 10 { didSet { for constraint in trailing { constraint.constant = -trailingInset } } }
    private var trailing: [NSLayoutConstraint] = []
    /// Called when the view was panned or zoomed, or fitted again.
    public var onViewportChange: (() -> Void)?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override var isOpaque: Bool { true }

    public init(frame: NSRect = NSRect(x: 0, y: 0, width: 640, height: 420), map: WorldMap? = WorldMapFile.shared) {
        renderer = MapRenderer(map: map, theme: .standard(dark: false))
        viewport = MapViewport(projection: .mercator, width: frame.width, height: frame.height)
        super.init(frame: frame)
        setUp()
    }
    public required init?(coder: NSCoder) { fatalError("not used") }

    private func setUp() {
        renderer.theme = .standard(for: effectiveAppearance)
        viewport = renderer.fittedViewport(width: bounds.width, height: bounds.height)

        func button(_ symbol: String, _ fallback: String, _ help: String, _ action: Selector) -> MapControlButton {
            let b = MapControlButton(symbol: symbol, fallback: fallback, target: self, action: action)
            b.toolTip = help
            b.setAccessibilityLabel(help)
            return b
        }
        buttons.orientation = .horizontal
        buttons.spacing = 4
        buttons.addArrangedSubview(button("minus", "−", "Zoom Out", #selector(zoomOut(_:))))
        buttons.addArrangedSubview(button("plus", "+", "Zoom In", #selector(zoomIn(_:))))
        buttons.addArrangedSubview(button("arrow.up.left.and.arrow.down.right", "Fit", "Zoom to Fit", #selector(zoomToFit(_:))))
        let large = button("macwindow", "Open", "Open in a Window", #selector(openLarge(_:)))
        large.isHidden = true
        buttons.addArrangedSubview(large)
        largeButton = large
        buttons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttons)
        readout.translatesAutoresizingMaskIntoConstraints = false
        readout.isHidden = true
        addSubview(readout)
        trailing = [buttons.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset), readout.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -trailingInset)]
        NSLayoutConstraint.activate(trailing + [
            buttons.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            readout.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityRoleDescription("map")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Zoom In", target: self, selector: #selector(zoomIn(_:))),
            NSAccessibilityCustomAction(name: "Zoom Out", target: self, selector: #selector(zoomOut(_:))),
            NSAccessibilityCustomAction(name: "Zoom to Fit", target: self, selector: #selector(zoomToFit(_:))),
        ])
        describe()
    }

    /// Shows these geometries, zoomed to all of them. `crs` is the coordinate system of their
    /// column's type as DuckDB gives it (`nil` when it has none).
    public func show(_ items: [MapPanelItem], crs: String? = nil) {
        renderer.setItems(items, crs: crs)
        followsFit = true
        viewport = renderer.fittedViewport(width: bounds.width, height: bounds.height)
        describe()
        needsDisplay = true
    }

    /// Shows another part of the map (a gesture, a test).
    public func setViewport(_ new: MapViewport) {
        var v = new.resized(width: bounds.width, height: bounds.height)
        v.normalize()
        guard v != viewport else { return }
        viewport = v
        followsFit = false
        describe()
        needsDisplay = true
        onViewportChange?()
    }

    /// A viewport as it was left (another view of the same geometries), without it counting as moved by hand when it is the fit.
    public func restore(_ kept: MapViewport?) {
        guard let kept else { return }
        setViewport(kept)
    }
    /// The viewport when it is not the fit (to be kept and restored), else `nil`.
    public var movedViewport: MapViewport? { followsFit ? nil : viewport }

    /// A step of a gesture: the map moves with the picture it has, and is drawn in full when no further step comes.
    private func moved() {
        isMoving = true
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settled() }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + MapPanelView.settleDelay, execute: work)
    }

    private func settled() {
        settle?.cancel()
        settle = nil
        guard isMoving else { return }
        isMoving = false
        needsDisplay = true
    }
    /// For tests and pictures: the gesture is over now.
    public func settleNow() { settled() }
    /// For tests and measurements: one step of a gesture, as a drag or a pinch makes it.
    public func gestureStepForChecks(panX: CGFloat = 0, panY: CGFloat = 0, zoom: CGFloat = 1) {
        moved()
        setViewport(viewport.panned(byX: panX, y: panY).zoomed(by: zoom))
    }

    private func describe() {
        setAccessibilityLabel(renderer.spokenDescription())
        let middle = GeoPoint(viewport.width / 2, viewport.height / 2)
        var value = "Centred on \(MapReadout.text(at: middle, in: viewport))"
        if let scale = MapScale(metresPerPoint: viewport.metresPerPoint) { value += ", \(scale.label) is \(Int(scale.points.rounded())) points" }
        setAccessibilityValue(value)
    }

    // MARK: Drawing

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        renderer.theme = .standard(for: effectiveAppearance)
        needsDisplay = true
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // (Out of its window, as a map in a row that scrolled away is: its picture of the world is let go.)
        if window == nil { renderer.forgetPicture() }
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if followsFit {
            viewport = renderer.fittedViewport(width: newSize.width, height: newSize.height)
        } else {
            viewport = viewport.resized(width: newSize.width, height: newSize.height)
        }
        needsDisplay = true
    }

    public override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        renderer.theme = .standard(for: effectiveAppearance)
        renderer.draw(in: context, viewport: viewport, moving: isMoving)
    }

    // MARK: Commands

    @objc public func zoomIn(_ sender: Any?) { setViewport(viewport.zoomed(by: 2)) }
    @objc public func zoomOut(_ sender: Any?) { setViewport(viewport.zoomed(by: 0.5)) }
    @objc public func zoomToFit(_ sender: Any?) {
        viewport = renderer.fittedViewport(width: bounds.width, height: bounds.height)
        followsFit = true
        describe()
        needsDisplay = true
        onViewportChange?()
    }
    @objc private func openLarge(_ sender: Any?) { onOpenLarge?() }

    // MARK: The pointer

    private func point(_ event: NSEvent) -> GeoPoint {
        let p = convert(event.locationInWindow, from: nil)
        return GeoPoint(p.x, p.y)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// Shows the coordinate under a point of the view (the pointer's, or a test's).
    public func readOut(at viewPoint: GeoPoint?) {
        guard let viewPoint else {
            readout.isHidden = true
            return
        }
        let position = MapReadout.text(at: viewPoint, in: viewport)
        // (Over a point that has a name: the name, then where it is.)
        readout.text = renderer.label(near: viewPoint, in: viewport).map { $0 + "  ·  " + position } ?? position
        readout.isHidden = false
    }

    /// What the read-out says, when it is shown (for tests).
    public var readOutText: String? { readout.isHidden ? nil : readout.text }

    public override func mouseMoved(with event: NSEvent) { readOut(at: point(event)) }
    public override func mouseExited(with event: NSEvent) { readOut(at: nil) }

    public override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            let out = event.modifierFlags.contains(.option) || event.modifierFlags.contains(.shift)
            setViewport(viewport.zoomed(by: out ? 0.5 : 2, around: point(event)))
            dragStart = nil
            return
        }
        dragStart = (convert(event.locationInWindow, from: nil), viewport)
    }

    public override func mouseDragged(with event: NSEvent) {
        guard let dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        moved()
        setViewport(dragStart.viewport.panned(byX: p.x - dragStart.point.x, y: p.y - dragStart.point.y))
        readOut(at: point(event))
    }

    public override func mouseUp(with event: NSEvent) {
        dragStart = nil
        settled()
    }

    public override func scrollWheel(with event: NSEvent) {
        let zooms = !event.modifierFlags.intersection([.command, .option, .control]).isEmpty
        // (Inside a table plain scrolling is the table's.)
        guard zooms || scrollPans else { return super.scrollWheel(with: event) }
        moved()
        if zooms {
            // A notch of a wheel is a tenth; a trackpad's fine steps add up to the same feel.
            let amount = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
            setViewport(viewport.zoomed(by: exp(amount), around: point(event)))
        } else {
            let k: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            setViewport(viewport.panned(byX: event.scrollingDeltaX * k, y: event.scrollingDeltaY * k))
        }
        readOut(at: point(event))
    }

    public override func magnify(with event: NSEvent) {
        moved()
        setViewport(viewport.zoomed(by: 1 + event.magnification, around: point(event)))
    }

    public override func smartMagnify(with event: NSEvent) { zoomToFit(nil) }

    public override func keyDown(with event: NSEvent) {
        let step = 80.0
        switch event.charactersIgnoringModifiers ?? "" {
        case "+", "=": zoomIn(nil)
        case "-", "_": zoomOut(nil)
        case "0": zoomToFit(nil)
        default:
            switch event.specialKey {
            case .leftArrow?: setViewport(viewport.panned(byX: step, y: 0))
            case .rightArrow?: setViewport(viewport.panned(byX: -step, y: 0))
            case .upArrow?: setViewport(viewport.panned(byX: 0, y: step))
            case .downArrow?: setViewport(viewport.panned(byX: 0, y: -step))
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: Pictures

    /// The view as it draws itself, controls included, without a window or a screen.
    public func picture(dark: Bool) -> NSBitmapImageRep? {
        appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        renderer.theme = .standard(dark: dark)
        layoutSubtreeIfNeeded()
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep
    }
}

/// A button on the map: a symbol on the same quiet box the scale and the read-out stand on,
/// which reads over land and water in both appearances.
final class MapControlButton: NSView {
    private let symbol: NSImage?
    private let fallback: String
    private weak var target: AnyObject?
    private let action: Selector
    private var isPressed = false { didSet { needsDisplay = true } }

    init(symbol: String, fallback: String, target: AnyObject, action: Selector) {
        self.symbol = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        self.fallback = fallback
        self.target = target
        self.action = action
        super.init(frame: NSRect(x: 0, y: 0, width: 26, height: 24))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: 26, height: 24) }
    override func accessibilityPerformPress() -> Bool {
        _ = target?.perform(action, with: self)
        return true
    }
    override func mouseDown(with event: NSEvent) { isPressed = true }
    override func mouseUp(with event: NSEvent) {
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        isPressed = false
        if inside { _ = target?.perform(action, with: self) }
    }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor(white: isPressed ? 0.3 : 0.16, alpha: 0.9) : NSColor(white: isPressed ? 0.85 : 1, alpha: 0.92)).setFill()
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        box.fill()
        NSColor.separatorColor.setStroke()
        box.stroke()
        if let symbol {
            let size = symbol.size
            let rect = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
            let tinted = NSImage(size: size, flipped: false) { r in
                symbol.draw(in: r)
                NSColor.labelColor.set()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: rect)
        } else {
            let text = NSAttributedString(string: fallback, attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.labelColor])
            let size = text.size()
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
        }
    }
}

/// The coordinate under the pointer, in a corner of the map.
final class MapReadoutLabel: NSView {
    var text = "" { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
        let size = NSAttributedString(string: text, attributes: [.font: font]).size()
        return NSSize(width: ceil(size.width) + 14, height: ceil(size.height) + 6)
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        (dark ? NSColor(white: 0.12, alpha: 0.85) : NSColor(white: 1, alpha: 0.88)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.labelColor]).draw(at: NSPoint(x: 7, y: 3))
    }
}

/// The panel as a view controller, for a popover, a sheet or a window of its own.
public final class MapPanelViewController: NSViewController {
    public let mapView: MapPanelView
    private let items: [MapPanelItem]
    private let crs: String?

    public init(items: [MapPanelItem], crs: String? = nil, size: NSSize = NSSize(width: 640, height: 420), map: WorldMap? = WorldMapFile.shared) {
        self.items = items
        self.crs = crs
        mapView = MapPanelView(frame: NSRect(origin: .zero, size: size), map: map)
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = size
    }
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func loadView() {
        view = mapView
        mapView.show(items, crs: crs)
    }

    public override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(mapView)
    }
}
