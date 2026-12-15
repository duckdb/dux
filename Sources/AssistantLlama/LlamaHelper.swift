// The process that runs the model: llama.cpp's `llama-server`, bundled at
// Contents/Helpers/llama-server (scripts/build-llama.sh), started lazily and supervised here.
//
// Fully local, by construction:
//   - the helper listens on 127.0.0.1 only, on a port the system hands out for this launch;
//   - every request needs a key that is made anew for each launch and handed to the helper
//     in its environment (never on its command line, where `ps` would show it);
//   - the helper is started with --offline and was built without TLS, without its web
//     interface and without llama.cpp's model download: it cannot fetch anything.
//
// Life: started on the first question (or when the model changes), stopped when nothing was
// asked for `idleSeconds`, when the app quits (killed outright then, and not waited for: the
// quit does not take the time the helper needs to put a model away), and when the app dies in
// any way (a small watcher holds a pipe to the app; when it closes, the watcher ends the helper). A helper
// that died is started again by the next question. A helper left by an earlier launch that
// was killed before its watcher ran is ended when found (a pid file in `stateDirectory`).
//
// On Windows the same life with the system's own means: there are no signals, so the helper
// is ended outright wherever a Mac asks first (Foundation's `terminate` is TerminateProcess
// there); in place of the watcher the helper is put into a job that Windows ends when this
// process is gone (`HelperJob`); and the port is asked of Winsock.
// The helper is a program for the console and the app is not: it is started without a
// window there (`WindowlessProcess`), or Windows would put a console on the screen for it.
import Assistant
import Foundation
#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
#else
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// kill(2), by a name that a type with a `kill` of its own can use.
#if !os(Windows)
private func sendSignal(_ pid: Int32, _ signal: Int32) {
    #if canImport(Darwin)
    _ = Darwin.kill(pid, signal)
    #else
    _ = Glibc.kill(pid, signal)
    #endif
}
#endif

/// The helper as a process. On Windows one that is started without a window: the helper is a program for the
/// console, and Windows gives such a program a console window of its own when a program with windows starts it
/// (`WindowlessProcess`).
#if os(Windows)
private typealias Helper = WindowlessProcess
#else
private typealias Helper = Process
#endif

/// The watcher (there is none on Windows, where a job does its work).
private func endWatcher(_ watcher: Process) {
    #if os(Windows)
    watcher.terminate()
    #else
    sendSignal(watcher.processIdentifier, SIGKILL)
    #endif
}

/// Ends a process of ours outright: SIGKILL; on Windows TerminateProcess.
private func endOutright(_ process: Helper) {
    #if os(Windows)
    process.terminate()
    #else
    sendSignal(process.processIdentifier, SIGKILL)
    #endif
}

#if os(Windows)
/// What ends the helper when this process is gone, however it went: a job of Windows that is
/// closed with this process (nothing else holds it) and ends every process in it then.
private enum HelperJob {
    static let job: HANDLE? = {
        guard let job = CreateJobObjectW(nil, nil) else { return nil }
        var limits = JOBOBJECT_EXTENDED_LIMIT_INFORMATION()
        // (0x2000: JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE.)
        limits.BasicLimitInformation.LimitFlags = DWORD(0x2000)
        guard SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, DWORD(MemoryLayout<JOBOBJECT_EXTENDED_LIMIT_INFORMATION>.size)) else {
            CloseHandle(job)
            return nil
        }
        return job
    }()

    /// Puts a process that was just started into the job; false: it is not watched.
    static func take(_ pid: Int32) -> Bool {
        // (0x0100 | 0x0001: PROCESS_SET_QUOTA | PROCESS_TERMINATE, what a job needs of a process.)
        guard let job = HelperJob.job, let process = OpenProcess(DWORD(0x0100 | 0x0001), false, DWORD(pid)) else { return false }
        defer { CloseHandle(process) }
        return AssignProcessToJobObject(job, process)
    }
}
#endif

