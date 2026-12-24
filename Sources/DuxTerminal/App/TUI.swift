// The application in a terminal: one frame is drawn after the other, each of them whole, by
// what is on screen (`Screen`, and the `Modal`s over it); keys go to the modal on top or to
// the screen, the mouse to whatever was drawn where it is. Without a terminal (`device` nil)
// frames can still be made and keys sent: the tests do that.
import Foundation
import TerminalKit

@MainActor
public protocol Screen: AnyObject {
    func draw(_ canvas: Canvas, in bounds: Rect)
    /// Returns whether the key meant something here.
    func key(_ event: KeyEvent) -> Bool
    func paste(_ text: String)
    /// About ten times a second: for what moves by itself (a spinner).
    func tick()
}

/// Something over the screen that takes every key while it is there: a menu, a sheet, a panel.
@MainActor
open class Modal {
    public init() {}
    open func draw(_ canvas: Canvas, in bounds: Rect) {}
    open func key(_ event: KeyEvent) -> Bool { false }
    open func paste(_ text: String) {}
    open func tick() {}
    /// Called when the modal has been taken off the screen.
    open func didDismiss() {}
    public func dismiss() { TUI.shared.dismiss(self) }
}

@MainActor
public final class TUI {
    public static var shared: TUI!

    public let device: TerminalDevice?
    private let renderer: Renderer
    public var theme: Theme { didSet { if theme != oldValue { setNeedsDisplay() } } }
    public private(set) var columns: Int
    public private(set) var rows: Int
    public var screen: Screen?
    public private(set) var modals: [Modal] = []
    /// What Paste pastes: the clipboard of this machine where it is the person's
    /// (`SystemClipboard`), and what was copied last in the program where it is not (over SSH).
    public var clipboard: String { systemClipboard?.read() ?? copied }
    private var copied = ""
    /// Only with a terminal: the tests leave the clipboard of the machine alone.
    private let systemClipboard: SystemClipboard?
    /// Counts up ten times a second; spinners take their picture from it.
    public private(set) var frame = 0
    /// The terminal's background is light (its answer to the question at the start); `nil`: it did not say.
    public private(set) var terminalIsLight: Bool?
    public var onTerminalBackground: (() -> Void)?
    /// Called before the program ends, whatever ends it.
    public var onQuit: (() -> Void)?

    private var needsDisplay = false
    private var hits: [HitRegion] = []
    private var captured: ((MouseEvent) -> Bool)?
    private var lastDown: (time: TimeInterval, position: Point, count: Int)?
    private var timer: DispatchSourceTimer?
    /// The last frame, for the tests.
    public private(set) var lastSurface: Surface?

    public init(device: TerminalDevice?, columns: Int = 100, rows: Int = 30, theme: Theme = .dark, colorDepth: ColorDepth = .full, curlyUnderlines: Bool = false) {
        self.device = device
        systemClipboard = device == nil ? nil : SystemClipboard()
        self.theme = theme
        renderer = Renderer(colorDepth: colorDepth, curlyUnderlines: curlyUnderlines)
        if let size = device?.size {
            self.columns = size.columns
            self.rows = size.rows
        } else {
            self.columns = columns
            self.rows = rows
        }
        TUI.shared = self
    }

    public var bounds: Rect { Rect(x: 0, y: 0, width: columns, height: rows) }

    // MARK: running

