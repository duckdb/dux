// What the engine asks the system about processes and files where Windows answers
// differently. In a file of its own: Windows' headers (WinSDK) have a UUID of their own, which
// a file that also uses Foundation's cannot tell apart.
import Foundation
#if os(Windows)
import WinSDK
#endif

/// Whether the process with this number is gone (and not merely one that may not be asked about).
func processIsGone(_ pid: Int32) -> Bool {
    #if os(Windows)
    // (0x1000: PROCESS_QUERY_LIMITED_INFORMATION. 87: ERROR_INVALID_PARAMETER, which is what
    // Windows says for a number no process has. 259: STILL_ACTIVE.)
    guard let handle = OpenProcess(DWORD(0x1000), false, DWORD(pid)) else { return GetLastError() == DWORD(87) }
    defer { CloseHandle(handle) }
    var code: DWORD = 0
    return GetExitCodeProcess(handle, &code) && code != DWORD(259)
    #else
    return kill(pid, 0) != 0 && errno == ESRCH
    #endif
}

/// A file's existence, size and date. Foundation's answers on a Mac and on Linux. On Windows the
/// directory is asked (`GetFileAttributesExW`), for two reasons that are one: DuckDB has its
/// database file to itself there while it is open. Foundation opens a file to ask about it; it
/// is refused for an open database and takes that for "not there"; and while it has a file open
/// to ask about it, DuckDB in turn cannot open that file (a window that opened its database at
/// the moment the kept results were swept was told the file was in use, by this very process).
/// Asking the directory opens nothing. A link is still Foundation's to follow.
enum FileFacts {
    static func exists(_ path: String) -> Bool {
        #if os(Windows)
        if let entry = entry(path), !entry.isLink { return true }
        #endif
        return FileManager.default.fileExists(atPath: path)
    }

    /// The size in bytes and when it was last written, as `attributesOfItem(atPath:)` has them
    /// under `.size` and `.modificationDate`; nil when the file cannot be asked about.
    static func attributes(_ path: String) -> (size: Int?, modified: Date?)? {
        #if os(Windows)
        if let entry = entry(path), !entry.isLink { return (entry.size, entry.modified) }
        #endif
        if let attributes = try? FileManager.default.attributesOfItem(atPath: path) { return (attributes[.size] as? Int, attributes[.modificationDate] as? Date) }
        return nil
    }
    static func size(_ path: String) -> Int? { attributes(path)?.size }
    static func modified(_ path: String) -> Date? { attributes(path)?.modified }

    #if os(Windows)
    /// Whether a program has the file open for writing. Asked by opening it for reading while refusing to share
    /// it with a writer: Windows turns that down (32: ERROR_SHARING_VIOLATION) when there is one. A program that
    /// only reads the file (a virus scanner, the search index) is not in the way.
    /// (0x80000000: GENERIC_READ. 1 | 4: FILE_SHARE_READ, FILE_SHARE_DELETE. 3: OPEN_EXISTING.)
    static func isOpenForWriting(_ path: String) -> Bool {
        let handle = path.withCString(encodedAs: UTF16.self) { CreateFileW($0, DWORD(0x8000_0000), DWORD(1 | 4), nil, DWORD(3), 0, nil) }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return GetLastError() == DWORD(32) }
        CloseHandle(handle)
        return false
    }

    /// Which file this is on its volume: the volume's number and the file's on it. Opened to be asked about and
    /// nothing else, which Windows allows also for a file that a program has to itself.
    /// (1 | 2 | 4: shared with everyone. 3: OPEN_EXISTING. 0x02000000: FILE_FLAG_BACKUP_SEMANTICS, without which a folder is not opened.)
    static func identity(_ path: String) -> String? {
        let handle = path.withCString(encodedAs: UTF16.self) { CreateFileW($0, 0, DWORD(1 | 2 | 4), nil, DWORD(3), DWORD(0x0200_0000), nil) }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(handle) }
        var facts = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(handle, &facts) else { return nil }
        return "\(facts.dwVolumeSerialNumber):\(UInt64(facts.nFileIndexHigh) << 32 | UInt64(facts.nFileIndexLow))"
    }

    /// The file takes the other name in one step, in place of what had it; nil, or Windows' error code.
    /// (1: MOVEFILE_REPLACE_EXISTING. 8: MOVEFILE_WRITE_THROUGH, the move is on the disk when this returns.)
    static func move(_ file: String, replacing name: String) -> Int? {
        let moved = file.withCString(encodedAs: UTF16.self) { from in
            name.withCString(encodedAs: UTF16.self) { to in MoveFileExW(from, to, DWORD(1 | 8)) }
        }
        return moved ? nil : Int(GetLastError())
    }

    /// What the directory says about a file; nil for what is not there.
    private static func entry(_ path: String) -> (size: Int, modified: Date, isLink: Bool)? {
        var data = WIN32_FILE_ATTRIBUTE_DATA()
        guard path.withCString(encodedAs: UTF16.self, { GetFileAttributesExW($0, GetFileExInfoStandard, &data) }) else { return nil }
        let size = Int(data.nFileSizeHigh) << 32 | Int(data.nFileSizeLow)
        // (A FILETIME counts tenths of a microsecond from 1601; 11,644,473,600 seconds later it is 1970.)
        let ticks = UInt64(data.ftLastWriteTime.dwHighDateTime) << 32 | UInt64(data.ftLastWriteTime.dwLowDateTime)
        // (0x400: FILE_ATTRIBUTE_REPARSE_POINT, a link or a junction.)
        return (size, Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600), data.dwFileAttributes & 0x400 != 0)
    }
    #endif
}
