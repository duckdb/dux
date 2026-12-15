// What a grid cell shows for one geometry value. No drawing here: a view draws `sketch` and
// writes `label` beside it, on any platform.
import Foundation

/// The sketch and the label of a value, or why it cannot be drawn.
public struct GeometryCellContent: Sendable {
    /// The value itself, when it was asked to be kept (a map wants it; a cell does not, and a
    /// result of many rows would hold every geometry twice).
    public var geometry: Geometry?
    public var sketch: GeometrySketch?
    public var label: String
    /// For VoiceOver and other screen readers.
    public var spoken: String
    public var placement: GeometryPlacement
    /// False when the value could not be read: `label` then says why.
    public var isDrawable: Bool { sketch != nil }

    public init(geometry: Geometry?, sketch: GeometrySketch?, label: String, spoken: String, placement: GeometryPlacement) {
        self.geometry = geometry
        self.sketch = sketch
        self.label = label
        self.spoken = spoken
        self.placement = placement
    }

    /// Reads a value of a geometry column and makes its sketch for a picture of the given
    /// size. A value that cannot be read gives a label that says so and no sketch; NULL gives
    /// `nil` (the cell shows NULL as it does for every type).
    public static func make(_ value: GeometrySample, column: GeometryColumn, width: Double, height: Double, keepsGeometry: Bool = true) -> GeometryCellContent? {
        do {
            guard let geometry = try column.read(value) else { return nil }
            let placement = GeometryPlacement.decide(crs: column.crs, srid: geometry.srid, bounds: geometry.bounds)
            let sketch = GeometrySketch.make(geometry, width: width, height: height, options: SketchOptions(geographic: placement.isWorld))
            return GeometryCellContent(geometry: keepsGeometry ? geometry : nil, sketch: sketch, label: GeometryLabel.short(geometry),
                                       spoken: GeometryLabel.spoken(geometry, placement: placement), placement: placement)
        } catch {
            return failure(GeometryLabel.failure(error))
        }
    }

    /// A cell that says why there is no sketch.
    public static func failure(_ text: String) -> GeometryCellContent {
        GeometryCellContent(geometry: nil, sketch: nil, label: text, spoken: text, placement: .world)
    }
}
