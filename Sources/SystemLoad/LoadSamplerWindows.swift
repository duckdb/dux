// Reading the system on Windows: the app's own process and the processes it started (and theirs), each asked
// for its processor time, its memory and its transfer.
//
// Which processes: the system's list of processes (a Toolhelp snapshot) says for each one who started it, and the
// list is walked from the app's own process downwards. That finds every helper however it was started (the
// model's helper, DuckDB's client in Terminal mode with its console, a program of the system's), without the
// places that start them having to say so. Two things are held against it:
//   - a process's number is given out again after it ended, so "started by" can name a process that is not the
//     one that started it: a helper is only taken when it began after the process that is said to have started it;
//   - every window of the app is a process of its own, and a window opened from another one is no helper: a
//     process with the app's own program name is left out (it shows its own load in its own window).
// Of the list only the numbers and the program names are read, and nothing is asked about a process that is not
// the app's.
//
// What is read of each process:
//   processor   GetProcessTimes: kernel and user time, in units of 100 nanoseconds
//   memory      GetProcessMemoryInfo: the private bytes (what the process has committed for itself), held
//               against the computer's memory (GlobalMemoryStatusEx)
//   transfer    GetProcessIoCounters: the bytes of its read and write operations. Windows counts every such
//               operation, whatever it is on: files above all, but also pipes (what a helper prints) and
//               devices. What reaches a process through a mapped file (a model as its helper loads it) is no
//               read operation and is not in the count. Sockets are counted by Windows as "other" operations,
//               which are not read here.
// The system has no public way to ask how many bytes a process moved over the network: the network numbers are
// the app's own count (TransferCounter: DuckDB's requests and the download of a model), as on the Mac. Nothing that is read leaves the process.
#if os(Windows)
import Foundation
import WinSDK

public struct WindowsLoadSampler: Sendable {
    /// The process whose load is read, with what it started.
    public let root: Int32
    /// How deep the helpers' own helpers are followed, and how many processes at most.
    static let maximumDepth = 6
    static let maximumProcesses = 256

    private let cores: Int
    private let physicalMemory: UInt64
    private let counter: TransferCounter?
    /// The name of the app's own program, in small letters: a process of that name under the app is another window.
    private let ownName: String

    public init(root: Int32? = nil, counter: TransferCounter? = .shared) {
        self.init(root: root, counter: counter, windowName: nil)
    }

    /// `windowName`: the program name that is taken for another window of the app (for tests); `nil`: this program's.
    init(root: Int32?, counter: TransferCounter?, windowName: String?) {
        let own = Int32(bitPattern: GetCurrentProcessId())
        self.root = root ?? own
        self.counter = counter
        // (All groups of processors: a computer with more than 64 has several.)
        let active = Int(GetActiveProcessorCount(0xFFFF /* ALL_PROCESSOR_GROUPS */))
        cores = active > 0 ? active : max(ProcessInfo.processInfo.activeProcessorCount, 1)
        var memory = MEMORYSTATUSEX()
        memory.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        physicalMemory = GlobalMemoryStatusEx(&memory) ? memory.ullTotalPhys : ProcessInfo.processInfo.physicalMemory
        var path = [WCHAR](repeating: 0, count: 1024)
        let length = Int(GetModuleFileNameW(nil, &path, DWORD(path.count)))
        let whole = String(decoding: path.prefix(max(length, 0)), as: UTF16.self)
        ownName = (windowName ?? whole.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? "").lowercased()
    }

    /// The clock's ticks in a second (it does not change while the system runs).
    private static let frequency: Double = {
        var frequency = LARGE_INTEGER()
        QueryPerformanceFrequency(&frequency)
        return frequency.QuadPart > 0 ? Double(frequency.QuadPart) : 10_000_000
    }()

    /// Seconds on a clock that only goes forward (QueryPerformanceCounter).
    public static func now() -> Double {
        var ticks = LARGE_INTEGER()
        QueryPerformanceCounter(&ticks)
        return Double(ticks.QuadPart) / frequency
    }

    /// A time of the system's (units of 100 nanoseconds) as one number.
    static func ticks(_ time: FILETIME) -> UInt64 { UInt64(time.dwHighDateTime) << 32 | UInt64(time.dwLowDateTime) }
    /// Seconds in a processor time of the system's.
    static func seconds(_ time: FILETIME) -> Double { Double(ticks(time)) / 10_000_000 }