/// Starts a process. On Linux, with no signal blocked in it: a child has the signal mask of
/// the thread that starts it, and the threads of the system's pool block nearly all signals,
/// so a child started from one could not be asked to end (SIGTERM would wait for ever).
#if !os(Windows)
private func runUnmasked(_ process: Process) throws {
    #if canImport(Darwin)
    try process.run()
    #else
    var none = sigset_t(), before = sigset_t()
    sigemptyset(&none)
    pthread_sigmask(SIG_SETMASK, &none, &before)
    defer { pthread_sigmask(SIG_SETMASK, &before, nil) }
    try process.run()
    #endif
}
#endif

public struct LlamaHelperConfiguration: Sendable {
    /// The `llama-server` executable.
    public var executable: URL
    /// Stop the helper (and free the model's memory) after this long without a question.
    public var idleSeconds: Double
    /// How long loading a model may take before it is given up.
    public var startTimeout: Double
    /// Where the pid file is kept; `nil`: none.
    public var stateDirectory: URL?
    /// More for the helper's environment (tests).
    public var environment: [String: String]
    /// How often a port that turned out to be taken is replaced by another.
    public var portAttempts: Int
    /// How many of the model's layers the helper puts on the GPU (`-ngl`). `allLayers`: the
    /// whole model, which is what the app does. 0: none; then, where the GPU is CUDA's, the
    /// helper is started without seeing a GPU at all (it would otherwise still take memory there).
    public var gpuLayers: Int
    public static let allLayers = 99

    public init(executable: URL, idleSeconds: Double = 300, startTimeout: Double = 180, stateDirectory: URL? = nil, environment: [String: String] = [:], portAttempts: Int = 3,
                gpuLayers: Int = LlamaHelperConfiguration.allLayers) {
        self.gpuLayers = gpuLayers
        self.executable = executable
        self.idleSeconds = idleSeconds
        self.startTimeout = startTimeout
        self.stateDirectory = stateDirectory
        self.environment = environment
        self.portAttempts = portAttempts
    }
}

/// Where a running helper is reached.
public struct LlamaEndpoint: Sendable, Equatable {
    public var port: Int
    public var key: String
    public var base: URL { URL(string: "http://127.0.0.1:\(port)")! }
}

/// The process, where code that cannot wait for the actor reaches it (the app is quitting).
private final class ProcessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Helper?
    private var watcher: Process?
    private var watcherPipe: Pipe?
    private var log = ""

    func set(_ process: Helper?, watcher: Process?, pipe: Pipe?) {
        lock.withLock {
            self.process = process
            self.watcher = watcher
            self.watcherPipe = pipe
        }
    }
    var isRunning: Bool { lock.withLock { process?.isRunning ?? false } }
    var pid: Int32? { lock.withLock { process.flatMap { $0.isRunning ? $0.processIdentifier : nil } } }

    func append(_ text: String) {
        lock.withLock {
            log += text
            if log.utf8.count > 16_000 { log = String(log.suffix(8_000)) }
        }
    }
    var logTail: String { lock.withLock { log } }
    func clearLog() { lock.withLock { log = "" } }

    /// Ends the helper now: asked first, killed after a moment. Safe from any thread, at exit too.
    func kill(wait: Double = 2) {
        let (process, watcher, pipe): (Helper?, Process?, Pipe?) = lock.withLock {
            // (The process stays in reach until it has gone: the app may leave during the wait below, and must find it.)
            defer { self.watcher = nil; self.watcherPipe = nil }
            return (self.process, self.watcher, self.watcherPipe)
        }
        defer { lock.withLock { if self.process === process { self.process = nil } } }
        // The watcher first: it must not end a process that later has the helper's number.
        if let watcher, watcher.isRunning { endWatcher(watcher) }
        try? pipe?.fileHandleForWriting.close()
        guard let process, process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(wait)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { endOutright(process) }
    }

    /// The process is leaving: the helper is ended outright and not waited for. It keeps
    /// nothing that an orderly end would save (the model is a file it only reads), a kill
    /// cannot be refused or put off, and the system takes the remains of a child whose
    /// parent has gone. (Asked and waited for, a quit took as long as the helper took to put
    /// away a model of several gigabytes, or the whole wait when it was busy.)
    func killForExit() {
        let (process, watcher, pipe): (Helper?, Process?, Pipe?) = lock.withLock {
            defer { self.process = nil; self.watcher = nil; self.watcherPipe = nil }
            return (self.process, self.watcher, self.watcherPipe)
        }
        // The watcher first, as above.
        if let watcher, watcher.isRunning { endWatcher(watcher) }
        try? pipe?.fileHandleForWriting.close()
        if let process, process.isRunning { endOutright(process) }
    }
}

