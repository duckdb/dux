// A map the model shows when the question is about where things are (the `map` tool): the statement goes
// through the gate of run_query, the columns to draw from are the ones the call names or the ones the result
// has (a GEOMETRY column, a longitude and a latitude by their names), what cannot be drawn comes back in one
// sentence and is repaired or said, the map stands in the answer where the result is named, is kept with the
// conversation and comes back with it. On DuckDB itself, with the scripted assistant.
import Assistant
import DuckDBEngine
import Foundation
import Geometry
import Testing
@testable import Workbench

@MainActor
private func places(_ scratch: QAScratch, _ location: DatabaseLocation = .memory, persistent: Bool = false) async throws -> DatabaseWindowModel {
    let window = try await scratch.window(location, persistent: persistent)
    let session = try #require(window.selectedTab?.session)
    for statement in [
        "CREATE TABLE stations AS FROM (VALUES ('Amsterdam', 4.90, 52.37, 192000), ('Cologne', 6.96, 50.94, 118000), ('Basel', 7.59, 47.56, 64000), ('Milan', 9.19, 45.46, 187000), ('Nowhere', NULL, NULL, 5)) t(name, lon, lat, passengers)",
        "CREATE TABLE areas AS SELECT name, shape::GEOMETRY AS shape FROM (VALUES ('West', 'POLYGON((6 46, 8 46, 8 48, 6 48, 6 46))'), ('East', 'POLYGON((10 46, 12 46, 12 48, 10 48, 10 46))'), ('Route', 'LINESTRING(4.9 52.37, 9.19 45.46)')) t(name, shape)",
        "CREATE TABLE harbours AS FROM (VALUES ('Tokyo', 139.69, 35.68), ('Sydney', 151.21, -33.87), ('Rotterdam', 4.48, 51.92)) t(name, lon, lat)",
        "CREATE TABLE customers AS SELECT i AS customer_id, ['DE', 'NL', 'FR', 'US'][1 + i % 4] AS country FROM range(1, 201) t(i)",
    ] {
        if case .failed(let error) = await session.run(statement, onProgress: nil).status { Issue.record("\(error)") }
    }
    return window
}

@MainActor
private func asking(_ window: DatabaseWindowModel, _ script: MockScript) {
    let assistant = MockAssistant(library: MockModelLibrary(ready: ["slide-rule-12b"]), fallback: script)
    window.forEveryConversation { conversation in
        conversation.assistant = assistant
        conversation.knowledge = InMemoryKnowledgeSource()
        conversation.usesToolSession = true
        conversation.model = { MockModelLibrary.catalogue[1] }
        conversation.basePolicy.timeBudget = 600
    }
}

@MainActor
private func tools(_ window: DatabaseWindowModel, rowLimit: Int? = nil) throws -> AskTools {
    let instance = try #require(window.instance)
    var policy = AskPolicy.policy(from: .standard)
    policy.timeBudget = 600
    if let rowLimit { policy.rowLimit = rowLimit }
    return AskTools(instance: instance, session: try instance.newSession(), syntax: window.engine.syntax, policy: policy, knowledge: nil)
}

private func map(_ sql: String, _ columns: [String: String] = [:]) -> ToolCall {
    ToolCall(id: UUID().uuidString, name: ToolName.map, arguments: columns.merging(["sql": sql]) { _, sql in sql })
}

/// The result of a statement, to decide on and to draw from.
@MainActor
private func result(_ window: DatabaseWindowModel, _ sql: String) async throws -> any ResultHandle {
    let session = try #require(window.instance).newSession()
    guard case .result(let handle) = await session.run(sql, options: RunOptions(readOnly: true), onProgress: nil).status else { throw AskMaps.Failure.noRows }
    return handle
}

private let stations = "FROM stations\nSELECT name, lon, lat, passengers\nWHERE lon IS NOT NULL"

