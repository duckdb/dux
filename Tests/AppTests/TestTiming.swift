// Time in the app's tests: the same rule and the same name as in the engine's and the Workbench tests
// (Tests/WorkbenchTests/TestTiming.swift; a test target cannot use another's helpers).
//
// The tests of this target run on the main actor, side by side. One of them that works there for seconds
// (reading the app's whole code, building its menus) holds up every other one for that long, and on a small or
// busy machine for longer: a test that waits for rows "at most ten seconds" then gives up while it is not even
// running, and fails for a reason it is not about.

enum TestTiming {
    /// What a test waits, at most, for something that takes milliseconds on a free machine. Nothing is measured
    /// with it: a wait ends as soon as what it waits for is there.
    static let patience: Duration = .seconds(120)
}
