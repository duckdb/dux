// Asking whether a database file is there, and how big it is, while DuckDB opens and closes it.
import Foundation
import Testing
@testable import DuckDBEngine

@Suite struct WhatIsAskedAboutAFileThatDuckDBOpens {
    /// On Windows DuckDB has its database file to itself. Foundation opens a file to ask about it: asked at the wrong
    /// moment the file was "not there" for the one who asked, or "in use" for DuckDB, which could not open it then.
    /// `FileFacts` opens nothing there.
    @Test func askingNeitherMissesTheFileNorKeepsDuckDBFromOpeningIt() async throws {
        let scratch = try Scratch()
        let file = scratch.file("asked-about.duckdb")
        let first = try await scratch.open(.file(file))
        let session = try first.newSession()
        #expect(await session.run("CREATE TABLE t AS SELECT 1 AS i", onProgress: nil).error == nil)
        // Open: it is there, with a size.
        #expect(FileFacts.exists(file.path) && (FileFacts.size(file.path) ?? 0) > 0 && FileFacts.modified(file.path) != nil)
        await first.close()
        #expect(!FileFacts.exists(file.path + ".nothing") && FileFacts.attributes(file.path + ".nothing") == nil)

        // Someone asks without a pause while the database is opened and closed.
        final class Asking: @unchecked Sendable {
            private let lock = NSLock()
            private var stopped = false, missed = 0, asked = 0
            var isStopped: Bool { lock.withLock { stopped } }
            func stop() { lock.withLock { stopped = true } }
            func note(found: Bool) { lock.withLock { asked += 1; if !found { missed += 1 } } }
            var counts: (asked: Int, missed: Int) { lock.withLock { (asked, missed) } }
        }
        let asking = Asking()
        let path = file.path
        let done = DispatchSemaphore(value: 0)
        for _ in 0..<2 {
            Thread.detachNewThread {
                while !asking.isStopped { asking.note(found: FileFacts.exists(path) && FileFacts.size(path) != nil) }
                done.signal()
            }
        }
        var failures: [String] = []
        for _ in 0..<40 {
            do {
                let instance = try await scratch.open(.file(file))
                await instance.close()
            } catch { failures.append("\(error)") }
        }
        asking.stop()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { done.wait(); done.wait(); continuation.resume() }
        }
        #expect(failures.isEmpty, "\(failures.count) of 40 openings failed: \(failures.first ?? "")")
        #expect(asking.counts.asked > 40 && asking.counts.missed == 0, "\(asking.counts)")
    }
}
