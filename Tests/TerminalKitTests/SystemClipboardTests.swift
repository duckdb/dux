// The clipboard of the machine, with other programs in the place of the system's own (the
// tests leave the real clipboard alone).
import Foundation
import Testing
@testable import TerminalKit

@Suite struct SystemClipboardTests {
    @Test func whatIsCopiedIsWhatIsReadNextWithEveryCharacter() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("dux-clipboard-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: file) }
        let clipboard = SystemClipboard(tools: .init(copy: ["/bin/sh", "-c", "cat > \"$0\"", file], paste: ["/bin/cat", file]))
        // (Nothing was copied yet: the program fails, and the caller is told so.)
        #expect(clipboard.read() == nil)
        clipboard.copy("main.\"café 🦆\"\nSELECT 1;")
        #expect(clipboard.read() == "main.\"café 🦆\"\nSELECT 1;")
        let long = String(repeating: "a row of a result\n", count: 20_000)
        clipboard.copy(long)
        #expect(clipboard.read() == long)
    }

    @Test func aProgramThatIsNotThereOrFailsIsNoClipboard() {
        let missing = SystemClipboard(tools: .init(copy: ["/nonexistent/copy"], paste: ["/nonexistent/paste"]))
        missing.copy("text")
        #expect(missing.read() == nil)
        let failing = SystemClipboard(tools: .init(copy: ["/usr/bin/false"], paste: ["/usr/bin/false"]))
        failing.copy(String(repeating: "x", count: 500_000))
        #expect(failing.read() == nil)
    }

    @Test func overSSHThisMachinesClipboardIsNotUsed() {
        let present: (String) -> Bool = { _ in true }
        for name in ["SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY"] {
            #expect(SystemClipboard.tools(environment: [name: "10.0.0.1 50000 10.0.0.2 22", "DISPLAY": ":0", "WAYLAND_DISPLAY": "wayland-0", "PATH": "/usr/bin"], isExecutable: present) == nil)
        }
        let local = SystemClipboard.tools(environment: ["DISPLAY": ":0", "PATH": "/usr/bin"], isExecutable: present)
        #if canImport(Darwin)
        #expect(local == .init(copy: ["/usr/bin/pbcopy"], paste: ["/usr/bin/pbpaste"]))
        #else
        #expect(local == .init(copy: ["/usr/bin/xclip", "-selection", "clipboard"], paste: ["/usr/bin/xclip", "-selection", "clipboard", "-o"]))
        // Wayland's programs come first where there is a Wayland display.
        #expect(SystemClipboard.tools(environment: ["WAYLAND_DISPLAY": "wayland-0", "DISPLAY": ":0", "PATH": "/usr/bin"], isExecutable: present)?.copy == ["/usr/bin/wl-copy"])
        // No display: a console, or a machine without one.
        #expect(SystemClipboard.tools(environment: ["PATH": "/usr/bin"], isExecutable: present) == nil)
        #endif
    }
}
