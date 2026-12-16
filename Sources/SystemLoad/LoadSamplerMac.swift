// Reading the system on the Mac: the app's own process and the processes it started (and theirs), each asked
// for its processor time, its memory and its storage transfer.
//
// Public interfaces only (libproc's proc_pid_rusage and proc_listchildpids, both in the SDK's libproc.h), no
// other program is run, and nothing is asked about any process that is not the app's. The system has no public
// way to ask how many bytes a process moved over the network, so that is not read here: the network numbers are
// the app's own count (TransferCounter: DuckDB's requests and the download of a model). Nothing that is read leaves the process.
#if os(macOS)
import Darwin
import Foundation

public struct MacLoadSampler: Sendable {
    /// The process whose load is read, with what it started.
    public let root: Int32
    /// How deep the helpers' own helpers are followed, and how many processes at most.
    static let maximumDepth = 6
    static let maximumProcesses = 256

    private let cores: Int
    private let physicalMemory: UInt64
    /// Processor times come in the units of the machine's clock (not nanoseconds on Apple silicon).
    private let secondsPerTick: Double
    private let counter: TransferCounter?

    public init(root: Int32 = getpid(), counter: TransferCounter? = .shared) {
        self.root = root
        self.counter = counter
        cores = ProcessInfo.processInfo.activeProcessorCount
        physicalMemory = ProcessInfo.processInfo.physicalMemory
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        secondsPerTick = timebase.denom == 0 ? 1e-9 : Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    /// Seconds on a clock that only goes forward (and stands still while the Mac sleeps).
    public static func now() -> Double {
        Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9
    }

    /// The processes `parent` started that are still there.
    static func children(of parent: Int32) -> [Int32] {
        var pids = [Int32](repeating: 0, count: 128)
        let size = Int32(pids.count * MemoryLayout<Int32>.stride)
        let answer = pids.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, size) }
        guard answer > 0 else { return [] }
        // (The call's answer has been a number of processes on some systems and of bytes on others; whatever was
        // not filled in is still 0, which is no process of the app's.)
        return pids.prefix(Int(min(answer, Int32(pids.count)))).filter { $0 > 0 && $0 != parent }
    }

    func counters(of pid: Int32) -> ProcessCounters? {
        var info = rusage_info_v4()
        let failed = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard failed == 0 else { return nil }
        return ProcessCounters(identity: .init(pid: pid, started: info.ri_proc_start_abstime),
                               cpuSeconds: Double(info.ri_user_time &+ info.ri_system_time) * secondsPerTick,
                               diskBytesRead: info.ri_diskio_bytesread, diskBytesWritten: info.ri_diskio_byteswritten,
                               memoryBytes: info.ri_phys_footprint)
    }

    /// One reading: the app first, then its helpers.
    public func sample() -> LoadSample {
        var processes: [ProcessCounters] = []
        var seen: Set<Int32> = [root]
        var own = 0
        if let app = counters(of: root) {
            processes.append(app)
            own = 1
            var level = [root]
            var depth = 0
            while !level.isEmpty, depth < Self.maximumDepth, processes.count < Self.maximumProcesses {
                var next: [Int32] = []
                for parent in level {
                    for child in Self.children(of: parent) where seen.insert(child).inserted && processes.count < Self.maximumProcesses {
                        // (A helper that ended between the two calls is simply not there.)
                        if let counters = counters(of: child) {
                            processes.append(counters)
                            next.append(child)
                        }
                    }
                }
                level = next
                depth += 1
            }
        }
        let transferred = counter?.totals
        return LoadSample(time: Self.now(), processes: processes, ownProcesses: own,
                          networkBytesReceived: transferred?.received, networkBytesSent: transferred?.sent,
                          cores: cores, physicalMemory: physicalMemory)
    }
}
#endif
