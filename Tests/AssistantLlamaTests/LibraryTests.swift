// The models on this Mac: the catalogue as it was measured, files that are found where they
// are (the app's folder, a development folder, a symbolic link), Import… with its checks,
// and deleting. The download has its own tests (DownloadTests.swift).
import Assistant
@testable import AssistantLlama
#if canImport(CryptoKit)
import CryptoKit
#else
import SHA256Fallback
#endif
import Foundation
import Testing
import Workbench

private struct Folders {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("assistant-llama-library-\(UUID().uuidString)", isDirectory: true)
    var own: URL { root.appendingPathComponent("Models", isDirectory: true) }
    var development: URL { root.appendingPathComponent("development", isDirectory: true) }
    var elsewhere: URL { root.appendingPathComponent("elsewhere", isDirectory: true) }
    init() throws {
        for folder in [own, development, elsewhere] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    }
    func remove() { try? FileManager.default.removeItem(at: root) }

    /// A file that is a GGUF file as far as its first bytes go.
    @discardableResult func gguf(_ url: URL, payload: String = "weights") throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = Data("GGUF".utf8)
        data.append(contentsOf: [3, 0, 0, 0])
        data.append(Data(payload.utf8))
        try data.write(to: url)
        return url
    }

    /// A catalogue of one small model whose file is the one `gguf` writes.
    func catalogue(payload: String = "weights") -> [LlamaCatalogueModel] {
        var data = Data("GGUF".utf8)
        data.append(contentsOf: [3, 0, 0, 0])
        data.append(Data(payload.utf8))
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return [LlamaCatalogueModel(entry: ModelEntry(id: "small-1b", name: "Small 1B", publisher: "Test", licence: "Apache 2.0", downloadBytes: Int64(data.count), memoryBytes: 1 << 30,
                                                      recommendedTier: .gb16, contextTokens: 4_096),
                                    repository: "test/Small-1B-GGUF", commit: "abc", file: "Small-1B-Q4_K_M.gguf", sha256: hash)]
    }
}

