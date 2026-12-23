// A result's rows on the map of the world, in an answer: the box that stands in the place of a result the
// model drew with its `map` tool, and that the "Map" switch of a result table shows above the table. The panel
// is the grid's (GridGeometryMaps.swift: zoom, pan, fit, open in a window, the lower edge to drag); what it
// shows is Workbench's `AskMapScene`, read from the kept result. What cannot be drawn is said in one sentence
// in the same place.
import AppKit
import Geometry
import GeometryViews
import Workbench

@MainActor
final class AskMapBox: NSView {
    private let card = CardView()
    private let map = InlineMapView()
    private let notes = WorkbenchTheme.label(size: 11.5, color: .secondaryLabelColor)
    private var height: NSLayoutConstraint?
    private var shown: (slot: ObjectIdentifier, map: AskMap)?
    private var work: Task<Void, Never>?
    /// What is drawn, once read.
    private(set) var scene: AskMapScene?

    static let height: CGFloat = 320

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let stack = AskTheme.stack(spacing: 4)
        addSubview(stack)
        stack.pin(to: self)
        card.translatesAutoresizingMaskIntoConstraints = false
        map.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(map)
        map.pin(to: card)
        notes.lineBreakMode = .byWordWrapping
        notes.maximumNumberOfLines = 0
        notes.isHidden = true
        stack.addArrangedSubview(card)
        stack.addArrangedSubview(notes)
        card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        height = card.heightAnchor.constraint(equalToConstant: Self.height)
        height?.isActive = true
        // (No scroller lies over this map's edge, as the grid's does over a map in a row.)
        map.mapView.trailingInset = 10
        map.onResize = { [weak self] wanted in
            self?.height?.constant = min(max(wanted, CGFloat(GeometryCells.mapHeightRange.lowerBound)), CGFloat(GeometryCells.mapHeightRange.upperBound))
        }
        map.mapView.onOpenLarge = { [weak self] in self?.openLarge() }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Shows `slot`'s rows as `map` says. Nothing is read again for a result and columns that are shown already.
    func show(_ slot: ResultSlot, map wanted: AskMap, isCut: Bool) {
        var columns = wanted
        columns.isShown = true
        if let shown, shown.slot == ObjectIdentifier(slot), shown.map == columns { return }
        shown = (ObjectIdentifier(slot), columns)
        work?.cancel()
        if scene == nil { map.showLoading() }
        let handle = slot.base
        work = Task { [weak self] in
            let read: Result<AskMapScene, any Error>
            do { read = .success(try await AskMaps.scene(of: handle, map: columns, isCut: isCut)) } catch { read = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            self.present(read)
        }
    }

    private func present(_ read: Result<AskMapScene, any Error>) {
        switch read {
        case .failure(let error):
            scene = nil
            map.fail((error as? AskMaps.Failure)?.sentence ?? "No map was drawn: \(error.localizedDescription)")
            notes.isHidden = true
        case .success(let scene):
            self.scene = scene
            map.title = scene.title
            map.show(Self.items(of: scene), crs: scene.crs)
            notes.stringValue = scene.notes.joined(separator: " ")
            notes.isHidden = scene.notes.isEmpty
        }
    }

    /// The scene's shapes as the panel takes them.
    static func items(of scene: AskMapScene) -> [MapPanelItem] {
        scene.shapes.map { shape in
            MapPanelItem(geometry: shape.geometry, title: shape.label ?? "row \(Words.count(shape.row + 1))", label: shape.label, radius: shape.radius, colorIndex: shape.colorIndex)
        }
    }

    /// The map in a window of its own, as the button on the panel opens it: the same shapes.
    private func openLarge() {
        guard !map.items.isEmpty else { return }
        GeometryMapWindows.show(map.items, crs: map.crs, title: map.title, near: window)
    }

    var mapViewForShots: MapPanelView { map.mapView }
    var sceneForChecks: AskMapScene? { scene }
    /// What the box says instead of a map (while it reads, or when there is none), and the lines under the map.
    var statusForChecks: String? { map.statusForChecks }
    var notesForChecks: String? { notes.isHidden ? nil : notes.stringValue }
    func openLargeForShots() { openLarge() }
}
