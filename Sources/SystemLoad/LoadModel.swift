// The load indicator's model: samples in, what the three bars and the detail panel show out.
//
// What is measured is the app's own load and nothing else: the app's process together with the helpers it
// started. Processor time is held against all logical cores, memory against the computer's memory, storage and
// network transfer against fixed reference rates. No clock, no system call: LoadSampler*.swift reads the system,
// a window draws `LoadReading`.
import Foundation

/// The numbers the indicator goes by.
public struct LoadTuning: Equatable, Sendable {
    /// How often the system is read, in seconds.
    public var sampleInterval = 0.25
    /// The smoothing's time constants, in seconds.
    public var cpuTimeConstant = 1.2
    public var transferTimeConstant = 1.2
    public var memoryTimeConstant = 1.8
    /// How many samples of each series are kept: a minute at four a second.
    public var historyCapacity = 240
    /// A full bar: bytes per second in one direction.
    public var diskReferenceRate = 100.0 * 1_000_000
    public var networkReferenceRate = 25.0 * 1_000_000
    /// Work: more than this share of all cores, or of a transfer's reference rate.
    public var activeCPUShare = 0.02
    public var activeTransferShare = 0.01
    /// Without work for this long, the bars make way for three ticks.
    public var idleDelay = 2.0
    /// The memory warning: on after `warningDelay` at or above `warningShare` of the computer's memory, off after
    /// `clearDelay` below `clearShare`.
    public var warningShare = 0.8
    public var warningDelay = 1.0
    public var clearShare = 0.75
    public var clearDelay = 3.0

    public init() {}
}

/// A warning that does not flicker: it needs a while over one mark to come on and a while under a lower one to go.
public struct WarningLatch: Equatable, Sendable {
    public private(set) var isOn = false
    private var aboveSince: Double?
    private var belowSince: Double?

    public init() {}

    @discardableResult
    public mutating func update(share: Double, time: Double, tuning: LoadTuning) -> Bool {
        if share >= tuning.warningShare {
            belowSince = nil
            let since = aboveSince ?? time
            aboveSince = since
            if time - since >= tuning.warningDelay { isOn = true }
        } else {
            aboveSince = nil
            if share < tuning.clearShare {
                let since = belowSince ?? time
                belowSince = since
                if time - since >= tuning.clearDelay { isOn = false }
            } else {
                belowSince = nil
            }
        }
        return isOn
    }
}

/// One direction of a transfer: what was measured last, and how long its mark is.
public struct TransferReading: Equatable, Sendable {
    /// Bytes per second at the last sample; nil when it is not measured.
    public var bytesPerSecond: Double?
    /// The smoothed rate over the reference rate, 0...1.
    public var share: Double

    public init(bytesPerSecond: Double? = nil, share: Double = 0) { (self.bytesPerSecond, self.share) = (bytesPerSecond, share) }
    public static let none = TransferReading()
}

/// What the indicator shows at one moment.
public struct LoadReading: Equatable, Sendable {
    /// Cores in use at the last sample, and all of them. nil: not measured (yet).
    public var cpuCores: Double?
    public var cores = 1
    /// The CPU bar: smoothed share of all cores, 0...1.
    public var cpuShare = 0.0

    /// Memory of the app and of its helpers, in bytes, and the computer's. nil: not measured.
    public var memoryBytes: UInt64?
    public var appMemoryBytes: UInt64?
    public var helperMemoryBytes: UInt64?
    public var physicalMemory: UInt64 = 0
    /// The memory bar: smoothed share of the computer's memory, 0...1.
    public var memoryShare = 0.0
    public var memoryWarning = false

    public var diskRead = TransferReading.none
    public var diskWrite = TransferReading.none
    public var networkReceive = TransferReading.none
    public var networkSend = TransferReading.none

    /// Whether there is work to show: bars when there is, ticks when there is not.
    public var isActive = false

    public init() {}
}

/// The series of the detail panel, oldest first; every series has a value per sample (0 where nothing was measured).
public struct LoadHistory: Sendable {
    public var cpuShare: HistoryRing<Double>
    public var memoryShare: HistoryRing<Double>
    /// Smoothed bytes per second.
    public var diskRead: HistoryRing<Double>
    public var diskWrite: HistoryRing<Double>
    public var networkReceive: HistoryRing<Double>
    public var networkSend: HistoryRing<Double>

    init(capacity: Int) {
        cpuShare = HistoryRing(capacity: capacity)
        memoryShare = HistoryRing(capacity: capacity)
        diskRead = HistoryRing(capacity: capacity)
        diskWrite = HistoryRing(capacity: capacity)
        networkReceive = HistoryRing(capacity: capacity)
        networkSend = HistoryRing(capacity: capacity)
    }
}

public struct LoadModel: Sendable {
    public let tuning: LoadTuning
    public private(set) var reading = LoadReading()
    public private(set) var history: LoadHistory

    private var tracker = RateTracker()
    private var cpu: ExponentialSmoother
    private var memory: ExponentialSmoother
    private var diskRead: ExponentialSmoother
    private var diskWrite: ExponentialSmoother
    private var networkReceive: ExponentialSmoother
    private var networkSend: ExponentialSmoother
    private var warning = WarningLatch()
    private var lastTime: Double?
    private var lastWork: Double?

