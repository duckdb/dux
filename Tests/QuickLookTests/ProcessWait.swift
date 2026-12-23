import Foundation

extension Process {
    /// Until the program has ended. Not `waitUntilExit()`: that waits on the run loop of the thread it is called
    /// on, and the end of the program is told to the thread that started it. A test that starts a program, awaits
    /// something and then waits is on another thread by then, and waited for ever (seen as a test run without a
    /// word for ten minutes; a program of twenty lines does it within some dozen rounds).
    func waitForExit() {
        while isRunning { Thread.sleep(forTimeInterval: 0.005) }
    }
}
