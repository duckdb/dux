// A copy that was installed as DuckDB.app, the bundle's name up to 0.1.13, or under the former name
// DUX.app (0.1.14 to 0.3.0) becomes dux.app (Sources/LauncherCore/InstallLocation.swift, "the name
// the bundle had before"): when the bundle is renamed, when it is left alone, and that the rename
// touches nothing in it. The former name in capitals differs from the new one only in how it is
// written, and a Mac's volume usually takes the two for one name: the tests of that run on the
// volume of the temporary folder and say which kind it is.
import Foundation
import Testing
@testable import LauncherCore

private final class Home {
    let url: URL
    init() throws {
        // (The path as the code under test writes it: standardized.)
        let made = FileManager.default.temporaryDirectory.appendingPathComponent("former-name-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: made.appendingPathComponent("Applications"), withIntermediateDirectories: true)
        url = URL(fileURLWithPath: (made.path as NSString).standardizingPath, isDirectory: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    var applications: URL { url.appendingPathComponent("Applications", isDirectory: true) }

    /// A stand-in for the app's bundle: an Info.plist with the identifier, and one file to tell copies apart.
    @discardableResult
    func makeApp(_ name: String, in folder: URL? = nil, identifier: String = AppIdentity.bundleIdentifier, content: String = "one") throws -> URL {
        let app = (folder ?? applications).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try (["CFBundleIdentifier": identifier] as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        try Data(content.utf8).write(to: app.appendingPathComponent("Contents/MacOS/DuckDB"))
        return app
    }

    func target(_ bundle: URL, translocated: Bool = false) -> Result<URL, InstallLocation.KeepsName> {
        InstallLocation.renameTarget(bundlePath: bundle.path, homeDirectory: url.path, isTranslocated: translocated)
    }

    /// What the Applications folder holds, as it has the names written.
    var installed: [String] { ((try? FileManager.default.contentsOfDirectory(atPath: applications.path)) ?? []).sorted() }

    /// Whether this volume takes a name in capitals and the same name in small letters for one name.
    var takesCapitalsForSmallLetters: Bool {
        let probe = url.appendingPathComponent("Probe")
        FileManager.default.createFile(atPath: probe.path, contents: nil)
        defer { try? FileManager.default.removeItem(at: probe) }
        return FileManager.default.fileExists(atPath: url.appendingPathComponent("probe").path)
    }
}

@Suite struct TheBundleTakesItsNewName {
    @Test func anInstalledDuckDBAppBecomesDuxAppBesideItself() throws {
        let home = try Home()
        let old = try home.makeApp("DuckDB.app")
        let target = try home.target(old).get()
        #expect(target.path == home.applications.appendingPathComponent("dux.app").path)
        try InstallLocation.rename(bundle: old, to: target)
        // One bundle, under the new name, with what was in it.
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.applications.path) == ["dux.app"])
        #expect(try String(contentsOf: target.appendingPathComponent("Contents/MacOS/DuckDB"), encoding: .utf8) == "one")
        // And then there is nothing left to do.
        #expect(home.target(target) == .failure(.notTheFormerName))
    }

    @Test func onlyAnInstalledCopyUnderTheOldNameIsRenamed() throws {
        let home = try Home()
        // Under the new name already, or under a name somebody gave it.
        let new = try home.makeApp("dux.app")
        #expect(home.target(new) == .failure(.notTheFormerName))
        try FileManager.default.removeItem(at: new)
        #expect(home.target(try home.makeApp("DuckDB 2.app")) == .failure(.notTheFormerName))
        #expect(home.target(try home.makeApp("Dux.app")) == .failure(.notTheFormerName))
        try FileManager.default.removeItem(at: home.applications.appendingPathComponent("Dux.app"))
        // In a build folder, on a disk image, translocated: left alone.
        let build = home.url.appendingPathComponent("build", isDirectory: true)
        #expect(home.target(try home.makeApp("DuckDB.app", in: build)) == .failure(.notInstalled))
        #expect(InstallLocation.renameTarget(bundlePath: "/Volumes/DuckDB 0.1.13/DuckDB.app", homeDirectory: home.url.path, isTranslocated: false) == .failure(.notInstalled))
        #expect(InstallLocation.renameTarget(bundlePath: "/Applications/DuckDB.app", homeDirectory: home.url.path, isTranslocated: true) == .failure(.notInstalled))
    }

    @Test func nothingIsEverReplaced() throws {
        let home = try Home()
        let old = try home.makeApp("DuckDB.app", content: "old")
        let new = try home.makeApp("dux.app", content: "new")
        #expect(home.target(old) == .failure(.newNameIsTaken(new.path)))
        // Also when it is asked for all the same: the rename itself refuses a name that is taken.
        #expect(throws: (any Error).self) { try InstallLocation.rename(bundle: old, to: new) }
        #expect(try String(contentsOf: new.appendingPathComponent("Contents/MacOS/DuckDB"), encoding: .utf8) == "new")
        #expect(try String(contentsOf: old.appendingPathComponent("Contents/MacOS/DuckDB"), encoding: .utf8) == "old")
        // A link of the new name that points at nothing is a name that is taken, too.
        try FileManager.default.removeItem(at: new)
        try FileManager.default.createSymbolicLink(atPath: new.path, withDestinationPath: "/nowhere/dux.app")
        #expect(home.target(old) == .failure(.newNameIsTaken(new.path)))
    }

    @Test func aLinkAndAFolderThatCannotBeWrittenToAreLeftAlone() throws {
        let home = try Home()
        let elsewhere = try home.makeApp("DuckDB.app", in: home.url.appendingPathComponent("tools", isDirectory: true))
        let link = home.applications.appendingPathComponent("DuckDB.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        #expect(home.target(link) == .failure(.isALink))
        try FileManager.default.removeItem(at: link)

        let old = try home.makeApp("DuckDB.app")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.applications.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.applications.path) }
        #expect(home.target(old) == .failure(.folderIsNotWritable(home.applications.path)))
    }

    /// The move to Applications of a copy called dux.app: the DuckDB.app that is there is the same app.
    @Test func theMoveFindsTheAppUnderItsEarlierName() throws {
        let home = try Home()
        func found() -> [String] { InstallLocation.formerBundles(in: home.applications, identifier: AppIdentity.bundleIdentifier).map(\.path) }
        #expect(found() == [])
        let old = try home.makeApp("DuckDB.app")
        #expect(found() == [old.path])
        // Another program that happens to have the name is not the app.
        #expect(InstallLocation.formerBundles(in: home.applications, identifier: "org.example.other") == [])
        try FileManager.default.removeItem(at: old)
        try home.makeApp("DuckDB.app", identifier: "org.example.other")
        #expect(found() == [])
    }
}

/// The former name DUX.app and dux.app differ only in how they are written.
private let capitals = "DUX.app"   // the former name, 0.1.14 to 0.3.0
@Suite struct TheFormerNameInCapitals {
    @Test func anInstalledCopyUnderTheFormerNameInCapitalsBecomesDuxApp() throws {
        let home = try Home()
        let old = try home.makeApp(capitals)
        let target = try home.target(old).get()
        #expect(target.path == home.applications.appendingPathComponent("dux.app").path)
        try InstallLocation.rename(bundle: old, to: target)
        // One bundle, written the new way, with what was in it.
        #expect(home.installed == ["dux.app"])
        #expect(InstallLocation.nameInFolder(target.path) == "dux.app")
        #expect(try String(contentsOf: target.appendingPathComponent("Contents/MacOS/DuckDB"), encoding: .utf8) == "one")
        // And then there is nothing left to do, whichever way the path is written.
        #expect(home.target(target) == .failure(.notTheFormerName))
        if home.takesCapitalsForSmallLetters { #expect(home.target(old) == .failure(.notTheFormerName)) }
    }

    /// A path may write the name otherwise than the folder has it (the bundle of the former name DUX.app
    /// started as dux.app): the folder's way counts.
    @Test func theNameIsTheOneTheFolderHas() throws {
        let home = try Home()
        let old = try home.makeApp(capitals)
        #expect(InstallLocation.nameInFolder(old.path) == capitals)
        #expect(InstallLocation.nameInFolder(home.applications.appendingPathComponent("nothing.app").path) == nil)
        guard home.takesCapitalsForSmallLetters else { return }
        let written = home.applications.appendingPathComponent("dux.app")
        #expect(InstallLocation.nameInFolder(written.path) == capitals && InstallLocation.isSameFile(written.path, old.path))
        let target = try home.target(written).get()
        try InstallLocation.rename(bundle: written, to: target)
        #expect(home.installed == ["dux.app"])
    }

    /// The way through a name of its own, for a file system that would leave the name as it was written:
    /// the same end, and nothing left behind.
    @Test func theRenameAlsoGoesThroughANameOfItsOwn() throws {
        let home = try Home()
        let old = try home.makeApp(capitals)
        guard home.takesCapitalsForSmallLetters else { return }
        try InstallLocation.rename(bundle: old, to: try home.target(old).get(), inOneStep: false)
        #expect(home.installed == ["dux.app"])
        #expect(try String(contentsOf: home.applications.appendingPathComponent("dux.app/Contents/MacOS/DuckDB"), encoding: .utf8) == "one")
        // And back, as the app puts the name back when the renamed bundle does not start.
        try InstallLocation.rename(bundle: home.applications.appendingPathComponent("dux.app"), to: old)
        #expect(home.installed == [capitals])
    }

    /// Where capitals and small letters are two names, another dux.app beside the former DUX.app is in the way
    /// like any other; where they are one, there cannot be another.
    @Test func anotherBundleOfTheNewNameIsNeverReplaced() throws {
        let home = try Home()
        let old = try home.makeApp(capitals, content: "old")
        guard !home.takesCapitalsForSmallLetters else {
            #expect(home.installed == [capitals])
            return
        }
        let new = try home.makeApp("dux.app", content: "new")
        #expect(home.target(old) == .failure(.newNameIsTaken(new.path)))
        #expect(throws: (any Error).self) { try InstallLocation.rename(bundle: old, to: new) }
        #expect(try String(contentsOf: new.appendingPathComponent("Contents/MacOS/DuckDB"), encoding: .utf8) == "new")
    }

    /// The move to Applications of a copy called dux.app onto a copy of the former name DUX.app: where the
    /// two are one name the copy replaces it and is written the new way, and is not what "the app under an
    /// earlier name" finds (that is removed after the move); where they are two names it is found.
    @Test func theMoveReplacesTheCopyOfTheFormerNameAndWritesTheNewOne() throws {
        let home = try Home()
        let image = home.url.appendingPathComponent("image", isDirectory: true)
        let source = try home.makeApp("dux.app", in: image, content: "new")
        let old = try home.makeApp(capitals, content: "old")
        let earlier = try home.makeApp("DuckDB.app", content: "older")
        let found = InstallLocation.formerBundles(in: home.applications, identifier: AppIdentity.bundleIdentifier).map(\.lastPathComponent)
        #expect(found == (home.takesCapitalsForSmallLetters ? ["DuckDB.app"] : [capitals, "DuckDB.app"]))
        let installed = try InstallLocation.install(source: source, into: home.applications)
        #expect(installed.lastPathComponent == "dux.app" && InstallLocation.nameInFolder(installed.path) == "dux.app")
        #expect(try String(contentsOf: installed.appendingPathComponent("Contents/MacOS/DuckDB"), encoding: .utf8) == "new")
        #expect(home.installed == (home.takesCapitalsForSmallLetters ? ["DuckDB.app", "dux.app"] : [capitals, "DuckDB.app", "dux.app"]))
        _ = (old, earlier)
    }
}
