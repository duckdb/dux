// The load indicator's core (Sources/SystemLoad) with samples and times that the tests make up: nothing here
// waits, reads a clock or depends on how fast the machine is.
import Foundation
import Testing
@testable import SystemLoad

private func process(_ pid: Int32, cpu: Double = 0, read: UInt64 = 0, written: UInt64 = 0, memory: UInt64 = 0, started: UInt64 = 1) -> ProcessCounters {
    ProcessCounters(identity: .init(pid: pid, started: started), cpuSeconds: cpu, diskBytesRead: read, diskBytesWritten: written, memoryBytes: memory)
}
private let gigabyte: UInt64 = 1 << 30
private func sample(_ time: Double, _ processes: [ProcessCounters], received: UInt64? = 0, sent: UInt64? = 0, cores: Int = 8, memory: UInt64 = 16 * gigabyte) -> LoadSample {
    LoadSample(time: time, processes: processes, ownProcesses: processes.isEmpty ? 0 : 1, networkBytesReceived: received, networkBytesSent: sent, cores: cores, physicalMemory: memory)
}
private func close(_ a: Double, _ b: Double, within tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }

@Suite struct SmoothingTests {
    @Test func theFirstSampleIsTakenAsItIs() {
        var smoother = ExponentialSmoother(timeConstant: 1.2)
        #expect(smoother.value == nil)
        #expect(smoother.update(0.7, elapsed: 0) == 0.7)
        #expect(smoother.value == 0.7)
    }

    @Test func aStepIsFollowedByTheFormula() {
        var smoother = ExponentialSmoother(timeConstant: 1.2)
        smoother.update(0, elapsed: 0)
        // One time constant: 1 − 1/e of the way.
        #expect(close(smoother.update(1, elapsed: 1.2), 1 - exp(-1)))
        // Four steps of 250 ms are one step of a second: the smoothing does not depend on how often it is asked.
        var often = ExponentialSmoother(timeConstant: 1.2), once = ExponentialSmoother(timeConstant: 1.2)
        often.update(0, elapsed: 0); once.update(0, elapsed: 0)
        for _ in 0..<4 { often.update(1, elapsed: 0.25) }
        once.update(1, elapsed: 1)
        #expect(close(often.value!, once.value!, within: 1e-12))
        #expect(close(once.value!, 1 - exp(-1 / 1.2)))
    }

    @Test func itNeverOvershootsAndSettles() {
        var smoother = ExponentialSmoother(timeConstant: 1.8)
        smoother.update(0.2, elapsed: 0)
        var before = 0.2
        for _ in 0..<200 {
            let now = smoother.update(0.9, elapsed: 0.25)
            #expect(now >= before && now <= 0.9)
            before = now
        }
        #expect(close(before, 0.9, within: 1e-6))
    }

    @Test func oddStepsAndSamplesChangeNothingTheyShouldNot() {
        var smoother = ExponentialSmoother(timeConstant: 1.2)
        smoother.update(0.5, elapsed: 0)
        #expect(smoother.update(1, elapsed: 0) == 0.5)
        #expect(smoother.update(1, elapsed: -3) == 0.5)
        #expect(smoother.update(.nan, elapsed: 1) == 0.5)
        #expect(smoother.update(.infinity, elapsed: 1) == 0.5)
        // A very long step lands on the sample; no time constant follows at once.
        #expect(close(smoother.update(1, elapsed: 1e6), 1))
        var immediate = ExponentialSmoother(timeConstant: 0)
        immediate.update(0, elapsed: 0)
        #expect(immediate.update(0.4, elapsed: 0.25) == 0.4)
        smoother.reset()
        #expect(smoother.update(0.1, elapsed: 5) == 0.1)
    }
}

@Suite struct HistoryRingTests {
    @Test func itFillsThenDropsTheOldest() {
        var ring = HistoryRing<Int>(capacity: 4)
        #expect(ring.isEmpty && ring.last == nil && ring.elements.isEmpty)
        for value in 1...3 { ring.append(value) }
        #expect(ring.elements == [1, 2, 3] && ring.count == 3 && ring.last == 3 && ring[0] == 1)
        for value in 4...9 { ring.append(value) }
        #expect(ring.elements == [6, 7, 8, 9] && ring.count == 4 && ring.last == 9)
        #expect((0..<4).map { ring[$0] } == [6, 7, 8, 9])
        ring.removeAll()
        #expect(ring.isEmpty)
        ring.append(1)
        #expect(ring.elements == [1])
    }

