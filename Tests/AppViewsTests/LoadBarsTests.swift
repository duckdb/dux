// The load indicator's views (Sources/AppViews/LoadBarsView.swift, LoadMonitor.swift, LoadDetailView.swift)
// without a window and without a clock: readings are handed over, and what is shown is read off the layers
// and the words. The monitor is given its samples and is ticked by hand.
import AppKit
import SystemLoad
import Testing
@testable import AppViews

@MainActor
@Suite struct LoadBarsTests {
    final class Surroundings { var reduceMotion = false; var seen = true }
    private func bars(_ surroundings: Surroundings = Surroundings(), monitor: LoadMonitor? = nil) -> LoadBarsView {
        LoadBarsView(monitor: monitor, reduceMotion: { surroundings.reduceMotion }, canBeSeen: { _ in surroundings.seen })
    }
    private func reading(cpu: Double = 0, memory: Double = 0, read: Double = 0, write: Double = 0, receive: Double = 0, send: Double = 0, active: Bool = true, warning: Bool = false) -> LoadReading {
        var reading = LoadReading()
        (reading.cpuCores, reading.cores, reading.cpuShare) = (cpu * 8, 8, cpu)
        (reading.memoryBytes, reading.appMemoryBytes, reading.helperMemoryBytes, reading.physicalMemory, reading.memoryShare) = (UInt64(max(memory, 0) * 16) << 30, UInt64(max(memory, 0) * 16) << 30, 0, 16 << 30, memory)
        reading.diskRead = TransferReading(bytesPerSecond: read * 100e6, share: read)
        reading.diskWrite = TransferReading(bytesPerSecond: write * 100e6, share: write)
        reading.networkReceive = TransferReading(bytesPerSecond: receive * 25e6, share: receive)
        reading.networkSend = TransferReading(bytesPerSecond: send * 25e6, share: send)
        (reading.isActive, reading.memoryWarning) = (active, warning)
        return reading
    }
    /// A sample of one process that has used `cpu` seconds by `time`.
    private func sample(_ time: Double, cpu: Double) -> LoadSample {
        LoadSample(time: time, processes: [ProcessCounters(identity: .init(pid: 1, started: 1), cpuSeconds: cpu, diskBytesRead: 0, diskBytesWritten: 0, memoryBytes: 4 << 30)],
                   networkBytesReceived: 0, networkBytesSent: 0, cores: 8, physicalMemory: 16 << 30)
    }

    @Test func withoutWorkThereAreThreeTicks() {
        let view = bars()
        #expect(!view.showsBars)
        #expect(view.intrinsicContentSize == NSSize(width: 128, height: 24))
        view.show(reading(cpu: 0.01, memory: 0.3, active: false))
        #expect(!view.showsBars && !view.showsWarning)
    }

    @Test func theFillsAreTheSharesOfTheirTracks() {
        let view = bars()
        view.show(reading(cpu: 0.5, memory: 0.25, read: 1, write: 0.5, receive: 0.25, send: 0))
        #expect(view.showsBars)
        #expect(view.fillWidths == [18, 9, 16, 8, 4, 0])
        // What is read grows rightward from the half's leading edge; what is written leftward from its trailing edge.
        let fills = view.movingLayers.suffix(4).map(\.frame)
        #expect(fills[0].minX == 92 && fills[1].maxX == 108 && fills[1].minX == 100 && fills[2].minX == 112 && fills[3].maxX == 128)
        #expect(fills[0].minY > fills[1].minY)
        // Out of range, a fill stays on its track.
        view.show(reading(cpu: 7, memory: -1))
        #expect(view.fillWidths[0] == 36 && view.fillWidths[1] == 0)
    }

    @Test func onlyTheMemoryWarningHasAColour() {
        let view = bars()
        view.show(reading(cpu: 1, memory: 0.5, read: 1, write: 1, receive: 1, send: 1))
        func isGrey(_ layer: CALayer) -> Bool {
            guard let parts = layer.backgroundColor?.components, parts.count >= 3 else { return false }
            return parts[0] == parts[1] && parts[1] == parts[2]
        }
        #expect(view.movingLayers.dropFirst(2).allSatisfy(isGrey) && !view.showsWarning)
        view.show(reading(cpu: 1, memory: 0.9, warning: true))
        #expect(view.showsWarning)
        #expect(view.movingLayers.dropFirst(2).filter { !isGrey($0) }.count == 1)
        view.show(reading(cpu: 1, memory: 0.5))
        #expect(!view.showsWarning)
    }

    @Test func theBarsSayWhatTheyShow() {
        let view = bars()
        view.show(reading(cpu: 0.5, memory: 0.25, read: 0.36))
        #expect(view.isAccessibilityElement() && view.accessibilityRole() == .group && view.accessibilityLabel() == "Load of dux")
        let elements = view.subviews.filter { $0.isAccessibilityElement() }
        #expect(elements.count == 3 && elements.allSatisfy { $0.accessibilityRole() == .levelIndicator })
        #expect(elements.map { $0.accessibilityLabel() ?? "" } == ["Processor load of dux", "Memory use of dux", "Disk and network transfer of dux"])
        #expect(elements.map { $0.accessibilityValue() as? String ?? "" } == LoadWords.Bar.allCases.map { LoadWords.value($0, view.reading) })
        #expect((elements[0].accessibilityValue() as? String)?.hasPrefix("50 percent of all cores") == true)
        // A tip per bar, with the value of the moment.
        view.layoutSubtreeIfNeeded()
        view.layout()
        for (index, bar) in LoadWords.Bar.allCases.enumerated() {
            let tip = view.view(view, stringForToolTip: 0, point: .zero, userData: UnsafeMutableRawPointer(bitPattern: index + 1))
            #expect(tip == LoadWords.tip(bar, view.reading))
        }
        // The bars take the click as one; the parts for VoiceOver take none.
        #expect(elements.allSatisfy { $0.hitTest(NSPoint(x: 1, y: 1)) == nil })
    }

