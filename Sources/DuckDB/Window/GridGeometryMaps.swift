// The maps of the result grid: the one that opens under a row whose geometry cell is
// expanded, and the window that shows a map large (one geometry, or all of a selection).
//
// The map under a row is a view of its own inside the row's view, over the cells: as wide as
// the grid shows, whatever the columns' widths, and as high as the person dragged its lower
// edge. It is only in a row view while that row has one (the table gives rows that scroll
// out of sight no view), so a map that is not on screen draws nothing.
import AppKit
import Geometry
import GeometryViews
import Workbench

/// The map under a row of the grid.
final class InlineMapView: NSView {
    let mapView = MapPanelView(frame: NSRect(x: 0, y: 0, width: 600, height: CGFloat(GeometryCells.mapHeight)))
    private let status = WorkbenchTheme.label("", size: 12)
    private let grip = MapResizeGrip()
    /// The column of the result whose value the map shows.
    var column = -1
    /// What the map shows and what a larger window of it is called.
    private(set) var items: [MapPanelItem] = []
    private(set) var crs: String?
    var title = ""
    /// The lower edge was dragged: the height that is wanted now.
    var onResize: ((CGFloat) -> Void)?
    /// Esc on the map: the keys go back to the grid.
    var onLeave: (() -> Void)?

    static let gripHeight: CGFloat = 7

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: CGFloat(GeometryCells.mapHeight)))
        // (A plain scroll over the map is the grid's; the map is moved by dragging and zoomed with a pinch or ⌘-scroll.)
        mapView.scrollPans = false
        // (The grid's scroller lies over the right edge while it shows.)
        mapView.trailingInset = 22
        mapView.isHidden = true
        addSubview(mapView)
        status.textColor = .secondaryLabelColor
        status.alignment = .center
        status.translatesAutoresizingMaskIntoConstraints = true
        addSubview(status)
        grip.onDrag = { [weak self] height in self?.onResize?(height) }
        grip.height = { [weak self] in self?.bounds.height ?? 0 }
        addSubview(grip)
        setAccessibilityElement(false)
        place()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    private func place() {
        // (A hairline of the grid above and below the map.)
        mapView.frame = NSRect(x: 0, y: 1, width: bounds.width, height: max(0, bounds.height - 2))
        status.frame = NSRect(x: 12, y: max(0, bounds.midY - 9), width: max(0, bounds.width - 24), height: 18)
        grip.frame = NSRect(x: 0, y: bounds.height - Self.gripHeight, width: bounds.width, height: Self.gripHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill(using: .sourceOver)
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }

    func showLoading() {
        items = []
        mapView.isHidden = true
        status.stringValue = "Reading the geometry…"
        status.isHidden = false
    }

    func show(_ items: [MapPanelItem], crs: String?) {
        self.items = items
        self.crs = crs
        mapView.show(items, crs: crs)
        mapView.isHidden = false
        status.isHidden = true
    }

    func fail(_ text: String) {
        items = []
        mapView.isHidden = true
        status.stringValue = text
        status.isHidden = false
    }

    /// For the checks and the pictures: what the map says instead of a map, if it does.
    var statusForChecks: String? { status.isHidden ? nil : status.stringValue }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onLeave?() } else { super.keyDown(with: event) }
    }
}

/// The lower edge of a map in a row: dragged up and down it makes the map lower and higher.
private final class MapResizeGrip: NSView {
    var onDrag: ((CGFloat) -> Void)?
    var height: (() -> CGFloat)?
    private var start: (y: CGFloat, height: CGFloat)?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Height of the map")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeUpDown) }

    override func draw(_ dirtyRect: NSRect) {
        // A short bar in the middle says that the edge can be taken hold of.
        let bar = NSRect(x: bounds.midX - 14, y: bounds.midY - 1.5, width: 28, height: 3)
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
    }

    override func mouseDown(with event: NSEvent) {
        start = (event.locationInWindow.y, height?() ?? 0)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        // (The window's y grows upwards: dragging down makes the map higher.)
        onDrag?(start.height + start.y - event.locationInWindow.y)
    }

    override func mouseUp(with event: NSEvent) { start = nil }

    override func accessibilityPerformIncrement() -> Bool { onDrag?((height?() ?? 0) + 60); return true }
    override func accessibilityPerformDecrement() -> Bool { onDrag?((height?() ?? 0) - 60); return true }
}

/// The windows that show a map large. They belong to nobody: a map stays open when the
/// result it came from is replaced, with the geometries it was given.
@MainActor
enum GeometryMapWindows {
    private static var open: [NSWindow] = []
    private static var observers: [ObjectIdentifier: NSObjectProtocol] = [:]
    /// The pictures put a window where no screen is before it is shown.
    static var beforeShowing: ((NSWindow) -> Void)?
    static var latest: NSWindow? { open.last }

    static let size = NSSize(width: 900, height: 600)

    @discardableResult
    static func show(_ items: [MapPanelItem], crs: String?, title: String, viewport: MapViewport? = nil, near parent: NSWindow?) -> NSWindow {
        let controller = MapPanelViewController(items: items, crs: crs, size: size)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.contentViewController = controller
        window.setContentSize(size)
        window.contentMinSize = NSSize(width: 360, height: 240)
        window.tabbingMode = .disallowed
        if let parent {
            // Over the window it came from, a little down and to the right of its corner.
            let frame = parent.frame
            window.setFrameTopLeftPoint(NSPoint(x: frame.minX + 60, y: frame.maxY - 60))
        } else {
            window.center()
        }
        open.append(window)
        observers[ObjectIdentifier(window)] = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak window] _ in
            MainActor.assumeIsolated {
                guard let window else { return }
                if let observer = observers.removeValue(forKey: ObjectIdentifier(window)) { NotificationCenter.default.removeObserver(observer) }
                open.removeAll { $0 === window }
            }
        }
        beforeShowing?(window)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    /// What a window of several geometries is called.
    static func title(count: Int, column: String, skipped: Int, cut: Bool) -> String {
        var title = "Map: \(Words.count(count)) \(count == 1 ? "geometry" : "geometries") of \(column)"
        if cut { title += " (the first of the selection)" }
        if skipped > 0 { title += ", \(Words.count(skipped)) not drawn" }
        return title
    }
}