    @Test func aMinuteAtFourSamplesASecond() {
        var ring = HistoryRing<Double>(capacity: LoadTuning().historyCapacity)
        for index in 0..<1000 { ring.append(Double(index)) }
        #expect(ring.count == 240 && ring[0] == 760 && ring.last == 999)
        #expect(HistoryRing<Int>(capacity: 0).capacity == 1)
    }
}

@Suite struct RateTests {
    @Test func ratesAreDifferencesOverTheTimeBetween() {
        var tracker = RateTracker()
        #expect(tracker.rates(for: sample(10, [process(1, cpu: 5, read: 1000, written: 0)])) == nil)
        let rates = tracker.rates(for: sample(10.25, [process(1, cpu: 5.5, read: 1000 + 25_000_000, written: 5_000_000)], received: 1_000_000, sent: 250))
        #expect(rates != nil)
        #expect(close(rates!.elapsed, 0.25) && close(rates!.cpuCores, 2))
        #expect(close(rates!.diskReadBytesPerSecond, 100_000_000) && close(rates!.diskWriteBytesPerSecond, 20_000_000))
        #expect(close(rates!.networkReceiveBytesPerSecond!, 4_000_000) && close(rates!.networkSendBytesPerSecond!, 1000))
        // A slow step gives the same rate for the same work per second.
        let slow = tracker.rates(for: sample(12.25, [process(1, cpu: 9.5, read: 1000 + 25_000_000, written: 5_000_000)], received: 1_000_000, sent: 250))
        #expect(close(slow!.cpuCores, 2) && slow!.diskReadBytesPerSecond == 0 && slow!.networkReceiveBytesPerSecond == 0)
    }

    @Test func helpersComeAndGoWithoutNegativeWork() {
        var tracker = RateTracker()
        _ = tracker.rates(for: sample(0, [process(1, cpu: 10), process(7, cpu: 100, read: 9_000_000)]))
        // The helper ended: its hundred seconds are gone from the sum, and that is no work undone.
        let after = tracker.rates(for: sample(1, [process(1, cpu: 10.5)]))
        #expect(close(after!.cpuCores, 0.5) && after!.diskReadBytesPerSecond == 0)
        // A new helper: what it has used since it began was used in this step.
        let started = tracker.rates(for: sample(2, [process(1, cpu: 10.5), process(8, cpu: 0.75, read: 2_000_000)]))
        #expect(close(started!.cpuCores, 0.75) && close(started!.diskReadBytesPerSecond, 2_000_000))
        // The same number given to another process is another process.
        let reused = tracker.rates(for: sample(3, [process(1, cpu: 10.5), process(8, cpu: 0.25, started: 99)]))
        #expect(close(reused!.cpuCores, 0.25))
        // A counter that went backwards is no growth.
        let backwards = tracker.rates(for: sample(4, [process(1, cpu: 9), process(8, cpu: 0.25, started: 99)]))
        #expect(backwards!.cpuCores == 0)
    }

    @Test func noRateWithoutTimeOrWithoutACount() {
        var tracker = RateTracker()
        _ = tracker.rates(for: sample(5, [process(1)], received: nil, sent: nil))
        #expect(tracker.rates(for: sample(5, [process(1, cpu: 1)])) == nil)
        #expect(tracker.rates(for: sample(4, [process(1, cpu: 1)])) == nil)
        let uncounted = tracker.rates(for: sample(6, [process(1, cpu: 2)], received: nil, sent: nil))
        #expect(uncounted != nil && uncounted!.networkReceiveBytesPerSecond == nil && uncounted!.networkSendBytesPerSecond == nil)
        tracker.reset()
        #expect(tracker.rates(for: sample(7, [process(1, cpu: 50)])) == nil)
    }

