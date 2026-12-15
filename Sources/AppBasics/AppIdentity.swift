// What the app is called: dux, short for "DuckDB User eXperience", in everything a person sees
// (the bundle dux.app, menus, alerts, settings, the disk image and the download files). From
// 0.1.14 to 0.3.0 it was written in capitals, which is the former name of its bundle and of its files.
//
// What state hangs on kept the name the app had before, DuckDB, and must keep it: the bundle
// identifier org.duckdb.DuckDB (preferences, the Keychain, the update feed's key), the folders
// under Application Support, Caches and Logs, the executable Contents/MacOS/DuckDB, the marks
// of the app's lines in a shell's startup file and TERM_PROGRAM. A copy that was installed as
// DuckDB.app (or under the former name DUX.app) and updated itself is the same app with the same state.
//
// "DuckDB" without ".app" is the database: the engine and the command line client inside.
import Foundation

public enum AppIdentity {
    /// The name in menus, alerts and settings.
    public static let name = "dux"
    /// What the three letters stand for; the About panel says it.
    public static let longName = "DuckDB User eXperience"
    /// The bundle's file name.
    public static let bundleName = "dux.app"
    /// The bundle's file names of earlier versions, the latest first: the former name `DUX.app` (0.1.14 to 0.3.0)
    /// and `DuckDB.app` (up to 0.1.13). A copy installed under one of them keeps that file name
    /// through an update (Sparkle puts the new bundle where the old one was) until the app
    /// renames itself (`InstallLocation.renameTarget`).
    public static let formerBundleNames = ["DUX.app", "DuckDB.app"]
    /// The bundle identifier. It did not change with the name: everything the system keeps
    /// for the app is kept under it.
    public static let bundleIdentifier = "org.duckdb.DuckDB"
    /// TERM_PROGRAM in the app's terminal windows. Startup files test it; it stays what it was.
    public static let termProgram = "DuckDB"

    /// "0.1.0 (18)": the app's own version and, in brackets, its build: the running number an
    /// update is recognised by (CFBundleShortVersionString and CFBundleVersion). The version
    /// is the app's, not the version of the DuckDB inside (which it was up to build 2.0.1.17,
    /// when the build was that version and a counter).
    public static func versionAndBuild(version: String?, build: String?) -> String {
        let version = version.flatMap { $0.isEmpty ? nil : $0 } ?? "?"
        guard let build, !build.isEmpty, build != version else { return version }
        return "\(version) (\(build))"
    }

    /// "dux.app 0.1.0 (18), with DuckDB 2.0.1 inside": what the app says it is, wherever it
    /// says so in full: the app by its bundle's name, next to the DuckDB inside, which has a
    /// version of its own. The two versions are independent; without a DuckDB
    /// version (a build that does not record one) only the app's is said.
    /// (`product`: what the app is called as a thing on disk; on Windows it is "dux", there is no bundle.)
    public static func versionLine(version: String?, build: String?, duckdb: String?, product: String = bundleName) -> String {
        let app = "\(product) \(versionAndBuild(version: version, build: build))"
        guard let duckdb, !duckdb.isEmpty else { return app }
        return app + ", with DuckDB \(duckdb.hasPrefix("v") ? String(duckdb.dropFirst()) : duckdb) inside"
    }
}
