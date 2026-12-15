// Paths as text, where Windows differs from a Mac and Linux, and file patterns without the C
// library's glob and fnmatch (Windows has neither).
//
// The rest of Ask writes and compares paths with "/" between their parts and takes a path
// that begins with "/" for one from the root. On Windows a path from the root begins with a
// drive ("C:\Users\…") or a share ("\\server\…"), and its parts may be divided by either
// stroke. So there a path is brought into the one form with "/" where it comes in (the home
// folder, what a question or a statement names): DuckDB and Foundation read both forms on
// Windows, and Foundation's own `URL.path` gives "C:/data/…" there. On a Mac and on Linux
// nothing here changes a path: a backslash is a character of a name.
//
// Every rule takes `windows:`, so that the rules for Windows are tested on a Mac.
import Foundation

public enum AskPath {
    /// Whether this program was built for Windows.
    public static var isWindows: Bool {
        #if os(Windows)
        return true
        #else
        return false
        #endif
    }

    /// "C:" at the beginning of a path.
    static func hasDrive(_ path: String) -> Bool {
        let start = path.unicodeScalars.prefix(2)
        guard start.count == 2, let letter = start.first, start.last == ":" else { return false }
        return ("a"..."z").contains(letter) || ("A"..."Z").contains(letter)
    }

    /// Whether a path begins at a root. Everywhere: "/…". On Windows also a drive with a
    /// stroke after it ("C:\…", "C:/…") and a share ("\\server\…").
    public static func isAbsolute(_ path: String, windows: Bool = isWindows) -> Bool {
        if path.hasPrefix("/") { return true }
        guard windows else { return false }
        if path.hasPrefix("\\\\") { return true }
        let third = path.unicodeScalars.dropFirst(2).first
        return hasDrive(path) && (third == "/" || third == "\\")
    }

    /// The path with "/" between its parts. On Windows; elsewhere the path as it is.
    public static func slashed(_ path: String, windows: Bool = isWindows) -> String {
        windows ? path.replacingOccurrences(of: "\\", with: "/") : path
    }

    /// How a path named in a question begins, as a regular expression: "~" or "/"; on Windows
    /// also a drive.
    static func beginning(windows: Bool = isWindows) -> String {
        windows ? "(?:~|/|[A-Za-z]:[\\\\/])" : "(?:~|/)"
    }
}

/// File patterns: what `fnmatch` and `glob` of the C library answer, written here for where
/// there is no such library (Windows). A Mac and Linux keep the library's own; a test holds
/// these against them.
enum AskPattern {
    /// `fnmatch(pattern, name, 0)`: `*` is any run of characters (a "/" among them), `?` is
    /// one, `[abc]`, `[a-z]` and `[!a]` are one of a set, and `\` takes the next character
    /// as it is.
    static func matches(_ pattern: String, _ name: String) -> Bool {
        match(Array(pattern)[...], Array(name)[...], acrossFolders: true)
    }

    /// `glob(pattern, 0, …)`: the paths that are there and match, sorted. Part by part: a
    /// wildcard stays inside its folder, and a name that begins with "." is matched only by
    /// a part that begins with "." too.
    static func expand(_ pattern: String, fileManager: FileManager = .default) -> [String] {
        var parts = pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var found: [String]
        if pattern.hasPrefix("/") {
            found = ["/"]
        } else if let first = parts.first, AskPath.hasDrive(first), first.count == 2 {
            found = [first + "/"]
            parts.removeFirst()
        } else {
            found = [""]
        }
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            var next: [String] = []
            for folder in found {
                if !part.contains(where: { "*?[".contains($0) }) {
                    next.append(folder + unescaped(part))
                    continue
                }
                let names = ((try? fileManager.contentsOfDirectory(atPath: folder.isEmpty ? "." : folder)) ?? []).sorted()
                for name in names where (!name.hasPrefix(".") || part.hasPrefix(".")) && match(Array(part)[...], Array(name)[...], acrossFolders: false) {
                    next.append(folder + name)
                }
            }
            // (What a later part is looked for in must be a folder.)
            found = last ? next : next.compactMap { path in
                var isDirectory: ObjCBool = false
                return fileManager.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? path + "/" : nil
            }
        }
        return found.filter { fileManager.fileExists(atPath: $0) }.sorted()
    }

    private static func unescaped(_ part: String) -> String {
        var out = "", escaped = false
        for character in part {
            if character == "\\", !escaped { escaped = true; continue }
            out.append(character)
            escaped = false
        }
        return out
    }

    private static func match(_ pattern: ArraySlice<Character>, _ name: ArraySlice<Character>, acrossFolders: Bool) -> Bool {
        var pattern = pattern, name = name
        while let character = pattern.first {
            switch character {
            case "*":
                pattern = pattern.drop { $0 == "*" }
                if pattern.isEmpty { return acrossFolders || !name.contains("/") }
                while true {
                    if match(pattern, name, acrossFolders: acrossFolders) { return true }
                    guard let next = name.first, acrossFolders || next != "/" else { return false }
                    name = name.dropFirst()
                }
            case "?":
                guard let next = name.first, acrossFolders || next != "/" else { return false }
                pattern = pattern.dropFirst()
                name = name.dropFirst()
            case "[":
                guard let next = name.first else { return false }
                if let (hit, rest) = set(pattern.dropFirst(), next) {
                    guard hit else { return false }
                    pattern = rest
                } else {
                    // (Not closed: a "[" like any other character.)
                    guard next == "[" else { return false }
                    pattern = pattern.dropFirst()
                }
                name = name.dropFirst()
            case "\\" where pattern.count > 1:
                guard name.first == pattern[pattern.index(after: pattern.startIndex)] else { return false }
                pattern = pattern.dropFirst(2)
                name = name.dropFirst()
            default:
                guard name.first == character else { return false }
                pattern = pattern.dropFirst()
                name = name.dropFirst()
            }
        }
        return name.isEmpty
    }

    /// A set after its "[": whether the character is in it, and the pattern after its "]".
    /// `nil`: the set is not closed.
    private static func set(_ pattern: ArraySlice<Character>, _ character: Character) -> (Bool, ArraySlice<Character>)? {
        var pattern = pattern
        var negated = false
        if let first = pattern.first, first == "!" || first == "^" { negated = true; pattern = pattern.dropFirst() }
        var hit = false, first = true
        while let member = pattern.first {
            if member == "]", !first { return (hit != negated, pattern.dropFirst()) }
            first = false
            var low = member
            pattern = pattern.dropFirst()
            if low == "\\", let escaped = pattern.first { low = escaped; pattern = pattern.dropFirst() }
            if pattern.first == "-", let high = pattern.dropFirst().first, high != "]" {
                pattern = pattern.dropFirst(2)
                if low <= character, character <= high { hit = true }
            } else if low == character {
                hit = true
            }
        }
        return nil
    }
}
