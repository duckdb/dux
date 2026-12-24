// What a terminal sends: keys, the mouse, pasted text, as values; and the parser that makes
// them from the bytes (the classic sequences, xterm's modifyOtherKeys, the kitty keyboard
// protocol, SGR mouse reports, bracketed paste). No terminal needed: bytes in, events out.
import Foundation

public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let shift = Modifiers(rawValue: 1)
    public static let alt = Modifiers(rawValue: 2)
    public static let ctrl = Modifiers(rawValue: 4)
    /// ⌘ on a Mac keyboard; only terminals with the kitty protocol report it.
    public static let command = Modifiers(rawValue: 8)
}

public enum KeyCode: Hashable, Sendable {
    /// A character key. With Ctrl or Alt it is the key's letter in lower case.
    case character(Character)
    case enter, tab, backspace, escape
    case up, down, left, right, home, end, pageUp, pageDown, insert, delete
    case function(Int)
}

public struct KeyEvent: Hashable, Sendable {
    public var code: KeyCode
    public var modifiers: Modifiers

    public init(_ code: KeyCode, _ modifiers: Modifiers = []) {
        self.code = code
        self.modifiers = modifiers
    }

    /// The character this key types into a text, when it is one that types.
    public var text: Character? {
        guard case .character(let character) = code, modifiers.subtracting(.shift).isEmpty else { return nil }
        return character
    }

    public func isCharacter(_ character: Character, _ modifiers: Modifiers = []) -> Bool {
        guard case .character(let mine) = code else { return false }
        return self.modifiers == modifiers && String(mine).lowercased() == String(character).lowercased()
    }

    public func `is`(_ code: KeyCode, _ modifiers: Modifiers = []) -> Bool {
        self.code == code && self.modifiers == modifiers
    }

    /// The bytes a program in a terminal expects for this key (what is passed on to the
    /// DuckDB client in the terminal mode). `applicationCursor`: the program asked for the
    /// other set of arrow keys (DECCKM).
    public func legacyBytes(applicationCursor: Bool = false) -> [UInt8] {
        let alt = modifiers.contains(.alt), ctrl = modifiers.contains(.ctrl), shift = modifiers.contains(.shift)
        let modifierCode = 1 + (shift ? 1 : 0) + (alt ? 2 : 0) + (ctrl ? 4 : 0)
        func csi(_ final: String, tilde number: Int? = nil) -> [UInt8] {
            if let number {
                return Array((modifierCode > 1 ? "\u{1b}[\(number);\(modifierCode)~" : "\u{1b}[\(number)~").utf8)
            }
            if modifierCode > 1 { return Array("\u{1b}[1;\(modifierCode)\(final)".utf8) }
            return Array(((applicationCursor ? "\u{1b}O" : "\u{1b}[") + final).utf8)
        }
        func prefixed(_ bytes: [UInt8]) -> [UInt8] { alt ? [0x1b] + bytes : bytes }
        switch code {
        case .character(let character):
            if ctrl, let ascii = String(character).lowercased().unicodeScalars.first?.value {
                if ascii >= 0x61, ascii <= 0x7a { return prefixed([UInt8(ascii - 0x60)]) }
                switch ascii {
                case 0x20, 0x40: return prefixed([0])
                case 0x5b: return prefixed([0x1b])
                case 0x5c: return prefixed([0x1c])
                case 0x5d: return prefixed([0x1d])
                case 0x5e: return prefixed([0x1e])
                case 0x5f, 0x2f: return prefixed([0x1f])
                default: break
                }
            }
            return prefixed(Array(String(character).utf8))
        case .enter: return prefixed([0x0d])
        case .tab: return shift ? Array("\u{1b}[Z".utf8) : prefixed([0x09])
        case .backspace: return prefixed([ctrl ? 0x08 : 0x7f])
        case .escape: return prefixed([0x1b])
        case .up: return csi("A")
        case .down: return csi("B")
        case .right: return csi("C")
        case .left: return csi("D")
        case .home: return csi("H")
        case .end: return csi("F")
        case .insert: return csi("", tilde: 2)
        case .delete: return csi("", tilde: 3)
        case .pageUp: return csi("", tilde: 5)
        case .pageDown: return csi("", tilde: 6)
        case .function(let number):
            switch number {
            case 1...4:
                let final = ["P", "Q", "R", "S"][number - 1]
                return modifierCode > 1 ? Array("\u{1b}[1;\(modifierCode)\(final)".utf8) : Array("\u{1b}O\(final)".utf8)
            case 5: return csi("", tilde: 15)
            case 6...10: return csi("", tilde: number + 11)
            case 11, 12: return csi("", tilde: number + 12)
            default: return []
            }
        }
    }
}

