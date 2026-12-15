// Scene `load` of `DuckDB --render-shots`: the load bars in the status line, in the states they have, and their
// detail panel. The bars of these windows read nothing of the machine (LoadIndicator.isLive is off for the
// run): every picture shows readings that are made up here, by the same model that smooths the real ones.
import AppKit
import AppViews
import SystemLoad

extension Shots {
    /// What the app is doing in a picture: cores in use, memory of the app and of its helper, and transfers in MB/s.
    struct LoadState {
        var cores: Double
        var appMemory: Double
        var helperMemory: Double
        var read = 0.0, written = 0.0, received = 0.0

        /// The model answering: most cores busy in the helper's name, its memory beside the app's.
        static let answering = LoadState(cores: 7.6, appMemory: 0.9, helperMemory: 5.8, read: 3)
    }

    /// A minute that begins quietly and ends in `state`, as the model shows it: 240 samples, a quarter of a second apart.
    static func load(endingIn state: LoadState, quietUntil rise: Int = 150) -> LoadModel {
        var model = LoadModel()
        let gigabyte = Double(1 << 30)
        var cpu = 0.0, read = 0.0, written = 0.0, received = 0.0
        for step in 0..<240 {
            // How far the work has come: nothing, then a rise over five seconds, then steady with a slow swell.
            let ramp = min(max(Double(step - rise) / 20, 0), 1)
            let share = ramp * (0.94 + 0.06 * sin(Double(step) / 9))
            cpu += (0.04 + (state.cores - 0.04) * share) * 0.25
            read += state.read * share * 250_000
            written += state.written * share * 250_000
            received += state.received * share * 250_000
            let app = ProcessCounters(identity: .init(pid: 1, started: 1), cpuSeconds: cpu, diskBytesRead: UInt64(read), diskBytesWritten: UInt64(written),
                                      memoryBytes: UInt64((0.6 + (state.appMemory - 0.6) * ramp) * gigabyte))
            let helper = ProcessCounters(identity: .init(pid: 2, started: 1), cpuSeconds: 0, diskBytesRead: 0, diskBytesWritten: 0, memoryBytes: UInt64(state.helperMemory * gigabyte))
            model.ingest(LoadSample(time: Double(step) * 0.25, processes: [app, helper], networkBytesReceived: UInt64(received), networkBytesSent: 0,
                                    cores: 10, physicalMemory: 16 << 30))
        }
        return model
    }

    static func loadScene(_ controller: DatabaseWindowController, _ options: Options, suffix: String) async throws {
        let bars = controller.results.loadBars
        guard bars.window != nil, !bars.isHidden, bars.frame.width == LoadBarsView.groupSize.width else {
            throw Failure(description: "the status line has no load bars: \(bars.frame), hidden \(bars.isHidden)")
        }
        let states: [(String, LoadState)] = [
            ("idle", LoadState(cores: 0.04, appMemory: 0.6, helperMemory: 3.2)),
            ("busy", LoadState(cores: 9.7, appMemory: 5.4, helperMemory: 3.2, read: 42, written: 6)),
            ("memory", LoadState(cores: 6.3, appMemory: 10.3, helperMemory: 3.2, read: 36, written: 85)),
            ("download", LoadState(cores: 1.4, appMemory: 0.9, helperMemory: 3.2, written: 14, received: 14)),
        ]
        for (name, state) in states {
            let model = load(endingIn: state)
            bars.show(model.reading, history: model.history)
            guard model.reading.isActive == (name != "idle"), model.reading.memoryWarning == (name == "memory") else {
                throw Failure(description: "the load scene \(name) shows \(model.reading)")
            }
            await pause(0.6)
            try capture(controller.window, "load-\(name)" + suffix, in: options)
        }
        // The detail panel, over the bars, in the state that has the most to say.
        let model = load(endingIn: states[2].1)
        bars.show(model.reading, history: model.history)
        bars.toggleDetail()
        guard bars.detailIsShown, let detail = bars.detailController else { throw Failure(description: "the load bars' detail panel did not open") }
        try await wait("the load bars' detail panel to be up") { detail.view.window?.isVisible ?? false }
        guard detail.view.frame.size == LoadDetailViewController.size else { throw Failure(description: "the load bars' detail panel is \(detail.view.frame.size)") }
        print("shots: the load bars' detail panel: " + detail.lines.map { $0.joined(separator: " | ") }.joined(separator: "; "))
        bars.toggleDetail()
        guard !bars.detailIsShown else { throw Failure(description: "the load bars' detail panel did not close") }
        // Its picture: the same panel in a plain window of its own (a popover of a window that is on no screen
        // is not always there to be drawn).
        let panel = LoadDetailViewController()
        panel.show(model.reading, history: model.history)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: LoadDetailViewController.size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = panel
        window.backgroundColor = .windowBackgroundColor
        place(window, size: LoadDetailViewController.size)
        await pause(0.3)
        try capture(window, "load-detail" + suffix, in: options)
        window.close()
        bars.show(LoadReading())
    }
}
