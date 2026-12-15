// The scenes of the geometry cells and their maps (`--render-shots`, scene y; `--ask --only geometry`;
// `--measure --only geometry`): pictures, with checks of what the grid then says of itself.
import AppKit
import DuckDBEngine
import Geometry
import GeometryViews
import Workbench

extension Shots {
    /// The outline of a country, to have one in a result: Switzerland as Natural Earth has it at 1:50m
    /// (public domain), to three decimals.
    static let countryOutline = """
        POLYGON((
        9.524 47.524, 9.554 47.511, 9.626 47.467, 9.609 47.392, 9.528 47.271, 9.484 47.173, 9.479 47.098, 9.488 47.062, 9.502 47.063, 9.580 47.057,
        9.620 47.057, 9.745 47.037, 9.845 47.007, 9.865 46.976, 9.878 46.938, 9.997 46.885, 10.133 46.852, 10.180 46.862, 10.349 46.985, 10.415 46.964,
        10.455 46.899, 10.453 46.865, 10.406 46.735, 10.398 46.665, 10.438 46.619, 10.442 46.583, 10.431 46.550, 10.363 46.547, 10.272 46.565, 10.196 46.621,
        10.138 46.614, 10.087 46.600, 10.061 46.547, 10.038 46.483, 10.046 46.448, 10.082 46.421, 10.110 46.363, 10.130 46.288, 10.145 46.254, 10.128 46.238,
        10.081 46.228, 10.041 46.238, 9.972 46.328, 9.939 46.362, 9.884 46.368, 9.788 46.346, 9.639 46.296, 9.580 46.296, 9.529 46.306, 9.481 46.349,
        9.441 46.431, 9.428 46.482, 9.399 46.481, 9.304 46.496, 9.260 46.475, 9.260 46.391, 9.251 46.287, 9.203 46.219, 9.071 46.102, 9.022 46.051,
        9.003 46.015, 8.999 45.983, 9.019 45.928, 9.047 45.876, 9.024 45.846, 8.954 45.830, 8.904 45.862, 8.885 45.919, 8.778 45.996, 8.827 46.061,
        8.819 46.077, 8.642 46.111, 8.565 46.160, 8.458 46.246, 8.438 46.283, 8.443 46.403, 8.437 46.432, 8.423 46.446, 8.371 46.445, 8.299 46.403,
        8.232 46.341, 8.096 46.271, 8.082 46.256, 8.127 46.188, 8.125 46.161, 8.014 46.052, 7.993 46.016, 7.852 45.947, 7.788 45.922, 7.593 45.972,
        7.539 45.978, 7.452 45.944, 7.328 45.912, 7.129 45.880, 7.056 45.904, 7.021 45.926, 7.004 45.959, 6.954 46.017, 6.897 46.052, 6.858 46.089,
        6.806 46.131, 6.772 46.165, 6.817 46.275, 6.784 46.314, 6.767 46.369, 6.776 46.407, 6.758 46.416, 6.578 46.437, 6.429 46.431, 6.322 46.394,
        6.235 46.333, 6.224 46.319, 6.230 46.308, 6.273 46.252, 6.199 46.193, 6.087 46.147, 6.007 46.142, 5.971 46.151, 5.970 46.215, 6.036 46.238,
        6.096 46.279, 6.116 46.338, 6.123 46.379, 6.060 46.428, 6.068 46.459, 6.107 46.516, 6.130 46.567, 6.161 46.611, 6.285 46.683, 6.410 46.755,
        6.429 46.832, 6.439 46.926, 6.456 46.948, 6.625 47.004, 6.667 47.027, 6.688 47.058, 6.821 47.163, 6.952 47.267, 6.979 47.302, 7.001 47.323,
        7.001 47.339, 6.984 47.353, 6.921 47.361, 6.900 47.394, 6.968 47.453, 7.053 47.489, 7.136 47.490, 7.169 47.473, 7.167 47.454, 7.203 47.433,
        7.266 47.426, 7.343 47.433, 7.420 47.455, 7.467 47.508, 7.495 47.547, 7.616 47.593, 7.698 47.570, 7.927 47.564, 8.094 47.576, 8.198 47.607,
        8.328 47.607, 8.415 47.590, 8.430 47.592, 8.454 47.596, 8.478 47.613, 8.559 47.624, 8.571 47.638, 8.567 47.652, 8.552 47.659, 8.452 47.652,
        8.413 47.663, 8.403 47.688, 8.436 47.731, 8.510 47.767, 8.573 47.776, 8.618 47.766, 8.728 47.700, 8.755 47.698, 8.770 47.710, 8.793 47.717,
        8.831 47.704, 8.874 47.663, 8.881 47.656, 9.128 47.671, 9.183 47.671, 9.350 47.599, 9.524 47.524
        ))
        """.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")

