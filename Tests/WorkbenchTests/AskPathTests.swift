// Paths as Windows writes them, tested where there is no Windows (the rules take `windows:`),
// and the file patterns that stand in for the C library's fnmatch and glob there, held against
// the library's own.
import Foundation
import Testing
@testable import Workbench

@Suite struct PathsAsWindowsWritesThem {
    @Test func aPathFromTheRootBeginsWithAStrokeADriveOrAShare() {
        for path in ["/", "/Users/someone/a.csv"] {
            #expect(AskPath.isAbsolute(path, windows: false) && AskPath.isAbsolute(path, windows: true), "\(path)")
        }
        for path in ["C:\\Users\\someone\\a.csv", "c:/Users/someone/a.csv", "D:\\", "\\\\server\\share\\a.csv"] {
            #expect(AskPath.isAbsolute(path, windows: true) && !AskPath.isAbsolute(path, windows: false), "\(path)")
        }
        for path in ["", "a.csv", "data/a.csv", "~/a.csv", "C:a.csv", "C:", "1:/a", "s3://bucket/a.csv", "\\a"] {
            #expect(!AskPath.isAbsolute(path, windows: true) && !AskPath.isAbsolute(path, windows: false), "\(path)")
        }
    }

    @Test func thePartsAreDividedByOneStrokeOnWindowsAndLeftAloneElsewhere() {
        #expect(AskPath.slashed("C:\\Users\\someone\\My Data\\a.csv", windows: true) == "C:/Users/someone/My Data/a.csv")
        #expect(AskPath.slashed("C:/Users/someone", windows: true) == "C:/Users/someone")
        // (On a Mac and on Linux a backslash is a character of a name.)
        #expect(AskPath.slashed("/Users/someone/odd\\name.csv", windows: false) == "/Users/someone/odd\\name.csv")
    }

    @Test func aPathUnderTheHomeFolderIsShownWithATildeWhicheverStrokeItCameBackWith() {
        let home = "C:\\Users\\someone"
        // (What DuckDB on Windows answers for '~/data/*': backslashes. For 'C:/…/*': what it was asked with.)
        #expect(AskTools.underHome("C:\\Users\\someone\\data\\a.csv", home: home, windows: true) == "~/data/a.csv")
        #expect(AskTools.underHome("C:/Users/someone/data/a.csv", home: home, windows: true) == "~/data/a.csv")
        #expect(AskTools.underHome("C:\\Users\\someone else\\a.csv", home: home, windows: true) == "C:\\Users\\someone else\\a.csv")
        #expect(AskTools.underHome("a\\b", home: home, windows: true) == "a\\b")
        // ("c:" and "C:" are one drive; another drive is another place.)
        #expect(AskTools.underHome("c:\\Users\\someone\\data\\a.csv", home: home, windows: true) == "~/data/a.csv")
        #expect(AskTools.underHome("C:/Users/someone/a.csv", home: "c:\\Users\\someone", windows: true) == "~/a.csv")
        #expect(AskTools.underHome("D:\\Users\\someone\\a.csv", home: home, windows: true) == "D:\\Users\\someone\\a.csv")
        // Elsewhere nothing changes: a backslash is a character of a name.
        #expect(AskTools.underHome("/Users/someone/data/a.csv", home: "/Users/someone", windows: false) == "~/data/a.csv")
        #expect(AskTools.underHome("/Users/someone/odd\\name.csv", home: "/Users/someone", windows: false) == "~/odd\\name.csv")
        #expect(AskTools.underHome("/Users/someoneelse/a.csv", home: "/Users/someone", windows: false) == "/Users/someoneelse/a.csv")
    }

    @Test func aQuestionNamesPathsWithADrive() {
        let home = "C:\\Users\\someone"
        func named(_ question: String) -> [String] { AskFileFacts.namedPaths(in: question, home: home, windows: true) }
        #expect(named("What is in C:\\Users\\someone\\Downloads\\cities.csv?") == ["C:/Users/someone/Downloads/cities.csv"])
        #expect(named("Compare ~/a.csv and D:/data/b.parquet, please.") == ["C:/Users/someone/a.csv", "D:/data/b.parquet"])
        #expect(named("Look at 'C:\\My Data\\sales 2025.csv' and \"~\\Documents\\x.json\".") == ["C:/My Data/sales 2025.csv", "C:/Users/someone/Documents/x.json"])
        #expect(named("the ratio is 3:4, and the time 12:30") == [])
        // The same questions as a Mac reads them: a drive is no path there, and a ":" ends a word.
        func here(_ question: String) -> [String] { AskFileFacts.namedPaths(in: question, home: "/Users/someone", windows: false) }
        #expect(here("What is in C:\\Users\\someone\\cities.csv?") == [])
        #expect(here("Compare ~/a.csv and /data/b.parquet: which is larger?") == ["/Users/someone/a.csv", "/data/b.parquet"])
        #expect(here("Look at '/My Data/sales 2025.csv'.") == ["/My Data/sales 2025.csv"])
    }

