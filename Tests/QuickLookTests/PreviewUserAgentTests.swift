// The Quick Look previews open DuckDB without the app's engine; they say who they are all the same.
import ClientIdentity
import Foundation
import LauncherCore
import PreviewSupport
import Testing

@Suite struct PreviewUserAgentTests {
    /// "duckdb/v2.0.1(osx_arm64) capi dux" or "… dux/0.2.0", and what follows.
    static func isTheApps(_ agent: String?, then rest: String = "") -> Bool {
        guard let agent else { return false }
        return agent.range(of: #"^duckdb/v[0-9][^ ]* capi dux(/[0-9A-Za-z.+_-]+)?"# + NSRegularExpression.escapedPattern(for: rest) + "$", options: .regularExpression) != nil
    }

    @Test func aPreviewsDuckDBSaysItIsTheApp() throws {
        let memory = try #require(PreviewConnection(settings: []))
        #expect(Self.isTheApps(try memory.run("SELECT user_agent FROM pragma_user_agent()").get().first?.first ?? nil))
        memory.close()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("preview-user-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try PreviewConnection.open(path: folder.appendingPathComponent("a.duckdb").path, settings: [("custom_user_agent", "mine/1"), ("threads", "1")]).get()
        #expect(Self.isTheApps(try file.run("SELECT user_agent FROM pragma_user_agent()").get().first?.first ?? nil, then: " mine/1"))
        file.close()
    }

    /// The version is taken from a bundle with the app's identifier: one identifier, said twice.
    @Test func theIdentifierIsTheApps() {
        #expect(UserAgent.bundleIdentifier == AppIdentity.bundleIdentifier)
        #expect(UserAgent.name == AppIdentity.name.lowercased())
    }
}