/// Every helper of this process, so that leaving the process ends them.
private enum LlamaHelpers {
    static let lock = NSLock()
    nonisolated(unsafe) static var boxes: [ProcessBox] = []
    nonisolated(unsafe) static var registered = false
    /// The process is leaving: no helper is started any more.
    nonisolated(unsafe) static var leaving = false

    static func add(_ box: ProcessBox) {
        lock.withLock {
            boxes.append(box)
            guard !registered else { return }
            registered = true
            atexit { LlamaHelpers.killAll() }
            // The app says so before it leaves (the name is AppKit's; this target is Foundation only).
            NotificationCenter.default.addObserver(forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: nil) { _ in LlamaHelpers.killAll() }
        }
    }
    static func killAll() {
        let all = lock.withLock { leaving = true; return boxes }
        for box in all { box.killForExit() }
    }
    /// Starts a helper (`body` starts it and puts it into its box), unless the process is
    /// leaving: false then. One that is started is in its box before `killAll` looks, so a
    /// question that asks for the helper while the app quits leaves none behind.
    static func start(_ body: () throws -> Void) rethrows -> Bool {
        try lock.withLock {
            if leaving { return false }
            try body()
            return true
        }
    }
}

public actor LlamaHelper {
    public let configuration: LlamaHelperConfiguration
    private let box = ProcessBox()
    private var endpoint: LlamaEndpoint?
    private var loaded: (model: URL, context: Int)?
    private var starting: Task<LlamaEndpoint, Error>?
    private var inFlight = 0
    /// Of those in flight: the ones that wait in `ready` for the others to end, before the model is changed.
    private var waitingHolders = 0
    private var idle: Task<Void, Never>?
    private var generation = 0
    /// Seconds the last start took, from launch to ready.
    public private(set) var lastLoadSeconds: Double?
    /// How many times a helper was started (tests; a restart after a death counts).
    public private(set) var starts = 0

    public init(configuration: LlamaHelperConfiguration) {
        self.configuration = configuration
        LlamaHelpers.add(box)
    }

    public var isRunning: Bool { box.isRunning && endpoint != nil }
    public nonisolated var processIdentifier: Int32? { box.pid }
    /// What leaving the process does to this helper: ended outright, nothing waited for.
    nonisolated func endForExit() { box.killForExit() }
    /// The end of what the helper printed (for an error's detail, and for tests).
    public nonisolated var logTail: String { box.logTail }

    /// The running helper with this model loaded; starts it (or starts it again: another
    /// model, another context size, or it died) when it is not. `onLoading` is called once
    /// when a start is needed, before it begins. Throws `AssistantError`.
    ///
    /// There is one helper, with one model: when it has another model (or context size) and a question is being
    /// answered with it, this waits until that question has ended, and does not end the helper under it.
    /// `holding`: the caller has called `begin()` for its own question.
    public func ready(model: URL, context: Int, holding: Bool = false, onLoading: (@Sendable () -> Void)? = nil) async throws -> LlamaEndpoint {
        var waits = false
        defer { if waits, holding { waitingHolders -= 1 } }
        while true {
            // (Whoever comes while a start is under way waits for it, and finds what it started: the start itself notes the
            // helper, not the one who asked for it, who may come to after those who waited.)
            while let under = starting {
                _ = try? await under.value
                if starting == under { starting = nil }
            }
            if let endpoint, let loaded, loaded.model == model, loaded.context == context, box.isRunning { return endpoint }
            // Questions that are being answered by the helper as it is: all that began, less those that wait here, less the caller's own.
            let others = inFlight - waitingHolders - (holding && !waits ? 1 : 0)
            guard loaded != nil, box.isRunning, others > 0 else { break }
            if !waits {
                waits = true
                if holding { waitingHolders += 1 }
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard FileManager.default.fileExists(atPath: model.path) else { throw AssistantError.noModel }
        guard FileManager.default.isExecutableFile(atPath: configuration.executable.path) else {
            throw AssistantError.runtime("The model's helper program is missing from the app (\(configuration.executable.lastPathComponent)).")
        }
        onLoading?()
        stopNow()
        let task = Task { () throws -> LlamaEndpoint in
            let endpoint = try await self.start(model: model, context: context)
            self.endpoint = endpoint
            self.loaded = (model, context)
            return endpoint
        }
        starting = task
        defer { if starting == task { starting = nil } }
        return try await task.value
    }

    /// A question begins and ends: the helper is not stopped for idleness in between.
    public func begin() {
        inFlight += 1
        idle?.cancel()
        idle = nil
    }

    public func end() {
        inFlight = max(0, inFlight - 1)
        guard inFlight == 0, configuration.idleSeconds > 0 else { return }
        idle?.cancel()
        let seconds = configuration.idleSeconds
        idle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
            guard !Task.isCancelled else { return }
            await self?.stopIfIdle()
        }
    }

    private func stopIfIdle() {
        if inFlight == 0 { stopNow() }
    }

    /// Stops the helper and frees the model's memory. The next `ready` starts it again.
    public func stop() { stopNow() }

    /// The same without waiting for the actor: for `Assistant.unload`, which never blocks.
    public nonisolated func stopSoon() { Task { await self.stop() } }

    private func stopNow() {
        idle?.cancel()
        idle = nil
        endpoint = nil
        loaded = nil
        generation += 1
        box.kill()
        removePidFile()
    }

    // MARK: starting

    private func start(model: URL, context: Int) async throws -> LlamaEndpoint {
        endStaleHelper()
        var lastError = AssistantError.runtime("The model's helper could not be started.")
        for _ in 0..<max(1, configuration.portAttempts) {
            guard let port = Self.freePort() else { throw AssistantError.runtime("No local port is free for the model's helper.") }
            do {
                return try await launch(model: model, context: context, port: port)
            } catch let error as StartFailure {
                switch error {
                case .portInUse: lastError = .runtime("The port for the model's helper was taken by another program."); continue
                case .failed(let reason): throw reason
                }
            }
        }
        throw lastError
    }

    private enum StartFailure: Error {
        case portInUse
        case failed(AssistantError)
    }

    private func launch(model: URL, context: Int, port: Int) async throws -> LlamaEndpoint {
        let key = Self.randomKey()
        let process = Helper()
        process.executableURL = configuration.executable
        process.arguments = ["-m", model.path, "--host", "127.0.0.1", "--port", String(port), "-c", String(context), "-np", "1", "-ngl", String(configuration.gpuLayers),
                             "--jinja", "--no-webui", "--cache-ram", "0", "--offline"]
        #if os(Windows)
        // What a program on Windows cannot do without (SystemRoot: the system's own libraries,
        // sockets among them), where its temporary files go, and what a helper built for a GPU
        // finds its libraries with (the path, CUDA's variables). Nothing else of the person's.
        var environment = ["LLAMA_API_KEY": key]
        for name in ["SystemRoot", "SystemDrive", "windir", "TEMP", "TMP", "USERPROFILE", "LOCALAPPDATA", "Path", "PATH", "CUDA_PATH", "CUDA_VISIBLE_DEVICES",
                     "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE"] {
            if let value = ProcessInfo.processInfo.environment[name] { environment[name] = value }
        }
        if configuration.gpuLayers == 0 { environment["CUDA_VISIBLE_DEVICES"] = "" }
        #else
        var environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "LLAMA_API_KEY": key]
        if let tmp = ProcessInfo.processInfo.environment["TMPDIR"] { environment["TMPDIR"] = tmp }
        #endif
        #if !canImport(Darwin) && !os(Windows)
        // CUDA's libraries may be found through LD_LIBRARY_PATH, and which GPUs are used is
        // said with CUDA_VISIBLE_DEVICES: both are handed on. Without layers on the GPU the
        // helper sees none.
        for key in ["LD_LIBRARY_PATH", "CUDA_VISIBLE_DEVICES"] {
            if let value = ProcessInfo.processInfo.environment[key] { environment[key] = value }
        }
        if configuration.gpuLayers == 0 { environment["CUDA_VISIBLE_DEVICES"] = "" }
        #endif
        environment.merge(configuration.environment) { _, new in new }
        process.environment = environment
        #if os(Windows)
        // (There is no one root; the helper's own folder is as good a place.)
        process.currentDirectoryURL = configuration.executable.deletingLastPathComponent()
        #else
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        #endif
        box.clearLog()
        let box = self.box
        #if os(Windows)
        process.output = { data in box.append(String(decoding: data, as: UTF8.self)) }
        #else
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { box.append(String(decoding: data, as: UTF8.self)) }
        }
        #endif
        let began = Date()
        let started: Bool
        do {
            started = try LlamaHelpers.start {
                #if os(Windows)
                try process.run()
                // In place of the watcher: the job, which Windows ends with this process.
                _ = HelperJob.take(process.processIdentifier)
                box.set(process, watcher: nil, pipe: nil)
                #else
                try runUnmasked(process)
                // The watcher: reads a pipe only this app writes to (it never does). When the app is
                // gone, however it went, the pipe ends and the watcher ends the helper.
                let watcher = Process(), pipe = Pipe()
                watcher.executableURL = URL(fileURLWithPath: "/bin/sh")
                watcher.arguments = ["-c", "/bin/cat >/dev/null; kill \"$0\" 2>/dev/null", String(process.processIdentifier)]
                watcher.standardInput = pipe
                watcher.standardOutput = FileHandle.nullDevice
                watcher.standardError = FileHandle.nullDevice
                watcher.environment = ["PATH": "/usr/bin:/bin"]
                let watching = (try? runUnmasked(watcher)) != nil
                box.set(process, watcher: watching ? watcher : nil, pipe: watching ? pipe : nil)
                #endif
            }
        } catch {
            throw StartFailure.failed(.runtime("The model's helper could not be started: \(error.localizedDescription)"))
        }
        guard started else { throw StartFailure.failed(.runtime("The model's helper is not started any more: \(ProcessInfo.processInfo.processName) is quitting.")) }
        starts += 1
        writePidFile(process.processIdentifier)

        let endpoint = LlamaEndpoint(port: port, key: key)
        let deadline = began.addingTimeInterval(configuration.startTimeout)
        while true {
            if !process.isRunning {
                // (What it printed last may still be in the pipe.)
                try? await Task.sleep(nanoseconds: 50_000_000)
                let failure = Self.startFailure(log: box.logTail, status: process.terminationStatus, signalled: Self.wasSignalled(process))
                box.kill(wait: 0)
                removePidFile()
                throw failure
            }
            if await Self.isHealthy(endpoint) { break }
            if Date() > deadline || Task.isCancelled {
                box.kill()
                removePidFile()
                throw StartFailure.failed(.runtime("The model took too long to load."))
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        lastLoadSeconds = Date().timeIntervalSince(began)
        return endpoint
    }

    /// Ended by a signal (Windows has none).
    private static func wasSignalled(_ process: Helper) -> Bool {
        #if os(Windows)
        return false
        #else
        return process.terminationReason == .uncaughtSignal
        #endif
    }

    /// Why a helper that ended while starting did, from what it printed.
    private static func startFailure(log: String, status: Int32, signalled: Bool) -> StartFailure {
        let lower = log.lowercased()
        let last = log.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.map { String($0.suffix(240)) } ?? "exit \(status)"
        if lower.contains("address already in use") || lower.contains("couldn't bind") || lower.contains("could not bind") || lower.contains("failed to bind") {
            return .portInUse
        }
        #if os(Windows)
        let killed = false
        #else
        let killed = signalled && status == SIGKILL
        #endif
        if lower.contains("out of memory") || lower.contains("failed to allocate") || lower.contains("insufficient memory") || lower.contains("unable to allocate")
            || lower.contains("std::bad_alloc") || killed {
            // (SIGKILL without a word: the system's memory pressure killer.)
            return .failed(.outOfMemory)
        }
        if lower.contains("failed to load model") || lower.contains("error loading model") || lower.contains("invalid magic") || lower.contains("failed to open") {
            return .failed(.runtime("This model file could not be loaded. It may be damaged or of a kind this version cannot read. (\(last))"))
        }
        return .failed(.runtime("The model's helper stopped while it was starting: \(last)"))
    }

    private static func isHealthy(_ endpoint: LlamaEndpoint) async -> Bool {
        var request = URLRequest(url: endpoint.base.appendingPathComponent("health"))
        request.timeoutInterval = 2
        request.setValue("Bearer \(endpoint.key)", forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await LlamaClient.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    /// A port of the loopback interface that is free now: the system picks it.
    static func freePort() -> Int? {
        #if os(Windows)
        // Winsock: the same calls under its own types. (0x0202: version 2.2.)
        var winsock = WSADATA()
        guard WSAStartup(0x0202, &winsock) == 0 else { return nil }
        defer { WSACleanup() }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        // (All bits set: INVALID_SOCKET.)
        guard fd != ~SOCKET(0) else { return nil }
        defer { closesocket(fd) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        address.sin_port = 0
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        guard bound else { return nil }
        return Int(UInt16(bigEndian: address.sin_port))
        #else
        #if canImport(Darwin)
        let stream = SOCK_STREAM
        #else
        let stream = Int32(SOCK_STREAM.rawValue)
        #endif
        let fd = socket(AF_INET, stream, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
        }
        guard bound else { return nil }
        return Int(UInt16(bigEndian: address.sin_port))
        #endif
    }

    static func randomKey() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<4).map { _ in String(generator.next() as UInt64, radix: 16) }.joined()
    }

    // MARK: a helper left behind

    private var pidFile: URL? { configuration.stateDirectory?.appendingPathComponent("llama-server.pid") }

    private func writePidFile(_ pid: Int32) {
        guard let pidFile else { return }
        try? FileManager.default.createDirectory(at: pidFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = Data("\(pid)\n".utf8)
        // (Whole or not at all, when that can be had. On Windows the move of the new file into its place was seen to fail
        // on a machine that wrote many files at once, and there was no pid file: then it is written where it belongs.)
        do { try text.write(to: pidFile, options: .atomic) } catch { try? text.write(to: pidFile) }
    }

    private func removePidFile() {
        if let pidFile { try? FileManager.default.removeItem(at: pidFile) }
    }

    /// Ends the helper of an earlier launch that is still there: the process the pid file
    /// names, when it is this helper program and not something else that has its number now.
    private func endStaleHelper() {
        guard let pidFile, let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else { return }
        if let program = Self.program(of: pid), Self.isSameFile(program, configuration.executable) {
            #if os(Windows)
            // (0x0001: PROCESS_TERMINATE.)
            if let process = OpenProcess(DWORD(0x0001), false, DWORD(pid)) {
                TerminateProcess(process, 1)
                CloseHandle(process)
            }
            #else
            sendSignal(pid, SIGTERM)
            #endif
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    /// The program a process runs; `nil`: there is no such process, or it is not ours to see.
    /// (Windows does not tell the case of letters in a file's name apart.)
    private static func isSameFile(_ one: URL, _ other: URL) -> Bool {
        let one = one.resolvingSymlinksInPath().path, other = other.resolvingSymlinksInPath().path
        #if os(Windows)
        return one.lowercased() == other.lowercased()
        #else
        return one == other
        #endif
    }

    private static func program(of pid: Int32) -> URL? {
        #if os(Windows)
        // (0x1000: PROCESS_QUERY_LIMITED_INFORMATION.)
        guard let process = OpenProcess(DWORD(0x1000), false, DWORD(pid)) else { return nil }
        defer { CloseHandle(process) }
        var name = [WCHAR](repeating: 0, count: 32_768)
        var length = DWORD(name.count)
        guard QueryFullProcessImageNameW(process, 0, &name, &length) else { return nil }
        return URL(fileURLWithPath: String(decoding: name.prefix(Int(length)), as: UTF16.self))
        #elseif canImport(Darwin)
        var buffer = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer))
        #else
        guard let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe") else { return nil }
        return URL(fileURLWithPath: path)
        #endif
    }
}
