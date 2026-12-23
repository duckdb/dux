// The load indicator as plain values, for a window that is not drawn by this package (the window for Windows):
// what the three bars show at one moment, and what the detail panel says with the last minute of each measure.
// The numbers and the words are LoadModel's and LoadWords'; nothing is measured or decided here.
import Foundation

public enum LoadOutline {
    /// What pressing a bar does, for somebody who cannot see it.
    public static let hint = "Shows the details and the last minute"
    /// The names of the detail panel's rows, and of their histories for somebody who cannot see them.
    public static let rows: [(id: String, title: String, picture: String)] = [
        ("cpu", "Processor", "Processor, last 60 seconds"),
        ("memory", "Memory", "Memory, last 60 seconds"),
        ("disk", "Disk", "Disk transfer, last 60 seconds"),
    ]
    /// The ends of the histories' time axis.
    public static let before = "−60 s"
    public static let now = "Now"

    private static func share(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }

    /// The three bars: how long each mark is (0...1), whether there is work to show, the memory warning, and each
    /// bar's name, its value in words and the tip over it.
    public static func bars(_ reading: LoadReading) -> [String: Any] {
        let ids = ["cpu", "memory", "disk"]
        return [
            "title": LoadWords.title, "hint": hint,
            "active": reading.isActive, "warning": reading.memoryWarning,
            "cpu": share(reading.cpuShare), "memory": share(reading.memoryShare),
            "diskRead": share(reading.diskRead.share), "diskWrite": share(reading.diskWrite.share),
            "bars": LoadWords.Bar.allCases.map { bar -> [String: Any] in
                ["id": ids[bar.rawValue], "label": LoadWords.label(bar), "value": LoadWords.value(bar, reading), "tip": LoadWords.tip(bar, reading)]
            },
        ]
    }

    /// The detail panel: three rows (processor, memory, disk), each with its value at the last reading, the
    /// line that says what is measured, and its history as one or two series of 0...1, oldest first (the second
    /// one is drawn dashed: writes). `capacity` is how many values a full minute has.
    public static func detail(_ reading: LoadReading, history: LoadHistory) -> [String: Any] {
        let values = [LoadWords.cpuValue(reading), LoadWords.memoryValue(reading), LoadWords.diskValue(reading)]
        let notes = [LoadWords.cpuNote, LoadWords.memoryNote(reading), LoadWords.diskNote]
        // The transfer is drawn against the minute's own peak (and at least 1 MB/s, so that nothing looks like much).
        func scaled(_ series: [[Double]]) -> [[Double]] {
            let peak = max(series.joined().max() ?? 0, 1_000_000)
            return series.map { $0.map { rounded($0 / peak) } }
        }
        func rounded(_ value: Double) -> Double { (share(value) * 10_000).rounded() / 10_000 }
        let series: [[[Double]]] = [
            [history.cpuShare.elements.map(rounded)],
            [history.memoryShare.elements.map(rounded)],
            scaled([history.diskRead.elements, history.diskWrite.elements]),
        ]
        return [
            "title": LoadWords.title, "window": LoadWords.window, "legend": LoadWords.legend, "before": before, "now": now,
            "capacity": history.cpuShare.capacity,
            "rows": rows.enumerated().map { index, row -> [String: Any] in
                ["id": row.id, "title": row.title, "value": values[index], "note": notes[index], "picture": row.picture,
                 "warning": index == 1 && reading.memoryWarning, "series": series[index]]
            },
        ]
    }
}

/// Made-up load, for pictures and for checks of a window: a minute that begins quietly and ends in a state, as
/// samples a quarter of a second apart on a computer of ten cores and 16 GB. Nothing of the machine is read.
public struct LoadExample: Sendable {
    /// What the app is doing at the minute's end: cores in use, memory of the app and of its helper in GB, and
    /// transfer in MB/s.
    public struct State: Equatable, Sendable {
        public var cores: Double
        public var appMemory: Double
        public var helperMemory: Double
        public var read = 0.0, written = 0.0

        public init(cores: Double, appMemory: Double, helperMemory: Double, read: Double = 0, written: Double = 0) {
            (self.cores, self.appMemory, self.helperMemory, self.read, self.written) = (cores, appMemory, helperMemory, read, written)
        }

        /// The states by their names: no work; a heavy query; most of the memory in use.
        public static let named: [String: State] = [
            "idle": State(cores: 0.04, appMemory: 0.6, helperMemory: 3.2),
            "busy": State(cores: 9.7, appMemory: 5.4, helperMemory: 3.2, read: 42, written: 6),
            "memory": State(cores: 6.3, appMemory: 10.3, helperMemory: 3.2, read: 36, written: 85),
        ]
    }

    public let state: State
    /// The step at which the work begins; it has risen to the state twenty steps later.
    public let rise: Int
    public private(set) var step = 0
    private var cpu = 0.0, read = 0.0, written = 0.0

    public init(_ state: State, quietUntil rise: Int = 150) {
        self.state = state
        self.rise = rise
    }

    /// The next sample, a quarter of a second after the last one.
    public mutating func next() -> LoadSample {
        let gigabyte = Double(1 << 30)
        // How far the work has come: nothing, then a rise over five seconds, then steady with a slow swell.
        let ramp = min(max(Double(step - rise) / 20, 0), 1)
        let share = ramp * (0.94 + 0.06 * sin(Double(step) / 9))
        cpu += (0.04 + (state.cores - 0.04) * share) * 0.25
        read += state.read * share * 250_000
        written += state.written * share * 250_000
        let app = ProcessCounters(identity: .init(pid: 1, started: 1), cpuSeconds: cpu, diskBytesRead: UInt64(read), diskBytesWritten: UInt64(written),
                                  memoryBytes: UInt64((0.6 + (state.appMemory - 0.6) * ramp) * gigabyte))
        let helper = ProcessCounters(identity: .init(pid: 2, started: 1), cpuSeconds: 0, diskBytesRead: 0, diskBytesWritten: 0, memoryBytes: UInt64(state.helperMemory * gigabyte))
        defer { step += 1 }
        return LoadSample(time: Double(step) * 0.25, processes: [app, helper], cores: 10, physicalMemory: 16 << 30)
    }

    /// The model after the whole minute, and the example where it goes on from there.
    public static func minute(endingIn state: State) -> (model: LoadModel, example: LoadExample) {
        var model = LoadModel()
        var example = LoadExample(state)
        for _ in 0..<model.tuning.historyCapacity { model.ingest(example.next()) }
        return (model, example)
    }
}