@Suite struct TheModelsOnThisMac {
    @Test func theCatalogueIsWhatWasMeasured() throws {
        let nine = try #require(LlamaCatalogue.models.first { $0.entry.id == "qwen3.5-9b" })
        #expect(nine.file == "Qwen3.5-9B-Q4_K_M.gguf" && nine.entry.downloadBytes == 5_680_522_464 && nine.entry.recommendedTier == .gb16)
        #expect(nine.sha256 == "03b74727a860a56338e042c4420bb3f04b2fec5734175f4cb9fa853daf52b7e8")
        #expect(nine.url.absoluteString == "https://huggingface.co/unsloth/Qwen3.5-9B-GGUF/resolve/3885219b6810b007914f3a7950a8d1b469d598a5/Qwen3.5-9B-Q4_K_M.gguf")
        let entries = LlamaCatalogue.models.map(\.entry)
        #expect(Set(entries.map(\.id)).count == entries.count && LlamaCatalogue.models.allSatisfy { $0.sha256.count == 64 })
        #expect(ModelChoice.isBelowMinimum(try #require(entries.first { $0.id == "qwen3.5-4b" })))
        // The larger ones, as they were fetched and hashed for the measurement.
        let middle = try #require(LlamaCatalogue.models.first { $0.entry.id == "qwen3.5-27b" })
        #expect(middle.file == "Qwen3.5-27B-Q4_K_M.gguf" && middle.entry.downloadBytes == 16_740_812_704 && middle.entry.recommendedTier == .gb32 && middle.entry.contextTokens == 16_384)
        #expect(middle.sha256 == "84b5f7f112156d63836a01a69dc3f11a6ba63b10a23b8ca7a7efaf52d5a2d806")
        #expect(middle.url.absoluteString == "https://huggingface.co/unsloth/Qwen3.5-27B-GGUF/resolve/3221f178a6b842d04f1fb42f1c413534adcc0a6a/Qwen3.5-27B-Q4_K_M.gguf")
        let large = try #require(LlamaCatalogue.models.first { $0.entry.id == "qwen3.5-35b-a3b" })
        #expect(large.file == "Qwen3.5-35B-A3B-Q4_K_M.gguf" && large.entry.downloadBytes == 22_016_023_168 && large.entry.recommendedTier == .gb48)
        #expect(large.sha256 == "3b46d1066bc91cc2d613e3bc22ce691dd77e6f0d33c9060690d24ce6de494375")
        #expect(large.url.absoluteString == "https://huggingface.co/unsloth/Qwen3.5-35B-A3B-GGUF/resolve/bc014a17be43adabd7066b7a86075ff935c6a4e2/Qwen3.5-35B-A3B-Q4_K_M.gguf")
        // What a model needs is never less than its file (the weights are in memory while it answers), and all are Apache 2.0.
        for entry in entries { #expect(entry.memoryBytes > entry.downloadBytes && entry.licence == "Apache 2.0" && !entry.summary.isEmpty, "\(entry.id)") }
    }

    /// Which model is offered, by what the helper computes on. Memory alone says how large a model can be; how
    /// long an answer takes is the processor's or the graphics processor's doing, and the offer goes by that.
    @Test func theOfferGoesByHowFastAModelWillAnswer() {
        let entries = LlamaCatalogue.models.map(\.entry)
        let gigabyte: UInt64 = 1 << 30
        func graphics(_ memory: UInt64?, _ layers: ModelCompute.Layers = .all) -> ModelCompute { .graphics(.init(name: "A graphics card", memory: memory.map { $0 * gigabyte }, layers: layers)) }
        struct Case { var name: String; var memory: UInt64; var cores: Int; var compute: ModelCompute; var offered: String?; var slow: [String] }
        let cases = [
            // A Mac with Apple silicon: as it always was, and nothing is slow.
            Case(name: "Mac, 16 GB", memory: 16, cores: 10, compute: .sharedGraphics, offered: "qwen3.5-9b", slow: []),
            Case(name: "Mac, 36 GB", memory: 36, cores: 14, compute: .sharedGraphics, offered: "qwen3.5-27b", slow: []),
            Case(name: "Mac, 64 GB", memory: 64, cores: 16, compute: .sharedGraphics, offered: "qwen3.5-35b-a3b", slow: []),
            // The processor only: the smallest model, however much memory there is; every other one that can run is slow.
            Case(name: "processor, 16 GB", memory: 16, cores: 8, compute: .processor, offered: "qwen3.5-4b", slow: ["qwen3.5-9b"]),
            Case(name: "processor, 64 GB, 12 cores", memory: 64, cores: 12, compute: .processor, offered: "qwen3.5-4b", slow: ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b"]),
            // Fewer cores than the speed was measured with: the smallest is still the offer, and is slow as well.
            Case(name: "processor, 16 GB, 4 cores", memory: 16, cores: 4, compute: .processor, offered: "qwen3.5-4b", slow: ["qwen3.5-9b", "qwen3.5-4b"]),
            // Memory stays the bound: below 16 GB nothing is offered, as before.
            Case(name: "processor, 8 GB", memory: 8, cores: 8, compute: .processor, offered: nil, slow: []),
            Case(name: "Mac, 8 GB", memory: 8, cores: 8, compute: .sharedGraphics, offered: nil, slow: []),
            // A graphics processor that was given no layer is the processor.
            Case(name: "no layers on the card", memory: 64, cores: 12, compute: graphics(24, .none), offered: "qwen3.5-4b", slow: ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b"]),
            // A card with memory of its own: only what it can take whole. 6 GB take the 4B, 12 GB the 9B, 24 GB the 27B.
            Case(name: "card with 6 GB, 32 GB", memory: 32, cores: 8, compute: graphics(6), offered: "qwen3.5-4b", slow: ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b"]),
            Case(name: "card with 12 GB, 32 GB", memory: 32, cores: 8, compute: graphics(12), offered: "qwen3.5-9b", slow: ["qwen3.5-35b-a3b", "qwen3.5-27b"]),
            Case(name: "card with 24 GB, 64 GB", memory: 64, cores: 16, compute: graphics(24), offered: "qwen3.5-27b", slow: ["qwen3.5-35b-a3b"]),
            // The card's memory does not lift the bound of the computer's: 16 GB are offered the 9B at most.
            Case(name: "card with 24 GB, 16 GB", memory: 16, cores: 8, compute: graphics(24), offered: "qwen3.5-9b", slow: []),
            // A card that takes a part of a model only, its memory unknown: as the processor, and said to be partly on it.
            Case(name: "some layers on a card", memory: 32, cores: 8, compute: graphics(nil, .some), offered: "qwen3.5-4b", slow: ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"]),
        ]
        for one in cases {
            let hardware = ModelHardware(physicalMemory: one.memory * gigabyte, cores: one.cores, compute: one.compute)
            #expect(ModelChoice.recommended(among: entries, on: hardware)?.id == one.offered, "\(one.name)")
            #expect(entries.filter { ModelChoice.slowness(of: $0, among: entries, on: hardware) != nil }.map(\.id) == one.slow, "\(one.name)")
            // Whatever is offered can run in the computer's memory.
            if let offered = ModelChoice.recommended(among: entries, on: hardware) { #expect(ModelChoice.fits(offered, physicalMemory: hardware.physicalMemory), "\(one.name)") }
        }
        let card = ModelHardware(physicalMemory: 32 * gigabyte, cores: 8, compute: graphics(6))
        #expect(ModelChoice.slowness(of: entries[2], among: entries, on: card) == .partly)
        #expect(ModelChoice.slowness(of: entries[2], among: entries, on: ModelHardware(physicalMemory: 32 * gigabyte, cores: 8, compute: .processor)) == .processor)
        // A model the person brought: nothing is known of it, so nothing is said, and it is never the offer.
        let own = ModelEntry(id: "own", name: "Own", publisher: "", licence: "", downloadBytes: 1 << 30, memoryBytes: 2 << 30, recommendedTier: .gb8, contextTokens: 8_192, isImported: true)
        let processor = ModelHardware(physicalMemory: 64 * gigabyte, cores: 12, compute: .processor)
        #expect(ModelChoice.slowness(of: own, among: entries + [own], on: processor) == nil && ModelChoice.recommended(among: entries + [own], on: processor)?.id == "qwen3.5-4b")
        // What a helper says of its layers.
        #expect(ModelCompute.Layers(onGraphics: 0, of: 33) == .none && ModelCompute.Layers(onGraphics: 12, of: 33) == .some && ModelCompute.Layers(onGraphics: 33, of: 33) == .all)
        #expect(ModelCompute.processor.isProcessorOnly && graphics(8, .none).isProcessorOnly && !graphics(8, .some).isProcessorOnly && !ModelCompute.sharedGraphics.isProcessorOnly)
    }

    /// What the helper of this build computes on, until a running helper says it itself.
    @Test func theBuildSaysWhatItsHelperComputesOn() {
        func layers(_ value: String?) -> ModelCompute.Layers? {
            guard case .graphics(let graphics) = LlamaRuntime.compute(environment: value.map { ["DUCKDB_APP_GPU_LAYERS": $0] } ?? [:]) else { return nil }
            return graphics.layers
        }
        // No layer for the graphics processor is the processor, on every system.
        #expect(LlamaRuntime.compute(environment: ["DUCKDB_APP_GPU_LAYERS": "0"]) == .processor)
        #if os(macOS) && arch(arm64)
        // Apple silicon: the whole model, in the memory the computer has.
        guard case .graphics(let graphics) = LlamaRuntime.compute(environment: [:]) else { Issue.record("this Mac has no graphics processor"); return }
        #expect(graphics.layers == .all && graphics.memory == nil && graphics.name?.isEmpty == false)
        #expect(layers("12") == .some && layers("99") == .all)
        #elseif !canImport(Metal)
        #expect(LlamaRuntime.compute(environment: [:]) == .processor)
        #expect(layers("12") == .some && layers("99") == .all)
        #endif
    }

    /// Which model the start page offers, by the memory of the Mac: the 9B from 16 GB, as it always was; the 27B from
    /// 32 GB; the 35B-A3B from 48 GB; nothing below 16 GB.
    @Test func eachMemorySizeIsOfferedItsModel() {
        let entries = LlamaCatalogue.models.map(\.entry)
        let offered: [(UInt64, String?)] = [(8, nil), (16, "qwen3.5-9b"), (18, "qwen3.5-9b"), (24, "qwen3.5-9b"), (32, "qwen3.5-27b"), (36, "qwen3.5-27b"),
                                            (48, "qwen3.5-35b-a3b"), (64, "qwen3.5-35b-a3b"), (96, "qwen3.5-35b-a3b"), (128, "qwen3.5-35b-a3b")]
        for (gigabytes, id) in offered {
            // (A Mac reports a little less than it is sold as.)
            for memory in [gigabytes << 30, (gigabytes << 30) - 200_000_000] {
                #expect(ModelChoice.recommended(among: entries, on: .sharedGraphics(physicalMemory: memory))?.id == id, "\(gigabytes) GB")
            }
        }
        // What is offered leaves the system its share: at most two thirds of the memory of the smallest Mac it is offered on.
        for entry in entries where !ModelChoice.isBelowMinimum(entry) {
            #expect(Double(entry.memoryBytes) <= Double(UInt64(entry.recommendedTier.rawValue) << 30) * 2 / 3, "\(entry.id) on \(entry.recommendedTier.title)")
        }
    }

    /// The list: a Mac with 16 or 24 GB is shown what it was shown before there were larger models; from 32 GB all of them, the 9B among them.
    @Test func theListOfAMacHasTheLargerModelsOnlyWhereTheyRun() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        func listed(_ gigabytes: UInt64) async -> [String] { await LlamaModelLibrary(directory: folders.own, physicalMemory: gigabytes << 30).entries().map(\.id) }
        for gigabytes: UInt64 in [8, 16, 24] { #expect(await listed(gigabytes) == ["qwen3.5-9b", "qwen3.5-4b"], "\(gigabytes) GB") }
        for gigabytes: UInt64 in [32, 36, 48, 64] { #expect(await listed(gigabytes) == ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"], "\(gigabytes) GB") }
        // A download of a larger model that was begun (on another Mac's disk, say) is listed, so that it can be given up.
        let model = try #require(LlamaCatalogue.models.first { $0.entry.id == "qwen3.5-27b" })
        try Data("GGUF and some".utf8).write(to: LlamaModelDownload.partialFile(of: model, in: folders.own))
        let small = LlamaModelLibrary(directory: folders.own, physicalMemory: 16 << 30)
        #expect(await small.entries().map(\.id) == ["qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"])
        #expect(await small.state(of: "qwen3.5-27b") == .downloading(received: 13, total: 16_740_812_704, isPaused: true))
        try await small.delete("qwen3.5-27b")
        #expect(await small.entries().map(\.id) == ["qwen3.5-9b", "qwen3.5-4b"])
    }

    @Test func aFileInAnyOfTheFoldersMakesItsModelReady() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let library = LlamaModelLibrary(directory: folders.own, readOnlyDirectories: [folders.development], catalogue: folders.catalogue())
        #expect(await library.state(of: "small-1b") == .notDownloaded && !library.hasReadyModel && library.modelFile(for: "small-1b") == nil)
        // As the experiment keeps them: a folder per model. And a projector file is not a model.
        let file = try folders.gguf(folders.development.appendingPathComponent("small-1b/Small-1B-Q4_K_M.gguf"))
        try folders.gguf(folders.development.appendingPathComponent("small-1b/mmproj-Small-1B.gguf"))
        let entries = await library.entries()
        #expect(entries.map(\.id) == ["small-1b"])
        #expect(await library.state(of: "small-1b") == .ready && library.hasReadyModel)
        #expect(library.modelFile(for: "small-1b") == LlamaModelFile(id: "small-1b", name: "Small 1B", file: file, contextTokens: 4_096))
    }

    @Test func aSymbolicLinkAndASingleFileAreFollowedAndOtherFilesAreListedAsImported() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let real = try folders.gguf(folders.elsewhere.appendingPathComponent("Small-1B-Q4_K_M.gguf"))
        try FileManager.default.createSymbolicLink(at: folders.own.appendingPathComponent("Small-1B-Q4_K_M.gguf"), withDestinationURL: real)
        let other = try folders.gguf(folders.elsewhere.appendingPathComponent("My-Own-7B.gguf"), payload: "other weights")
        // The name of a catalogue model with other contents (another size) is not that model.
        try folders.gguf(folders.development.appendingPathComponent("Small-1B-Q4_K_M.gguf"), payload: "something else entirely")
        let library = LlamaModelLibrary(directory: folders.own, readOnlyDirectories: [folders.development], files: [other], catalogue: folders.catalogue())
        let entries = await library.entries()
        #expect(entries.map(\.id) == ["small-1b", "file-small-1b-q4_k_m", "file-my-own-7b"])
        #expect(entries[2].isImported && entries[2].name == "My-Own-7B" && entries[2].contextTokens == LlamaModelLibrary.importedContextTokens)
        #expect(await library.state(of: "file-my-own-7b") == .ready && library.modelFile(for: "file-my-own-7b")?.file == other)
        #expect(library.modelFile(for: "small-1b")?.file.lastPathComponent == "Small-1B-Q4_K_M.gguf")
    }

    @Test func importCopiesAGGUFFileIntoTheAppsFolder() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let library = LlamaModelLibrary(directory: folders.own, catalogue: folders.catalogue())
        let changes = library.changes()
        let source = try folders.gguf(folders.elsewhere.appendingPathComponent("My-Own-7B.gguf"), payload: "other weights")
        let entry = try await library.importModel(at: source)
        #expect(entry.id == "file-my-own-7b" && entry.isImported && entry.downloadBytes == 21)
        #expect(FileManager.default.contentsEqual(atPath: source.path, andPath: folders.own.appendingPathComponent("My-Own-7B.gguf").path))
        #expect(await library.state(of: entry.id) == .ready)
        var seen: ModelChange?
        for await change in changes { seen = change; break }
        #expect(seen == ModelChange(id: "file-my-own-7b", state: .ready, listChanged: true))
        // A catalogue model's file is recognised, and checked against the catalogue's hash.
        let known = try await library.importModel(at: try folders.gguf(folders.elsewhere.appendingPathComponent("Small-1B-Q4_K_M.gguf")))
        #expect(known.id == "small-1b" && !known.isImported)
        #expect(await library.state(of: "small-1b") == .ready)
        // Deleting removes the copy, never the original.
        try await library.delete("file-my-own-7b")
        #expect(await library.entries().map(\.id) == ["small-1b"])
        #expect(FileManager.default.fileExists(atPath: source.path) && !FileManager.default.fileExists(atPath: folders.own.appendingPathComponent("My-Own-7B.gguf").path))
    }

    /// A file named like an installed model, with other contents: it is refused, and the installed model is as it was.
    @Test func aWrongFileNamedLikeAnInstalledModelLeavesThatModelReady() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let library = LlamaModelLibrary(directory: folders.own, catalogue: folders.catalogue(payload: "the real weights"))
        let good = try folders.gguf(folders.elsewhere.appendingPathComponent("Small-1B-Q4_K_M.gguf"), payload: "the real weights")
        _ = try await library.importModel(at: good)
        #expect(await library.state(of: "small-1b") == .ready)
        let other = folders.elsewhere.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let wrong = try folders.gguf(other.appendingPathComponent("Small-1B-Q4_K_M.gguf"), payload: "the fake weights")
        await #expect(throws: ModelFailure.self) { try await library.importModel(at: wrong) }
        #expect(await library.state(of: "small-1b") == .ready)
        #expect(FileManager.default.contentsEqual(atPath: good.path, andPath: folders.own.appendingPathComponent("Small-1B-Q4_K_M.gguf").path))
    }

    /// A copy that was cut short (the app ended under it) is under a name of its own: never a model, and gone with the next import.
    @Test func aCopyThatWasCutShortIsNoModel() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let library = LlamaModelLibrary(directory: folders.own, catalogue: folders.catalogue())
        try FileManager.default.createDirectory(at: folders.own, withIntermediateDirectories: true)
        let leftover = folders.own.appendingPathComponent(".My-Own-7B.gguf.importing")
        try Data("GGUF half of".utf8).write(to: leftover)
        library.scan()
        #expect(await library.entries().allSatisfy { $0.id != "file-my-own-7b" })
        let source = try folders.gguf(folders.elsewhere.appendingPathComponent("My-Own-7B.gguf"), payload: "other weights")
        _ = try await library.importModel(at: source)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folders.own.path) == ["My-Own-7B.gguf"])
        // Imported once more over itself: the one that is there is replaced whole.
        _ = try await library.importModel(at: source)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folders.own.path) == ["My-Own-7B.gguf"])
        #expect(FileManager.default.contentsEqual(atPath: source.path, andPath: folders.own.appendingPathComponent("My-Own-7B.gguf").path))
    }

    @Test func whatIsNoModelFileIsRefused() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let library = LlamaModelLibrary(directory: folders.own, catalogue: folders.catalogue(payload: "the real weights"))
        let text = folders.elsewhere.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        await #expect(throws: ModelFailure.unreadable("it is not a GGUF file.")) { try await library.importModel(at: text) }
        let fake = folders.elsewhere.appendingPathComponent("fake.gguf")
        try Data("NOPE and more".utf8).write(to: fake)
        await #expect(throws: ModelFailure.unreadable("it is not a GGUF file.")) { try await library.importModel(at: fake)  }
        // The catalogue's name and size with other contents: the checksum says so.
        let wrong = try folders.gguf(folders.elsewhere.appendingPathComponent("Small-1B-Q4_K_M.gguf"), payload: "the fake weights")
        do {
            _ = try await library.importModel(at: wrong)
            Issue.record("a file with the wrong checksum was imported")
        } catch let failure as ModelFailure {
            #expect(failure.message.contains("checksum does not match"))
        }
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folders.own.path)) ?? [] == [])
        #expect(await library.entries().map(\.id) == ["small-1b"])
    }

    @Test func aFileOutsideTheAppsFolderIsNeverDeleted() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let file = try folders.gguf(folders.development.appendingPathComponent("Small-1B-Q4_K_M.gguf"))
        let library = LlamaModelLibrary(directory: folders.own, readOnlyDirectories: [folders.development], catalogue: folders.catalogue())
        do {
            try await library.delete("small-1b")
            Issue.record("deleted a file of a folder that is only read")
        } catch let failure as ModelFailure {
            #expect(failure.message.contains(file.path))
        }
        #expect(FileManager.default.fileExists(atPath: file.path) && library.modelFile(for: "small-1b") != nil)
    }

    @Test func theRuntimeLooksWhereItSays() throws {
        let folders = try Folders()
        defer { folders.remove() }
        let file = try folders.gguf(folders.elsewhere.appendingPathComponent("My-Own-7B.gguf"))
        let library = LlamaRuntime.library(home: folders.root.path, environment: ["DUCKDB_APP_MODELS_DIR": folders.development.path, "DUCKDB_APP_MODEL_PATH": file.path])
        #if canImport(Darwin)
        #expect(library.directory.path == folders.root.path + "/Library/Application Support/DuckDB/Models")
        #elseif os(Windows)
        #expect(library.directory.path == folders.root.appendingPathComponent("AppData/Local/DuckDB/Models").path)
        #else
        #expect(library.directory.path == folders.root.path + "/.local/share/duckdb-app/Models")
        #endif
        #expect(library.readOnlyDirectories == [folders.development] && library.files == [file] && library.modelFile(for: "file-my-own-7b")?.file == file)
        #expect(LlamaRuntime.helper(environment: ["DUCKDB_APP_LLAMA_SERVER": Rig.fake.path]) == Rig.fake)
    }
}