    public init(tuning: LoadTuning = LoadTuning()) {
        self.tuning = tuning
        history = LoadHistory(capacity: tuning.historyCapacity)
        cpu = ExponentialSmoother(timeConstant: tuning.cpuTimeConstant)
        memory = ExponentialSmoother(timeConstant: tuning.memoryTimeConstant)
        diskRead = ExponentialSmoother(timeConstant: tuning.transferTimeConstant)
        diskWrite = ExponentialSmoother(timeConstant: tuning.transferTimeConstant)
        networkReceive = ExponentialSmoother(timeConstant: tuning.transferTimeConstant)
        networkSend = ExponentialSmoother(timeConstant: tuning.transferTimeConstant)
    }

    private static func clamped(_ value: Double) -> Double { value.isFinite ? min(max(value, 0), 1) : 0 }

    /// Takes a sample and returns what is shown from now on.
    @discardableResult
    public mutating func ingest(_ sample: LoadSample) -> LoadReading {
        let elapsed = lastTime.map { sample.time - $0 } ?? 0
        guard lastTime == nil || elapsed > 0 else { return reading }
        lastTime = sample.time
        var next = reading
        next.cores = max(sample.cores, 1)
        next.physicalMemory = sample.physicalMemory

        // Memory is an amount, there from the first sample on.
        if sample.processes.isEmpty {
            (next.memoryBytes, next.appMemoryBytes, next.helperMemoryBytes) = (nil, nil, nil)
        } else {
            let own = sample.processes.prefix(max(sample.ownProcesses, 0)).reduce(UInt64(0)) { $0 &+ $1.memoryBytes }
            let helpers = sample.processes.dropFirst(max(sample.ownProcesses, 0)).reduce(UInt64(0)) { $0 &+ $1.memoryBytes }
            (next.memoryBytes, next.appMemoryBytes, next.helperMemoryBytes) = (own &+ helpers, own, helpers)
            if sample.physicalMemory > 0 {
                let share = Double(own &+ helpers) / Double(sample.physicalMemory)
                next.memoryShare = Self.clamped(memory.update(share, elapsed: elapsed))
                next.memoryWarning = warning.update(share: share, time: sample.time, tuning: tuning)
            }
        }

        // Rates need two samples.
        let rates = sample.processes.isEmpty ? nil : tracker.rates(for: sample)
        if sample.processes.isEmpty { tracker.reset() }
        var isWorking = false
        if let rates {
            next.cpuCores = rates.cpuCores
            let share = rates.cpuCores / Double(next.cores)
            next.cpuShare = Self.clamped(cpu.update(share, elapsed: elapsed))
            next.diskRead = TransferReading(bytesPerSecond: rates.diskReadBytesPerSecond,
                                            share: Self.clamped(diskRead.update(rates.diskReadBytesPerSecond, elapsed: elapsed) / tuning.diskReferenceRate))
            next.diskWrite = TransferReading(bytesPerSecond: rates.diskWriteBytesPerSecond,
                                             share: Self.clamped(diskWrite.update(rates.diskWriteBytesPerSecond, elapsed: elapsed) / tuning.diskReferenceRate))
            isWorking = share >= tuning.activeCPUShare
                || rates.diskReadBytesPerSecond >= tuning.activeTransferShare * tuning.diskReferenceRate
                || rates.diskWriteBytesPerSecond >= tuning.activeTransferShare * tuning.diskReferenceRate
            if let receive = rates.networkReceiveBytesPerSecond {
                next.networkReceive = TransferReading(bytesPerSecond: receive, share: Self.clamped(networkReceive.update(receive, elapsed: elapsed) / tuning.networkReferenceRate))
                isWorking = isWorking || receive >= tuning.activeTransferShare * tuning.networkReferenceRate
            } else {
                next.networkReceive = .none
            }
            if let send = rates.networkSendBytesPerSecond {
                next.networkSend = TransferReading(bytesPerSecond: send, share: Self.clamped(networkSend.update(send, elapsed: elapsed) / tuning.networkReferenceRate))
                isWorking = isWorking || send >= tuning.activeTransferShare * tuning.networkReferenceRate
            } else {
                next.networkSend = .none
            }
        } else if sample.processes.isEmpty {
            next.cpuCores = nil
            (next.cpuShare, next.diskRead, next.diskWrite, next.networkReceive, next.networkSend) = (0, .none, .none, .none, .none)
        }

        // Bars while there is work and for a moment after it; a warning keeps them up.
        if isWorking { lastWork = sample.time }
        next.isActive = next.memoryWarning || lastWork.map { sample.time - $0 < tuning.idleDelay } ?? false

        history.cpuShare.append(next.cpuShare)
        history.memoryShare.append(next.memoryShare)
        history.diskRead.append(diskRead.value ?? 0)
        history.diskWrite.append(diskWrite.value ?? 0)
        history.networkReceive.append(networkReceive.value ?? 0)
        history.networkSend.append(networkSend.value ?? 0)
        reading = next
        return next
    }

    /// Sampling stopped for a while (no window to show it in): the next sample starts the rates afresh, so that
    /// what happened in between is not spread over one step. What is shown and the history stay.
    public mutating func pause() {
        tracker.reset()
        lastTime = nil
    }
}
