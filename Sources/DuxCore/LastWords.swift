// Where what the runtime says when it stops goes: a program of the desktop has no console, so with DUX_LOG=<file>
// its standard error is the file <file>.err.
//
// Every window is a program of its own, and all of them are given the same DUX_LOG: the file is opened so that
// the next window can open it as well. (The C library's own way of giving a stream a file, freopen_s, opens it
// for itself alone. The second window then could not have the file, was left with a standard error that is
// closed, and the first word written to it ended the program.) So the file is opened here, shared, and the
// stream is given it: first the device that takes everything and keeps nothing, which every program can have,
// and then the file in its place.
#if os(Windows)
import Foundation
import WinSDK

enum LastWords {
    /// Makes `stream` write to the file at `path`, which begins empty and is shared with every other program
    /// that writes to it. `false`: the stream writes to nothing (the file could not be made), or is as it was.
    @discardableResult
    static func go(to path: String, from stream: UnsafeMutablePointer<FILE>) -> Bool {
        let shared = DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE) | DWORD(FILE_SHARE_DELETE)
        let handle = path.wide.withUnsafeBufferPointer {
            // (Opened to add to its end: what two windows write stands one after the other.)
            CreateFileW($0.baseAddress, DWORD(FILE_APPEND_DATA) | DWORD(SYNCHRONIZE), shared, nil, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return false }
        let file = _open_osfhandle(Int(bitPattern: handle), _O_WRONLY | _O_APPEND)
        guard file >= 0 else { CloseHandle(handle); return false }
        // (The stream gets a descriptor of its own for the file; this one is closed, and the handle with it.)
        defer { _close(file) }
        var reopened: UnsafeMutablePointer<FILE>?
        guard freopen_s(&reopened, "NUL", "w", stream) == 0 else { return false }
        guard _dup2(file, _fileno(stream)) == 0 else { return false }
        // (Nothing waits in the stream: what is said last is in the file when the program has stopped.)
        setvbuf(stream, nil, _IONBF, 0)
        return true
    }
}
#endif