    /// A few places as a result with a geometry column: cities as points, a country, a route, and the kinds that are rarer.
    static let placesQuery = """
        SELECT name, kind, shape::GEOMETRY('OGC:CRS84') AS shape
        FROM (VALUES
            ('Amsterdam', 'city', 'POINT(4.90 52.37)'),
            ('Zürich', 'city', 'POINT(8.54 47.38)'),
            ('Milan', 'city', 'POINT(9.19 45.46)'),
            ('Rome', 'city', 'POINT(12.50 41.90)'),
            ('Switzerland', 'country', '\(countryOutline)'),
            ('Amsterdam to Rome', 'route', 'LINESTRING(4.90 52.37, 5.12 52.09, 6.96 50.94, 8.68 50.11, 8.40 49.01, 7.59 47.56, 8.31 47.05, 8.59 46.53, 8.95 46.00, 9.19 45.46, 11.34 44.49, 11.26 43.77, 12.50 41.90)'),
            ('Stops at a lake', 'stops', 'MULTIPOINT(8.31 47.05, 8.95 46.00, 6.63 46.52)'),
            ('Atlantis', 'legend', NULL),
            ('Fare zone', 'area', 'POLYGON((6 45, 11 45, 11 48, 6 48, 6 45), (7.5 46, 9.5 46, 9.5 47, 7.5 47, 7.5 46))'),
            ('Terminus', 'mixed', 'GEOMETRYCOLLECTION(POINT(12.50 41.90), LINESTRING(12.3 41.8, 12.6 42.0))'),
            ('Not surveyed', 'area', 'POLYGON EMPTY')
        ) t(name, kind, shape);
        """

    /// The same kind of thing in a system that is not longitude and latitude: metres of the Dutch grid.
    static let projectedQuery = """
        SELECT name, ST_SetCRS(shape::GEOMETRY, '{"type": "ProjectedCRS", "name": "Amersfoort / RD New", "id": {"authority": "EPSG", "code": 28992}}') AS shape
        FROM (VALUES
            ('Tower', 'POINT(121000 487000)'),
            ('Ring road', 'POLYGON((116500 483500, 125800 483900, 126900 490200, 120500 492300, 115400 489000, 116500 483500))'),
            ('Tram line', 'LINESTRING(117200 486100, 119400 486900, 121000 487000, 123300 488400, 125100 488200)')
        ) t(name, shape);
        """

    /// Geometries that are not of the GEOMETRY type: as WKB in a BLOB, as text, as WKB in hexadecimal digits.
    static let encodedQuery = """
        SELECT name, ST_AsWKB(shape::GEOMETRY) AS wkb, shape AS wkt, hex(ST_AsWKB(shape::GEOMETRY)) AS hex, length(shape) AS characters
        FROM (VALUES
            ('Amsterdam', 'POINT(4.90 52.37)'),
            ('Fare zone', 'POLYGON((6 45, 11 45, 11 48, 6 48, 6 45), (7.5 46, 9.5 46, 9.5 47, 7.5 47, 7.5 46))'),
            ('Amsterdam to Basel', 'LINESTRING(4.90 52.37, 5.12 52.09, 6.96 50.94, 8.68 50.11, 8.40 49.01, 7.59 47.56)')
        ) t(name, shape);
        """

    static func waitForSketches(_ grid: ResultGridViewController, column: Int, row: Int = 0) async throws {
        try await wait("the sketches of column \(column)") { grid.geometryLabelForChecks(row: row, column: column) != nil }
        await pause(0.2)
    }

    static func waitForMap(_ grid: ResultGridViewController, row: Int) async throws {
        try await wait("the map of row \(row)") { grid.mapForChecks(row: row).map { $0.statusForChecks == nil && !$0.items.isEmpty } ?? false }
        await pause(0.3)
    }

