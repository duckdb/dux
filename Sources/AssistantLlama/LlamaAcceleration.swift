import Assistant
import Foundation

// Where the model computes: on a graphics card, and with how many of its layers, or on the processor, and with
// which of its instructions. Not assumed from the build: read from what the helper itself says when it starts
// (the lines "using device …", "offloaded N/M layers to GPU" and "system_info: …"), so that a helper built for a
// graphics card that found none, or put nothing on it, is seen to run on the processor and is not taken for fast.

public struct LlamaAcceleration: Sendable, Equatable, Codable {
    /// The graphics card the helper chose, by its own name ("NVIDIA GeForce RTX 4050 Laptop GPU"); none on the processor.
    public var device: String?
    /// How many of the model's layers went to the card, of how many.
    public var offloaded: Int?
    public var layers: Int?
    /// The processor's instructions the helper computes with ("AVX2", "NEON"), when it said them.
    public var processor: String?
    /// Why a helper for a graphics card computes on the processor all the same.
    public var why: String?
    /// The memory the card said it had free when the helper chose it, in bytes; `nil`: it did not say.
    public var memory: UInt64?
    /// The size of the model's file that was loaded, in bytes: the layers are that model's.
    public var model: Int64?

    public init(device: String? = nil, offloaded: Int? = nil, layers: Int? = nil, processor: String? = nil, why: String? = nil, memory: UInt64? = nil, model: Int64? = nil) {
        self.device = device
        self.offloaded = offloaded
        self.layers = layers
        self.processor = processor
        self.why = why
        self.memory = memory
        self.model = model
    }

    /// The model's layers are on a graphics card, some of them at least.
    public var usesGraphics: Bool { device != nil && (offloaded ?? 0) > 0 }

    /// "runs on NVIDIA GeForce RTX 4050 Laptop GPU, 25 of 33 layers", "runs on the processor (AVX2)", and with
    /// the reason behind it when a graphics card was expected: "runs on the processor (AVX2): no graphics card
    /// it can use was found".
    public var words: String { "runs on " + place() }

    /// The same as an expectation, for the time when no helper has the model loaded: "will run on NVIDIA GeForce
    /// RTX 4050 Laptop GPU, 25 of 33 layers", "will run on the processor (AVX2): no graphics card it can use was
    /// found". `counts`: with the layers, which are one model's (left out when it may be another model's turn).
    public func expected(counts: Bool = true) -> String { "will run on " + place(counts: counts) }

    private func place(counts: Bool = true) -> String {
        if let device, let offloaded, offloaded > 0 {
            guard counts else { return device }
            return "\(device), " + (layers.map { "\(offloaded) of \($0) layers" } ?? "\(offloaded) layers")
        }
        return "the processor" + (processor.map { " (\($0))" } ?? "") + (why.map { ": \($0)" } ?? "")
    }

    /// The same for the advice about models (`ModelChoice`): the card with its memory and what was seen of the
    /// model that was loaded, or the processor. The layers are a fact about that one model; for the others the
    /// card's memory is what there is to go by, and where it is not known nothing is claimed.
    public var compute: ModelCompute {
        guard usesGraphics, let device, let offloaded else { return .processor }
        // (All of them, where the helper did not say of how many: it says so when some stay behind.)
        let seen = ModelCompute.Seen(fileBytes: model ?? 0, layers: ModelCompute.Layers(onGraphics: offloaded, of: layers ?? offloaded))
        return .graphics(.init(name: device, memory: memory, seen: seen))
    }

    // MARK: what the last helper said, for the next launch

    /// What is kept of the last loading, with the helper that said it: another helper's word is not this one's.
    private struct Kept: Codable {
        var helper: String
        var found: LlamaAcceleration
    }
    private static func file(in directory: URL) -> URL { directory.appendingPathComponent("llama-server.runs-on.json") }