    @Test func theAppsOwnCountOfItsTransfers() {
        let counter = TransferCounter()
        counter.add(received: 1200)
        counter.add(received: -5)
        // What DuckDB's requests moved comes in both directions at once.
        counter.add(received: 800, sent: 300)
        counter.add(received: 0, sent: 0)
        #expect(counter.totals.received == 2000 && counter.totals.sent == 300)
    }
}

@Suite struct LoadModelTests {
    /// Samples every 250 ms from `start`, with what `make` says the processes are at each.
    private func run(_ model: inout LoadModel, from start: Double, steps: Int, _ make: (Int) -> [ProcessCounters], received: (Int) -> UInt64 = { _ in 0 }) {
        for step in 0..<steps { model.ingest(sample(start + Double(step) * 0.25, make(step), received: received(step))) }
    }

    @Test func processorTimeIsHeldAgainstAllCoresAndSmoothed() {
        var model = LoadModel()
        // Four of eight cores busy: a second of processor time per 250 ms.
        run(&model, from: 0, steps: 2) { [process(1, cpu: Double($0))] }
        #expect(close(model.reading.cpuCores!, 4) && close(model.reading.cpuShare, 0.5) && model.reading.cores == 8)
        // Then nothing: the number says so at once, the bar follows with τ = 1.2 s.
        model.ingest(sample(0.5, [process(1, cpu: 1)]))
        #expect(model.reading.cpuCores == 0)
        #expect(close(model.reading.cpuShare, 0.5 * exp(-0.25 / 1.2)))
        // More than all cores (it cannot be, but a bar must not leave its track).
        var over = LoadModel()
        run(&over, from: 0, steps: 2) { [process(1, cpu: Double($0) * 100)] }
        #expect(over.reading.cpuShare == 1)
    }

    @Test func memoryIsTheAppAndItsHelpersAgainstTheComputers() {
        var model = LoadModel()
        model.ingest(sample(0, [process(1, memory: gigabyte), process(2, memory: 3 * gigabyte)]))
        let reading = model.reading
        #expect(reading.memoryBytes == 4 * gigabyte && reading.appMemoryBytes == gigabyte && reading.helperMemoryBytes == 3 * gigabyte)
        #expect(close(reading.memoryShare, 0.25) && !reading.memoryWarning && reading.cpuCores == nil)
        // The helper goes: the amount is right at once, the bar follows with τ = 1.8 s.
        model.ingest(sample(0.25, [process(1, memory: gigabyte)]))
        #expect(model.reading.memoryBytes == gigabyte && model.reading.helperMemoryBytes == 0)
        #expect(close(model.reading.memoryShare, 0.0625 + (0.25 - 0.0625) * exp(-0.25 / 1.8)))
    }

    @Test func theMemoryWarningNeedsAWhileToComeAndAWhileToGo() {
        var model = LoadModel()
        let high = [process(1, memory: 14 * gigabyte)], middle = [process(1, memory: UInt64(12.4 * Double(gigabyte)))], low = [process(1, memory: 4 * gigabyte)]
        model.ingest(sample(0, high))
        model.ingest(sample(0.75, high))
        #expect(!model.reading.memoryWarning)
        model.ingest(sample(1, high))
        #expect(model.reading.memoryWarning && model.reading.isActive)
        // Between the two marks it stays, however long.
        model.ingest(sample(60, middle))
        #expect(model.reading.memoryWarning)
        // Below the lower mark it goes after three seconds, not before; a moment above in between starts the wait again.
        model.ingest(sample(61, low))
        model.ingest(sample(63.5, low))
        #expect(model.reading.memoryWarning)
        model.ingest(sample(63.75, middle))
        model.ingest(sample(64, low))
        model.ingest(sample(66.75, low))
        #expect(model.reading.memoryWarning)
        model.ingest(sample(67, low))
        #expect(!model.reading.memoryWarning)
        // A short peak is no warning.
        model.ingest(sample(70, high))
        model.ingest(sample(70.5, low))
        model.ingest(sample(72, high))
        #expect(!model.reading.memoryWarning)
    }

