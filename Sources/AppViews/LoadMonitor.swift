// Where the load indicator's readings come from: one monitor for the whole app reads the system four times a
// second and hands what the bars show to every view that shows it.
//
// It does nothing while there is nothing to show it in: the timer runs only while at least one of its views is
// in a window that can be seen (not hidden, not covered, not minimized) and stops when the last one goes. The
// timer has a tolerance, so that the system can fire it together with others. One reading is a handful of
// system calls about the app's own processes (SystemLoad's sampler); nothing is written, logged or sent. (The
// network half is the app's own count, TransferCounter: the download of a model, and what DuckDB's requests
// moved, which the engine reads from DuckDB's log of them in memory while the bars are switched on.)
import AppKit
import SystemLoad

@MainActor
public protocol LoadObserver: AnyObject {
    /// Whether this view can be seen right now.
    var wantsLoad: Bool { get }
    func loadDidChange(_ reading: LoadReading, history: LoadHistory)
}

@MainActor
public final class LoadMonitor {
    /// The app's monitor, reading this process and what it started.
    public static let shared = LoadMonitor()

    public private(set) var model: LoadModel
    private let sample: () -> LoadSample
    private var observers: [() -> LoadObserver?] = []
    private var timer: Timer?
    /// Whether the timer is made at all (not in tests, which call `tick()` themselves).
    private let keepsTime: Bool

    public init(tuning: LoadTuning = LoadTuning(), keepsTime: Bool = true, sample: (() -> LoadSample)? = nil) {
        model = LoadModel(tuning: tuning)
        self.keepsTime = keepsTime
        if let sample {
            self.sample = sample
        } else {
            let sampler = MacLoadSampler()
            self.sample = { sampler.sample() }
        }
    }

    public var isRunning = false

    public func add(_ observer: LoadObserver) {
        observers.removeAll { $0() == nil || $0() === observer }
        observers.append { [weak observer] in observer }
        // What is shown elsewhere is shown here at once.
        observer.loadDidChange(model.reading, history: model.history)
        observersChanged()
    }

    public func remove(_ observer: LoadObserver) {
        observers.removeAll { $0() == nil || $0() === observer }
        observersChanged()
    }

    /// A view came, went, was hidden or uncovered: the monitor runs exactly while one of them can be seen.
    public func observersChanged() {
        observers.removeAll { $0() == nil }
        let wanted = observers.contains { $0()?.wantsLoad ?? false }
        guard wanted != isRunning else { return }
        isRunning = wanted
        if wanted {
            if keepsTime {
                let timer = Timer(timeInterval: model.tuning.sampleInterval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
                timer.tolerance = model.tuning.sampleInterval / 5
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
            tick()
        } else {
            timer?.invalidate()
            timer = nil
            model.pause()
        }
    }

    /// One reading, handed to the views that can be seen.
    public func tick() {
        guard isRunning else { return }
        let reading = model.ingest(sample())
        let history = model.history
        var gone = false
        for observer in observers {
            guard let view = observer() else { gone = true; continue }
            if view.wantsLoad { view.loadDidChange(reading, history: history) }
        }
        if gone { observersChanged() }
    }
}
