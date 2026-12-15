// Where the app is, whether to offer moving it to the Applications folder, and the move itself.
// No AppKit and no global state: everything takes its inputs as arguments, so that the tests
// (Tests/LauncherCoreTests) can run it against temporary directories.
import Foundation

public enum InstallLocation {
    /// What is known about the place the app is running from.
    public struct Facts: Equatable, Sendable {
        /// The bundle as the process sees it (for a translocated app: the temporary path).
        public var bundlePath: String
        public var homeDirectory: String
        /// macOS runs the app from a temporary read-only copy ("App Translocation").
        public var isTranslocated: Bool
        /// The volume the bundle is on cannot be written to (a mounted disk image is like that).
        public var volumeIsReadOnly: Bool

        public init(bundlePath: String, homeDirectory: String, isTranslocated: Bool, volumeIsReadOnly: Bool) {
            self.bundlePath = bundlePath
            self.homeDirectory = homeDirectory
            self.isTranslocated = isTranslocated
            self.volumeIsReadOnly = volumeIsReadOnly
        }
    }

    /// `path` is `directory` itself or something inside it. Plain string logic on standardized paths.
    public static func isInside(_ path: String, directory: String) -> Bool {
        let p = (path as NSString).standardizingPath
        var d = (directory as NSString).standardizingPath
        if p == d { return true }
        if !d.hasSuffix("/") { d += "/" }
        return p.hasPrefix(d)
    }

    /// The translocation directory is recognisable by its path; the system call
    /// (SecTranslocateIsTranslocatedURL) is asked as well, by the app.
    public static func looksTranslocated(_ path: String) -> Bool {
        path.contains("/AppTranslocation/")
    }

    /// Whether to ask "Move dux to the Applications folder?".
    ///
    /// Yes when the app runs from where it was downloaded to and cannot stay or update itself:
    /// translocated (a downloaded app opened before it was moved: from the mounted disk image,
    /// from Downloads, ...), or on a read-only volume (the disk image, when the image carries
    /// no quarantine and so nothing is translocated). Never when it already is in /Applications or
    /// ~/Applications, and not for a copy that someone put elsewhere on a writable disk on
    /// purpose (a build directory, a tools folder): that is their choice, and the updater
    /// works there.
    public static func shouldOfferMove(_ facts: Facts) -> Bool {
        if facts.isTranslocated || looksTranslocated(facts.bundlePath) { return true }
        if isInside(facts.bundlePath, directory: "/Applications") { return false }
        if isInside(facts.bundlePath, directory: facts.homeDirectory + "/Applications") { return false }
        return facts.volumeIsReadOnly
    }