    @Test func transfersAreHeldAgainstTheirReferenceRates() {
        var model = LoadModel()
        // 50 MB/s read, 100 MB/s written, 25 MB/s received, held for long enough to settle.
        run(&model, from: 0, steps: 80, { [process(1, read: UInt64($0) * 12_500_000, written: UInt64($0) * 25_000_000)] }, received: { UInt64($0) * 6_250_000 })
        let reading = model.reading
        #expect(close(reading.diskRead.bytesPerSecond!, 50_000_000) && close(reading.diskWrite.bytesPerSecond!, 100_000_000))
        #expect(close(reading.diskRead.share, 0.5, within: 1e-6) && close(reading.diskWrite.share, 1, within: 1e-6))
        #expect(close(reading.networkReceive.share, 1, within: 1e-6) && reading.networkSend.share == 0 && reading.networkSend.bytesPerSecond == 0)
        // Faster than the reference: the mark is full, the number is what it is.
        var fast = LoadModel()
        run(&fast, from: 0, steps: 3) { [process(1, read: UInt64($0) * 250_000_000)] }
        #expect(fast.reading.diskRead.share == 1 && close(fast.reading.diskRead.bytesPerSecond!, 1_000_000_000))
    }

    @Test func barsWhileThereIsWorkAndTicksTwoSecondsAfter() {
        var model = LoadModel()
        // Idle: half a percent of all cores.
        run(&model, from: 0, steps: 8) { [process(1, cpu: Double($0) * 0.01)] }
        #expect(!model.reading.isActive)
        // One busy sample is work.
        model.ingest(sample(2, [process(1, cpu: 0.07 + 1)]))
        #expect(model.reading.isActive)
        // Quiet again: still bars just under two seconds later, ticks at two.
        model.ingest(sample(3.75, [process(1, cpu: 1.07)]))
        #expect(model.reading.isActive)
        model.ingest(sample(4, [process(1, cpu: 1.07)]))
        #expect(!model.reading.isActive)
        // A transfer alone is work too: 1% of the disk's reference rate, or of the network's.
        model.ingest(sample(4.25, [process(1, cpu: 1.07, written: 250_000)]))
        #expect(model.reading.isActive)
        model.ingest(sample(10, [process(1, cpu: 1.07, written: 250_000)]))
        #expect(!model.reading.isActive)
        model.ingest(sample(10.25, [process(1, cpu: 1.07, written: 250_000)], received: 62_500))
        #expect(model.reading.isActive)
    }

    @Test func theHistoryKeepsTheLastMinuteOfWhatWasShown() {
        var model = LoadModel()
        run(&model, from: 0, steps: 300) { [process(1, cpu: Double($0) * 0.5, read: UInt64($0) * 2_500_000, memory: 8 * gigabyte)] }
        let history = model.history
        #expect(history.cpuShare.count == 240 && history.memoryShare.count == 240 && history.diskRead.count == 240 && history.networkSend.count == 240)
        #expect(close(history.cpuShare.last!, model.reading.cpuShare) && close(history.cpuShare.last!, 0.25, within: 1e-6))
        #expect(close(history.memoryShare.last!, 0.5) && close(history.diskRead.last!, 10_000_000, within: 1))
        #expect(history.diskWrite.elements.allSatisfy { $0 == 0 })
    }

    @Test func whatTheSystemDoesNotSayIsNotMeasured() {
        var model = LoadModel()
        run(&model, from: 0, steps: 4) { [process(1, cpu: Double($0), memory: gigabyte)] }
        #expect(model.reading.cpuCores != nil)
        model.ingest(sample(1, []))
        let reading = model.reading
        #expect(reading.cpuCores == nil && reading.memoryBytes == nil && reading.diskRead.bytesPerSecond == nil && reading.cpuShare == 0)
        #expect(LoadWords.cpuValue(reading) == LoadWords.notMeasured && LoadWords.memoryValue(reading) == LoadWords.notMeasured && LoadWords.diskValue(reading) == LoadWords.notMeasured)
        // The app does not count its transfers: the network is not measured, the rest is.
        var uncounted = LoadModel()
        for step in 0..<3 { uncounted.ingest(sample(Double(step), [process(1, cpu: Double(step))], received: nil, sent: nil)) }
        #expect(uncounted.reading.networkReceive.bytesPerSecond == nil && LoadWords.networkValue(uncounted.reading) == LoadWords.notMeasured && uncounted.reading.cpuCores != nil)
    }