    /// One line of the system's list of processes.
    struct Listed {
        var pid: DWORD
        var parent: DWORD
        var name: String
    }

    /// Every process there is, with the one that is said to have started it. Empty: the system did not say.
    static func listed() -> [Listed] {
        guard let snapshot = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), snapshot != INVALID_HANDLE_VALUE else { return [] }
        defer { CloseHandle(snapshot) }
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        var all: [Listed] = []
        guard Process32FirstW(snapshot, &entry) else { return [] }
        repeat {
            let name = withUnsafeBytes(of: &entry.szExeFile) { raw -> String in
                let letters = raw.bindMemory(to: WCHAR.self)
                return String(decoding: letters.prefix(while: { $0 != 0 }), as: UTF16.self)
            }
            all.append(Listed(pid: entry.th32ProcessID, parent: entry.th32ParentProcessID, name: name))
        } while Process32NextW(snapshot, &entry)
        return all
    }

    /// What a process has used. `handle` needs the right to ask for limited information, no more.
    static func counters(of handle: HANDLE, pid: DWORD) -> ProcessCounters? {
        var created = FILETIME(), ended = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(handle, &created, &ended, &kernel, &user) else { return nil }
        var io = IO_COUNTERS()
        let counted = GetProcessIoCounters(handle, &io)
        var memory = PROCESS_MEMORY_COUNTERS_EX()
        let size = DWORD(MemoryLayout<PROCESS_MEMORY_COUNTERS_EX>.size)
        memory.cb = size
        let measured = withUnsafeMutablePointer(to: &memory) { pointer in
            pointer.withMemoryRebound(to: PROCESS_MEMORY_COUNTERS.self, capacity: 1) { K32GetProcessMemoryInfo(handle, $0, size) }
        }
        return ProcessCounters(identity: .init(pid: Int32(bitPattern: pid), started: ticks(created)),
                               cpuSeconds: seconds(kernel) + seconds(user),
                               diskBytesRead: counted ? io.ReadTransferCount : 0, diskBytesWritten: counted ? io.WriteTransferCount : 0,
                               memoryBytes: measured ? UInt64(memory.PrivateUsage) : 0)
    }

    func counters(of pid: DWORD) -> ProcessCounters? {
        if pid == GetCurrentProcessId() { return Self.counters(of: GetCurrentProcess(), pid: pid) }
        // (The right to ask for limited information, and to ask whether it has ended; no more.)
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION) | 0x0010_0000 /* SYNCHRONIZE */, false, pid) else { return nil }
        defer { CloseHandle(handle) }
        // (A process that has ended is still there for as long as somebody holds it: it is no load any more.)
        guard WaitForSingleObject(handle, 0) == 258 /* WAIT_TIMEOUT */ else { return nil }
        return Self.counters(of: handle, pid: pid)
    }

    /// One reading: the app first, then its helpers.
    public func sample() -> LoadSample {
        var processes: [ProcessCounters] = []
        var own = 0
        let rootPid = DWORD(bitPattern: root)
        if let app = counters(of: rootPid) {
            processes.append(app)
            own = 1
            var children: [DWORD: [Listed]] = [:]
            for process in Self.listed() where process.pid != 0 && process.pid != process.parent { children[process.parent, default: []].append(process) }
            var seen: Set<DWORD> = [rootPid]
            var level = [app]
            var depth = 0
            while !level.isEmpty, depth < Self.maximumDepth, processes.count < Self.maximumProcesses {
                var next: [ProcessCounters] = []
                for parent in level {
                    for child in children[DWORD(bitPattern: parent.identity.pid)] ?? [] where processes.count < Self.maximumProcesses {
                        // (Another window of the app, opened from this one: it shows its own load.)
                        guard !seen.contains(child.pid), ownName.isEmpty || child.name.lowercased() != ownName else { continue }
                        // (A helper that ended between the two calls is simply not there; a process that began
                        // before the one named as its parent was started by an earlier owner of that number.)
                        guard let counters = counters(of: child.pid), counters.identity.started >= parent.identity.started else { continue }
                        seen.insert(child.pid)
                        processes.append(counters)
                        next.append(counters)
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
