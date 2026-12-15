// On Windows the engine is a library of its own, duckdb.dll, loaded when the program first
// calls into it (Package.swift: /DELAYLOAD). Before anything else the program loads it here,
// so that a DLL that is missing or is not for this machine is said in words. (Elsewhere the
// engine is part of the program, and there is nothing to look for.)
#if os(Windows)
import Foundation
import WinSDK

enum EngineLibrary {
    /// Loads duckdb.dll as Windows looks for it (beside the program first, then the PATH).
    /// nil when it is loaded; else the sentence to end with.
    static func problem() -> String? {
        if "duckdb.dll".withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }) != nil { return nil }
        let code = GetLastError()
        // (126: ERROR_MOD_NOT_FOUND, the DLL or one it needs is not there. 193: ERROR_BAD_EXE_FORMAT, it is for another processor.)
        switch code {
        case 126: return "duckdb.dll, the DuckDB engine, was not found. It belongs in the folder of duckdb-ask.exe (scripts\\build-windows.ps1 build puts it there)."
        case 193: return "duckdb.dll, the DuckDB engine, is not for this machine's processor. The one beside duckdb-ask.exe must be of the architecture the program was built for."
        default: return "duckdb.dll, the DuckDB engine, could not be loaded (Windows error \(code))."
        }
    }
}
#endif
