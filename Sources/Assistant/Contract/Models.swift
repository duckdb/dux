// The models a person can have on this Mac, and what the app may do with them: the first half
// of the Assistant contract (the second is Session.swift). Nothing here knows how a model is
// run: a runtime (llama.cpp or another) implements `ModelLibrary` and `Assistant`, the app
// and its tests work against the protocols, `AssistantMock` stands in until there is one.
import Foundation

/// The app's name, in one place: every sentence that says it reads it from here. (dux, short for
/// "DuckDB User eXperience"; DuckDB is the database inside. `AppIdentity` in LauncherCore has the same.)
public enum AppName {
    public static let display = "dux"
}

/// How much memory a Mac has, in the steps models are recommended for.
public enum MemoryTier: Int, Codable, Sendable, Comparable, CaseIterable {
    /// (48 GB is a step of its own: Macs are sold with it, and a model that needs well over
    /// half of 32 GB runs there with room to spare.)
    case gb8 = 8, gb16 = 16, gb32 = 32, gb48 = 48, gb64 = 64

    public static func < (a: MemoryTier, b: MemoryTier) -> Bool { a.rawValue < b.rawValue }

    /// The tier of a Mac with this much memory (a 24 GB Mac is of the 16 GB tier, a 36 GB
    /// Mac of the 32 GB tier; anything under 16 GB is of the lowest).
    public static func tier(forPhysicalMemory bytes: UInt64) -> MemoryTier {
        let gigabytes = Double(bytes) / Double(1 << 30)
        // (A Mac sold as "16 GB" reports a little less than 16 GiB on some configurations.)
        return allCases.last { Double($0.rawValue) <= gigabytes + 0.5 } ?? .gb8
    }

    public var title: String { "\(rawValue) GB" }
}

/// What the model's helper computes on. Whether an answer comes in seconds or in minutes depends on this
/// far more than on how much memory there is.
public enum ModelCompute: Sendable, Equatable {
    /// The processor only: no part of a model is on a graphics processor.
    case processor
    case graphics(Graphics)
    /// Not known yet: the helper finds out whether a graphics card can be used when it first loads a model
    /// (Windows, before that first loading). Advice goes by the processor until then, and says that it does.
    case undetermined

    public struct Graphics: Sendable, Equatable {
        /// What it is called, where that is known ("Apple M4 Pro").
        public var name: String?
        /// The memory the graphics processor has of its own, in bytes. `nil`: it shares the computer's
        /// (Apple silicon), or how much it has is not known.
        public var memory: UInt64?
        /// How much of a model it is given.
        public var layers: Layers
        /// What a helper found when it loaded a model on it; `nil`: nothing was loaded, the rest is what the
        /// system says.
        public var seen: Seen?

        public init(name: String? = nil, memory: UInt64? = nil, layers: Layers = .all, seen: Seen? = nil) {
            self.name = name
            self.memory = memory
            self.layers = layers
            self.seen = seen
        }
    }

    /// One loading of a model on a graphics processor, as its helper reported it: a fact about that model, and
    /// no more than a bound for the others (a larger model takes no less of the card's memory).
    public struct Seen: Sendable, Equatable {
        /// The size of the model's file, which is how the model is known again; 0: not known.
        public var fileBytes: Int64
        /// How much of it went on the graphics processor.
        public var layers: Layers

        public init(fileBytes: Int64, layers: Layers) {
            self.fileBytes = fileBytes
            self.layers = layers
        }
    }

    public enum Layers: Sendable, Equatable {
        case all
        /// A part: the rest is computed on the processor.
        case some
        /// The graphics processor is there and was given nothing.
        case none

        /// From what a helper says after loading a model: so many of its layers are on the graphics processor.
        public init(onGraphics: Int, of total: Int) {
            self = onGraphics <= 0 ? .none : (onGraphics >= total ? .all : .some)
        }
    }

    /// A graphics processor that shares the computer's memory and takes the whole model: a Mac with Apple silicon.
    public static let sharedGraphics = ModelCompute.graphics(Graphics())

    public var isProcessorOnly: Bool {
        switch self {
        case .processor, .undetermined: return true
        case .graphics(let graphics): return graphics.layers == .none
        }
    }

    /// Where a model will compute, said before any helper has loaded one: "will run on Apple M3 Max", "will run
    /// on the processor". An expectation, and worded as one; what a helper says after loading takes its place.
    public var expected: String {
        if self == .undetermined { return "will run on a graphics card if one can be used, otherwise on the processor" }
        guard case .graphics(let graphics) = self, graphics.layers != .none else { return "will run on the processor" }
        let name = graphics.name ?? "the graphics processor"
        return graphics.layers == .all ? "will run on \(name)" : "will run partly on \(name), the rest on the processor"
    }
}

