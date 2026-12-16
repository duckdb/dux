// The load indicator in words: the numbers of the detail panel, the tips over the bars, and what is said to
// somebody who cannot see them. The same words on every platform.
import Foundation

public enum LoadWords {
    /// What is measured, in one phrase.
    public static let subject = "dux and its helpers"
    public static let title = "Load of dux"
    public static let window = "Last 60 seconds"
    public static let notMeasured = "Not measured"

    private static func decimal(_ value: Double, digits: Int) -> String {
        String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    /// "0", "0.4", "3.2", "12": one decimal below ten, none from there.
    static func short(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0" }
        if value < 0.05 { return "0" }
        return value < 9.95 ? decimal(value, digits: 1) : decimal(value, digits: 0)
    }

    /// An amount of memory: "512 MB", "3.2 GB" (binary units under the names the Mac uses for memory).
    public static func memory(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        if megabytes < 1000 { return decimal(megabytes, digits: 0) + " MB" }
        let gigabytes = megabytes / 1024
        let text = gigabytes < 99.95 ? decimal(gigabytes, digits: 1) : decimal(gigabytes, digits: 0)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " GB"
    }

    /// A transfer rate: "0 KB/s", "340 KB/s", "36 MB/s" (decimal units, as for files).
    public static func rate(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 500 else { return "0 KB/s" }
        let kilobytes = bytesPerSecond / 1000
        if kilobytes < 999.5 { return decimal(kilobytes, digits: 0) + " KB/s" }
        return short(kilobytes / 1000) + " MB/s"
    }

    public static func percent(_ share: Double) -> String {
        let value = share.isFinite ? min(max(share, 0), 1) * 100 : 0
        return (value > 0 && value < 1 ? "under 1" : decimal(value, digits: 0)) + " percent"
    }

    // MARK: the detail panel

    /// "1.3 of 10 cores"
    public static func cpuValue(_ reading: LoadReading) -> String {
        guard let cores = reading.cpuCores else { return notMeasured }
        return "\(short(cores)) of \(reading.cores) \(reading.cores == 1 ? "core" : "cores")"
    }
    public static let cpuNote = "\(subject) · of all cores"

    /// "4.2 GB of 16 GB"
    public static func memoryValue(_ reading: LoadReading) -> String {
        guard let bytes = reading.memoryBytes else { return notMeasured }
        return reading.physicalMemory > 0 ? "\(memory(bytes)) of \(memory(reading.physicalMemory))" : memory(bytes)
    }
    /// "App 0.9 GB · helpers 3.3 GB" (the value before it says of how much), or the warning in words.
    public static func memoryNote(_ reading: LoadReading) -> String {
        if reading.memoryWarning { return "Using most of this computer’s memory" }
        guard let app = reading.appMemoryBytes, let helpers = reading.helperMemoryBytes else { return subject }
        return "App \(memory(app)) · helpers \(memory(helpers))"
    }

    /// "R 36 MB/s · W 85 MB/s"
    public static func diskValue(_ reading: LoadReading) -> String {
        guard let read = reading.diskRead.bytesPerSecond, let write = reading.diskWrite.bytesPerSecond else { return notMeasured }
        return "R \(rate(read)) · W \(rate(write))"
    }
    /// On Windows the system counts what a process reads and writes whatever it is on: files above all, and pipes.
    #if os(Windows)
    public static let diskNote = "\(subject) · files and pipes"
    static let diskTip = "what \(subject) read (top) and wrote (bottom) through files and pipes"
    #else
    public static let diskNote = subject
    static let diskTip = "what \(subject) read from (top) and wrote to (bottom) storage"
    #endif

    /// "↓ 12 MB/s · ↑ 0 KB/s"
    public static func networkValue(_ reading: LoadReading) -> String {
        guard let receive = reading.networkReceive.bytesPerSecond, let send = reading.networkSend.bytesPerSecond else { return notMeasured }
        return "↓ \(rate(receive)) · ↑ \(rate(send))"
    }
    /// What the network half counts (LoadRates.swift, `TransferCounter`): DuckDB's requests in the app's windows,
    /// each when it has ended, and the download of a model as it comes. (Short: the panel has room for some 36
    /// letters. That a request counts when it ends is in the bar's tip and in the help.)
    public static let networkNote = "DuckDB requests · model downloads"
    /// Under the histories: what a dashed line is.
    public static let legend = "Dashed: writes and uploads"

    // MARK: the bars

    public enum Bar: Int, CaseIterable, Sendable { case cpu, memory, transfer }

    /// The name of a bar for somebody who cannot see it.
    public static func label(_ bar: Bar) -> String {
        switch bar {
        case .cpu: return "Processor load of dux"
        case .memory: return "Memory use of dux"
        case .transfer: return "Disk and network transfer of dux"
        }
    }

    /// What a bar says at this moment, as a sentence.
    public static func value(_ bar: Bar, _ reading: LoadReading) -> String {
        switch bar {
        case .cpu:
            guard reading.cpuCores != nil else { return notMeasured }
            return "\(percent(reading.cpuShare)) of all cores: \(cpuValue(reading))"
        case .memory:
            guard reading.memoryBytes != nil else { return notMeasured }
            return "\(percent(reading.memoryShare)) of this computer’s memory: \(memoryValue(reading))" + (reading.memoryWarning ? ". Warning: \(memoryNote(reading))" : "")
        case .transfer:
            guard let read = reading.diskRead.bytesPerSecond, let write = reading.diskWrite.bytesPerSecond else { return notMeasured }
            var text = "Disk: reading \(rate(read)), writing \(rate(write))"
            if let receive = reading.networkReceive.bytesPerSecond, let send = reading.networkSend.bytesPerSecond {
                text += ". Network: receiving \(rate(receive)), sending \(rate(send))"
            }
            return text
        }
    }

    /// The tip over a bar: what it is, what it is held against, and its value now.
    public static func tip(_ bar: Bar, _ reading: LoadReading) -> String {
        switch bar {
        case .cpu:
            return "Processor: \(cpuValue(reading)).\nProcessor time of \(subject), against all cores of this computer. Click for details."
        case .memory:
            return "Memory: \(memoryValue(reading)).\nMemory of \(subject), against this computer’s memory."
                + (reading.memoryWarning ? "\n\(memoryNote(reading))." : "") + " Click for details."
        case .transfer:
            return "Disk: \(diskValue(reading)). Network: \(networkValue(reading)).\n"
                + "Left: \(diskTip); full at 100 MB/s. "
                + "Right: what DuckDB in dux received (top) and sent (bottom) in web requests, counted when a request ends, "
                + "and model downloads; full at 25 MB/s. The terminal and other network use are not counted. Click for details."
        }
    }
}