    /// Geometry cells, the map under a row, the map in a window, several geometries on one map; a column in
    /// another coordinate system; columns that hold geometries as bytes and as text; the table summary.
    static func geometryScene(_ options: Options, _ environment: WorkbenchEnvironment, suffix: String) async throws {
        let controller = DatabaseWindowController(environment: environment, location: .memory, readOnly: false, mode: .editor, neighbour: nil)
        place(controller.window, size: NSSize(width: 1180, height: 820))
        try await controller.start()
        if let first = controller.model.selectedTab { controller.model.rename(first, to: "Places") }
        let grid = controller.results.grid
        func expect(_ condition: Bool, _ what: @autoclosure () -> String) throws {
            if !condition { throw Failure(description: "geometry: " + what()) }
        }
        GeometryMapWindows.beforeShowing = { place($0) }
        defer { GeometryMapWindows.beforeShowing = nil }
        let hasMap = WorldMapFile.shared != nil
        let tag = hasMap ? "" : "-no-map-file"

        setText(controller, placesQuery)
        try await runAndWait(controller)
        try await waitForRows(controller)
        controller.results.isExplorerWanted = false
        try await waitForSketches(grid, column: 2)
        let labels = (0..<11).map { grid.geometryLabelForChecks(row: $0, column: 2) }
        try expect(labels[0] == "POINT 4.90, 52.37" && labels[4] == "POLYGON · 187 points" && labels[5] == "LINESTRING · 13 points" && labels[6] == "MULTIPOINT · 3 parts"
                   && labels[7] == nil && labels[9] == "GEOMETRYCOLLECTION · 2 parts" && labels[10] == "POLYGON EMPTY", "the labels of the cells are \(labels)")
        try capture(controller.window, "geometry-cells" + tag + suffix, in: options)

        // Selected cells: the sketches read on the highlight.
        grid.selectForChecks(GridSelection(anchor: GridCell(row: 3, column: 0), focus: GridCell(row: 8, column: 2)))
        await pause(0.2)
        try capture(controller.window, "geometry-selected" + tag + suffix, in: options)

        // The keys, as on a nested value: right shows the map, left hides it, Space does either. NULL and an empty value have none.
        let rowHeight = ResultGridViewController.rowHeight
        grid.selectForChecks(GridSelection(anchor: GridCell(row: 4, column: 2)))
        grid.keyForChecks(124)
        try expect(grid.isMapOpenForChecks(row: 4, column: 2) && grid.heightForChecks(ofRow: 4) == rowHeight + CGFloat(GeometryCells.mapHeight), "the right arrow did not show the map")
        grid.keyForChecks(123)
        try expect(!grid.isMapOpenForChecks(row: 4, column: 2) && grid.heightForChecks(ofRow: 4) == rowHeight, "the left arrow did not hide the map")
        grid.keyForChecks(49)
        try expect(grid.isMapOpenForChecks(row: 4, column: 2), "Space did not show the map")
        try await waitForMap(grid, row: 4)
        try expect(grid.mapForChecks(row: 4)?.mapView.renderer.placement.isWorld == true, "a column of longitudes and latitudes is not on the world's map")
        try capture(controller.window, "geometry-map-in-row" + tag + suffix, in: options)
        for row in [7, 10] {
            grid.selectForChecks(GridSelection(anchor: GridCell(row: row, column: 2)))
            grid.keyForChecks(124)
            try expect(!grid.isMapOpenForChecks(row: row, column: 2), "row \(row + 1) has nothing for a map and got one")
            grid.selectForChecks(GridSelection(anchor: GridCell(row: row, column: 2)))
        }

        // Its lower edge dragged: the row is as high as the map then is, within limits.
        grid.setMapHeightForChecks(380, row: 4)
        try expect(grid.heightForChecks(ofRow: 4) == rowHeight + 380, "the map is not as high as it was dragged")
        grid.setMapHeightForChecks(20, row: 4)
        try expect(grid.heightForChecks(ofRow: 4) == rowHeight + CGFloat(GeometryCells.mapHeightRange.lowerBound), "the map can be made lower than its least height")
        grid.setMapHeightForChecks(CGFloat(GeometryCells.mapHeight), row: 4)

        // A second map, of the route; then the rows in another order: the maps go with their rows.
        try expect(grid.toggleMap(at: GridCell(row: 5, column: 2)), "no map for the route")
        try await waitForMap(grid, row: 5)
        grid.scroll(toRow: 3)
        await pause(0.3)
        try capture(controller.window, "geometry-two-maps" + tag + suffix, in: options)
        grid.scroll(toRow: 0)
        grid.toggleMap(at: GridCell(row: 5, column: 2))
        controller.results.resultGrid(grid, didClickHeaderOf: 0)
        try await wait("the rows sorted by name") { grid.cache?.text(row: 0, column: 0) == .some("Amsterdam") && grid.cache?.text(row: 1, column: 0) == .some("Amsterdam to Rome") }
        await pause(0.4)
        // (Amsterdam, Amsterdam to Rome, Atlantis, Fare zone, Milan, Not surveyed, Rome, Stops at a lake, Switzerland, …)
        try expect(grid.isMapOpenForChecks(row: 8, column: 2) && !grid.isMapOpenForChecks(row: 4, column: 2) && grid.heightForChecks(ofRow: 8) > rowHeight && grid.heightForChecks(ofRow: 4) == rowHeight,
                   "the map did not follow its row into the new order")
        try expect(grid.geometryLabelForChecks(row: 8, column: 2) == "POLYGON · 187 points", "the sketches did not follow their rows into the new order")
        grid.scroll(toRow: 2)
        try await waitForMap(grid, row: 8)
        try capture(controller.window, "geometry-sorted" + tag + suffix, in: options)

        // The button on the map: the same geometry in a window of its own.
        grid.mapForChecks(row: 8)?.mapView.onOpenLarge?()
        guard let large = GeometryMapWindows.latest else { throw Failure(description: "geometry: the map's button opened no window") }
        try expect(large.title == "Map: shape, row 9", "the window of one geometry is called \(large.title)")
        await pause(0.5)
        try capture(large, "geometry-window" + tag + suffix, in: options)
        large.close()
        grid.toggleMap(at: GridCell(row: 8, column: 2))
        grid.scroll(toRow: 0)

        // Several cells selected, "Show on Map": all of them on one map.
        grid.selectForChecks(GridSelection(anchor: GridCell(row: 0, column: 2), focus: GridCell(row: 10, column: 2)))
        grid.showOnMap(nil)
        try await wait("the map of the selection") { GeometryMapWindows.latest != nil }
        guard let several = GeometryMapWindows.latest else { return }
        try expect(several.title == "Map: 9 geometries of shape", "the window of the selection is called \(several.title)")
        await pause(0.5)
        try capture(several, "geometry-selection-on-map" + tag + suffix, in: options)
        several.close()
        try expect(GeometryMapWindows.latest == nil, "a closed map window is still kept")

        // Copying gives what it gave before: the value as DuckDB writes it.
        guard let handle = grid.cache?.handle else { throw Failure(description: "geometry: no rows to copy") }
        let copied = await ResultExport.copy(GridSelection(anchor: GridCell(row: 0, column: 2)), of: handle, as: .tsv, includeHeader: false)
        guard case .text(let text) = copied, text == "POINT (4.9 52.37)" else { throw Failure(description: "geometry: the copy of a point is \(copied)") }
        // And the inspector has the whole value.
        grid.selectForChecks(GridSelection(anchor: GridCell(row: 1, column: 2)))
        grid.inspectValue(nil)
        try expect(grid.isInspecting, "no inspector for a geometry")
        grid.closeInspector()

        // A column in another coordinate system: no world under it, and a line that says why.
        setText(controller, projectedQuery)
        try await runAndWait(controller)
        try await waitForRows(controller)
        try await waitForSketches(grid, column: 1)
        try expect(grid.toggleMap(at: GridCell(row: 1, column: 1)), "no map for the projected polygon")
        try await waitForMap(grid, row: 1)
        guard let projected = grid.mapForChecks(row: 1)?.mapView.renderer else { return }
        try expect(!projected.placement.isWorld && projected.note?.contains("EPSG:28992") == true, "a column in metres is placed \(projected.placement), with the note \(projected.note ?? "none")")
        try capture(controller.window, "geometry-other-system" + tag + suffix, in: options)

        // Geometries in a BLOB and in text columns are seen from the first rows; a text column of something else is not.
        setText(controller, encodedQuery)
        try await runAndWait(controller)
        try await waitForRows(controller)
        for column in 1...3 { try await waitForSketches(grid, column: column, row: 1) }
        let encoded = (1...4).map { grid.geometryLabelForChecks(row: 1, column: $0) }
        try expect(encoded == ["POLYGON · 10 points", "POLYGON · 10 points", "POLYGON · 10 points", nil] && grid.geometryLabelForChecks(row: 1, column: 0) == nil,
                   "the cells of the columns that hold geometries as bytes and text say \(encoded)")
        try capture(controller.window, "geometry-in-blob-and-text" + tag + suffix, in: options)

        // The summary of a table has the same cells in its first rows.
        setText(controller, "CREATE OR REPLACE TABLE places AS " + placesQuery)
        try await runAndWait(controller)
        await controller.model.waitForCatalog()
        let path = [controller.model.databaseName, "main", "places"]
        controller.sidebar.select(path: path)
        controller.sidebar(controller.sidebar, summarize: path, section: nil, debounced: false)
        await controller.model.summary.waitUntilLoaded()
        let summaryGrid = controller.queryArea.summary.grid
        try await wait("the rows of the summary") { summaryGrid.cache.map { $0.isLoaded(row: 0) } ?? false }
        try await waitForSketches(summaryGrid, column: 2)
        try expect(summaryGrid.geometryLabelForChecks(row: 4, column: 2) == "POLYGON · 187 points", "the summary's rows have no sketches")
        await pause(0.5)
        try capture(controller.window, "geometry-table-summary" + tag + suffix, in: options)

        controller.window.close()
        await controller.closing?.value
    }