/// The computer, as far as it decides which model to offer: a value, so that the decision can be
/// tested for computers other than the one at hand.
public struct ModelHardware: Sendable, Equatable {
    /// In bytes.
    public var physicalMemory: UInt64
    public var cores: Int
    public var compute: ModelCompute

    public init(physicalMemory: UInt64, cores: Int, compute: ModelCompute) {
        self.physicalMemory = physicalMemory
        self.cores = cores
        self.compute = compute
    }

    /// A Mac with Apple silicon and this much memory.
    public static func sharedGraphics(physicalMemory: UInt64, cores: Int = ModelChoice.measuredCores) -> ModelHardware {
        ModelHardware(physicalMemory: physicalMemory, cores: cores, compute: .sharedGraphics)
    }
}

/// One model of the catalogue, or one the person imported.
public struct ModelEntry: Codable, Sendable, Equatable, Identifiable {
    /// Stable across versions of the catalogue: the chosen model is remembered by it.
    public var id: String
    public var name: String
    public var publisher: String
    /// The licence's name as its publisher writes it ("Apache 2.0"), and where it can be read.
    public var licence: String
    public var licenceURL: String?
    /// The bytes that are downloaded and kept on disk.
    public var downloadBytes: Int64
    /// The memory the model needs while it answers (weights, context, working memory).
    public var memoryBytes: Int64
    /// The smallest Mac it is recommended for.
    public var recommendedTier: MemoryTier
    /// How many tokens the model can keep in mind: the brief, the conversation, tool results.
    public var contextTokens: Int
    /// One sentence about what it is good at, for the list.
    public var summary: String
    /// The person brought the file (Import…): it is not in the catalogue and cannot be downloaded again.
    public var isImported: Bool
    /// Where the download comes from, as a person reads it ("huggingface.co/unsloth/…"); `nil`: not said.
    public var source: String?

    public init(id: String, name: String, publisher: String, licence: String, licenceURL: String? = nil, downloadBytes: Int64, memoryBytes: Int64,
                recommendedTier: MemoryTier, contextTokens: Int, summary: String = "", isImported: Bool = false, source: String? = nil) {
        self.id = id
        self.name = name
        self.publisher = publisher
        self.licence = licence
        self.licenceURL = licenceURL
        self.downloadBytes = downloadBytes
        self.memoryBytes = memoryBytes
        self.recommendedTier = recommendedTier
        self.contextTokens = contextTokens
        self.summary = summary
        self.isImported = isImported
        self.source = source
    }
}

/// Why a model is not usable.
public enum ModelFailure: Error, Sendable, Equatable {
    /// The download broke off; what arrived is kept and `download` goes on from there.
    case network(String)
    /// The file is not what the catalogue says (its checksum differs): it was removed.
    case verification
    case diskFull
    /// The disk has no room for the download, said before it begins: the bytes it needs
    /// (with a margin that stays free) and the bytes that are free.
    case noRoom(needed: Int64, available: Int64)
    /// Not a model file this runtime reads.
    case unreadable(String)
    case other(String)

    public var message: String {
        switch self {
        case .network(let text): return "The download stopped: \(text)"
        case .verification: return "The downloaded file was damaged and has been removed."
        case .diskFull: return "There is not enough room on the disk."
        case .noRoom(let needed, let available):
            return "There is not enough room on the disk: the download needs \(ByteText.size(needed)) free, and \(ByteText.size(available)) are."
        case .unreadable(let text): return "This file cannot be used as a model: \(text)"
        case .other(let text): return text
        }
    }
}

/// Where a model is between the catalogue and being usable.
public enum ModelState: Sendable, Equatable {
    case notDownloaded
    /// Bytes on disk of the bytes expected. `isPaused`: nothing is being transferred (the
    /// person paused it, or the app was quit); `download` resumes from `received`.
    case downloading(received: Int64, total: Int64, isPaused: Bool)
    /// The whole file is there and is being checked against the catalogue's checksum.
    case verifying
    case ready
    /// `received` is what is kept for a resume (0 when nothing is).
    case failed(ModelFailure, received: Int64)

    public var isReady: Bool { self == .ready }

    /// 0...1 while downloading, else `nil`.
    public var fraction: Double? {
        if case .downloading(let received, let total, _) = self, total > 0 { return min(1, Double(received) / Double(total)) }
        return nil
    }
}

