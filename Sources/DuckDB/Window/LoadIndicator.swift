// The load indicator in the app's windows: three thin bars at the trailing end of the SQL view's status line
// and of the line under the Ask input, which show the load of the app itself (Sources/AppViews/LoadBarsView.swift
// draws them; Sources/SystemLoad measures). This file is where the windows get their bars and where the setting
// that switches them off reaches all of them.
import AppKit
import AppViews
import LauncherCore

@MainActor
enum LoadIndicator {
    /// Off for runs that draw windows into pictures: the bars then show no reading of their own (three ticks),
    /// so that a picture does not depend on what the machine was doing.
    static var isLive = true
    /// The setting (General > Show the load of dux): off, no window has the bars and nothing is measured.
    private(set) static var isOn = true
    private static var all: [() -> LoadBarsView?] = []
    private static var observer: NSObjectProtocol?
    private static var followed: AppSettings?

    /// A set of bars for a window. It follows the setting from now on.
    static func bars() -> LoadBarsView {
        let bars = LoadBarsView(monitor: isLive ? LoadMonitor.shared : nil)
        bars.isHidden = !isOn
        all.removeAll { $0() == nil }
        all.append { [weak bars] in bars }
        return bars
    }

    /// The app's settings decide whether the bars are there, now and whenever they change.
    static func follow(_ settings: AppSettings) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        followed = settings
        apply(settings.showsLoad)
        // (From whichever object over the same store: the Settings window may have its own.)
        observer = NotificationCenter.default.addObserver(forName: AppSettings.didChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if let followed { apply(followed.showsLoad) } }
        }
    }

    private static func apply(_ on: Bool) {
        isOn = on
        for bars in all.compactMap({ $0() }) where bars.isHidden == on { bars.isHidden = !on }
    }
}