/// The list of models as the window shows it (the same model the window has), over the files that are really there.
@Suite @MainActor struct TheListOfModelsOverTheFiles {
    private func settings() -> AskSettings {
        let name = "assistant-llama-list-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: name)!
        store.removePersistentDomain(forName: name)
        return AskSettings(store: store)
    }
    private func loaded(_ library: LlamaModelLibrary, _ settings: AskSettings) async -> ModelSetupModel {
        let setup = ModelSetupModel(library: library, settings: settings)
        await setup.reload()
        return setup
    }

    /// A computer whose helper computes on the processor: the smallest model is the offer and says what it is, the
    /// larger ones say that they will be slow, and nothing else about them changes (they can be downloaded and used).
    @Test func whereTheProcessorComputesTheSmallestModelIsOfferedAndTheLargerOnesSaySo() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let setup = await loaded(LlamaModelLibrary(directory: folders.own, physicalMemory: 64 << 30, compute: .processor, cores: 12), settings())
        #expect(setup.rows.map(\.id) == ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"] && setup.offer?.id == "qwen3.5-4b" && setup.smallMacNote == nil)
        for row in setup.rows.dropLast() {
            #expect(row.slow == .processor && !row.isRecommended && row.fits && row.status == "Will be slow on this computer", "\(row.id)")
            #expect(row.summary == "Answers better than a smaller model, but slowly: dux computes models on the processor of this Mac, not on a graphics processor.", "\(row.id)")
            #expect(row.controls().primary?.isEnabled == true && !row.controls().isProblem, "\(row.id)")
        }
        let small = try #require(setup.rows.last)
        #expect(small.isRecommended && small.slow == nil && small.status.isEmpty)
        #expect(small.summary == "The quickest model on this Mac. It gets queries wrong more often than the larger ones.")
        // In the words of the window for Windows.
        #expect(AppPlatform.windows([]).here(setup.rows[0].status) == "Will be slow on this computer" && AppPlatform.windows([]).here(small.summary).hasPrefix("The quickest model on this computer."))
        // The same computer with a graphics processor that takes whole models: the catalogue's words, as they were.
        let fast = await loaded(LlamaModelLibrary(directory: folders.own, physicalMemory: 64 << 30, compute: .sharedGraphics, cores: 12), settings())
        #expect(fast.offer?.id == "qwen3.5-35b-a3b" && fast.rows.allSatisfy { $0.slow == nil && $0.summary == $0.entry.summary })
        #expect(fast.rows.last?.status == "Below the recommended minimum: expect wrong answers" && fast.rows.dropLast().allSatisfy(\.status.isEmpty))
        // With little memory nothing is offered there either, and the model that does not fit says that, not that it is slow.
        let little = await loaded(LlamaModelLibrary(directory: folders.own, physicalMemory: 8 << 30, compute: .processor, cores: 8), settings())
        #expect(little.offer == nil && little.smallMacNote != nil && little.rows.first?.status == "Needs more memory than this Mac has")
    }

    /// Where a helper finds out what it computes on when it loads a model (Windows), the advice goes by what it
    /// found: the card with the memory it said it had, and how much of the loaded model went on it. A fact about
    /// the model that was loaded, a bound for the others, and beyond that the card's memory against what a model
    /// needs. Nothing is claimed that was not found: before the first loading, and of a card whose memory is not known.
    @Test func theAdviceGoesByWhatTheHelperFoundOnAGraphicsCard() throws {
        let entries = LlamaCatalogue.models.map(\.entry)
        let small = try #require(entries.first { $0.id == "qwen3.5-4b" }), nine = try #require(entries.first { $0.id == "qwen3.5-9b" })
        let gigabyte: UInt64 = 1 << 30
        let features = "system_info: n_threads = 8 | CPU : SSE3 = 1 | AVX2 = 1 |"
        /// What the helper for graphics cards says after loading a model on a card that has so much free.
        func found(_ free: Int?, _ some: Int, of all: Int = 33, model: ModelEntry? = nil) -> LlamaAcceleration {
            var found = LlamaAcceleration.read(["x: using device Vulkan0 (A Card) (unknown id) - " + (free.map { "\($0) MiB free" } ?? "unknown"), "load_tensors: offloaded \(some)/\(all) layers to GPU", features], forGraphics: true)
            found.model = (model ?? small).downloadBytes
            return found
        }
        func compute(_ remembered: LlamaAcceleration?) -> ModelCompute { LlamaRuntime.compute(build: .processor, graphics: .chosen, remembered: remembered) }
        struct Case { var name: String; var memory: UInt64 = 32; var cores = 8; var compute: ModelCompute; var offered: String; var slow: [String: ModelChoice.Slow] }
        let none = LlamaAcceleration.read(["ggml_vulkan: No devices found.", features], forGraphics: true)
        let larger: [String: ModelChoice.Slow] = ["qwen3.5-35b-a3b": .partly, "qwen3.5-27b": .partly, "qwen3.5-9b": .partly]
        let cases = [
            // No card: the helper said so. The processor's advice, as a fact.
            Case(name: "no card", compute: compute(none), offered: "qwen3.5-4b", slow: ["qwen3.5-35b-a3b": .processor, "qwen3.5-27b": .processor, "qwen3.5-9b": .processor]),
            // Never loaded: the processor's advice, and of the larger ones that it is not known.
            Case(name: "never loaded", compute: compute(nil), offered: "qwen3.5-4b", slow: ["qwen3.5-35b-a3b": .unknown, "qwen3.5-27b": .unknown, "qwen3.5-9b": .unknown]),
            Case(name: "never loaded, 4 cores", cores: 4, compute: compute(nil), offered: "qwen3.5-4b", slow: ["qwen3.5-9b": .unknown, "qwen3.5-4b": .unknown].merging(["qwen3.5-35b-a3b": .unknown, "qwen3.5-27b": .unknown]) { a, _ in a }),
            // 6 GB (a laptop's card), the smallest model whole on it: it is the offer, and no larger one fits the card.
            Case(name: "6 GB", compute: compute(found(5_862, 33)), offered: "qwen3.5-4b", slow: larger),
            // The same card took only a part of the smallest: still the offer and no slower than the processor alone
            // (with the cores the speed was measured on); with fewer cores it is said to be partly on the card.
            Case(name: "6 GB, 25 of 33", compute: compute(found(5_862, 25)), offered: "qwen3.5-4b", slow: larger),
            Case(name: "6 GB, 25 of 33, 4 cores", cores: 4, compute: compute(found(5_862, 25)), offered: "qwen3.5-4b", slow: larger.merging(["qwen3.5-4b": .partly]) { a, _ in a }),
            // 12 GB: the 9B fits whole, by the card's memory (it was the 4B that was loaded).
            Case(name: "12 GB", compute: compute(found(11_962, 33)), offered: "qwen3.5-9b", slow: ["qwen3.5-35b-a3b": .partly, "qwen3.5-27b": .partly]),
            // … and when it was the 9B that was loaded and only a part of it went on the card, that is what holds.
            Case(name: "12 GB, the 9B partly", compute: compute(found(11_962, 30, of: 41, model: nine)), offered: "qwen3.5-4b", slow: larger),
            // 24 GB: the 27B.
            Case(name: "24 GB", memory: 64, cores: 16, compute: compute(found(23_028, 33)), offered: "qwen3.5-27b", slow: ["qwen3.5-35b-a3b": .partly]),
            // The computer's memory stays the bound.
            Case(name: "24 GB, 16 GB of memory", memory: 16, compute: compute(found(23_028, 33)), offered: "qwen3.5-9b", slow: [:]),
            // A card that did not say its memory: the loaded model is known, the larger ones are not.
            Case(name: "memory not said", compute: compute(found(nil, 33)), offered: "qwen3.5-4b", slow: ["qwen3.5-35b-a3b": .unknown, "qwen3.5-27b": .unknown, "qwen3.5-9b": .unknown]),
            Case(name: "memory not said, partly", compute: compute(found(nil, 25)), offered: "qwen3.5-4b", slow: larger),
            // What an earlier version kept (no memory, no model): a card is in use, and nothing more is known.
            Case(name: "kept by an earlier version", compute: compute(LlamaAcceleration(device: "A Card", offloaded: 33, layers: 33)), offered: "qwen3.5-4b",
                 slow: ["qwen3.5-35b-a3b": .unknown, "qwen3.5-27b": .unknown, "qwen3.5-9b": .unknown]),
        ]
        for one in cases {
            let hardware = ModelHardware(physicalMemory: one.memory * gigabyte, cores: one.cores, compute: one.compute)
            #expect(ModelChoice.recommended(among: entries, on: hardware)?.id == one.offered, "\(one.name)")
            var slow: [String: ModelChoice.Slow] = [:]
            for entry in entries { slow[entry.id] = ModelChoice.slowness(of: entry, among: entries, on: hardware) }
            #expect(slow == one.slow, "\(one.name)")
        }
        // What is read and what it becomes.
        #expect(found(5_862, 25).memory == 5_862 << 20 && found(nil, 25).memory == nil && none.memory == nil)
        #expect(compute(found(5_862, 25)) == .graphics(.init(name: "A Card", memory: 5_862 << 20, seen: .init(fileBytes: small.downloadBytes, layers: .some))))
        #expect(compute(none) == .processor && compute(nil) == .undetermined && ModelCompute.undetermined.isProcessorOnly)
        #expect(ModelCompute.undetermined.expected == "will run on a graphics card if one can be used, otherwise on the processor")
        // Only the helper for graphics cards that will be started is asked; no layers for a card is the processor.
        #expect(LlamaRuntime.compute(build: .processor, graphics: .none, remembered: found(11_962, 33)) == .processor)
        #expect(LlamaRuntime.compute(build: .sharedGraphics) == .sharedGraphics && LlamaRuntime.compute(build: .processor, graphics: .cannotStart) == .processor)
        #expect(LlamaRuntime.compute(build: .sharedGraphics, layers: 0, graphics: .chosen, remembered: found(11_962, 33)) == .processor)

        // The card's memory is what was free when the helper chose it: the most it ever said is kept.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("runs-on-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        found(5_862, 33).remember(in: folder, helper: "helper")
        found(3_100, 20).remember(in: folder, helper: "helper")
        let kept = try #require(LlamaAcceleration.remembered(in: folder, helper: "helper"))
        #expect(kept.memory == 5_862 << 20 && kept.offloaded == 20 && kept.model == small.downloadBytes)
        none.remember(in: folder, helper: "helper")
        #expect(LlamaAcceleration.remembered(in: folder, helper: "helper")?.compute == .processor)
    }

    /// The rows of the list say it in words, and say something else as soon as the helper has found out: a
    /// first loading that shows a card, and a later one that shows none.
    @Test func theListSaysWhatIsKnownOfAGraphicsCardAndFollowsWhatTheHelperFinds() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let library = LlamaModelLibrary(directory: folders.own, physicalMemory: 32 << 30, compute: .undetermined, cores: 8)
        let setup = ModelSetupModel(library: library, settings: settings())
        var changes = 0
        setup.onChange = { changes += 1 }
        setup.start()
        func settled(_ what: String, _ condition: @escaping @MainActor () -> Bool) async throws {
            for _ in 0..<400 where !condition() { try await Task.sleep(nanoseconds: 10_000_000) }
            #expect(condition(), "\(what)")
        }
        try await settled("the list") { setup.isLoaded }
        func row(_ id: String) throws -> ModelSetupModel.Row { try #require(setup.rows.first { $0.id == id }) }
        let windows = AppPlatform.windows([])
        // Before any loading: the processor's advice, and no claim that there is no graphics card.
        let first = try row("qwen3.5-4b")
        #expect(setup.offer?.id == "qwen3.5-4b" && first.slow == nil)
        for id in ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b"] {
            #expect(try row(id).status == "May be slow on this computer", "\(id)")
            #expect(try row(id).summary == "Answers better than a smaller model, but slowly unless a graphics card can take all of it. dux finds that out when it loads a model.", "\(id)")
        }
        #expect(windows.here(try row("qwen3.5-4b").summary) == "The quickest model on this computer. It gets queries wrong more often than the larger ones.")

        // The first loading shows a card with 12 GB that took the whole of the smallest model: the list changes.
        let small = first.entry
        let before = changes
        library.learn(compute: LlamaAcceleration(device: "A Card", offloaded: 33, layers: 33, memory: 11_962 << 20, model: small.downloadBytes).compute)
        try await settled("the 9B to be the offer") { setup.offer?.id == "qwen3.5-9b" }
        let nine = try row("qwen3.5-9b")
        #expect(changes > before && nine.slow == nil && nine.summary == nine.entry.summary)
        for id in ["qwen3.5-35b-a3b", "qwen3.5-27b"] {
            #expect(try row(id).status == "Will be slow on this computer", "\(id)")
            #expect(try row(id).summary == "Answers better than a smaller model, but slowly: it is larger than the memory of the graphics processor, so part of it is computed on the processor.", "\(id)")
        }
        // The same again changes nothing and tells nobody.
        let told = changes
        library.learn(compute: library.compute)
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(changes == told)

        // A later loading shows no card (the driver is gone, say): the processor's advice, now as a fact.
        library.learn(compute: .processor)
        try await settled("the 4B to be the offer again") { setup.offer?.id == "qwen3.5-4b" }
        for id in ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b"] {
            #expect(try row(id).status == "Will be slow on this computer", "\(id)")
            #expect(windows.here(try row(id).summary) == "Answers better than a smaller model, but slowly: dux computes models on the processor of this computer, not on a graphics processor.", "\(id)")
        }

        // A card with 6 GB that took 25 of the 33 layers of the smallest model: that model stays the offer and is
        // not called slow; every larger one is partly on the processor, and says so.
        let partly = "Answers better than a smaller model, but slowly: it is larger than the memory of the graphics processor, so part of it is computed on the processor."
        library.learn(compute: LlamaAcceleration(device: "A Card", offloaded: 25, layers: 33, memory: 5_862 << 20, model: small.downloadBytes).compute)
        try await settled("the larger models to be partly on the card") { setup.rows.first?.slow == .partly }
        let six = try row("qwen3.5-4b")
        #expect(setup.offer?.id == "qwen3.5-4b" && six.slow == nil && six.status.isEmpty)
        for id in ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b"] {
            #expect(try row(id).status == "Will be slow on this computer", "\(id)")
            #expect(try row(id).summary == partly, "\(id)")
        }
        // A card with 24 GB: the 27B is the offer, the 9B is whole on it too, and only the largest is not.
        library.learn(compute: LlamaAcceleration(device: "A Card", offloaded: 33, layers: 33, memory: 23_028 << 20, model: small.downloadBytes).compute)
        try await settled("the 27B to be the offer") { setup.offer?.id == "qwen3.5-27b" }
        let large = try row("qwen3.5-35b-a3b"), middle = try row("qwen3.5-9b")
        #expect(large.status == "Will be slow on this computer" && large.summary == partly && middle.slow == nil && middle.status.isEmpty)
    }

    /// A model that was chosen stays chosen, whatever is offered now; with none chosen, the offered one is taken.
    @Test func aChosenModelStaysWhenAnotherIsOffered() async {
        let ids = MockModelLibrary.catalogue.map(\.id)
        let library = MockModelLibrary(physicalMemory: 64 << 30, ready: Set(ids))
        library.compute = .processor
        let kept = settings()
        kept.chosenModel = ids[1]
        let setup = ModelSetupModel(library: library, settings: kept)
        await setup.reload()
        #expect(setup.recommended?.id == ids[0] && setup.activeModel?.id == ids[1] && kept.chosenModel == ids[1])
        #expect(setup.rows.map(\.status) == ["Ready", "In use", "Ready"] && setup.rows.map(\.slow) == [nil, .processor, .processor])
        let fresh = settings()
        let first = ModelSetupModel(library: library, settings: fresh)
        await first.reload()
        #expect(first.activeModel?.id == ids[0] && fresh.chosenModel == ids[0])
    }

    /// The memory sizes between and beyond the steps: what is offered, listed and said, and nothing fails at none or at an absurd amount.
    @Test func oddMemorySizesAreOfferedAndListedByTheSameRule() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let entries = LlamaCatalogue.models.map(\.entry)
        let cases: [(UInt64, String?, [String])] = [
            (0, nil, ["qwen3.5-9b", "qwen3.5-4b"]), (12 << 30, nil, ["qwen3.5-9b", "qwen3.5-4b"]),
            (18 << 30, "qwen3.5-9b", ["qwen3.5-9b", "qwen3.5-4b"]), (24 << 30, "qwen3.5-9b", ["qwen3.5-9b", "qwen3.5-4b"]),
            (36 << 30, "qwen3.5-27b", ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"]),
            (40 << 30, "qwen3.5-27b", ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"]),
            (96 << 30, "qwen3.5-35b-a3b", ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"]),
            (128 << 30, "qwen3.5-35b-a3b", ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"]),
            (.max, "qwen3.5-35b-a3b", ["qwen3.5-35b-a3b", "qwen3.5-27b", "qwen3.5-9b", "qwen3.5-4b"]),
        ]
        for (memory, offered, listed) in cases {
            #expect(ModelChoice.recommended(among: entries, on: .sharedGraphics(physicalMemory: memory))?.id == offered, "\(memory)")
            let setup = await loaded(LlamaModelLibrary(directory: folders.own, physicalMemory: memory, compute: .sharedGraphics), settings())
            #expect(setup.rows.map(\.id) == listed && setup.offer?.id == offered && setup.activeModel == nil, "\(memory): \(setup.rows.map(\.id))")
            // Whatever is offered can run, and what cannot run cannot be downloaded.
            #expect(setup.rows.allSatisfy { !$0.isRecommended || $0.fits }, "\(memory)")
            #expect((setup.smallMacNote != nil) == (offered == nil) && !setup.memoryLine.isEmpty, "\(memory): \(setup.smallMacNote ?? "")")
        }
        #expect(await loaded(LlamaModelLibrary(directory: folders.own, physicalMemory: 12 << 30, compute: .sharedGraphics), settings()).smallMacNote
                == "This Mac has 12 GB of memory. The models that answer reliably need 16 GB or more, so none is offered here. The SQL editor and the terminal work as always.")
    }

    /// Part of a larger model's download on a Mac the model cannot run on: it is listed so that it can be given up,
    /// not so that the rest of 22 GB is fetched. Given up, it is gone from the list.
    @Test func aBegunDownloadOfAModelThatCannotRunHereCanOnlyBeGivenUp() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let model = try #require(LlamaCatalogue.models.first { $0.entry.id == "qwen3.5-35b-a3b" })
        let partial = LlamaModelDownload.partialFile(of: model, in: folders.own)
        try Data("GGUF and some".utf8).write(to: partial)
        var download = LlamaDownloadSettings()
        download.address = { _ in URL(string: "http://127.0.0.1:9/never")! }
        download.retries = 0
        let library = LlamaModelLibrary(directory: folders.own, physicalMemory: 16 << 30, downloadSettings: download)
        let setup = await loaded(library, settings())
        setup.start()
        let row = try #require(setup.rows.first { $0.id == model.entry.id })
        #expect(!row.fits && row.state == .downloading(received: 13, total: model.entry.downloadBytes, isPaused: true))
        #expect(row.status == "Needs more memory than this Mac has. 1 KB of its download are kept." && !row.canDownload, "\(row.status)")
        #expect(setup.rows.first { $0.id == "qwen3.5-9b" }?.canDownload == true)
        setup.download(model.entry.id)
        try await Task.sleep(nanoseconds: 200_000_000)
        #expect(!library.hasTransfer(model.entry.id) && setup.rows.first { $0.id == model.entry.id }?.state == row.state)
        await setup.delete(model.entry.id)
        for _ in 0..<12_000 where setup.rows.contains(where: { $0.id == model.entry.id }) { try await Task.sleep(nanoseconds: 5_000_000) }
        #expect(setup.rows.map(\.id) == ["qwen3.5-9b", "qwen3.5-4b"] && !FileManager.default.fileExists(atPath: partial.path))
    }

    /// The chosen model's file is taken away while the app runs (in the Finder), or the chosen model is one this
    /// version no longer has: looked at again, the list says so, and the choice falls to a model that is there, or to none.
    @Test func aChosenModelWhoseFileIsGoneIsNoLongerInUse() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let file = try folders.gguf(folders.own.appendingPathComponent("Small-1B-Q4_K_M.gguf"))
        // (A Mac of 16 GB, whatever this one has: the catalogue's model is offered from there, and the offer is asked for below.)
        let library = LlamaModelLibrary(directory: folders.own, physicalMemory: 16 << 30, catalogue: folders.catalogue())
        let kept = settings()
        let setup = await loaded(library, kept)
        #expect(setup.activeModel?.id == "small-1b" && kept.chosenModel == "small-1b" && setup.rows.first?.status == "In use")
        try FileManager.default.removeItem(at: file)
        #expect(library.modelFile(for: "small-1b") == nil)
        await setup.reload()
        #expect(setup.activeModel == nil && kept.chosenModel == nil && setup.rows.first?.state == .notDownloaded && setup.offer?.id == "small-1b")
        // A choice of a model that is not in the catalogue any more, with another one ready: that one answers.
        try folders.gguf(file)
        kept.chosenModel = "a-model-of-an-earlier-version"
        let later = await loaded(library, kept)
        #expect(later.activeModel?.id == "small-1b" && kept.chosenModel == "small-1b")
        // And with none ready: no model, no stored choice, the offer.
        try FileManager.default.removeItem(at: file)
        kept.chosenModel = "a-model-of-an-earlier-version"
        let none = await loaded(library, kept)
        #expect(none.activeModel == nil && kept.chosenModel == nil && none.offer?.id == "small-1b")
    }
}
