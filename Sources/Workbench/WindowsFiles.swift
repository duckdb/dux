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

    /// What the system says a path is; `nil` when nothing is there. Asked without opening anything, so it is
    /// answered also for a file that a program has opened for itself alone.
    static func attributes(_ path: String) -> DWORD? {
        let found = path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) { GetFileAttributesW($0) }
        return found == INVALID_FILE_ATTRIBUTES ? nil : found
    }

    static func isFolder(_ attributes: DWORD) -> Bool { attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 }

    /// A file with bytes in it: no folder, and no device.
    static func isPlainFile(_ path: String) -> Bool {
        guard let found = attributes(path) else { return false }
        return found & (DWORD(FILE_ATTRIBUTE_DIRECTORY) | DWORD(FILE_ATTRIBUTE_DEVICE)) == 0
    }
}
#endif