@Suite @MainActor struct AMapThatWasAskedFor {
    @Test func aQuestionAboutWhereEndsWithTheMapWhereTheAnswerNamesTheResult() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        asking(window, MockScript([DemoScripts.map(stations, ["lon": "lon", "lat": "lat", "label": "name", "size": "passengers"]), .say("The stations:\n\n{{result:$last}}\n\nMost are along the Rhine.")]))
        let ask = window.ask
        ask.ask("where are our stations?")
        await ask.waitUntilIdle()
        let turn = try #require(ask.turns.first)
        #expect(turn.state == .finished && turn.steps.count == 1)
        // The call is a query in the log, with the columns it named; the model read the rows and the map in one line.
        let step = turn.steps[0]
        #expect(step.kind == .query && step.title == "Drew a map" && step.sql == stations && !step.isError && step.resultID == "r1" && step.outcome == "4 rows", "\(step)")
        #expect(step.map == ["lon": "lon", "lat": "lat", "label": "name", "size": "passengers"], "\(step.map ?? [:])")
        #expect(step.seen?.hasPrefix("Result r1: 4 rows.\nname (VARCHAR) | lon (DECIMAL(3,2)) | lat (DECIMAL(4,2)) | passengers (INTEGER)") == true, "\(step.seen ?? "")")
        #expect(step.seen?.contains("Drawn as map r1: 4 points at lon, lat, named by name, sized by passengers. The person sees the map where your answer has {{result:r1}}.") == true, "\(step.seen ?? "")")
        #expect(step.jsonRecord["tool"] as? String == "map" && (step.jsonRecord["map"] as? [String: String])?["lon"] == "lon")
        // In the answer: prose, the map, prose. What it is drawn from is kept with the block.
        let kinds = turn.blocks.map { block -> String in if case .data(let data) = block { return data.style.rawValue } else { return "prose" } }
        #expect(kinds == ["prose", "map", "prose"])
        let block = try #require(turn.dataBlocks.first)
        #expect(block.map == AskMap(longitude: "lon", latitude: "lat", label: "name", size: "passengers", isShown: true))
        // The scene: a point a row, each with its name, the largest number the largest dot, all of one colour.
        let slot = try #require(ask.slot(for: block.id))
        let scene = try await AskMaps.scene(of: slot.base, map: try #require(block.map))
        #expect(scene.shapes.map(\.label) == ["Amsterdam", "Cologne", "Basel", "Milan"] && scene.shapes.map(\.row) == [0, 1, 2, 3])
        #expect(scene.shapes[0].geometry.kind == .point && scene.shapes[0].geometry.points == [GeoPoint(4.90, 52.37)])
        #expect(scene.shapes[0].radius == AskMaps.radii.upperBound && scene.shapes.allSatisfy { AskMaps.radii.contains($0.radius ?? 0) && $0.colorIndex == 0 })
        #expect((scene.shapes[2].radius ?? 99) < (scene.shapes[1].radius ?? 0))
        #expect(scene.placement.isWorld && scene.notes.isEmpty && scene.title == "Map: 4 points at lon, lat, named by name, sized by passengers")
        // What the model is shown of the turn afterwards names the tool and its columns.
        let replayed = try #require(turn.forHistory.steps.first)
        #expect(replayed.tool == ToolName.map && replayed.arguments == ["sql": stations, "lon": "lon", "lat": "lat", "label": "name", "size": "passengers"] && !replayed.isError)
        await window.close()
    }

    @Test func aGeometryColumnIsDrawnWithoutAWordAboutColumns() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        let tools = try tools(window)
        let drawn = await tools.call(map("FROM areas"))
        #expect(!drawn.isError && drawn.resultID == "r1")
        #expect(drawn.text.contains("Drawn as map r1: 2 polygons, 1 line of shape, named by name."), "\(drawn.text)")
        #expect(tools.map("r1") == AskMap(geometry: "shape", label: "name") && tools.mapProblem == nil)
        let rows = try #require(tools.rows("r1"))
        let scene = try await AskMaps.scene(of: rows.handle, map: try #require(tools.map("r1")))
        // Areas and lines have the colours of the palette in turn (no index of their own); their names are their rows'.
        #expect(scene.shapes.count == 3 && scene.shapes.allSatisfy { $0.colorIndex == nil && $0.radius == nil } && scene.shapes.map(\.label) == ["West", "East", "Route"])
        #expect(scene.outline["shapes"] as? Int == 3 && scene.outline["labels"] as? Int == 3 && scene.outline["world"] as? Bool == true)
        // The same from text that is WKT, and from WKB in a BLOB: no GEOMETRY type is needed.
        let text = await tools.call(map("SELECT name, shape::VARCHAR AS wkt FROM areas"))
        #expect(text.text.contains("Drawn as map r2: 2 polygons, 1 line of wkt, named by name."), "\(text.text)")
        let blob = await tools.call(map("SELECT ST_AsWKB(shape) AS wkb FROM areas"))
        #expect(blob.text.contains("Drawn as map r3: 2 polygons, 1 line of wkb."), "\(blob.text)")
        await window.close()
    }

