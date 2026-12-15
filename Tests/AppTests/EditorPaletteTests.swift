// The editor's colours for a window that is not the Mac's (`EditorPalette` in Workbench) are the Mac app's own
// (`DuckDBColors`, which the Mac editor's theme reads): one palette in two places, held together here.
import Testing
import LauncherCore
import Workbench

@Suite struct EditorPalettes {
    @Test func theOtherWindowsHaveTheMacsColours() {
        for dark in [false, true] {
            let ours = DuckDBColors.scheme(dark: dark), theirs = EditorPalette.palette(dark: dark)
            #expect(theirs.background == ours.background)
            #expect(theirs.foreground == ours.foreground)
            #expect(theirs.comment == ours.comment)
            #expect(theirs.keyword == ours.keyword)
            #expect(theirs.string == ours.string)
            #expect(theirs.number == ours.number)
            #expect(theirs.function == ours.function)
            #expect(theirs.error == ours.error)
        }
        #expect(EditorPalette.hex(0x005FFF) == "#005FFF")
    }
}