    @Test func theHintUnderAnEmptyListingWalksAPathThatBeginsWithADrive() throws {
        // (The walk itself: what there is on a Mac to try it with is a path from "/".)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ask-path-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("data"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try Data("a\n1\n".utf8).write(to: scratch.appendingPathComponent("data/a.csv"))
        let words = AskListingHint.words(forPath: scratch.path + "/data/2025/*.csv", home: "/Users/someone", fileManager: .default)
        #expect(words?.contains("There is no") == true && words?.contains("a.csv") == true, "\(words ?? "nil")")
        #expect(AskListingHint.words(forPath: "relative/*.csv", home: "/Users/someone", fileManager: .default) == nil)
        #expect(AskListingHint.words(forPath: "/nowhere-at-all-\(UUID().uuidString)/*.csv", home: "/Users/someone", fileManager: .default) == nil)
    }
}

#if !os(Windows)
@Suite struct FilePatternsWithoutTheCLibrary {
    @Test func aPatternCoversWhatFnmatchSaysItCovers() {
        let cases: [(String, String)] = [
            ("/data/*.csv", "/data/a.csv"), ("/data/*.csv", "/data/sub/a.csv"), ("/data/*.csv", "/data/a.parquet"), ("/data/*", "/data/"),
            ("/data/day-??.csv", "/data/day-01.csv"), ("/data/day-??.csv", "/data/day-1.csv"), ("/data/day-??.csv", "/data/day-/1.csv"),
            ("/data/[ab].csv", "/data/a.csv"), ("/data/[ab].csv", "/data/c.csv"), ("/data/[!ab].csv", "/data/c.csv"), ("/data/[!ab].csv", "/data/a.csv"),
            ("/data/[a-c]*.csv", "/data/b1.csv"), ("/data/[a-c]*.csv", "/data/d1.csv"), ("/data/[]x].csv", "/data/].csv"),
            ("/data/**/*.csv", "/data/a/b/c.csv"), ("/data/**/*.csv", "/data/c.csv"), ("*", ""), ("", ""), ("a", ""), ("", "a"),
            ("/data/a\\*.csv", "/data/a*.csv"), ("/data/a\\*.csv", "/data/ab.csv"), ("/d/*a*b*c", "/d/xaxbxbxc"), ("/d/*a*b*c", "/d/xaxbxbx"),
            ("/data/Ünïcode-*.csv", "/data/Ünïcode-1.csv"), ("/data/*.CSV", "/data/a.csv"), ("/data/.*", "/data/.hidden"), ("/data/*", "/data/.hidden"),
        ]
        for (pattern, name) in cases {
            #expect(AskPattern.matches(pattern, name) == (fnmatch(pattern, name, 0) == 0), "\(pattern) on \(name)")
        }
        // (A set that is not closed: the C libraries do not agree on it. Here it is a "[" like any other character.)
        #expect(AskPattern.matches("/data/[x", "/data/[x") && !AskPattern.matches("/data/[x", "/data/x"))
    }

    @Test func aPatternExpandsToWhatGlobFinds() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ask-pattern-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: scratch) }
        for folder in ["days", "days/2024", "days/2025", "empty", ".dot"] {
            try FileManager.default.createDirectory(at: scratch.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        for file in ["days/day-01.csv", "days/day-02.csv", "days/day-10.csv.gz", "days/notes.txt", "days/.hidden.csv", "days/2024/a.csv", "days/2025/a.csv",
                     "days/2025/b.json", ".dot/x.csv", "top.csv", "with space.csv"] {
            try Data("a\n".utf8).write(to: scratch.appendingPathComponent(file))
        }
        func library(_ pattern: String) -> [String] {
            var found = glob_t()
            defer { globfree(&found) }
            guard glob(pattern, 0, nil, &found) == 0 else { return [] }
            return (0..<Int(found.gl_pathc)).compactMap { found.gl_pathv[$0].map { String(cString: $0) } }
        }
        let root = scratch.path
        for pattern in ["/days/*.csv", "/days/day-0?.csv", "/days/*", "/days/*/a.csv", "/days/202[45]/*", "/*/*.csv", "/*.csv", "/days/.*.csv", "/.*/x.csv",
                        "/days/day-01.csv", "/days/nothing.csv", "/nowhere/*.csv", "/days/**/*.csv", "/empty/*", "/with space.csv", "/days/*.csv*", "/days/notes.txt/*"] {
            #expect(AskPattern.expand(root + pattern) == library(root + pattern).sorted(), "\(pattern)")
        }
        #expect(AskPattern.expand(root + "/days/day-0?.csv") == [root + "/days/day-01.csv", root + "/days/day-02.csv"])
    }
}
#endif