    @Test func aColumnThatIsNotThereAndNumbersTheWrongWayRoundAreRepaired() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        asking(window, MockScript([DemoScripts.map(stations, ["lon": "longitude", "lat": "lat"]), .retry(ToolName.map, ["sql": "FROM harbours", "lon": "lat", "lat": "lon"]),
                                   .retry(ToolName.map, ["sql": "FROM harbours", "lon": "lon", "lat": "lat"]), .say("{{result:$last}}")]))
        let ask = window.ask
        ask.ask("where are our stations?")
        await ask.waitUntilIdle()
        let turn = try #require(ask.turns.first)
        #expect(turn.state == .finished && turn.steps.count == 3, "\(turn.steps.map { $0.seen ?? "" })")
        guard turn.steps.count == 3 else { return }
        let first = turn.steps[0], second = turn.steps[1], third = turn.steps[2]
        // One sentence, the columns there are, and what to do; nothing of a failed call is kept or shown.
        #expect(first.isError && first.resultID == nil, "\(first)")
        #expect(first.seen == "No map was drawn: the result has no column called longitude. The statement's columns are: name (VARCHAR), lon (DECIMAL(3,2)), lat (DECIMAL(4,2)), passengers (INTEGER). Call map again with the same sql and a column of the result.", "\(first.seen ?? "")")
        #expect(second.isError && second.resultID == nil, "\(second)")
        #expect(second.seen?.hasPrefix("No map was drawn: lat and lon look exchanged (a latitude is between -90 and 90).") == true && second.seen?.hasSuffix("Call map again with lon lon and lat lat.") == true, "\(second.seen ?? "")")
        #expect(!third.isError && third.isRepair && third.title == "Drew a map" && turn.logSteps.map(\.id) == [third.id])
        #expect(turn.dataBlocks.count == 1 && turn.dataBlocks.first?.style == .map && turn.dataBlocks.first?.map?.longitude == "lon")
        // No sentence about a map that was not drawn: there is one.
        #expect(!turn.answer.contains("No map was drawn"))
        await window.close()
    }

    @Test func aResultWithNothingToPlaceIsShownAsRowsAndTheAnswerSaysSoInOneSentence() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        let byCountry = "FROM customers\nSELECT country, count(*) AS customers\nGROUP BY ALL\nORDER BY country"
        asking(window, MockScript([DemoScripts.map(byCountry), .say("Our customers by country:\n\n{{result:$last}}")]))
        let ask = window.ask
        ask.ask("where are our customers?")
        await ask.waitUntilIdle()
        let turn = try #require(ask.turns.first)
        let step = try #require(turn.steps.first)
        // The statement worked: its rows are a result like any other, and the model is told why there is no map and what to do.
        #expect(turn.state == .finished && !step.isError && step.title == "Ran a query" && step.resultID == "r1" && step.outcome == "4 rows", "\(step)")
        #expect(step.seen?.contains("No map was drawn: the result has no GEOMETRY column and no longitude and latitude columns. The statement's columns are: country (VARCHAR), customers (BIGINT). A map needs a GEOMETRY column, or two number columns") == true, "\(step.seen ?? "")")
        let block = try #require(turn.dataBlocks.first)
        #expect(turn.dataBlocks.count == 1 && block.style == .table && block.map == nil)
        #expect(turn.answer.hasSuffix("{{result:r1}}\n\n(No map was drawn: the result has no GEOMETRY column and no longitude and latitude columns.)"), "\(turn.answer)")
        // Its "Map" switch is not offered; used all the same, it says the same sentence and draws nothing.
        let slot = try #require(ask.slot(for: block.id))
        #expect(!AskMaps.mayHaveMap(slot))
        #expect(await ask.showMap(true, for: block.id) == AskMaps.Failure.nothingToPlace.sentence)
        #expect(ask.turns.first?.dataBlocks.first?.map == nil)

        // A model that says so itself is not said twice.
        asking(window, MockScript([DemoScripts.map(byCountry), .say("There is no map to show: the table has countries, not positions.\n\n{{result:$last}}")]))
        let second = window.newConversation()
        second.ask("where are our customers?")
        await second.waitUntilIdle()
        #expect(second.turns.first?.answer.contains("No map was drawn") == false, "\(second.turns.first?.answer ?? "")")
        await window.close()
    }

    @Test func whatCannotBeDrawnIsSaidInOneSentenceEach() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        let tools = try tools(window)
        func said(_ call: ToolCall) async -> (text: String, isError: Bool, problem: String?) {
            let result = await tools.call(call)
            return (result.text, result.isError, tools.mapProblem)
        }
        // No rows.
        var out = await said(map("FROM stations WHERE name = 'Paris'"))
        #expect(!out.isError && out.problem == "No map was drawn: the statement returned no rows.", "\(out)")
        // Numbers that are not degrees (metres of a grid): the rows stay, the sentence says what a longitude is.
        out = await said(map("SELECT 121000 AS x, 487000 AS y"))
        #expect(!out.isError && out.problem == "No map was drawn: the values of x and y are not longitude and latitude (between -180 and 180, and between -90 and 90).", "\(out)")
        #expect(out.text.contains("If the numbers are in another unit or coordinate system, say so in one sentence and show the rows instead."), "\(out.text)")
        // One of the two.
        out = await said(map("SELECT name, lat FROM stations"))
        #expect(!out.isError && out.problem == "No map was drawn: the result has a latitude (lat) and no longitude column to go with it.", "\(out)")
        // Positions that are all missing.
        out = await said(map("SELECT name, lon, lat FROM stations WHERE lon IS NULL"))
        #expect(!out.isError && out.problem == "No map was drawn: none of the 1 row has a position that can be drawn.", "\(out)")
        // A column that was named and is something else.
        out = await said(map("FROM stations", ["geometry": "name"]))
        #expect(out.isError && out.problem == "No map was drawn: the column name does not hold geometries.", "\(out)")
        out = await said(map("FROM stations", ["size": "name"]))
        #expect(out.isError && out.problem == "No map was drawn: the column name does not hold numbers.", "\(out)")
        // Geometries of two coordinate systems in one column (their numbers in the values themselves).
        let mixed = "SELECT * FROM (VALUES (from_hex('0101000020E610000000000000000014400000000000004A40')), (from_hex('0101000020407100000000000000A0FD400000000080B91D41'))) t(shape)"
        out = await said(map(mixed))
        #expect(!out.isError && out.problem == "No map was drawn: the geometries are in different coordinate systems (SRID 4326, 28992).", "\(out)")
        // A statement that fails is DuckDB's error and no sentence about a map; one that works after it clears what was said.
        out = await said(map("FROM nowhere"))
        #expect(out.isError && out.problem == nil, "\(out)")
        out = await said(map(stations))
        #expect(!out.isError && out.problem == nil && out.text.contains("Drawn as map"), "\(out)")
        await window.close()
    }

    @Test func rowsWithoutAPositionAndRowsBeyondTheLimitAreSaidUnderTheMap() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        // One row of five has no position.
        var tools = try tools(window)
        let few = try WorkbenchTests.tools(window, rowLimit: 50)
        var drawn = await tools.call(map("FROM stations"))
        #expect(drawn.text.contains("Drawn as map r1: 4 points at lon, lat, named by name. 1 row has no position that can be drawn. The person sees the map"), "\(drawn.text)")
        // More rows than the result holds: the first are drawn, and the model and the person are told.
        tools = few
        drawn = await tools.call(map("SELECT i AS id, (i % 300) / 10.0 AS lon, 40 + (i % 100) / 10.0 AS lat FROM range(200) t(i)"))
        #expect(!drawn.isError && drawn.text.contains("Drawn as map r1: 50 points at lon, lat. Only the first 50 rows are on the map: the statement returns more."), "\(drawn.text)")
        let rows = try #require(tools.rows("r1"))
        let scene = try await AskMaps.scene(of: rows.handle, map: try #require(tools.map("r1")), isCut: true)
        #expect(scene.shapes.count == 50 && scene.notes == ["Only the first 50 rows are on the map: the statement returns more."] && (scene.outline["notes"] as? [String])?.count == 1)
        // A statement that limits itself is whole.
        drawn = await tools.call(map("SELECT i AS id, i / 10.0 AS lon, 45.0 AS lat FROM range(200) t(i) LIMIT 50"))
        #expect(drawn.text.contains("Drawn as map r2: 50 points at lon, lat. The person sees"), "\(drawn.text)")
        // Never more shapes than a map is drawn from.
        let many = try await result(window, "SELECT (i % 3000) / 10.0 - 150 AS lon, (i % 1000) / 10.0 - 50 AS lat FROM range(\(AskMaps.maxRows + 10)) t(i)")
        defer { many.dispose() }
        let most = try await AskMaps.scene(of: many, map: try await AskMaps.plan(for: many))
        #expect(most.shapes.count == AskMaps.maxRows && most.notes == ["Only the first 5,000 rows are on the map: the statement returns more."], "\(most.notes)")
        await window.close()
    }

    @Test func aMapTheAnswerDoesNotNameStandsUnderItAndAMarkerCanAskForOne() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        asking(window, MockScript([DemoScripts.map(stations), .say("The stations are along the Rhine and south of the Alps.")]))
        let ask = window.ask
        ask.ask("where are our stations?")
        await ask.waitUntilIdle()
        let turn = try #require(ask.turns.first)
        #expect(turn.answer.hasSuffix("south of the Alps.\n\n{{result:r1}}") && turn.dataBlocks.map(\.style) == [.map], "\(turn.answer)")
        // A result of run_query the answer names as a map: drawn when it can be, its rows when not.
        asking(window, MockScript([.call(ToolName.runQuery, ["sql": "FROM areas"]), .call(ToolName.runQuery, ["sql": "SELECT 1 AS one"]), .say("{{result:$1|map}}\n\n{{result:$2|map}}")]))
        let second = window.newConversation()
        second.ask("show the areas")
        await second.waitUntilIdle()
        let blocks = try #require(second.turns.first?.dataBlocks)
        #expect(blocks.map(\.style) == [.map, .table] && blocks.first?.map == AskMap(geometry: "shape", label: "name") && blocks.last?.map == nil, "\(blocks)")
        await window.close()
    }

    @Test func theSwitchOfAResultDrawsItsMapAndTheMapComesBackWithItsConversation() async throws {
        let scratch = try QAScratch()
        let file = scratch.file("places.duckdb")
        var window = try await places(scratch, .file(file), persistent: true)
        asking(window, MockScript([.call(ToolName.runQuery, ["sql": stations]), .say("{{result:$last}}")]))
        let first = window.ask
        first.ask("list the stations")
        await first.waitUntilIdle()
        // A result of run_query with a longitude and a latitude: the switch is offered, and draws the map above the rows.
        let listed = try #require(first.turns.first?.dataBlocks.first)
        let listedSlot = try #require(first.slot(for: listed.id))
        #expect(listed.style == .table && listed.map == nil && AskMaps.mayHaveMap(listedSlot))
        #expect(await first.showMap(true, for: listed.id) == nil)
        #expect(first.turns.first?.dataBlocks.first?.map == AskMap(longitude: "lon", latitude: "lat", label: "name", isShown: true))
        // A second conversation with a map that was asked for; the person looks at its rows instead.
        asking(window, MockScript([DemoScripts.map("FROM areas"), .say("{{result:$last}}")]))
        let second = window.newConversation()
        second.ask("where do we deliver?")
        await second.waitUntilIdle()
        let asked = try #require(second.turns.first?.dataBlocks.first)
        #expect(asked.style == .map && asked.map?.isShown == true && asked.keptID != nil)
        await second.showMap(false, for: asked.id)
        #expect(second.turns.first?.dataBlocks.first?.map == AskMap(geometry: "shape", label: "name", isShown: false))
        window.saveNow()
        await window.close()

        // After a quit both are back: the table with its map shown, the map with its rows shown, and each can be drawn from the rows that were kept.
        window = try await scratch.window(.file(file), persistent: true)
        #expect(window.conversations.count == 2)
        let table = try #require(window.conversations[0].turns.first?.dataBlocks.first)
        #expect(table.style == .table && table.map == AskMap(longitude: "lon", latitude: "lat", label: "name", isShown: true))
        let back = try #require(window.conversations[1].turns.first?.dataBlocks.first)
        #expect(back.style == .map && back.map == AskMap(geometry: "shape", label: "name", isShown: false))
        let slot = try #require(window.conversations[1].slot(for: back.id))
        let scene = try await AskMaps.scene(of: slot.base, map: try #require(back.map))
        #expect(AskMaps.line(id: back.id, scene: scene) == "map \(back.id): 2 polygons, 1 line of shape, named by name")
        let step = try #require(window.conversations[1].turns.first?.steps.first)
        #expect(step.title == "Drew a map" && step.map == [:])
        await window.close()
    }

    /// For a window that is not the Mac's (AskOutline): the block says that it is a map, what it is drawn from, and where its rows are.
    @Test func asValuesTheMapStandsForItsRowsAndSaysWhatItIsDrawnFrom() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        asking(window, MockScript([DemoScripts.map(stations, ["label": "name"]), .say("{{result:$last}}")]))
        let ask = window.ask
        ask.ask("Where are our stations?")
        await ask.waitUntilIdle()
        func data() -> [String: Any]? {
            let outline = AskOutline.conversation(ask, chips: AskChipDetails(), appName: "dux") { slot in ["rowCount": slot.current.rowCount] }
            let turn = (outline["turns"] as? [[String: Any]])?.first
            return (turn?["blocks"] as? [[String: Any]])?.first { $0["kind"] as? String == "data" }
        }
        var block = try #require(data())
        #expect(block["style"] as? String == "map" && block["map"] as? Bool == true && block["mapOffered"] as? Bool == true && block["grid"] as? Bool == false && block["chartOffered"] as? Bool == false, "\(block)")
        #expect(block["mapColumns"] as? [String: String] == ["lon": "lon", "lat": "lat", "label": "name"] && (block["result"] as? [String: Any])?["target"] as? String == "ask:r1", "\(block)")
        // Its switch off: the rows, and the switch is still there.
        await ask.showMap(false, for: "r1")
        block = try #require(data())
        #expect(block["map"] as? Bool == false && block["mapOffered"] as? Bool == true && block["grid"] as? Bool == true && block["mapColumns"] == nil, "\(block)")
        await window.close()
    }

    @Test func aStateFromBeforeTheToolLoadsAsItWas() throws {
        let old = #"{"id":"r1","sql":"FROM t","rowCount":3,"columnNames":["a"],"isComplete":true,"style":"table"}"#
        let block = try JSONDecoder().decode(AskDataBlock.self, from: Data(old.utf8))
        #expect(block.map == nil && block.style == .table)
        let kept = try JSONDecoder().decode(AskMap.self, from: JSONEncoder().encode(AskMap(geometry: "geom", label: "name", isShown: false)))
        #expect(kept == AskMap(geometry: "geom", label: "name", isShown: false))
        #expect(AnswerMarkup.ResultStyle(rawValue: "map") == .map)
    }
}