/// The models on this Mac. Implemented by the runtime's side (files under Application
/// Support, a downloader that resumes); every function may be called from any thread.
public protocol ModelLibrary: AnyObject, Sendable {
    /// The memory of this Mac, in bytes (a test says something else).
    var physicalMemory: UInt64 { get }
    /// This Mac as the choice of a model sees it: its memory, its cores and what the helper computes on.
    var hardware: ModelHardware { get }
    /// The catalogue and what was imported, in the order to list them.
    func entries() async -> [ModelEntry]
    func state(of id: String) async -> ModelState
    /// Every change of any model's state from now on. One stream per call; ends never.
    func changes() -> AsyncStream<ModelChange>
    /// Starts the download, or goes on with one that was paused or broke off. Returns at once;
    /// the states arrive through `changes()`: downloading, verifying, ready or failed.
    func download(_ id: String) async
    /// Stops transferring and keeps what arrived.
    func pause(_ id: String) async
    /// Removes the file (and a partial download). An imported model is gone from the list.
    func delete(_ id: String) async throws
    /// Takes a model file the person has (GGUF, for the llama.cpp runtime): checked, copied
    /// into the library, listed as ready. Throws `ModelFailure`.
    func importModel(at file: URL) async throws -> ModelEntry
}

public struct ModelChange: Sendable, Equatable {
    public var id: String
    public var state: ModelState
    /// The list itself changed (an import, an imported model deleted): read `entries()` again.
    public var listChanged: Bool
    public init(id: String, state: ModelState, listChanged: Bool = false) {
        self.id = id
        self.state = state
        self.listChanged = listChanged
    }
}

public enum ModelChoice {
    /// The smallest tier whose models write SQL well enough to be offered. Measured: the
    /// model of the 8 GB tier was too weak, so nothing is recommended below 16 GB, and a
    /// smaller Mac is told so plainly instead of being given a model that answers wrongly.
    public static let minimumTier = MemoryTier.gb16

    /// A model of the catalogue that is below what is recommended at all.
    public static func isBelowMinimum(_ entry: ModelEntry) -> Bool { !entry.isImported && entry.recommendedTier < minimumTier }

    /// The processor cores of the computer the speed without a graphics processor was measured on. There the
    /// smallest model read 85 to 90 tokens a second and wrote 14 (the first question of a conversation, 6,000 to
    /// 7,000 tokens of instructions, took 80 seconds), and the next larger one took twice as long.
    public static let measuredCores = 8

    /// Of the memory a graphics processor has of its own, the part a model may take: the rest is the screen's
    /// and other programs'. (Not measured: a careful guess.)
    public static func graphicsRoom(_ memory: UInt64) -> UInt64 { memory / 10 * 9 }

    /// Why a model answers slowly on a computer.
    public enum Slow: Sendable, Equatable {
        /// It is computed on the processor.
        case processor
        /// It is larger than what the graphics processor can take, so part of it is computed on the processor.
        case partly
        /// Whether a graphics processor takes it whole is not known: no model was loaded yet, or what was loaded
        /// says nothing about this one. It is slow unless one does.
        case unknown
    }

    /// How much of a model a graphics processor takes.
    public enum OnGraphics: Sendable, Equatable {
        case whole
        case partly
        /// Not known: a card whose memory nobody said, and a loading that does not settle it for this model.
        case unknown
    }

    /// How much of this model the graphics processor of the computer takes; `nil`: there is none that is given
    /// anything. A loading that a helper reported decides for the model that was loaded, and bounds the others:
    /// a larger model than one that went partly is partly too, a smaller one than one that went whole is whole.
    /// Beyond that the card's memory decides, against what the model needs; where the memory is not known and a
    /// loading was seen, nothing is claimed. (A graphics processor that shares the computer's memory and has
    /// loaded nothing takes every model that fits the computer: Apple silicon.)
    public static func onGraphics(_ entry: ModelEntry, on hardware: ModelHardware) -> OnGraphics? {
        guard case .graphics(let graphics) = hardware.compute, graphics.layers != .none else { return nil }
        guard graphics.layers == .all else { return .partly }
        if let seen = graphics.seen, seen.fileBytes > 0 {
            if entry.downloadBytes == seen.fileBytes { return seen.layers == .all ? .whole : .partly }
            if seen.layers != .all, entry.downloadBytes > seen.fileBytes { return .partly }
            if seen.layers == .all, entry.downloadBytes < seen.fileBytes { return .whole }
        }
        if let memory = graphics.memory { return UInt64(max(0, entry.memoryBytes)) <= graphicsRoom(memory) ? .whole : .partly }
        return graphics.seen == nil ? .whole : .unknown
    }

