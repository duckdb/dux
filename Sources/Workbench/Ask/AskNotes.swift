// What the model can look up that is the app's own and not DuckDB's documentation: how a result gets onto the
// map of the world, and how GEOMETRY values come about in the DuckDB the app runs. The passages are found by
// `search_documentation` before the pack's (a question about maps or places gets them first) and read by
// `read_documentation` under their ids, like any passage.
//
// What they say about DuckDB is held to DuckDB itself: a test runs the statements they show and looks up every
// function they name, without the spatial extension (Tests/WorkbenchTests/AskMapTests.swift).
import Assistant
import Foundation

public enum AskNotes {
    /// A question with one of these words is about where things are.
    static let words: Set<String> = ["map", "maps", "geometry", "geometries", "geography", "geographic", "longitude", "latitude", "lon", "lat", "lng",
                                     "coordinate", "coordinates", "route", "routes", "polygon", "polygons", "linestring", "spatial",
                                     "wkt", "wkb", "geojson", "st_point", "st_geomfromtext", "places", "location", "locations"]

    public static let passages: [DocPassage] = [
        DocPassage(id: "dux/maps", title: "Maps in dux", section: "Showing rows on a map", text: """
            The map tool runs one read-only statement like run_query and shows its rows on a map of the world in the answer. Use it when the question is about where things are: places, stations, customers by city, a route, areas, "on a map".
            The statement returns one row for each place. A place is either a GEOMETRY column (points, lines, polygons) or two number columns with the longitude and the latitude in degrees; no extension is needed for either.
            Arguments beside sql, all optional: lon and lat name the two number columns (left out, columns called lon, lng, long or longitude and lat or latitude are found, also pickup_lon with pickup_lat, and x with y); geometry names the GEOMETRY column when there are several; label names a text column whose values are written beside the places; size names a number column, larger dots for larger values.
            Example: sql SELECT name, lon, lat, visitors FROM stations, lon lon, lat lat, label name, size visitors.
            Longitude is between -180 and 180 and latitude between -90 and 90; when the two are exchanged the tool says so. Rows without a position are left out and counted. The map is drawn from the first rows of a long result and says so: filter or aggregate in SQL to show fewer. Coordinates that are not degrees (metres of a projected system) are shown without the world behind them.
            Cite the result as usual, {{result:r2}}: the map stands there, and the rows are behind its Map switch.
            """, topic: "app"),
        DocPassage(id: "dux/geometry", title: "Geometry in DuckDB 2.0", section: "Making GEOMETRY values, with and without the spatial extension", text: """
            GEOMETRY is a built-in type of DuckDB 2.0. Without any extension:
            - A WKT text casts to it: 'POINT (4.9 52.37)'::GEOMETRY, 'LINESTRING (4.9 52.37, 13.4 52.52)'::GEOMETRY, 'POLYGON ((0 0, 1 0, 1 1, 0 0))'::GEOMETRY. x is the longitude, y the latitude. TRY_CAST gives NULL for a text that is no geometry.
            - A point from two number columns: ('POINT (' || lon || ' ' || lat || ')')::GEOMETRY.
            - A route from points in order: ('LINESTRING (' || string_agg(lon || ' ' || lat, ', ' ORDER BY seq) || ')')::GEOMETRY.
            - ST_GeomFromGeoJSON(json) and ST_GeomFromWKB(blob) read GeoJSON and WKB; ST_AsText(g), ST_AsGeoJSON(g) and ST_AsWKB(g) write them; g::VARCHAR is the WKT.
            - a && b says whether the boxes around two geometries overlap. ST_CRS(g) gives the coordinate system; the type can carry one: GEOMETRY('OGC:CRS84').
            - A GEOMETRY column that was written to a Parquet file is a GEOMETRY column when the file is read.
            Everything else needs the spatial extension: ST_Point, ST_GeomFromText, ST_X and ST_Y, ST_Distance, ST_Area, ST_Centroid, ST_Intersects, ST_Contains, ST_MakeLine, and ST_Read for shapefiles and GeoJSON files. It is installed and loaded with INSTALL AND LOAD spatial; which changes something: propose it and let the person run it.
            To show places on a map none of this is needed: two number columns with longitude and latitude are enough.
            """, topic: "app"),
    ]

    /// The app's passages that fit a search, best first: those that share a word of their heading with it, when
    /// the search is about where things are.
    public static func search(_ query: String, limit: Int = 2) -> [DocPassage] {
        let asked = Set(InMemoryKnowledgeSource.words(query))
        guard !asked.isDisjoint(with: words), limit > 0 else { return [] }
        let scored = passages.enumerated().map { index, passage -> (score: Int, index: Int, passage: DocPassage) in
            let heading = Set(InMemoryKnowledgeSource.words(passage.heading + " " + passage.id)), body = Set(InMemoryKnowledgeSource.words(passage.text))
            return (asked.reduce(0) { $0 + (heading.contains($1) ? 3 : 0) + (body.contains($1) ? 1 : 0) }, index, passage)
        }
        return scored.filter { $0.score > 0 }.sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }.prefix(limit).map(\.passage)
    }

    public static func read(_ id: String) -> DocPassage? { passages.first { $0.id == id } }
}
