// What Workbench asks of Windows itself. In a file of its own: Windows' headers (WinSDK) have
// a UUID of their own, which a file that also uses Foundation's cannot tell apart.
#if os(Windows)
import Foundation
import WinSDK

enum WindowsFiles {
    /// The file takes the other name in one step, in place of what had it.
    /// (1: MOVEFILE_REPLACE_EXISTING. 8: MOVEFILE_WRITE_THROUGH, the move is on the disk when this returns.)
    static func move(_ file: String, replacing name: String) -> Bool {
        file.withCString(encodedAs: UTF16.self) { from in
            name.withCString(encodedAs: UTF16.self) { to in MoveFileExW(from, to, DWORD(1 | 8)) }
        }
    }
}
#endif