public enum MouseButton: Hashable, Sendable {
    case left, middle, right
}

public enum MouseKind: Hashable, Sendable {
    case down(MouseButton)
    case up(MouseButton)
    case drag(MouseButton)
    case move
    /// The wheel: `dy` is -1 for up and 1 for down, `dx` -1 for left and 1 for right.
    case wheel(dx: Int, dy: Int)
}

public struct MouseEvent: Hashable, Sendable {
    public var kind: MouseKind
    public var position: Point
    public var modifiers: Modifiers
    /// 2 for the second press of a double click (the application counts; the parser says 1).
    public var clicks = 1

    public init(_ kind: MouseKind, at position: Point, modifiers: Modifiers = [], clicks: Int = 1) {
        self.kind = kind
        self.position = position
        self.modifiers = modifiers
        self.clicks = clicks
    }

    public var isLeftDown: Bool { kind == .down(.left) }
    public var isRightDown: Bool { kind == .down(.right) }
}

public enum InputEvent: Equatable, Sendable {
    case key(KeyEvent)
    case mouse(MouseEvent)
    case paste(String)
    /// The terminal's window got or lost the keyboard.
    case focus(Bool)
    /// The terminal's answer to the question for its background colour.
    case backgroundColor(r: UInt8, g: UInt8, b: UInt8)
}

public struct InputParser {
    private var pending: [UInt8] = []
    private var paste: [UInt8]?

    public init() {}

    /// Whether bytes are held back that may be the beginning of a sequence (a lone Esc):
    /// when nothing more arrives soon, `flush()` says what they were.
    public var hasPending: Bool { !pending.isEmpty && paste == nil }

    public mutating func feed(_ bytes: [UInt8]) -> [InputEvent] {
        pending.append(contentsOf: bytes)
        var events: [InputEvent] = []
        parse(&events, final: false)
        return events
    }

    public mutating func flush() -> [InputEvent] {
        var events: [InputEvent] = []
        parse(&events, final: true)
        return events
    }

    private static let pasteEnd: [UInt8] = Array("\u{1b}[201~".utf8)