@Suite @MainActor struct TheColumnsAMapIsDrawnFrom {
    @Test func aLongitudeAndALatitudeAreFoundByTheirNames() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        func found(_ select: String) async throws -> [String?] {
            let handle = try await result(window, "SELECT " + select)
            defer { handle.dispose() }
            let pair = AskMaps.positionColumns(in: handle.columns)
            return [pair.longitude.map { handle.columns[$0].name }, pair.latitude.map { handle.columns[$0].name }]
        }
        do { let got = try await found("1 AS id, 2.0 AS lat, 3.0 AS lon"); #expect(got == ["lon", "lat"], "\(got)") }
        do { let got = try await found("2.0 AS Latitude, 3.0 AS Longitude"); #expect(got == ["Longitude", "Latitude"], "\(got)") }
        do { let got = try await found("2.0 AS lat, 3.0 AS lng"); #expect(got == ["lng", "lat"], "\(got)") }
        do { let got = try await found("2.0 AS lat, 3.0 AS long"); #expect(got == ["long", "lat"], "\(got)") }
        do { let got = try await found("2.0 AS y, 3.0 AS x"); #expect(got == ["x", "y"], "\(got)") }
        // As a word of a longer name; of two pairs the one whose other words agree.
        do { let got = try await found("1.0 AS dropoff_lat, 2.0 AS pickup_lon, 3.0 AS pickup_lat, 4.0 AS dropoff_lon"); #expect(got == ["pickup_lon", "pickup_lat"], "\(got)") }
        do { let got = try await found("1.0 AS \"Start Latitude\", 2.0 AS \"Start Longitude\""); #expect(got == ["Start Longitude", "Start Latitude"], "\(got)") }
        do { let got = try await found("1.0 AS stationlatitude, 2.0 AS stationlongitude"); #expect(got == ["stationlongitude", "stationlatitude"], "\(got)") }
        // Not: text of such a name, a long thing without a latitude, a name that only contains the letters.
        do { let got = try await found("'a' AS lon, 'b' AS lat"); #expect(got == [nil, nil], "\(got)") }
        do { let got = try await found("1.0 AS long, 2.0 AS wide"); #expect(got == [nil, nil], "\(got)") }
        do { let got = try await found("1.0 AS salon, 2.0 AS plate, 3.0 AS flat"); #expect(got == [nil, nil], "\(got)") }
        do { let got = try await found("1.0 AS lon, 2.0 AS amount"); #expect(got == ["lon", nil], "\(got)") }
        await window.close()
    }

    @Test func whatTheCallNamesComesFirstAndTheRestIsWhatTheResultHas() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        func plan(_ sql: String, _ request: AskMaps.Request = AskMaps.Request()) async throws -> AskMap {
            let handle = try await result(window, sql)
            defer { handle.dispose() }
            return try await AskMaps.plan(for: handle, request: request)
        }
        // A GEOMETRY column before numbers; numbers when the call names them.
        let both = "SELECT name, shape, 5.0 AS lon, 50.0 AS lat FROM areas"
        do { let got = try await plan(both); #expect(got == AskMap(geometry: "shape", label: "name"), "\(got)") }
        do { let got = try await plan(both, AskMaps.Request(longitude: "LON", latitude: "lat")); #expect(got == AskMap(longitude: "lon", latitude: "lat", label: "name"), "\(got)") }
        // One of the two named: the other by its name. Names are taken without regard to case and quotes.
        do { let got = try await plan("SELECT 5.0 AS east, 50.0 AS lat", AskMaps.Request(longitude: "\"East\"")); #expect(got == AskMap(longitude: "east", latitude: "lat"), "\(got)") }
        // The name of a row: the column the call names, else a text column that is called a name.
        do { let got = try await plan("SELECT 'a' AS code, 'b' AS station_name, 5.0 AS lon, 50.0 AS lat"); #expect(got == AskMap(longitude: "lon", latitude: "lat", label: "station_name"), "\(got)") }
        do { let got = try await plan("SELECT 'a' AS code, 'b' AS station_name, 5.0 AS lon, 50.0 AS lat", AskMaps.Request(label: "code")); #expect(got == AskMap(longitude: "lon", latitude: "lat", label: "code"), "\(got)") }
        do { let got = try await plan("SELECT 'a' AS code, 5.0 AS lon, 50.0 AS lat"); #expect(got == AskMap(longitude: "lon", latitude: "lat"), "\(got)") }
        // The arguments of the tool by the names a model uses for them.
        #expect(AskMaps.Request(arguments: ["sql": "FROM t", "longitude": "a", "latitude": "b", "name": "c", "size": "d"]) == AskMaps.Request(longitude: "a", latitude: "b", label: "c", size: "d"))
        #expect(AskMaps.Request(arguments: ["lng": "a", "lat": "b", "geom": " "]) == AskMaps.Request(longitude: "a", latitude: "b"))
        #expect(AskMaps.Request(arguments: ["sql": "FROM t"]).isEmpty)
        await #expect(throws: AskMaps.Failure.noSuchColumn("nope")) { _ = try await plan(both, AskMaps.Request(label: "nope")) }
        await #expect(throws: AskMaps.Failure.nothingToPlace) { _ = try await plan("SELECT 1 AS one, 'x' AS word") }
        await window.close()
    }

    @Test func theSizeOfADotGrowsWithItsNumber() {
        let radii = AskMaps.radii(for: [0, 25, 100, nil])
        #expect(radii[0] == 3 && radii[1] == 7.5 && radii[2] == 12 && radii[3] == nil)
        // All the same: no sizes. Negative numbers: from the smallest.
        #expect(AskMaps.radii(for: [5, 5, 5]) == [nil, nil, nil])
        #expect(AskMaps.radii(for: [-10, 90]) == [3, 12])
        #expect(AskMaps.position(4.9, 52.37) != nil && AskMaps.position(52.37, 104.9) == nil && AskMaps.position(181, 0) == nil && AskMaps.position(.nan, 0) == nil)
    }

    @Test func anAnswerThatSaysThereIsNoMapIsHeard() {
        #expect(AskMaps.saysThereIsNoMap("I could not draw a map: the table has no positions."))
        #expect(AskMaps.saysThereIsNoMap("Here are the rows.\nNo map is possible without coordinates."))
        #expect(!AskMaps.saysThereIsNoMap("Here is the map. The stations are not far apart"))
        #expect(!AskMaps.saysThereIsNoMap("Our customers by country:"))
    }
}

@Suite @MainActor struct WhatTheModelCanLookUpAboutMaps {
    @Test func theAppsOwnPassagesAreFoundAndRead() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        let tools = try tools(window)
        let found = await tools.call(ToolCall(id: "a", name: ToolName.searchDocumentation, arguments: ["query": "show points on a map from longitude latitude"]))
        #expect(!found.isError && found.text.contains("dux/maps"), "\(found.text)")
        let geometry = await tools.call(ToolCall(id: "b", name: ToolName.searchDocumentation, arguments: ["query": "ST_Point spatial extension geometry"]))
        #expect(geometry.text.contains("dux/geometry"), "\(geometry.text)")
        let read = await tools.call(ToolCall(id: "c", name: ToolName.readDocumentation, arguments: ["id": "dux/geometry"]))
        #expect(!read.isError && read.text.contains("INSTALL AND LOAD spatial") && read.text.contains("::GEOMETRY"), "\(read.text)")
        // A question about something else finds nothing of the app's own.
        #expect(AskNotes.search("rows where a point in time is in a range").isEmpty)
        #expect(AskNotes.search("window functions over a partition").isEmpty)
        // Where maps are not drawn the tool is not offered and its passages are not found.
        tools.drawsMaps = false
        #expect(!tools.tools.contains { $0.name == ToolName.map })
        let none = await tools.call(ToolCall(id: "d", name: ToolName.searchDocumentation, arguments: ["query": "show points on a map"]))
        #expect(!none.text.contains("dux/maps"), "\(none.text)")
        await window.close()
    }

    /// What the cheat-sheet and the app's passage say about geometries, held to DuckDB as the app runs it: the
    /// statements they show work without an extension, the functions they call built in are there, and the ones
    /// they send to the spatial extension are not.
    @Test func whatTheModelIsToldAboutGeometryHoldsInDuckDB() async throws {
        let scratch = try QAScratch()
        let window = try await places(scratch)
        let session = try #require(window.instance).newSession()
        func first(_ sql: String) async throws -> [String?] {
            let outcome = await session.run(sql, onProgress: nil)
            guard case .result(let handle) = outcome.status else {
                if case .failed(let error) = outcome.status { throw error }
                return []
            }
            defer { handle.dispose() }
            let page = try await handle.page(offset: 0, count: 1)
            return page.rowCount > 0 ? (0..<handle.columns.count).map { page.text(row: 0, column: $0) } : []
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sheet = try String(contentsOf: root.appendingPathComponent("Resources/Assistant/duckdb-cheatsheet.md"), encoding: .utf8)
        let section = try #require(sheet.components(separatedBy: "\n## ").first { $0.hasPrefix("Geometry") })
        let passage = try #require(AskNotes.read("dux/geometry")).text
        // The functions: in each text, the lines that send to the spatial extension, and the others.
        func functions(_ text: String) -> Set<String> {
            var names: Set<String> = []
            for word in text.components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_")).inverted) where word.hasPrefix("ST_") { names.insert(word.lowercased()) }
            return names
        }
        var builtIn: Set<String> = [], extension_: Set<String> = []
        for text in [section, passage] {
            for line in text.components(separatedBy: "\n") {
                if line.contains("spatial extension") { extension_.formUnion(functions(line)) } else { builtIn.formUnion(functions(line)) }
            }
        }
        #expect(builtIn.isSuperset(of: ["st_astext", "st_asgeojson", "st_aswkb", "st_geomfromgeojson", "st_geomfromwkb", "st_crs"]), "\(builtIn)")
        #expect(extension_.isSuperset(of: ["st_point", "st_geomfromtext", "st_x", "st_y", "st_distance", "st_area", "st_centroid", "st_intersects", "st_contains", "st_makeline", "st_read"]), "\(extension_)")
        for name in builtIn.union(extension_).sorted() {
            let count = try await first("SELECT count(*) FROM duckdb_functions() WHERE function_name = '\(name)'").first ?? nil
            #expect((count != "0") == builtIn.contains(name), "\(name) is \(count == "0" ? "not " : "")a function of DuckDB without an extension")
        }
        // The statements, as the texts show them.
        for shown in ["'POINT (4.9 52.37)'::GEOMETRY", "('POINT (' || lon || ' ' || lat || ')')::GEOMETRY", "('LINESTRING (' || string_agg(lon || ' ' || lat, ', ' ORDER BY seq) || ')')::GEOMETRY"] {
            #expect(section.contains(shown) && passage.contains(shown), "\(shown)")
        }
        #expect(try await first("SELECT typeof('POINT (4.9 52.37)'::GEOMETRY), 'LINESTRING (4.9 52.37, 13.4 52.52)'::GEOMETRY::VARCHAR, 'POLYGON ((0 0, 1 0, 1 1, 0 0))'::GEOMETRY::VARCHAR, TRY_CAST('nonsense' AS GEOMETRY) IS NULL")
            == ["GEOMETRY", "LINESTRING (4.9 52.37, 13.4 52.52)", "POLYGON ((0 0, 1 0, 1 1, 0 0))", "true"])
        #expect(try await first("SELECT ST_AsText(('POINT (' || lon || ' ' || lat || ')')::GEOMETRY) FROM stations WHERE name = 'Amsterdam'") == ["POINT (4.9 52.37)"])
        #expect(try await first("SELECT (('LINESTRING (' || string_agg(lon || ' ' || lat, ', ' ORDER BY seq) || ')')::GEOMETRY)::VARCHAR FROM (SELECT lon, lat, row_number() OVER () AS seq FROM stations WHERE name IN ('Amsterdam', 'Cologne'))")
            == ["LINESTRING (4.9 52.37, 6.96 50.94)"])
        #expect(try await first("SELECT ST_GeomFromGeoJSON(ST_AsGeoJSON('POINT (1 2)'::GEOMETRY))::VARCHAR, ST_GeomFromWKB(ST_AsWKB('POINT (1 2)'::GEOMETRY))::VARCHAR, "
            + "'POINT (1 2)'::GEOMETRY && 'POLYGON ((0 0, 3 0, 3 3, 0 0))'::GEOMETRY, ST_CRS('POINT (1 2)'::GEOMETRY('OGC:CRS84'))") == ["POINT (1 2)", "POINT (1 2)", "true", "OGC:CRS84"])
        // A GEOMETRY column comes back from a Parquet file as one.
        let file = scratch.file("areas.parquet").path
        _ = try await first("COPY (SELECT name, shape FROM areas) TO '\(file)' (FORMAT parquet)")
        let back = try await first("SELECT typeof(shape), shape::VARCHAR FROM '\(file)' WHERE name = 'Route'")
        #expect(back.first??.hasPrefix("GEOMETRY") == true && back.last == "LINESTRING (4.9 52.37, 9.19 45.46)", "\(back)")
        await window.close()
    }
}
