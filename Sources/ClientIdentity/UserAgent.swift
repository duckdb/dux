// How the app names itself to servers that DuckDB talks to.
//
// DuckDB puts a user agent on its own requests: extension downloads, and HTTP(S) and S3 reads
// through httpfs. Measured with 2.0.1, a database opened through the C API says
//
//     duckdb/v2.0.1(osx_arm64) capi
//
// (`PRAGMA user_agent`; on the wire DuckDB's source id follows, "8d78114e90"). A program built
// on DuckDB adds its own name with the setting `custom_user_agent`, as "name/version", and
// DuckDB puts that behind its own:
//
//     duckdb/v2.0.1(osx_arm64) capi dux/0.2.0
//
// The setting is part of the configuration a database is opened with and of nothing else:
// `SET custom_user_agent`, `SET GLOBAL` and `RESET` are refused on a running database
// ("Cannot change custom_user_agent setting while database is running"), as is `duckdb_api`,
// which is left alone ("capi" is true). So every place that opens a database passes its
// settings through `UserAgent.settings`, and nobody can change the name afterwards.
//
// The name carries the app and its version and nothing else: nothing about the person, the
// computer or the data. README.md ("What does go over the network") and the help's privacy
// page say so; a change here is a change there.
//
// Foundation only, the same on every platform, and beside the engine instead of in it, because
// the Quick Look previews open DuckDB without the engine.
import Foundation

public enum UserAgent {
    /// The app's name as servers see it: lower case, as DuckDB's clients write theirs.
    public static let name = "dux"
    /// The bundle identifier of the app; what is part of the app has one beneath it
    /// ("org.duckdb.DuckDB.QuickLook"). The same as `AppIdentity.bundleIdentifier` (a test holds them together).
    public static let bundleIdentifier = "org.duckdb.DuckDB"
    /// DuckDB's setting.
    public static let setting = "custom_user_agent"

    /// The app's version, "0.2.0". Read from where the app's version is: the main bundle's
    /// CFBundleShortVersionString, if the bundle is the app or a part of it (a test runner or
    /// a command-line tool is neither, and has no version of the app to state). A host
    /// without such a bundle states it once, before the first database is opened (nil takes
    /// that back). Without a version the name stands alone.
    public static var version: String? {
        get { state.lock.withLock { state.stated } ?? bundleVersion }
        set { state.lock.withLock { state.stated = newValue.flatMap(clean) } }
    }

    /// "dux/0.2.0": what `custom_user_agent` is set to.
    public static var current: String { text(version: version) }

    /// "dux/0.2.0", or "dux" without a version.
    public static func text(version: String?) -> String {
        guard let version = version.flatMap(clean) else { return name }
        return name + "/" + version
    }

    /// The version in a bundle's Info.plist, if the bundle is the app or a part of it.
    public static func version(inInfo info: [String: Any]?) -> String? {
        guard let info, let identifier = info["CFBundleIdentifier"] as? String,
              identifier == bundleIdentifier || identifier.hasPrefix(bundleIdentifier + ".") else { return nil }
        return (info["CFBundleShortVersionString"] as? String).flatMap(clean)
    }

    /// The settings to open a database with: `settings`, and the app's name in front. If
    /// `settings` name a user agent of their own, it follows the app's (most general first, as
    /// in every user agent); it never replaces it.
    public static func settings(_ settings: [(String, String)], agent: String = UserAgent.current) -> [(String, String)] {
        var agent = agent
        var others: [(String, String)] = []
        for (name, value) in settings {
            guard name.lowercased() == setting else { others.append((name, value)); continue }
            let further = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !further.isEmpty, further != agent { agent += " " + further }
        }
        return [(setting, agent)] + others
    }

    /// What a version may consist of in a header: letters, digits and ".-+_". Anything else is
    /// left out; nothing left is no version.
    static func clean(_ version: String) -> String? {
        let kept = String(String.UnicodeScalarView(version.unicodeScalars.filter { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || ".-+_".unicodeScalars.contains(scalar))
        }))
        return kept.isEmpty ? nil : kept
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var stated: String?
    }
    private static let state = State()
    private static let bundleVersion: String? = version(inInfo: Bundle.main.infoDictionary)
}
