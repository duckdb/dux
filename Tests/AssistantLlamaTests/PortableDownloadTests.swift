// Downloading a model, where there is no Network.framework for the server of DownloadTests.swift
// (Linux, Windows): the real library against a small file server on 127.0.0.1 (Tests/TestServer),
// into a scratch folder. That server knows no ranges, so this is the path of a whole file: fetched,
// hashed as it arrives, put under its name; and other bytes than the catalogue's refused. The Mac
// runs it too. Resuming, pausing and the rest are in DownloadTests.swift.
import Assistant
@testable import AssistantLlama
import Foundation
import Testing
import TestServer
#if canImport(CryptoKit)
import CryptoKit
#else
import SHA256Fallback
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class FileServer: @unchecked Sendable {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("assistant-llama-fetch-\(UUID().uuidString)", isDirectory: true)
    var served: URL { root.appendingPathComponent("served", isDirectory: true) }
    var models: URL { root.appendingPathComponent("Models", isDirectory: true) }
    var port: Int { server.port }
    private let server: LoopbackServer

    init() throws {
        server = try LoopbackServer()
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
        // A file of the folder, whole; anything else is not there.
        server.start { [served] connection in
            guard let request = connection.request() else { return }
            let name = request.path.split(separator: "/").last.map(String.init) ?? ""
            guard request.method == "GET" || request.method == "HEAD", !name.isEmpty, name != "..",
                  let body = try? Data(contentsOf: served.appendingPathComponent(name)) else {
                return connection.reply(404, "Not Found", type: "text/plain", body: Data("not there\n".utf8))
            }
            connection.reply(200, type: "application/octet-stream", body: body, headOnly: request.method == "HEAD")
        }
    }

    func close() {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }

    /// A catalogue of one model whose file is `bytes`, and a library that fetches it from here.
    func library(for bytes: Data, serving: Data) throws -> (LlamaModelLibrary, LlamaCatalogueModel) {
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let model = LlamaCatalogueModel(entry: ModelEntry(id: "small-1b", name: "Small 1B", publisher: "Test", licence: "Apache 2.0", downloadBytes: Int64(bytes.count),
                                                          memoryBytes: 1 << 30, recommendedTier: .gb16, contextTokens: 4_096),
                                        repository: "test/Small-1B-GGUF", commit: "abc", file: "Small-1B-Q4_K_M.gguf", sha256: hash)
        try serving.write(to: served.appendingPathComponent(model.file))
        var settings = LlamaDownloadSettings()
        settings.address = { [port] in URL(string: "http://127.0.0.1:\(port)/\($0.file)")! }
        settings.freeSpace = { _ in nil }
        settings.retries = 0
        settings.retryDelay = 0
        return (LlamaModelLibrary(directory: models, catalogue: [model], downloadSettings: settings), model)
    }
}

private func weights(_ count: Int, seed: UInt64) -> Data {
    var data = Data("GGUF".utf8)
    data.append(contentsOf: [3, 0, 0, 0])
    var state = seed
    while data.count < count {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        data.append(UInt8(truncatingIfNeeded: state >> 33))
    }
    return data
}

@Suite struct AModelIsFetchedEverywhere {
    @Test func aWholeFileIsFetchedCheckedAndPutUnderItsName() async throws {
        let server = try FileServer()
        defer { server.close() }
        let body = weights(600_000, seed: 42)
        let (library, model) = try server.library(for: body, serving: body)
        await library.download(model.entry.id)
        await library.waitForDownload(model.entry.id)
        #expect(await library.state(of: model.entry.id) == .ready)
        let file = server.models.appendingPathComponent(model.file)
        #expect(try Data(contentsOf: file) == body)
        #expect(!FileManager.default.fileExists(atPath: file.path + ".partial"))
        #expect(library.modelFile(for: model.entry.id)?.file.lastPathComponent == model.file)
    }

    @Test func otherBytesThanTheCataloguesAreRefusedAndNothingIsKept() async throws {
        let server = try FileServer()
        defer { server.close() }
        let body = weights(600_000, seed: 42)
        let (library, model) = try server.library(for: body, serving: weights(600_000, seed: 7))
        await library.download(model.entry.id)
        await library.waitForDownload(model.entry.id)
        #expect(await library.state(of: model.entry.id) == .failed(.verification, received: 0))
        let file = server.models.appendingPathComponent(model.file)
        #expect(!FileManager.default.fileExists(atPath: file.path) && !FileManager.default.fileExists(atPath: file.path + ".partial"))
    }
}