    private mutating func parse(_ events: inout [InputEvent], final: Bool) {
        var index = 0
        let bytes = pending
        let count = bytes.count
        var text: [UInt8] = []
        func flushText(_ events: inout [InputEvent]) {
            guard !text.isEmpty else { return }
            for character in String(decoding: text, as: UTF8.self) {
                if character == "\u{fffd}" { continue }
                events.append(.key(KeyEvent(.character(character))))
            }
            text.removeAll(keepingCapacity: true)
        }
        loop: while index < count {
            if paste != nil {
                // Everything up to the end marker is the pasted text.
                if let end = find(Self.pasteEnd, in: bytes, from: index) {
                    paste!.append(contentsOf: bytes[index..<end])
                    let pasted = String(decoding: paste!, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                    events.append(.paste(pasted))
                    paste = nil
                    index = end + Self.pasteEnd.count
                    continue
                }
                // Keep what may be the beginning of the marker for the next read.
                let keep = min(Self.pasteEnd.count - 1, count - index)
                paste!.append(contentsOf: bytes[index..<(count - keep)])
                index = count - keep
                break loop
            }
            let byte = bytes[index]
            if byte == 0x1b {
                flushText(&events)
                guard index + 1 < count else {
                    if final { events.append(.key(KeyEvent(.escape))); index += 1 }
                    break loop
                }
                let next = bytes[index + 1]
                if next == 0x5b {       // CSI
                    var end = index + 2
                    while end < count, bytes[end] < 0x40 || bytes[end] > 0x7e { end += 1 }
                    guard end < count else {
                        if final { index = count }
                        break loop
                    }
                    let body = bytes[(index + 2)..<end]
                    let finalByte = bytes[end]
                    index = end + 1
                    if finalByte == 0x7e, body.elementsEqual("200".utf8) {
                        paste = []
                        continue
                    }
                    if let event = Self.csi(String(decoding: body, as: UTF8.self), finalByte) { events.append(event) }
                    continue
                }
                if next == 0x4f {       // SS3
                    guard index + 2 < count else {
                        if final { events.append(.key(KeyEvent(.character("O"), .alt))); index += 2 }
                        break loop
                    }
                    let code = bytes[index + 2]
                    index += 3
                    switch code {
                    case 0x41: events.append(.key(KeyEvent(.up)))
                    case 0x42: events.append(.key(KeyEvent(.down)))
                    case 0x43: events.append(.key(KeyEvent(.right)))
                    case 0x44: events.append(.key(KeyEvent(.left)))
                    case 0x48: events.append(.key(KeyEvent(.home)))
                    case 0x46: events.append(.key(KeyEvent(.end)))
                    case 0x50...0x53: events.append(.key(KeyEvent(.function(Int(code) - 0x4f))))
                    case 0x4d: events.append(.key(KeyEvent(.enter)))
                    default: break
                    }
                    continue
                }
                if next == 0x5d || next == 0x50 {       // OSC or DCS: an answer of the terminal's
                    var end = index + 2
                    var terminator = 0
                    while end < count {
                        if bytes[end] == 0x07 { terminator = 1; break }
                        if bytes[end] == 0x1b, end + 1 < count, bytes[end + 1] == 0x5c { terminator = 2; break }
                        end += 1
                    }
                    guard terminator > 0 else {
                        if final { index = count }
                        break loop
                    }
                    if next == 0x5d, let event = Self.osc(String(decoding: bytes[(index + 2)..<end], as: UTF8.self)) { events.append(event) }
                    index = end + terminator
                    continue
                }
                if next == 0x1b {
                    // Esc Esc: the first is the key; the second starts over.
                    events.append(.key(KeyEvent(.escape)))
                    index += 1
                    continue
                }
                // Esc and a key: the key with Alt.
                let (event, used) = Self.plain(bytes, at: index + 1)
                guard used > 0 else {
                    if final { events.append(.key(KeyEvent(.escape))); index += 1; continue }
                    break loop
                }
                if case .key(var key)? = event {
                    key.modifiers.insert(.alt)
                    events.append(.key(key))
                }
                index += 1 + used
                continue
            }
            if byte >= 0x20, byte != 0x7f {
                // Printable: collect a whole UTF-8 sequence.
                let length = byte < 0x80 ? 1 : byte >= 0xf0 ? 4 : byte >= 0xe0 ? 3 : byte >= 0xc0 ? 2 : 1
                guard index + length <= count else {
                    if final { index = count }
                    break loop
                }
                text.append(contentsOf: bytes[index..<(index + length)])
                index += length
                continue
            }
            flushText(&events)
            let (event, used) = Self.plain(bytes, at: index)
            if let event { events.append(event) }
            index += max(1, used)
        }
        flushText(&events)
        pending = Array(bytes[min(index, count)...])
    }

    private func find(_ needle: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard bytes.count - start >= needle.count else { return nil }
        var index = start
        while index + needle.count <= bytes.count {
            if bytes[index] == needle[0], bytes[index..<(index + needle.count)].elementsEqual(needle) { return index }
            index += 1
        }
        return nil
    }

    /// One key that is not a sequence, at `index`: a control byte, or a character (after Esc).
    private static func plain(_ bytes: [UInt8], at index: Int) -> (InputEvent?, Int) {
        let byte = bytes[index]
        switch byte {
        case 0x0d: return (.key(KeyEvent(.enter)), 1)
        case 0x09: return (.key(KeyEvent(.tab)), 1)
        case 0x7f: return (.key(KeyEvent(.backspace)), 1)
        case 0x08: return (.key(KeyEvent(.backspace, .ctrl)), 1)
        case 0x00: return (.key(KeyEvent(.character(" "), .ctrl)), 1)
        case 0x01...0x1a: return (.key(KeyEvent(.character(Character(UnicodeScalar(byte + 0x60))), .ctrl)), 1)
        case 0x1c: return (.key(KeyEvent(.character("\\"), .ctrl)), 1)
        case 0x1d: return (.key(KeyEvent(.character("]"), .ctrl)), 1)
        case 0x1e: return (.key(KeyEvent(.character("^"), .ctrl)), 1)
        case 0x1f: return (.key(KeyEvent(.character("/"), .ctrl)), 1)
        case 0x1b: return (.key(KeyEvent(.escape)), 1)
        default:
            let length = byte < 0x80 ? 1 : byte >= 0xf0 ? 4 : byte >= 0xe0 ? 3 : byte >= 0xc0 ? 2 : 1
            guard index + length <= bytes.count else { return (nil, 0) }
            guard let character = String(decoding: bytes[index..<(index + length)], as: UTF8.self).first, character != "\u{fffd}" else { return (nil, length) }
            return (.key(KeyEvent(.character(character))), length)
        }
    }

    private static func modifiers(_ parameter: Int?) -> Modifiers {
        guard let parameter, parameter > 1 else { return [] }
        let bits = parameter - 1
        var out: Modifiers = []
        if bits & 1 != 0 { out.insert(.shift) }
        if bits & 2 != 0 { out.insert(.alt) }
        if bits & 4 != 0 { out.insert(.ctrl) }
        if bits & 8 != 0 { out.insert(.command) }
        return out
    }

    private static func csi(_ body: String, _ final: UInt8) -> InputEvent? {
        // SGR mouse: ESC [ < b ; x ; y M (press, motion) or m (release)
        if body.hasPrefix("<"), final == 0x4d || final == 0x6d {
            let parts = body.dropFirst().split(separator: ";").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            let code = parts[0]
            var mods: Modifiers = []
            if code & 4 != 0 { mods.insert(.shift) }
            if code & 8 != 0 { mods.insert(.alt) }
            if code & 16 != 0 { mods.insert(.ctrl) }
            let position = Point(parts[1] - 1, parts[2] - 1)
            if code & 64 != 0 {
                switch code & 3 {
                case 0: return .mouse(MouseEvent(.wheel(dx: 0, dy: -1), at: position, modifiers: mods))
                case 1: return .mouse(MouseEvent(.wheel(dx: 0, dy: 1), at: position, modifiers: mods))
                case 2: return .mouse(MouseEvent(.wheel(dx: -1, dy: 0), at: position, modifiers: mods))
                default: return .mouse(MouseEvent(.wheel(dx: 1, dy: 0), at: position, modifiers: mods))
                }
            }
            let button: MouseButton? = [MouseButton.left, .middle, .right, nil][code & 3]
            if code & 32 != 0 {
                return .mouse(MouseEvent(button.map { .drag($0) } ?? .move, at: position, modifiers: mods))
            }
            guard let button else { return nil }
            return .mouse(MouseEvent(final == 0x4d ? .down(button) : .up(button), at: position, modifiers: mods))
        }
        if body.hasPrefix("?") || body.hasPrefix(">") { return nil }      // an answer to a question about the terminal
        // (A parameter may carry more after a colon: the kitty protocol's alternates and event types.)
        let fields = body.split(separator: ";", omittingEmptySubsequences: false).map { field in field.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) } }
        let first = fields.first?.first ?? nil
        let second = fields.count > 1 ? (fields[1].first ?? nil) : nil
        // (Event type 3 is a key going up: only terminals asked for it send it.)
        if fields.count > 1, fields[1].count > 1, fields[1][1] == 3 { return nil }
        let mods = modifiers(second)
        switch final {
        case 0x41: return .key(KeyEvent(.up, mods))
        case 0x42: return .key(KeyEvent(.down, mods))
        case 0x43: return .key(KeyEvent(.right, mods))
        case 0x44: return .key(KeyEvent(.left, mods))
        case 0x48: return .key(KeyEvent(.home, mods))
        case 0x46: return .key(KeyEvent(.end, mods))
        case 0x50: return .key(KeyEvent(.function(1), mods))
        case 0x51: return .key(KeyEvent(.function(2), mods))
        case 0x52: return .key(KeyEvent(.function(3), mods))
        case 0x53: return .key(KeyEvent(.function(4), mods))
        case 0x5a: return .key(KeyEvent(.tab, mods.union(.shift)))
        case 0x49: return .focus(true)
        case 0x4f: return .focus(false)
        case 0x7e:
            guard let first else { return nil }
            switch first {
            case 1, 7: return .key(KeyEvent(.home, mods))
            case 2: return .key(KeyEvent(.insert, mods))
            case 3: return .key(KeyEvent(.delete, mods))
            case 4, 8: return .key(KeyEvent(.end, mods))
            case 5: return .key(KeyEvent(.pageUp, mods))
            case 6: return .key(KeyEvent(.pageDown, mods))
            case 11...15: return .key(KeyEvent(.function(first - 10), mods))
            case 17...21: return .key(KeyEvent(.function(first - 11), mods))
            case 23, 24: return .key(KeyEvent(.function(first - 12), mods))
            case 27:
                // modifyOtherKeys: ESC [ 27 ; modifiers ; code ~
                guard fields.count > 2, let code = fields[2].first ?? nil else { return nil }
                return key(code: code, mods)
            default: return nil
            }
        case 0x75:      // the kitty protocol: ESC [ code ; modifiers u
            guard let first else { return nil }
            return key(code: first, mods)
        default: return nil
        }
    }

    /// A key named by its Unicode code point, with modifiers.
    private static func key(code: Int, _ mods: Modifiers) -> InputEvent? {
        switch code {
        case 13, 57414: return .key(KeyEvent(.enter, mods))
        case 9: return .key(KeyEvent(.tab, mods))
        case 127, 8: return .key(KeyEvent(.backspace, mods))
        case 27: return .key(KeyEvent(.escape, mods))
        case 57358...57363, 57441...57454: return nil       // lock keys and modifier keys by themselves
        case 57417: return .key(KeyEvent(.left, mods))
        case 57418: return .key(KeyEvent(.right, mods))
        case 57419: return .key(KeyEvent(.up, mods))
        case 57420: return .key(KeyEvent(.down, mods))
        case 57421: return .key(KeyEvent(.pageUp, mods))
        case 57422: return .key(KeyEvent(.pageDown, mods))
        case 57423: return .key(KeyEvent(.home, mods))
        case 57424: return .key(KeyEvent(.end, mods))
        case 57425: return .key(KeyEvent(.insert, mods))
        case 57426: return .key(KeyEvent(.delete, mods))
        case 57364...57398: return .key(KeyEvent(.function(code - 57363), mods))
        default:
            guard let scalar = UnicodeScalar(UInt32(code)), code >= 32 else { return nil }
            var character = Character(scalar)
            var mods = mods
            // Shift and a letter, with nothing else, is the capital letter.
            if mods == .shift, character.isLetter {
                character = Character(String(character).uppercased())
                mods = []
            }
            return .key(KeyEvent(.character(character), mods))
        }
    }

    private static func osc(_ body: String) -> InputEvent? {
        // "11;rgb:RRRR/GGGG/BBBB": the background colour.
        guard body.hasPrefix("11;rgb:") else { return nil }
        let parts = body.dropFirst(7).split(separator: "/")
        guard parts.count == 3 else { return nil }
        let values = parts.compactMap { part -> UInt8? in
            guard let value = UInt32(part.prefix(4), radix: 16) else { return nil }
            let digits = min(4, part.count)
            let most = (1 << (4 * digits)) - 1
            return UInt8(Double(value) / Double(most) * 255)
        }
        guard values.count == 3 else { return nil }
        return .backgroundColor(r: values[0], g: values[1], b: values[2])
    }
}
