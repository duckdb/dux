// The file that takes what the runtime says when it stops (DUX_LOG=<file> gives <file>.err): every window is a
// program of its own and all of them are given the same file, so a second one has to get it while the first
// holds it. Two streams of this program stand for the standard errors of two windows.
#if os(Windows)
import Foundation
import Testing
import WinSDK
@testable import DuxCore

@Suite struct LastWordsTests {
    /// A stream that is open, as a window's standard error is; on a file of its own.
    private func stream(_ folder: URL, _ name: String) throws -> UnsafeMutablePointer<FILE> {
        try #require(_fsopen(folder.appendingPathComponent(name).path, "wb", _SH_DENYNO))
    }

    @Test func aSecondWindowGetsTheFileWhileTheFirstHoldsIt() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("last-words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("log.err")
        let first = try stream(folder, "first"), second = try stream(folder, "second")
        defer { fclose(first); fclose(second) }

        #expect(LastWords.go(to: file.path, from: first))
        #expect(fputs("the first window\n", first) >= 0)
        // The second window: the file is its standard error too, and what it writes arrives. (It begins the
        // file again, as a window that starts always has.)
        #expect(LastWords.go(to: file.path, from: second))
        #expect(fputs("the second window\n", second) >= 0)
        #expect(ferror(second) == 0)
        // The first one's stream is still good, and its next words are in the file as well.
        #expect(fputs("the first window again\n", first) >= 0)
        #expect(ferror(first) == 0)
        let text = try String(contentsOf: file, encoding: .utf8)
        #expect(text == "the second window\nthe first window again\n", "\(text)")
    }

    @Test func aFileThatCannotBeMadeLeavesTheStreamAsItWas() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("last-words-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let own = try stream(folder, "own")
        defer { fclose(own) }
        #expect(!LastWords.go(to: folder.appendingPathComponent("no such folder").appendingPathComponent("log.err").path, from: own))
        #expect(fputs("still its own\n", own) >= 0)
        fflush(own)
        #expect(try String(contentsOf: folder.appendingPathComponent("own"), encoding: .utf8) == "still its own\n")
    }
}
#endif