    /// The whole model is computed on a graphics processor: the only way a model larger than the smallest
    /// answers at a pace that is pleasant to work with.
    public static func isWholeOnGraphics(_ entry: ModelEntry, on hardware: ModelHardware) -> Bool {
        onGraphics(entry, on: hardware) == .whole
    }

    /// The smallest model of the catalogue that can run with this much memory.
    private static func smallest(among entries: [ModelEntry], physicalMemory: UInt64) -> ModelEntry? {
        entries.filter { !$0.isImported && fits($0, physicalMemory: physicalMemory) }
            .min { ($0.memoryBytes, $0.downloadBytes, $0.id) < ($1.memoryBytes, $1.downloadBytes, $1.id) }
    }

    /// The model to offer on this computer. Memory is the upper bound, as it always was: nothing is offered
    /// below `minimumTier`, and never a model that does not leave a quarter of the memory to everything else.
    /// Within that, speed decides. Where whole models run on a graphics processor, it is the most capable one
    /// (the most memory needed) of at least `minimumTier` whose recommended tier the computer reaches and that
    /// the graphics processor can take whole. Where no such model does (the helper computes on the processor,
    /// or the graphics processor's memory is too small), it is the smallest model: the only one that answers
    /// at a bearable pace there, although it is right less often. `nil` when nothing is to be offered.
    public static func recommended(among entries: [ModelEntry], on hardware: ModelHardware) -> ModelEntry? {
        let tier = MemoryTier.tier(forPhysicalMemory: hardware.physicalMemory)
        let offered = entries.filter { !$0.isImported && $0.recommendedTier >= minimumTier && $0.recommendedTier <= tier && fits($0, physicalMemory: hardware.physicalMemory) }
        guard !offered.isEmpty else { return nil }
        return offered.filter { isWholeOnGraphics($0, on: hardware) }.max { ($0.memoryBytes, $1.id) < ($1.memoryBytes, $0.id) }
            ?? smallest(among: entries, physicalMemory: hardware.physicalMemory)
    }

    /// Whether, and why, this model answers slowly on this computer; `nil`: it does not, or nothing is known
    /// of it (a model the person brought), or it cannot run here at all. Every model that is not whole on a
    /// graphics processor is slow, except the smallest on a processor with at least `measuredCores` cores (and
    /// the same model where a helper put what it could of it on a card: that is no slower than the processor alone).
    public static func slowness(of entry: ModelEntry, among entries: [ModelEntry], on hardware: ModelHardware) -> Slow? {
        guard !entry.isImported, fits(entry, physicalMemory: hardware.physicalMemory) else { return nil }
        let placed = onGraphics(entry, on: hardware)
        if placed == .whole { return nil }
        let isSmallest = entry.id == smallest(among: entries, physicalMemory: hardware.physicalMemory)?.id
        let isQuickEnough = isSmallest && hardware.cores >= measuredCores
        guard let placed else { return isQuickEnough ? nil : (hardware.compute == .undetermined ? .unknown : .processor) }
        guard case .graphics(let graphics) = hardware.compute, graphics.seen != nil else { return .partly }
        return isQuickEnough ? nil : (placed == .unknown ? .unknown : .partly)
    }

    /// Whether the model can run here at all: it needs no more than three quarters of the memory.
    public static func fits(_ entry: ModelEntry, physicalMemory: UInt64) -> Bool {
        UInt64(max(0, entry.memoryBytes)) <= physicalMemory / 4 * 3
    }

    /// A model of the catalogue that is for a larger Mac than the smallest one that is offered a model.
    public static func isLarger(_ entry: ModelEntry) -> Bool { !entry.isImported && entry.recommendedTier > minimumTier }

    /// The models to list on a Mac with this much memory. The larger models are listed only
    /// where they can run: a Mac they do not fit is shown the list it was always shown, not
    /// rows it can do nothing with. `isHere`: the model's file, or part of it, is on this
    /// Mac (then it is listed whatever its size, so that it can be removed).
    public static func listed(_ entries: [ModelEntry], physicalMemory: UInt64, isHere: (ModelEntry) -> Bool = { _ in false }) -> [ModelEntry] {
        entries.filter { !isLarger($0) || fits($0, physicalMemory: physicalMemory) || isHere($0) }
    }
}

public enum ByteText {
    /// "4.7 GB", "640 MB": as the Finder counts (1000).
    public static func size(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if value >= 1e9 { return String(format: value >= 1e11 ? "%.0f GB" : "%.1f GB", value / 1e9) }
        if value >= 1e6 { return String(format: "%.0f MB", value / 1e6) }
        // (Nothing yet, of a download: "0 MB of 5.7 GB".)
        return bytes <= 0 ? "0 MB" : String(format: "%.0f KB", max(1, value / 1e3))
    }
}
