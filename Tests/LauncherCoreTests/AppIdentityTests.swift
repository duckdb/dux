// What the app is called and what it says its version is (Sources/AppBasics/AppIdentity.swift).
import Foundation
import Testing
@testable import LauncherCore

@Suite struct TheAppsNameAndVersion {
    @Test func theNameIsDuxWhereverTheAppSaysIt() {
        #expect(AppIdentity.name == "dux" && AppIdentity.bundleName == "dux.app" && AppIdentity.longName == "DuckDB User eXperience")
        #expect(InstallLocation.moveAlertTitle == "Move dux to the Applications folder?" && CloseQuestion.quitTitle == "Quit dux?")
        #expect(ShellPath.block(directory: "/Applications/dux.app/Contents/Helpers/bin", for: .zsh)
            == "# >>> DuckDB.app >>> added by dux.app so that `duckdb` runs the DuckDB inside it; delete these three lines to undo\n"
            + "export PATH='/Applications/dux.app/Contents/Helpers/bin':\"$PATH\"\n# <<< DuckDB.app <<<\n")
    }

    /// What installed copies hang on is what it was when the app was called DuckDB, and no rename may touch it:
    /// the identifier, the marks of the block in a startup file (a block written by 0.1.13 must be found by
    /// every later version), TERM_PROGRAM, the names the bundle had (the former name in capitals among them).
    @Test func whatStateHangsOnKeptTheEarlierName() {
        #expect(AppIdentity.bundleIdentifier == "org.duckdb.DuckDB" && AppIdentity.formerBundleNames == ["DUX.app", "DuckDB.app"] && AppIdentity.termProgram == "DuckDB")
        #expect(ShellPath.blockBegin == "# >>> DuckDB.app >>>" && ShellPath.blockEnd == "# <<< DuckDB.app <<<")
    }

    /// The block 0.1.13 wrote names the app as DuckDB.app after the opening mark. For the place the app is in
    /// it is as good as the one written today (nothing to do); after the bundle was renamed it is a block for
    /// another place, and is rewritten where it stands.
    @Test func aBlockWrittenUnderTheEarlierNameIsTheApps() {
        func written(by name: String, bundle: String) -> String {
            "# >>> DuckDB.app >>> added by \(name) so that `duckdb` runs the DuckDB inside it; delete these three lines to undo\n"
                + "export PATH='/Applications/\(bundle)/Contents/Helpers/bin':\"$PATH\"\n# <<< DuckDB.app <<<\n"
        }
        let old = "export EDITOR=vi\n\n" + written(by: "DuckDB.app", bundle: "DuckDB.app")
        let stayed = ShellPath.block(directory: "/Applications/DuckDB.app/Contents/Helpers/bin", for: .zsh)
        #expect(stayed == written(by: "dux.app", bundle: "DuckDB.app"))
        #expect(ShellPath.blockState(in: old, block: stayed) == .here)
        let renamed = ShellPath.block(directory: "/Applications/dux.app/Contents/Helpers/bin", for: .zsh)
        #expect(ShellPath.blockState(in: old, block: renamed) == .elsewhere)
        #expect(ShellPath.applying(block: renamed, to: old) == "export EDITOR=vi\n\n" + renamed)
    }

    /// The app has a version of its own (0.1.0) and a build that is one running number (18);
    /// the DuckDB inside is said beside them and is neither. Up to build 2.0.1.17 the version
    /// was DuckDB's and the build was that version and a counter. Where both are said, the
    /// app goes by its bundle's name.
    @Test func theAppSaysItsOwnVersionAndTheDuckDBInsideBesideIt() {
        #expect(AppIdentity.versionLine(version: "0.1.0", build: "18", duckdb: "2.0.1") == "dux.app 0.1.0 (18), with DuckDB 2.0.1 inside")
        #expect(AppIdentity.versionLine(version: "0.1.0", build: "18", duckdb: "v2.1.0") == "dux.app 0.1.0 (18), with DuckDB 2.1.0 inside")
        // A build that does not record which DuckDB it has says nothing about it: never the app's version in its place.
        #expect(AppIdentity.versionLine(version: "0.1.0", build: "18", duckdb: nil) == "dux.app 0.1.0 (18)")
        #expect(AppIdentity.versionLine(version: "0.1.0", build: "18", duckdb: "") == "dux.app 0.1.0 (18)")
        #expect(AppIdentity.versionAndBuild(version: "0.1.0", build: "18") == "0.1.0 (18)")
        #expect(AppIdentity.versionAndBuild(version: "0.1.0", build: nil) == "0.1.0" && AppIdentity.versionAndBuild(version: nil, build: nil) == "?")
        // What an installed copy of the old scheme says, read by the same code.
        #expect(AppIdentity.versionAndBuild(version: "2.0.1", build: "2.0.1.17") == "2.0.1 (2.0.1.17)")
    }

    /// "Not Now" holds until the app's version is another one: the same or not, never older or
    /// newer, so the step from 2.0.1 (DuckDB's version, as the app's was) to 0.1.0 is a change like any other.
    @Test func aDeclinedOfferComesBackWhenTheVersionIsAnotherOneWhicheverWay() {
        func looks(app: String, declined: String?) -> Bool {
            ShellPath.shouldLook(ShellPath.Situation(bundlePath: "/Applications/DuckDB.app", homeDirectory: "/Users/someone", isTranslocated: false,
                                                     appVersion: app, suppressed: false, declinedVersion: declined, knownOnPathDirectory: nil))
        }
        #expect(!looks(app: "0.1.0", declined: "0.1.0"))
        #expect(looks(app: "0.1.0", declined: "2.0.1") && looks(app: "0.1.1", declined: "0.1.0") && looks(app: "0.1.0", declined: nil))
    }

    /// Lines in a startup file that are marked for something else are the person's own: not
    /// taken for the app's block, not changed; the app's block is added after them.
    @Test func linesWithOtherMarksAreNotTheApps() {
        let other = "# >>> Other.app >>> added by something else\nexport PATH='/Applications/Other.app/Contents/Helpers/bin':\"$PATH\"\n# <<< Other.app <<<\n"
        let block = ShellPath.block(directory: "/Applications/DuckDB.app/Contents/Helpers/bin", for: .zsh)
        #expect(ShellPath.blockState(in: other, block: block) == .none)
        #expect(ShellPath.applying(block: block, to: other) == other + "\n" + block)
    }
}