    @Test func afterAPauseTheRatesStartAfresh() {
        var model = LoadModel()
        run(&model, from: 0, steps: 4) { [process(1, cpu: Double($0) * 0.5)] }
        let shown = model.reading.cpuShare
        model.pause()
        // Ten minutes later the app has worked a lot: that is not one step's work.
        model.ingest(sample(600, [process(1, cpu: 500)]))
        #expect(model.reading.cpuShare == shown)
        model.ingest(sample(600.25, [process(1, cpu: 500)]))
        #expect(model.reading.cpuCores == 0 && model.reading.cpuShare < shown)
        // A sample that is not later than the last changes nothing.
        let before = model.reading
        model.ingest(sample(600.25, [process(1, cpu: 900)]))
        #expect(model.reading == before)
    }
}

@Suite struct LoadWordsTests {
    @Test func amountsAndRates() {
        #expect(LoadWords.memory(0) == "0 MB" && LoadWords.memory(512 << 20) == "512 MB" && LoadWords.memory(3_435_973_837) == "3.2 GB")
        #expect(LoadWords.memory(16 * gigabyte) == "16 GB" && LoadWords.memory(128 * gigabyte) == "128 GB" && LoadWords.memory(1000 << 20) == "1 GB")
        #expect(LoadWords.rate(0) == "0 KB/s" && LoadWords.rate(499) == "0 KB/s" && LoadWords.rate(340_000) == "340 KB/s")
        #expect(LoadWords.rate(999_600) == "1.0 MB/s" && LoadWords.rate(3_240_000) == "3.2 MB/s" && LoadWords.rate(36_400_000) == "36 MB/s" && LoadWords.rate(.nan) == "0 KB/s")
        #expect(LoadWords.percent(0) == "0 percent" && LoadWords.percent(0.004) == "under 1 percent" && LoadWords.percent(0.426) == "43 percent" && LoadWords.percent(7) == "100 percent")
    }

    @Test func thePanelsLinesAndWhatTheBarsSay() {
        var model = LoadModel()
        for step in 0..<3 {
            model.ingest(sample(Double(step) * 0.25, [process(1, cpu: Double(step) * 0.325, read: UInt64(step) * 9_000_000, written: UInt64(step) * 85_000, memory: 900 << 20),
                                                    process(2, memory: UInt64(3.3 * Double(gigabyte)))], received: UInt64(step) * 3_000_000))
        }
        let reading = model.reading
        #expect(LoadWords.cpuValue(reading) == "1.3 of 8 cores")
        #expect(LoadWords.memoryValue(reading) == "4.2 GB of 16 GB" && LoadWords.memoryNote(reading) == "App 900 MB · helpers 3.3 GB")
        #expect(LoadWords.diskValue(reading) == "R 36 MB/s · W 340 KB/s" && LoadWords.networkValue(reading) == "↓ 12 MB/s · ↑ 0 KB/s")
        #expect(LoadWords.value(.cpu, reading) == "16 percent of all cores: 1.3 of 8 cores")
        #expect(LoadWords.value(.memory, reading) == "26 percent of this computer’s memory: 4.2 GB of 16 GB")
        #expect(LoadWords.value(.transfer, reading) == "Disk: reading 36 MB/s, writing 340 KB/s. Network: receiving 12 MB/s, sending 0 KB/s")
        // Every bar has a name and a tip that says what it is held against; none speaks of anything but the app.
        for bar in LoadWords.Bar.allCases {
            #expect(!LoadWords.label(bar).isEmpty && LoadWords.label(bar).contains("dux"))
            #expect(LoadWords.tip(bar, reading).contains(LoadWords.subject))
        }
        var warned = reading
        warned.memoryWarning = true
        #expect(LoadWords.value(.memory, warned).contains("Warning") && LoadWords.memoryNote(warned).contains("most of this computer’s memory"))
    }
}