    /// Writes down where the helper computed, beside its log: the list of models says it as an expectation
    /// before the next helper has loaded a model.
    public func remember(in directory: URL, helper: String) {
        var found = self
        // (The card's memory is what was free at that moment: with another window's model on the card it is
        // less. The most it ever said is the nearest to what the card has.)
        if let before = Self.remembered(in: directory, helper: helper), before.device == device, let most = before.memory, most > memory ?? 0 { found.memory = most }
        guard let data = try? JSONEncoder().encode(Kept(helper: helper, found: found)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // (A file that was written a moment ago may still be held by a program that looks at new files: once more, a little later.)
        for attempt in 1...5 {
            if (try? data.write(to: Self.file(in: directory), options: .atomic)) != nil { return }
            Thread.sleep(forTimeInterval: 0.05 * Double(attempt))
        }
    }

    /// What a helper of that name said the last time it loaded a model; `nil`: nothing is kept of it.
    public static func remembered(in directory: URL, helper: String) -> LlamaAcceleration? {
        guard let data = try? Data(contentsOf: file(in: directory)), let kept = try? JSONDecoder().decode(Kept.self, from: data), kept.helper == helper else { return nil }
        return kept.found
    }

    /// A line of the helper's that says where it computes, or why not on a graphics card: kept as it passes (the
    /// helper writes thousands of lines about a model while it loads, and the app keeps only the last of them).
    static func isOfInterest(_ line: String) -> Bool {
        marks.contains { line.contains($0) }
    }
    private static let marks = ["using device ", " layers to GPU", "system_info:", "no usable GPU", "ggml_vulkan:", "ggml_opencl:", "skipping device "]

    /// What the kept lines say. `forGraphics`: the helper is one built for a graphics card (or runs where every
    /// helper is: a Mac); `fellBack`: that helper did not come up and the plain one runs in its place.
    public static func read(_ lines: [String], forGraphics: Bool = false, fellBack: Bool = false) -> LlamaAcceleration {
        var result = LlamaAcceleration()
        var devices: [String] = []
        var said: [String] = []
        for line in lines {
            if let name = device(in: line) {
                // (The memory of the first: the one the model's layers go to first.)
                if devices.isEmpty { result.memory = freeMemory(in: line) }
                devices.append(name)
            }
            if let (some, all) = layers(in: line) { result.offloaded = some; result.layers = all }
            if let features = features(in: line) { result.processor = features }
            if line.contains("no usable GPU") || line.contains("No devices found") { said.append("no graphics card it can use was found") }
        }
        if (result.offloaded ?? 0) > 0, let first = devices.first {
            result.device = devices.count > 1 ? "\(first) and \(devices.count - 1) more" : first
            return result
        }
        result.offloaded = nil
        result.layers = nil
        result.memory = nil
        if fellBack {
            result.why = "the helper for the graphics card did not start"
        } else if forGraphics {
            if let first = devices.first { result.why = "none of the model's layers went to \(first)" }
            else { result.why = said.first ?? "no graphics card it can use was found" }
        }
        return result
    }

    /// "…: using device Vulkan0 (NVIDIA GeForce RTX 4050 Laptop GPU) (unknown id) - 5862 MiB free": the name in
    /// the first brackets, which may have brackets of its own ("Intel(R) Arc(TM) Graphics").
    static func device(in line: String) -> String? {
        guard let start = line.range(of: "using device "), let end = line.range(of: " - ", options: .backwards, range: start.upperBound..<line.endIndex) else { return nil }
        var rest = String(line[start.upperBound..<end.lowerBound])
        // (The last brackets are the device's id.)
        if rest.hasSuffix(")"), let open = rest.range(of: " (", options: .backwards) { rest = String(rest[..<open.lowerBound]) }
        guard let open = rest.range(of: " ("), rest.hasSuffix(")") else { return rest.isEmpty ? nil : rest }
        let name = String(rest[open.upperBound...].dropLast()).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? String(rest[..<open.lowerBound]) : name
    }

    /// "… - 5862 MiB free": what the device said it had free, in bytes.
    static func freeMemory(in line: String) -> UInt64? {
        guard let end = line.range(of: " MiB free", options: .backwards), let start = line.range(of: " - ", options: .backwards, range: line.startIndex..<end.lowerBound),
              let megabytes = UInt64(line[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespaces)), megabytes > 0 else { return nil }
        return megabytes << 20
    }

    /// "load_tensors: offloaded 25/33 layers to GPU".
    static func layers(in line: String) -> (Int, Int)? {
        guard let start = line.range(of: "offloaded "), let end = line.range(of: " layers to GPU", range: start.upperBound..<line.endIndex) else { return nil }
        let parts = line[start.upperBound..<end.lowerBound].split(separator: "/")
        guard parts.count == 2, let some = Int(parts[0]), let all = Int(parts[1]) else { return nil }
        return (some, all)
    }

    /// "system_info: n_threads = 8 … | CPU : SSE3 = 1 | AVX2 = 1 | AVX512 = 0 | …": the widest instructions that
    /// are on, by the name a person knows them by.
    static func features(in line: String) -> String? {
        guard let start = line.range(of: "system_info:") else { return nil }
        var on: Set<String> = []
        for part in line[start.upperBound...].split(separator: "|") {
            let pair = part.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard pair.count == 2, pair[1] == "1", let name = pair[0].split(whereSeparator: { $0 == " " || $0 == ":" }).last else { continue }
            on.insert(String(name))
        }
        for name in ["AVX512", "AVX2", "AVX", "SVE", "NEON", "SSE3"] where on.contains(name) {
            if name == "NEON", on.contains("DOTPROD") { return "NEON with dot product" }
            return name
        }
        return nil
    }
}
