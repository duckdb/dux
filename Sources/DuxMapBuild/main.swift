// `dux-map-build`: makes the app's map file, world.duxmap, from Natural Earth's shapefiles.
// The builds run it (scripts/build-map-data.sh on a Mac, scripts/build-windows.ps1 on Windows);
// it is in no product of the app. Foundation only, one of the portable targets.
//
//   dux-map-build <folder> <out.duxmap> [--info <text>] [--report]
//
// <folder> holds the seven archives of ThirdParty/natural-earth/NOTICE.md, each unpacked into a
// folder of its own name (<folder>/ne_10m_lakes/ne_10m_lakes.shp, .dbf). --info is the line
// the file carries about itself; --report prints what other choices of content would weigh.
// The same input gives the same file on a Mac and on Windows (Tests/MapBuildTests holds a small one to that).
import Foundation
import MapBuild

do {
    try BuildMap.run(Array(CommandLine.arguments.dropFirst()), program: "dux-map-build")
} catch let usage as BuildMapUsage {
    FileHandle.standardError.write(Data((usage.description + "\n").utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("dux-map-build: \(error)\n".utf8))
    exit(1)
}