/// The indicator as plain values, for a window that this package does not draw, and the made-up minutes.
@Suite struct LoadOutlineTests {
    @Test func theBarsAsValues() throws {
        let reading = LoadExample.minute(endingIn: LoadExample.State.named["memory"]!).model.reading
        let bars = LoadOutline.bars(reading)
        #expect(bars["active"] as? Bool == true && bars["warning"] as? Bool == true && bars["title"] as? String == "Load of dux")
        // Every mark's length is a share, and the same one the model has.
        for key in ["cpu", "memory", "diskRead", "diskWrite", "networkReceive", "networkSend"] {
            let share = try #require(bars[key] as? Double)
            #expect(share >= 0 && share <= 1)
        }
        #expect(bars["cpu"] as? Double == reading.cpuShare && bars["memory"] as? Double == reading.memoryShare && bars["diskWrite"] as? Double == reading.diskWrite.share)
        let three = try #require(bars["bars"] as? [[String: Any]])
        #expect(three.map { $0["id"] as? String } == ["cpu", "memory", "transfer"])
        #expect(three.map { $0["label"] as? String } == LoadWords.Bar.allCases.map { LoadWords.label($0) })
        #expect(three.map { $0["value"] as? String } == LoadWords.Bar.allCases.map { LoadWords.value($0, reading) })
        #expect(three.map { $0["tip"] as? String } == LoadWords.Bar.allCases.map { LoadWords.tip($0, reading) })
        // (It goes to the window as JSON.)
        #expect(JSONSerialization.isValidJSONObject(bars))
        // A share that is no number is no length.
        var odd = reading
        odd.cpuShare = .nan
        odd.memoryShare = 7
        #expect(LoadOutline.bars(odd)["cpu"] as? Double == 0 && LoadOutline.bars(odd)["memory"] as? Double == 1)
    }

    @Test func thePanelAsValues() throws {
        let model = LoadExample.minute(endingIn: LoadExample.State.named["memory"]!).model
        let detail = LoadOutline.detail(model.reading, history: model.history)
        #expect(detail["title"] as? String == "Load of dux" && detail["window"] as? String == "Last 60 seconds" && detail["legend"] as? String == "Dashed: writes and uploads")
        #expect(detail["capacity"] as? Int == 240 && detail["before"] as? String == "−60 s" && detail["now"] as? String == "Now")
        let rows = try #require(detail["rows"] as? [[String: Any]])
        #expect(rows.map { $0["title"] as? String } == ["Processor", "Memory", "Disk", "Network"])
        #expect(rows.map { $0["value"] as? String } == ["6.3 of 10 cores", "13.5 GB of 16 GB", "R 36 MB/s · W 85 MB/s", "↓ 0 KB/s · ↑ 0 KB/s"])
        #expect(rows[1]["note"] as? String == "Using most of this computer’s memory" && rows[3]["note"] as? String == LoadWords.networkNote)
        #expect(rows.map { $0["warning"] as? Bool } == [false, true, false, false])
        // One line for the processor and for memory, two for the transfers (the second one is the dashed one);
        // every value is a share of the picture's height, a minute of them.
        let series = rows.map { $0["series"] as? [[Double]] ?? [] }
        #expect(series.map(\.count) == [1, 1, 2, 2])
        #expect(series.joined().allSatisfy { $0.count == 240 && $0.allSatisfy { $0 >= 0 && $0 <= 1 } })
        // Transfers are drawn against the minute's own peak: the larger of the two reaches the top, and what
        // moved nothing stays at the bottom (it is not blown up to look like something).
        #expect(series[2][1].max() == 1 && (series[2][0].max() ?? 0) < 0.5 && (series[2][0].max() ?? 0) > 0.3)
        #expect(series[3].joined().allSatisfy { $0 == 0 })
        #expect(series[0][0].first == model.history.cpuShare.elements.first.map { ($0 * 10_000).rounded() / 10_000 })
        #expect(JSONSerialization.isValidJSONObject(detail))
        // Before anything was measured the panel says so, and has no line to draw.
        let empty = LoadModel()
        let nothing = try #require(LoadOutline.detail(empty.reading, history: empty.history)["rows"] as? [[String: Any]])
        #expect(nothing.map { $0["value"] as? String } == Array(repeating: LoadWords.notMeasured, count: 4))
        #expect(nothing.allSatisfy { ($0["series"] as? [[Double]] ?? []).allSatisfy(\.isEmpty) })
    }

