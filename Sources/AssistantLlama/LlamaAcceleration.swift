import Foundation

// Where the model computes: on a graphics card, and with how many of its layers, or on the processor, and with
// which of its instructions. Not assumed from the build: read from what the helper itself says when it starts
// (the lines "using device …", "offloaded N/M layers to GPU" and "system_info: …"), so that a helper built for a
// graphics card that found none, or put nothing on it, is seen to run on the processor and is not taken for fast.

public struct LlamaAcceleration: Sendable, Equatable {
    /// The graphics card the helper chose, by its own name ("NVIDIA GeForce RTX 4050 Laptop GPU"); none on the processor.
    public var device: String?
    /// How many of the model's layers went to the card, of how many.
    public var offloaded: Int?
    public var layers: Int?
    /// The processor's instructions the helper computes with ("AVX2", "NEON"), when it said them.
    public var processor: String?
    /// Why a helper for a graphics card computes on the processor all the same.
    public var why: String?

    public init(device: String? = nil, offloaded: Int? = nil, layers: Int? = nil, processor: String? = nil, why: String? = nil) {
        self.device = device
        self.offloaded = offloaded
        self.layers = layers
        self.processor = processor
        self.why = why
    }

    /// The model's layers are on a graphics card, some of them at least.
    public var usesGraphics: Bool { device != nil && (offloaded ?? 0) > 0 }

    /// "runs on NVIDIA GeForce RTX 4050 Laptop GPU, 25 of 33 layers", "runs on the processor (AVX2)", and with
    /// the reason behind it when a graphics card was expected: "runs on the processor (AVX2): no graphics card
    /// it can use was found".
    public var words: String {
        if let device, let offloaded, offloaded > 0 {
            return "runs on \(device), " + (layers.map { "\(offloaded) of \($0) layers" } ?? "\(offloaded) layers")
        }
        return "runs on the processor" + (processor.map { " (\($0))" } ?? "") + (why.map { ": \($0)" } ?? "")
    }

    /// A line of the helper's that says where it computes, or why not on a graphics card: kept as it passes (the
    /// helper writes thousands of lines about a model while it loads, and the app keeps only the last of them).
    static func isOfInterest(_ line: String) -> Bool {
        marks.contains { line.contains($0) }
    }
    private static let marks = deciding + ["ggml_vulkan:", "ggml_opencl:", "skipping device ", "Unsupported GPU Family"]
    /// Of those, the lines the sentence is made of (the others are a backend's account of itself, for the log).
    static func decides(_ line: String) -> Bool {
        deciding.contains { line.contains($0) } || reason(in: line) != nil
    }
    private static let deciding = ["using device ", " layers to GPU", "system_info:", "no usable GPU"]

    /// Why a helper for a graphics card found none it can use, in the helper's own lines: Vulkan's "No devices
    /// found", and what the OpenCL backend says when it looks at what the driver offers (ggml-opencl.cpp of
    /// llama.cpp: no driver that names a device, a device that is not Qualcomm's Adreno, a driver too old).
    static func reason(in line: String) -> String? {
        if line.contains("no usable GPU") || line.contains("No devices found") { return "no graphics card it can use was found" }
        guard line.contains("ggml_opencl:") else { return nil }
        if line.contains("platform IDs not available") || line.contains("could find any OpenCL devices") { return "OpenCL names no graphics processor on this computer" }
        if let start = line.range(of: "unsupported GPU '") ?? line.range(of: "drop unsupported device '"),
           let end = line.range(of: "'", options: .backwards, range: start.upperBound..<line.endIndex) {
            return "\(line[start.upperBound..<end.lowerBound]) is not a graphics processor the helper can use"
        }
        if line.contains("OpenCL 2.0 or above is required") || line.contains("does not support FP16") || line.contains("does not support subgroups") {
            return "the graphics driver's OpenCL lacks what the helper needs"
        }
        return nil
    }

    /// What the kept lines say. `forGraphics`: the helper is one built for a graphics card (or runs where every
    /// helper is: a Mac); `fellBack`: that helper did not come up and the plain one runs in its place.
    public static func read(_ lines: [String], forGraphics: Bool = false, fellBack: Bool = false) -> LlamaAcceleration {
        var result = LlamaAcceleration()
        var devices: [String] = []
        var said: [String] = []
        for line in lines {
            if let name = device(in: line) { devices.append(name) }
            if let (some, all) = layers(in: line) { result.offloaded = some; result.layers = all }
            if let features = features(in: line) { result.processor = features }
            if let reason = reason(in: line) { said.append(reason) }
        }
        if (result.offloaded ?? 0) > 0, let first = devices.first {
            result.device = devices.count > 1 ? "\(first) and \(devices.count - 1) more" : first
            return result
        }
        result.offloaded = nil
        result.layers = nil
        if fellBack {
            result.why = "the helper for the graphics card did not start"
        } else if forGraphics {
            if let first = devices.first { result.why = "none of the model's layers went to \(first)" }
            // (The most telling: what a backend said of the device it looked at, before the general "none found".)
            else { result.why = said.first { $0 != "no graphics card it can use was found" } ?? said.first ?? "no graphics card it can use was found" }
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
