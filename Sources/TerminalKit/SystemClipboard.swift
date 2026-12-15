// The clipboard of the machine the program runs on, through that system's own programs
// (pbcopy and pbpaste on a Mac; wl-copy, xclip or xsel on Linux). It is the person's clipboard
// only when the program runs on the machine they sit at: over SSH there is none here, and the
// terminal's escape sequence (OSC 52, `TerminalDevice.copyToClipboard`) is the only way.
// Terminals that ignore that sequence (Apple's Terminal does) are why this exists.
import Foundation

public final class SystemClipboard: @unchecked Sendable {
    /// The command lines that take the text to copy on their input, and that print the clipboard.
    public struct Tools: Equatable, Sendable {
        public var copy: [String]
        public var paste: [String]
        public init(copy: [String], paste: [String]) {
            self.copy = copy
            self.paste = paste
        }
    }

    public let tools: Tools
    /// One after the other: what is read after a copy is that copy.
    private let queue = DispatchQueue(label: "org.duckdb.dux.clipboard")

    public init(tools: Tools) {
        self.tools = tools
        // A program that ends before it has read everything must not end this one.
        signal(SIGPIPE, SIG_IGN)
    }

    /// `nil` where there is no clipboard to reach: over SSH, or without the programs.
    public convenience init?(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard let tools = Self.tools(environment: environment) else { return nil }
        self.init(tools: tools)
    }

    public static func tools(environment: [String: String], isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }) -> Tools? {
        // Over SSH this machine's clipboard is not the person's.
        if ["SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY"].contains(where: { !(environment[$0] ?? "").isEmpty }) { return nil }
        #if canImport(Darwin)
        guard isExecutable("/usr/bin/pbcopy"), isExecutable("/usr/bin/pbpaste") else { return nil }
        return Tools(copy: ["/usr/bin/pbcopy"], paste: ["/usr/bin/pbpaste"])
        #else
        func find(_ name: String) -> String? {
            (environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin").split(separator: ":").map { String($0) + "/" + name }.first(where: isExecutable)
        }
        if !(environment["WAYLAND_DISPLAY"] ?? "").isEmpty, let copy = find("wl-copy"), let paste = find("wl-paste") {
            return Tools(copy: [copy], paste: [paste, "--no-newline"])
        }
        if !(environment["DISPLAY"] ?? "").isEmpty {
            if let xclip = find("xclip") { return Tools(copy: [xclip, "-selection", "clipboard"], paste: [xclip, "-selection", "clipboard", "-o"]) }
            if let xsel = find("xsel") { return Tools(copy: [xsel, "--clipboard", "--input"], paste: [xsel, "--clipboard", "--output"]) }
        }
        return nil
        #endif
    }

    /// Puts `text` on the clipboard. Returns at once; the program is run off the caller's thread.
    public func copy(_ text: String) {
        let tools = self.tools
        queue.async { _ = Self.run(tools.copy, input: Data(text.utf8)) }
    }

    /// The text on the clipboard; `nil` when it could not be read (then the caller has its own copy).
    public func read() -> String? {
        let tools = self.tools
        return queue.sync { Self.run(tools.paste, input: nil).flatMap { String(data: $0, encoding: .utf8) } }
    }

    private static func run(_ command: [String], input: Data?) -> Data? {
        guard let program = command.first else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        process.arguments = Array(command.dropFirst())
        #if canImport(Darwin)
        // pbcopy and pbpaste take the text's encoding from the locale: UTF-8, whatever the shell's is.
        var environment = ProcessInfo.processInfo.environment
        environment["LC_ALL"] = nil
        environment["LC_CTYPE"] = "UTF-8"
        process.environment = environment
        #endif
        let pipe = Pipe()
        process.standardInput = input == nil ? FileHandle.nullDevice : pipe
        process.standardOutput = input == nil ? pipe : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        var output = Data()
        if let input {
            try? pipe.fileHandleForWriting.write(contentsOf: input)
            try? pipe.fileHandleForWriting.close()
        } else {
            output = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 ? output : nil
    }
}
