// The load of dux itself, for the three bars at the end of the SQL view's status line and under Ask's input, and
// for the panel a click on them opens. As on the Mac it is the load the app makes and nothing else: this process
// together with the helpers it started (SystemLoad: the sampler for Windows reads them, the same model smooths
// the readings and keeps their last minute, the same words say them).
//
// Nothing here keeps time. The window asks for a reading four times a second (`load`), and only while it can be
// seen and is not minimized; when it stops asking it says so (`loadPause`), so that the next reading starts
// afresh instead of spreading the pause's work over one step. With the setting "Show the load of dux" off,
// nothing is read at all. Nothing that is read is written, logged or sent. (The network half is the app's own
// count, TransferCounter: the download of a model, and what DuckDB's requests moved, which the engine reads
// from DuckDB's log of them in memory while the setting is on; Core.swift sets that up.)
//
//   load       {"detail": true|false} -> {"shown": false}, or {"shown": true, "interval": seconds} with what
//              LoadOutline.bars says (the marks' lengths 0...1, "active", "warning", the bars' names, values and
//              tips) and, with "detail", "detail": what LoadOutline.detail says (the panel's four rows and their
//              histories)
//   loadPause  the window stopped asking
//
// For pictures and for the checks of the window, `DUX_LOAD_SCENE` names a file: while it holds the name of one
// of the made-up states (LoadExample.State.named: idle, busy, memory, download), the readings are that state's,
// of a made-up computer, and nothing of this one is read; while it is empty, missing or says anything else, the
// readings are the real ones.
#if os(Windows)
import Foundation
import SystemLoad

@MainActor
final class LoadCore {
    private(set) var model: LoadModel
    private let tuning: LoadTuning
    private let live: () -> LoadSample
    /// The file that names a made-up state, and the one that is being shown.
    private let scene: URL?
    private var example: (name: String, samples: LoadExample)?
    private(set) var isPaused = true

    /// `sample`: where the readings come from; `nil` reads this process and what it started.
    init(environment: [String: String] = [:], tuning: LoadTuning = LoadTuning(), sample: (() -> LoadSample)? = nil) {
        self.tuning = tuning
        model = LoadModel(tuning: tuning)
        if let sample {
            live = sample
        } else {
            let sampler = WindowsLoadSampler()
            live = { sampler.sample() }
        }
        scene = environment["DUX_LOAD_SCENE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
    }

    /// The made-up state the file names now, if it names one.
    private func named() -> (name: String, state: LoadExample.State)? {
        guard let scene, let text = try? String(contentsOf: scene, encoding: .utf8) else { return nil }
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return LoadExample.State.named[name].map { (name, $0) }
    }

    /// One reading, and what the window shows of it.
    func tick(detail: Bool, shown: Bool) -> [String: Any] {
        guard shown else {
            pause()
            return ["shown": false]
        }
        isPaused = false
        let reading: LoadReading
        if let wanted = named() {
            if example?.name != wanted.name {
                let minute = LoadExample.minute(endingIn: wanted.state)
                model = minute.model
                example = (wanted.name, minute.example)
            }
            reading = model.ingest(example!.samples.next())
        } else {
            if example != nil {
                // (Back from a made-up state: what it left is not this computer's.)
                example = nil
                model = LoadModel(tuning: tuning)
            }
            reading = model.ingest(live())
        }
        var answer = LoadOutline.bars(reading)
        answer["shown"] = true
        answer["interval"] = tuning.sampleInterval
        if detail { answer["detail"] = LoadOutline.detail(reading, history: model.history) }
        return answer
    }

    /// The window stopped asking (it is hidden, minimized, or the bars are switched off). What is shown and the
    /// history stay.
    func pause() {
        guard !isPaused else { return }
        isPaused = true
        model.pause()
    }
}

extension Core {
    /// The commands of the load bars; `nil` for a name that is not one of them.
    func loadCommand(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        switch name {
        case "load":
            return load.tick(detail: (command["detail"] as? NSNumber)?.boolValue ?? false, shown: Core.outline.app.showsLoad)
        case "loadPause":
            load.pause()
            return [:]
        default:
            return nil
        }
    }
}
#endif