    @Test func withReduceMotionNothingMovesBetweenReadings() {
        let surroundings = Surroundings()
        let view = bars(surroundings)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView?.addSubview(view)
        func animations() -> [String] { view.movingLayers.flatMap { $0.animationKeys() ?? [] } }
        // Not in a window nothing moves either way.
        #expect(!bars().movesBetweenReadings)
        surroundings.reduceMotion = true
        view.show(reading(cpu: 0.8, memory: 0.4, read: 0.5))
        #expect(animations().isEmpty && !view.movesBetweenReadings && view.showsBars && view.fillWidths[0] == 36 * 0.8)
        view.show(reading(cpu: 0.1, active: false))
        #expect(animations().isEmpty && !view.showsBars)
        // Without it, the layers move to the next reading, and the bars fade in.
        surroundings.reduceMotion = false
        view.show(reading(cpu: 0.6, memory: 0.4, read: 0.5))
        #expect(view.movesBetweenReadings && view.showsBars && view.fillWidths[0] == 36 * 0.6)
    }

    @Test func theMonitorRunsOnlyWhileABarCanBeSeen() {
        var time = 0.0, taken = 0
        let monitor = LoadMonitor(keepsTime: false) {
            taken += 1
            time += 0.25
            return self.sample(time, cpu: time * 4)
        }
        let surroundings = Surroundings()
        let view = bars(surroundings, monitor: monitor)
        // Not in a window: nothing is read.
        #expect(!monitor.isRunning && !view.wantsLoad)
        monitor.tick()
        #expect(taken == 0)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 60), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView?.addSubview(view)
        #expect(monitor.isRunning && taken == 1)
        monitor.tick()
        monitor.tick()
        #expect(taken == 3 && view.reading.cpuCores == 4 && view.reading.cpuShare == 0.5 && view.showsBars)
        // Covered or minimized: the monitor stops, and what was shown stays.
        surroundings.seen = false
        view.surroundingsChanged()
        #expect(!monitor.isRunning)
        monitor.tick()
        #expect(taken == 3 && view.reading.cpuShare == 0.5)
        // Seen again long after: the time in between is not one step's work.
        time = 600
        surroundings.seen = true
        view.surroundingsChanged()
        #expect(monitor.isRunning && taken == 4 && view.reading.cpuShare == 0.5)
        // Hidden (the setting is off), and shown again.
        view.isHidden = true
        #expect(!monitor.isRunning)
        view.isHidden = false
        #expect(monitor.isRunning)
        // A second view shares the monitor and gets what is shown at once; the monitor stops when the last one goes.
        let other = bars(Surroundings(), monitor: monitor)
        #expect(other.reading == view.reading)
        view.removeFromSuperview()
        #expect(!monitor.isRunning)
        window.contentView?.addSubview(other)
        #expect(monitor.isRunning)
        other.monitor = nil
        #expect(!monitor.isRunning)
    }

    @Test func theDetailPanelHasTheNumbersAndSaysWhatIsMeasured() {
        var model = LoadModel()
        for step in 0..<12 {
            let app = ProcessCounters(identity: .init(pid: 1, started: 1), cpuSeconds: Double(step) * 0.5, diskBytesRead: UInt64(step) * 9_000_000, diskBytesWritten: 0, memoryBytes: 1 << 30)
            let helper = ProcessCounters(identity: .init(pid: 2, started: 1), cpuSeconds: 0, diskBytesRead: 0, diskBytesWritten: 0, memoryBytes: 3 << 30)
            model.ingest(LoadSample(time: Double(step) * 0.25, processes: [app, helper], networkBytesReceived: 0, networkBytesSent: 0, cores: 8, physicalMemory: 16 << 30))
        }
        let detail = LoadDetailViewController()
        detail.show(model.reading, history: model.history)
        #expect(detail.view.frame.size == NSSize(width: 396, height: 365))
        #expect(detail.lines == [
            ["Processor", "2.0 of 8 cores", "dux and its helpers · of all cores"],
            ["Memory", "4 GB of 16 GB", "App 1 GB · helpers 3 GB"],
            ["Disk", "R 36 MB/s · W 0 KB/s", "dux and its helpers"],
            ["Network", "↓ 0 KB/s · ↑ 0 KB/s", "DuckDB requests · model downloads"],
        ])
        #expect(!detail.memoryIsWarned)
        // The histories: the newest value at the right edge, a minute across the width, never outside the picture.
        detail.view.layoutSubtreeIfNeeded()
        let history = LoadHistoryView(name: "Processor")
        history.frame = NSRect(origin: .zero, size: LoadHistoryView.size)
        history.show([[0, 0.5, 1, 7]], scale: 1, capacity: 240)
        let points = history.points([0, 0.5, 1, 7])
        #expect(points.last!.x == 129.5 && points[0].y == 2 && points[1].y == 16 && points[2].y == 30 && points[3].y == 30)
        #expect(history.points(Array(repeating: 0, count: 240)).first!.x == 0.5)
        // The warning is the number's colour and the note's words.
        var warned = model.reading
        warned.memoryWarning = true
        detail.show(warned, history: model.history)
        #expect(detail.memoryIsWarned && detail.lines[1][2] == "Using most of this computer’s memory")
    }
}