    /// What the maps in the rows cost: opening one, scrolling over rows with maps, a gesture on a map.
    static func geometryMapTimings(_ controller: DatabaseWindowController, rows: Int) async throws {
        let grid = controller.results.grid
        func drawn() { controller.window.displayIfNeeded(); CATransaction.flush() }
        func summary(_ values: [Double]) -> String {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return "nothing measured" }
            return String(format: "median %.2f ms, p95 %.2f ms, max %.2f ms", sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))], sorted.last ?? 0)
        }
        if let cells = grid.geometryCellsForChecks {
            print("measure:   the sketches so far: \(Words.count(cells.batchCount)) batches, \(ByteCountFormatter.string(fromByteCount: Int64(cells.bytesRead), countStyle: .file)) of geometry read")
        }
        grid.scroll(toRow: 0)
        try await waitForRows(controller)
        // The first rows that have something to show.
        var cells: [GridCell] = []
        for row in 0..<60 where cells.count < 3 {
            try await wait("the sketch of row \(row)") { grid.cache?.text(row: row, column: 1) == .some(nil) || grid.geometryLabelForChecks(row: row, column: 1) != nil }
            if grid.geometryLabelForChecks(row: row, column: 1) != nil { cells.append(GridCell(row: row, column: 1)) }
        }
        guard cells.count == 3 else { throw Failure(description: "measure: no geometries in the first rows") }
        var began = Date()
        grid.toggleMap(at: cells[0])
        drawn()
        let opened = Date().timeIntervalSince(began) * 1000
        try await waitForMap(grid, row: cells[0].row)
        print(String(format: "measure:   showing a map under a row (%@ rows): %.1f ms until the row is as high and drawn", Words.count(rows), opened))
        for cell in cells.dropFirst() {
            grid.toggleMap(at: cell)
            try await waitForMap(grid, row: cell.row)
        }
        drawn()
        // Scrolling as a wheel does, over the rows with the three maps and on.
        var steps: [Double] = []
        for step in 1...300 {
            began = Date()
            grid.scrollForChecks(to: NSPoint(x: 0, y: CGFloat(step) * 40))
            drawn()
            steps.append(Date().timeIntervalSince(began) * 1000)
            await Task.yield()
        }
        print("measure:   wheel over three rows with maps and on, 300 steps of 40 points (scroll and draw): \(summary(steps))")
        // Back to them: the maps come into sight again.
        steps = []
        for step in (0..<300).reversed() {
            began = Date()
            grid.scrollForChecks(to: NSPoint(x: 0, y: CGFloat(step) * 40))
            drawn()
            steps.append(Date().timeIntervalSince(began) * 1000)
            await Task.yield()
        }
        print("measure:   and back up to them: \(summary(steps))")
        // A gesture on a map in a row: far out, where the world's outlines are the most to draw.
        guard let map = grid.mapForChecks(row: cells[0].row)?.mapView else { return }
        map.zoomToFit(nil)
        for _ in 0..<12 { map.zoomOut(nil) }
        drawn()
        let before = map.renderer.worldDrawings
        began = Date()
        map.setViewport(map.viewport.panned(byX: 3, y: 0))
        drawn()
        let full = Date().timeIntervalSince(began) * 1000
        steps = []
        for step in 1...60 {
            began = Date()
            map.gestureStepForChecks(panX: CGFloat(step % 7) + 2, zoom: step % 2 == 0 ? 1.03 : 0.98)
            drawn()
            steps.append(Date().timeIntervalSince(began) * 1000)
        }
        let during = map.renderer.worldDrawings - before - 1
        map.settleNow()
        began = Date()
        drawn()
        print(String(format: "measure:   a map in a row, zoomed out to the world: a full drawing %.1f ms; a step of a gesture: %@ (the world drawn from the file %d times in 60 steps); the drawing when it ends %.1f ms",
                     full, summary(steps), during, Date().timeIntervalSince(began) * 1000))
        for cell in cells { grid.toggleMap(at: cell) }
    }
}