    /// The folder the app is moved to: the first of `candidates` (normally /Applications, then
    /// ~/Applications) that is, or can be made, a writable directory.
    public static func destinationDirectory(candidates: [URL], fileManager: FileManager = .default) -> URL? {
        for candidate in candidates {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory) {
                if isDirectory.boolValue && fileManager.isWritableFile(atPath: candidate.path) { return candidate }
            } else if (try? fileManager.createDirectory(at: candidate, withIntermediateDirectories: true)) != nil {
                return candidate
            }
        }
        return nil
    }

    public enum MoveError: Error, Equatable, LocalizedError {
        case sourceIsNotAnApp(String)
        case sourceIsDestination(String)

        public var errorDescription: String? {
            switch self {
            case .sourceIsNotAnApp(let path): return "\(path) is not an application."
            case .sourceIsDestination(let path): return "The application already is at \(path)."
            }
        }
    }

    /// Copies the bundle at `source` into `directory` and returns where it is now. An
    /// application of the same name that is already there is replaced, in one step, only once
    /// the copy is complete: a failed copy leaves what was there untouched. (A program still
    /// running from the replaced bundle keeps its files until it exits.) The quarantine
    /// attribute is removed from the copy: the person has just approved the app and asked for
    /// it to be installed. The source is left where it is (it may be on a read-only disk image).
    @discardableResult
    public static func install(source: URL, into directory: URL, fileManager: FileManager = .default) throws -> URL {
        var isDirectory: ObjCBool = false
        guard source.pathExtension == "app", fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw MoveError.sourceIsNotAnApp(source.path)
        }
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        if destination.resolvingSymlinksInPath().path == source.resolvingSymlinksInPath().path {
            throw MoveError.sourceIsDestination(destination.path)
        }
        let stagingPrefix = ".\(source.lastPathComponent).installing-"
        removeLeftovers(of: stagingPrefix, in: directory, fileManager: fileManager)
        let staging = directory.appendingPathComponent(stagingPrefix + UUID().uuidString)
        do {
            try fileManager.copyItem(at: source, to: staging)
            removeQuarantine(at: staging, fileManager: fileManager)
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
        // On a volume that does not tell capitals from small letters, what was replaced may have been
        // written otherwise (a copy from the time of the former name, DUX.app), and the file system
        // keeps the way the replaced one was written: the copy gets the name as the source has it.
        if let written = nameInFolder(destination.path), written != destination.lastPathComponent {
            try? rename(bundle: directory.appendingPathComponent(written), to: destination)
        }
        return destination
    }

    /// A move that was cut short (the app was force quit, the Mac lost power) leaves its
    /// half-copied bundle behind, hidden: it is removed by the next move. Only what has not
    /// been touched for an hour: a younger one may be another copy of the app at work.
    static func removeLeftovers(of prefix: String, in directory: URL, olderThan age: TimeInterval = 3600,
                                fileManager: FileManager = .default) {
        for name in (try? fileManager.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(prefix) {
            let path = directory.appendingPathComponent(name).path
            guard let modified = (try? fileManager.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                  Date().timeIntervalSince(modified) > age else { continue }
            try? fileManager.removeItem(atPath: path)
        }
    }

    /// Removes com.apple.quarantine from `root` and everything in it. Returns how many items had it.
    @discardableResult
    public static func removeQuarantine(at root: URL, fileManager: FileManager = .default) -> Int {
        var removed = 0
        func strip(_ path: String) {
            if removexattr(path, "com.apple.quarantine", XATTR_NOFOLLOW) == 0 { removed += 1 }
        }
        strip(root.path)
        if let walker = fileManager.enumerator(atPath: root.path) {
            for case let relative as String in walker {
                strip(root.path + "/" + relative)
            }
        }
        return removed
    }

    /// Whether the bundle sits at the top of the volume mounted at `volumePath`, as the app
    /// does on its disk image ("/Volumes/dux 0.1.14/dux.app"). Only such a volume is
    /// ejected after a move; deciding that it is a disk image is the app's part.
    public static func bundle(_ bundlePath: String, isAtTopOfVolume volumePath: String) -> Bool {
        let volume = (volumePath as NSString).standardizingPath
        guard volume != "/", bundlePath.hasSuffix(".app") else { return false }
        return ((bundlePath as NSString).standardizingPath as NSString).deletingLastPathComponent == volume
    }
}

// MARK: - what the alert says

extension InstallLocation {
    public static let moveAlertTitle = "Move \(AppIdentity.name) to the Applications folder?"

    /// The explanation under the title.
    /// - fromDiskImage: the app runs from a mounted disk image (else: from wherever it was downloaded to).
    /// - destinationDirectory: where it will go, "/Applications" normally.
    /// - existingVersion: the version of the app that is already there (as dux.app, or under an earlier file name), "" if unknown, nil if there is none.
    /// - formerName: the earlier file name of what is already there (DuckDB.app), when it is not there as dux.app.
    public static func moveAlertText(fromDiskImage: Bool, destinationDirectory: String, existingVersion: String?, formerName: String? = nil, homeDirectory: String) -> String {
        var text = fromDiskImage
            ? "\(AppIdentity.name) is running from its disk image. "
            : "\(AppIdentity.name) is running from the place it was downloaded to. "
        text += "In the Applications folder it is still there after the disk image is gone, and it can keep itself up to date."
        if (destinationDirectory as NSString).standardizingPath != "/Applications" {
            text += "\n\nIt will be put in \(ShellPath.abbreviated(destinationDirectory, homeDirectory: homeDirectory))."
        }
        if let existing = existingVersion {
            let there = formerName.map { "\($0), which is \(AppIdentity.name) under its earlier name and is already there," } ?? "The \(AppIdentity.name) that is already there"
            text += "\n\n" + there + (existing.isEmpty ? "" : " (version \(existing))") + " will be replaced."
        }
        return text
    }
}

// MARK: - the name the bundle had before

// Up to 0.1.13 the bundle was DuckDB.app, and from 0.1.14 to 0.3.0 it had the former name DUX.app.
// An update does not change that: Sparkle puts the new
// bundle where the old one was, under the old file name (Autoupdate/SUInstaller.m: the
// installation path is the host's bundle path), and the installer that does it is the one of
// the version that is being replaced. So the app gives itself its name: at a launch from an
// Applications folder under an old file name it renames its bundle to dux.app, in place, and
// starts again from there (Sources/DuckDB/Startup.swift, `FormerName`). The same bundle, the
// same identifier, the same signature: only the last part of its path changes.
//
// A Mac's volume usually does not tell capitals from small letters. There the former name DUX.app
// and dux.app are one name written in two ways: the bundle answers to both, a path may say either,
// and nothing else can have the new name. What counts is how the folder has the name written
// (`nameInFolder`), and the rename changes that and nothing else.
extension InstallLocation {
    /// Why a bundle is not given its new name. (What the log says.)
    public enum KeepsName: Error, Equatable, Sendable {
        /// It does not have an old one.
        case notTheFormerName
        /// A build folder, a disk image, a translocated copy: only an installed copy is renamed.
        case notInstalled
        /// The path is a link to the bundle: the link is somebody's own arrangement.
        case isALink
        /// Another dux.app is already beside it: nothing is ever replaced by a rename.
        case newNameIsTaken(String)
        /// The folder cannot be written to (installed by an administrator).
        case folderIsNotWritable(String)
    }

    /// How the folder has the name of the file at `path` written, which on a volume that does not
    /// tell capitals from small letters need not be how the path writes it. Of a link: the link's
    /// own name. Nil when nothing is there.
    public static func nameInFolder(_ path: String) -> String? {
        var url = URL(fileURLWithPath: path)
        url.removeAllCachedResourceValues()
        return try? url.resourceValues(forKeys: [.nameKey]).name
    }

    /// Whether the two paths name one and the same file (and not a file and a link to it).
    public static func isSameFile(_ one: String, _ other: String) -> Bool {
        var first = stat(), second = stat()
        return lstat(one, &first) == 0 && lstat(other, &second) == 0 && first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// Where the bundle at `bundlePath` goes to have its new name: `dux.app` beside it. Only
    /// for a bundle that the folder has under an old name (`AppIdentity.formerBundleNames`) and
    /// that is installed in /Applications or ~/Applications.
    public static func renameTarget(bundlePath: String, homeDirectory: String, isTranslocated: Bool,
                                    fileManager: FileManager = .default) -> Result<URL, KeepsName> {
        let path = (bundlePath as NSString).standardizingPath
        let name = nameInFolder(path) ?? (path as NSString).lastPathComponent
        guard AppIdentity.formerBundleNames.contains(name) else { return .failure(.notTheFormerName) }
        guard PathCheck.isInstalled(bundlePath: path, homeDirectory: homeDirectory, isTranslocated: isTranslocated) else { return .failure(.notInstalled) }
        if (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil { return .failure(.isALink) }
        let directory = (path as NSString).deletingLastPathComponent
        let target = directory + "/" + AppIdentity.bundleName
        // (lstat: a link of that name that points at nothing is a name that is taken, too. The
        // bundle itself, answering to the new name written otherwise, is not in its own way.)
        var information = stat()
        if lstat(target, &information) == 0 && !isSameFile(target, path) { return .failure(.newNameIsTaken(target)) }
        guard fileManager.isWritableFile(atPath: directory) else { return .failure(.folderIsNotWritable(directory)) }
        return .success(URL(fileURLWithPath: target, isDirectory: true))
    }

    /// Gives the bundle its new name: one rename in its folder, which either happens or does
    /// not, and never replaces anything (RENAME_EXCL). Nothing inside the bundle is touched,
    /// so its signature and the Quick Look extension in it are what they were.
    ///
    /// When the new name is the old one written otherwise, on a volume that takes the two for one
    /// name, APFS and HFS+ write it anew in that one step. Should a file system say yes and leave
    /// the name as it was written, or refuse because the name "is there", the bundle goes through
    /// a name of its own (`inOneStep: false` does only that, for the tests): two renames, the first
    /// taken back when the second fails.
    public static func rename(bundle: URL, to target: URL, inOneStep: Bool = true) throws {
        func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: target.path]) }
        let sameName = isSameFile(bundle.path, target.path)
        if inOneStep || !sameName {
            if renamex_np(bundle.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                if nameInFolder(target.path) == target.lastPathComponent { return }
            } else if !sameName {
                throw failure()
            }
        }
        // The same name, written otherwise, and still written as before.
        let between = target.deletingLastPathComponent().appendingPathComponent("\(target.deletingPathExtension().lastPathComponent) (renaming \(getpid())).\(target.pathExtension)")
        guard renamex_np(bundle.path, between.path, UInt32(RENAME_EXCL)) == 0 else { throw failure() }
        guard renamex_np(between.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            let why = failure()
            _ = renamex_np(between.path, bundle.path, UInt32(RENAME_EXCL))
            throw why
        }
    }

    /// The app under an earlier file name in `directory`, when a copy under the new name is
    /// about to be put there: `DuckDB.app` or the former name `DUX.app`, with this app's bundle
    /// identifier (and not a link). The move replaces them, as it replaces a dux.app; otherwise
    /// there would be two of the app. Never what answers to the new name itself: on a volume that
    /// does not tell capitals from small letters a copy of the former name is where the new copy
    /// goes, and is replaced there.
    public static func formerBundles(in directory: URL, identifier: String, fileManager: FileManager = .default) -> [URL] {
        let destination = directory.appendingPathComponent(AppIdentity.bundleName, isDirectory: true)
        return AppIdentity.formerBundleNames.compactMap { name in
            let candidate = directory.appendingPathComponent(name, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: candidate.path, isDirectory: &isDirectory), isDirectory.boolValue,
                  !isSameFile(candidate.path, destination.path),
                  (try? fileManager.destinationOfSymbolicLink(atPath: candidate.path)) == nil,
                  let information = NSDictionary(contentsOf: candidate.appendingPathComponent("Contents/Info.plist")),
                  information["CFBundleIdentifier"] as? String == identifier else { return nil }
            return candidate
        }
    }
}