    @Test func theMadeUpMinutesEndInTheirStates() throws {
        for (name, state) in LoadExample.State.named {
            var (model, example) = LoadExample.minute(endingIn: state)
            #expect(model.reading.isActive == (name != "idle"), "\(name)")
            #expect(model.reading.memoryWarning == (name == "memory"), "\(name)")
            #expect(example.step == 240 && model.history.cpuShare.count == 240)
            // They go on from where the minute ended, in the same state, a quarter of a second a step.
            let before = model.reading
            for _ in 0..<8 { model.ingest(example.next()) }
            #expect(model.reading.isActive == before.isActive && model.reading.memoryWarning == before.memoryWarning && example.step == 248)
            #expect(abs(model.reading.cpuShare - before.cpuShare) < 0.05)
        }
        let download = LoadExample.minute(endingIn: LoadExample.State.named["download"]!).model.reading
        #expect(LoadWords.networkValue(download) == "↓ 14 MB/s · ↑ 0 KB/s" && download.networkReceive.share > 0.4)
    }
}

#if os(macOS)
/// The Mac's sampler against the system as it is: what must hold whatever the machine is doing.
@Suite struct MacLoadSamplerTests {
    @Test func theAppsOwnProcessIsReadFirst() {
        let sampler = MacLoadSampler(counter: nil)
        let first = sampler.sample()
        #expect(first.ownProcesses == 1 && first.processes.first?.identity.pid == ProcessInfo.processInfo.processIdentifier)
        #expect(first.processes[0].memoryBytes > 0 && first.processes[0].cpuSeconds > 0 && first.processes[0].identity.started > 0)
        #expect(first.cores >= 1 && first.physicalMemory > first.processes[0].memoryBytes)
        #expect(first.networkBytesReceived == nil && first.networkBytesSent == nil)
        // No process twice, and the counters only grow.
        #expect(Set(first.processes.map(\.identity)).count == first.processes.count)
        let second = sampler.sample()
        #expect(second.time >= first.time && second.processes[0].identity == first.processes[0].identity && second.processes[0].cpuSeconds >= first.processes[0].cpuSeconds)
        // The app's count of its transfers is part of a sample.
        let counter = TransferCounter()
        counter.add(received: 4096)
        #expect(MacLoadSampler(counter: counter).sample().networkBytesReceived == 4096)
    }

    /// Processor time is in seconds: the same as what the process is told about itself (on Apple silicon the
    /// system counts it in another unit, which the sampler converts).
    @Test func processorTimeIsInSeconds() {
        var spin = 0.0
        for index in 0..<3_000_000 { spin += sin(Double(index)) }
        #expect(spin.isFinite)
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let told = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        let read = MacLoadSampler(counter: nil).sample().processes[0].cpuSeconds
        #expect(read >= told * 0.8 && read <= told * 1.25 + 0.5, "read \(read) s, told \(told) s")
    }

    /// A program the process started is read with it, after the app itself; once it has ended it is not.
    @Test func whatTheProcessStartedIsReadWithIt() throws {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        helper.arguments = ["30"]
        try helper.run()
        let sampler = MacLoadSampler(counter: nil)
        let with = sampler.sample()
        #expect(with.processes.dropFirst().contains { $0.identity.pid == helper.processIdentifier })
        #expect(with.ownProcesses == 1 && with.processes[0].identity.pid == ProcessInfo.processInfo.processIdentifier)
        helper.terminate()
        helper.waitUntilExit()
        #expect(!sampler.sample().processes.contains { $0.identity.pid == helper.processIdentifier })
    }

    @Test func aProcessThatIsNotThereGivesNothing() {
        // (No process has this number: the system's largest is far below.)
        let sample = MacLoadSampler(root: 0x3FFF_FFF0, counter: nil).sample()
        #expect(sample.processes.isEmpty && sample.ownProcesses == 0)
        #expect(MacLoadSampler.children(of: 0x3FFF_FFF0).isEmpty)
    }
}
#endif