    /// Takes the terminal. The caller then has the main thread serve the main queue (a run
    /// loop on a Mac, `dispatchMain()` elsewhere); the program ends through `quit`.
    public func start() {
        guard let device else { fatalError("no terminal") }
        device.onEvents = { [weak self] events in
            MainActor.assumeIsolated { self?.handle(events) }
        }
        device.onResize = { [weak self] size in
            MainActor.assumeIsolated { self?.resize(columns: size.columns, rows: size.rows) }
        }
        device.onEndRequest = { [weak self] in
            MainActor.assumeIsolated { self?.quit() }
        }
        device.enter()
        device.askBackgroundColor()
        device.start()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.1, repeating: 0.1)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.resume()
        self.timer = timer
        setNeedsDisplay()
    }

    public func quit(code: Int32 = 0) {
        onQuit?()
        device?.leave()
        exit(code)
    }

    public func resize(columns: Int, rows: Int) {
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        renderer.invalidate()
        setNeedsDisplay()
    }

    private func tick() {
        frame &+= 1
        screen?.tick()
        for modal in modals { modal.tick() }
    }

    public static let spinnerFrames: [Character] = ["⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏"]
    public var spinner: String { String(Self.spinnerFrames[frame % Self.spinnerFrames.count]) }

    // MARK: drawing

    public func setNeedsDisplay() {
        guard !needsDisplay else { return }
        needsDisplay = true
        guard device != nil else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.renderIfNeeded() }
        }
    }

    private func renderIfNeeded() {
        guard needsDisplay else { return }
        let surface = makeFrame()
        device?.write(renderer.render(surface))
    }

    /// Draws a frame. (The tests call it for the frame itself.)
    @discardableResult
    public func makeFrame() -> Surface {
        needsDisplay = false
        let surface = Surface(width: columns, height: rows, style: theme.base)
        let canvas = surface.canvas
        screen?.draw(canvas, in: bounds)
        for modal in modals {
            // Nothing under a modal answers the mouse.
            canvas.hit(bounds) { _ in true }
            // (Neither does it show the cursor.)
            surface.cursor = nil
            modal.draw(canvas, in: bounds)
        }
        hits = surface.hits
        lastSurface = surface
        return surface
    }

    /// The whole screen is written again (after another program wrote to the terminal).
    public func redrawEverything() {
        renderer.invalidate()
        setNeedsDisplay()
    }

    // MARK: modals

    public func present(_ modal: Modal) {
        modals.append(modal)
        captured = nil
        setNeedsDisplay()
    }

    public func dismiss(_ modal: Modal) {
        guard let index = modals.firstIndex(where: { $0 === modal }) else { return }
        modals.remove(at: index)
        captured = nil
        modal.didDismiss()
        setNeedsDisplay()
    }

    public var topModal: Modal? { modals.last }

    // MARK: input

    public func handle(_ events: [InputEvent]) {
        for event in events {
            switch event {
            case .key(let key): send(key)
            case .mouse(let mouse): send(mouse)
            case .paste(let text):
                if let modal = modals.last { modal.paste(text) } else { screen?.paste(text) }
            case .focus: break
            case .backgroundColor(let r, let g, let b):
                // (Perceived brightness.)
                let light = (0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)) > 140
                if terminalIsLight != light {
                    terminalIsLight = light
                    onTerminalBackground?()
                }
            }
        }
        setNeedsDisplay()
    }

    public func send(_ key: KeyEvent) {
        if let modal = modals.last {
            _ = modal.key(key)
        } else {
            _ = screen?.key(key)
        }
        setNeedsDisplay()
    }

    public func send(_ event: MouseEvent) {
        var event = event
        switch event.kind {
        case .down:
            let now = ProcessInfo.processInfo.systemUptime
            if let last = lastDown, now - last.time < 0.45, last.position == event.position {
                event.clicks = last.count + 1
            }
            lastDown = (now, event.position, event.clicks)
            captured = nil
            for region in hits.reversed() where region.rect.contains(event.position) {
                if region.handler(event) {
                    captured = region.handler
                    break
                }
            }
        case .drag, .up:
            // What took the press gets the rest of the gesture, wherever the pointer goes.
            if let captured { _ = captured(event) }
            if case .up = event.kind { captured = nil }
        case .wheel, .move:
            for region in hits.reversed() where region.rect.contains(event.position) {
                if region.handler(event) { break }
            }
        }
        setNeedsDisplay()
    }

    // MARK: the clipboard, and a sound

    /// To the terminal's clipboard (OSC 52: the person's also over SSH, where the terminal
    /// allows it) and to this machine's, which a terminal that ignores the sequence leaves out.
    public func copy(_ text: String) {
        copied = text
        device?.copyToClipboard(text)
        systemClipboard?.copy(text)
    }

    public func beep() { device?.write("\u{07}") }
}
