// The load indicator's arithmetic, part two: rates from counters that only grow.
//
// The system keeps, for every process, how much processor time it has had and how many bytes it has read and
// written since it began. A rate is the difference between two readings over the time between them. The app is
// several processes (itself and the helpers it started, which come and go), so the differences are taken per
// process and then added: a helper that ended takes its counters with it, and must not look like negative work.
import Foundation

/// What one process has used since it began, as read at one moment.
public struct ProcessCounters: Equatable, Sendable {
    /// Which process: its number together with when it began (a number is given out again after a process ended).
    public struct Identity: Hashable, Sendable {
        public var pid: Int32
        public var started: UInt64
        public init(pid: Int32, started: UInt64) { (self.pid, self.started) = (pid, started) }
    }

    public var identity: Identity
    /// Processor time, user and system, in seconds.
    public var cpuSeconds: Double
    /// Bytes read from and written to storage.
    public var diskBytesRead: UInt64
    public var diskBytesWritten: UInt64
    /// The memory the system charges the process with, in bytes (not a counter: the amount at this moment).
    public var memoryBytes: UInt64

    public init(identity: Identity, cpuSeconds: Double, diskBytesRead: UInt64, diskBytesWritten: UInt64, memoryBytes: UInt64) {
        self.identity = identity
        self.cpuSeconds = cpuSeconds
        self.diskBytesRead = diskBytesRead
        self.diskBytesWritten = diskBytesWritten
        self.memoryBytes = memoryBytes
    }
}

/// One reading of everything the indicator shows. `time` is in seconds on a clock that only goes forward.
public struct LoadSample: Equatable, Sendable {
    public var time: Double
    /// The app's own process first, then the helpers it started (and theirs). Empty: the system did not say.
    public var processes: [ProcessCounters]
    /// How many of `processes`, from the front, are the app itself (1, or 0 when it could not be read).
    public var ownProcesses: Int
    /// Bytes the app itself has counted as received from and sent to the network since it began (`TransferCounter`:
    /// DuckDB's requests and the download of a model); nil: not counted.
    public var networkBytesReceived: UInt64?
    public var networkBytesSent: UInt64?
    /// What the measures are held against: the logical cores and the memory of the computer.
    public var cores: Int
    public var physicalMemory: UInt64

    public init(time: Double, processes: [ProcessCounters], ownProcesses: Int = 1, networkBytesReceived: UInt64? = nil, networkBytesSent: UInt64? = nil,
                cores: Int, physicalMemory: UInt64) {
        self.time = time
        self.processes = processes
        self.ownProcesses = ownProcesses
        self.networkBytesReceived = networkBytesReceived
        self.networkBytesSent = networkBytesSent
        self.cores = cores
        self.physicalMemory = physicalMemory
    }
}

/// What happened between two samples, per second.
public struct LoadRates: Equatable, Sendable {
    /// Seconds between the two samples.
    public var elapsed: Double
    /// Cores in use: processor seconds per second (2.5 is two and a half cores busy).
    public var cpuCores: Double
    public var diskReadBytesPerSecond: Double
    public var diskWriteBytesPerSecond: Double
    /// nil where the app does not count its transfers.
    public var networkReceiveBytesPerSecond: Double?
    public var networkSendBytesPerSecond: Double?
}

/// Turns samples into rates. The first sample gives none (there is nothing to hold it against), and neither does
/// one whose time is not after the last one's.
public struct RateTracker: Sendable {
    private var last: LoadSample?
    private var lastByProcess: [ProcessCounters.Identity: ProcessCounters] = [:]

    public init() {}

    /// A counter's growth; one that went backwards (it should not) counts as no growth.
    static func growth(_ now: UInt64, since before: UInt64) -> UInt64 { now >= before ? now - before : 0 }

    public mutating func rates(for sample: LoadSample) -> LoadRates? {
        defer {
            last = sample
            lastByProcess = Dictionary(sample.processes.map { ($0.identity, $0) }, uniquingKeysWith: { first, _ in first })
        }
        guard let last, sample.time > last.time, sample.time.isFinite else { return nil }
        let elapsed = sample.time - last.time
        var cpu = 0.0
        var read: UInt64 = 0, written: UInt64 = 0
        for process in sample.processes {
            // A process seen for the first time began after the last sample (or was not the app's then): all it
            // has used so far was used in between, when it is a helper; counting from nothing is right. What a
            // process used before it ended and after the last sample is lost, which errs on the quiet side.
            let before = lastByProcess[process.identity]
            cpu += max(0, process.cpuSeconds - (before?.cpuSeconds ?? 0))
            read += Self.growth(process.diskBytesRead, since: before?.diskBytesRead ?? 0)
            written += Self.growth(process.diskBytesWritten, since: before?.diskBytesWritten ?? 0)
        }
        func perSecond(_ now: UInt64?, _ before: UInt64?) -> Double? {
            guard let now, let before else { return nil }
            return Double(Self.growth(now, since: before)) / elapsed
        }
        return LoadRates(elapsed: elapsed, cpuCores: cpu / elapsed, diskReadBytesPerSecond: Double(read) / elapsed, diskWriteBytesPerSecond: Double(written) / elapsed,
                         networkReceiveBytesPerSecond: perSecond(sample.networkBytesReceived, last.networkBytesReceived),
                         networkSendBytesPerSecond: perSecond(sample.networkBytesSent, last.networkBytesSent))
    }

    /// Forgets the last sample: after a pause, the next one starts afresh instead of spreading the pause's work
    /// over it.
    public mutating func reset() {
        last = nil
        lastByProcess = [:]
    }
}

/// The app's own count of what it moved over the network: whoever transfers something adds to it. There is no
/// way to ask the system for a process's network bytes, so this is all the indicator's network half can show.
/// Two add to it: the download of a model, as its bytes arrive, and the DuckDB that runs in the app, which says
/// what its HTTP requests moved (https, s3 and the like, the download of an extension) when each has ended: the
/// bodies, as DuckDB's own log of requests has them. A request therefore shows as a step when it ends and not as
/// a flow while it runs. What is not in the count: the DuckDB of the terminal, which is a program of its own,
/// and whatever else the app asks of the network (a look for updates, map tiles).
public final class TransferCounter: @unchecked Sendable {
    public static let shared = TransferCounter()

    private let lock = NSLock()
    private var received: UInt64 = 0
    private var sent: UInt64 = 0

    public init() {}

    public func add(received bytes: Int) {
        guard bytes > 0 else { return }
        lock.lock(); received &+= UInt64(bytes); lock.unlock()
    }

    /// For `LocalEngine.Configuration.onTraffic`: what DuckDB's requests moved.
    public func add(received: UInt64, sent: UInt64) {
        lock.lock(); self.received &+= received; self.sent &+= sent; lock.unlock()
    }

    public var totals: (received: UInt64, sent: UInt64) {
        lock.lock(); defer { lock.unlock() }
        return (received, sent)
    }
}
