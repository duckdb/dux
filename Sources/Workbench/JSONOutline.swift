// DuckDB supplies validated JSON for JSON and VARIANT values. Read the immediate children of
// one container when it opens. Keep slices of the source so copied values retain their spelling.
import DuckDBEngine
import Foundation

struct JSONOutlineValue {
    let text: Substring
    let kind: ScalarKind

    init?(value: NestedValue) {
        guard case let .scalar(text, kind) = value, kind == .json || kind == .variant else { return nil }
        self.init(text: text[...], kind: kind)
    }

    private init(text: Substring, kind: ScalarKind) {
        self.text = text
        self.kind = kind
    }

    var hasChildren: Bool {
        // A cut JSON leaf ends in an ellipsis. Keep it as text until the inspector has read the cell.
        let bytes = text.utf8
        guard let first = bytes.firstIndex(where: { $0 > 32 }), let last = bytes.last(where: { $0 > 32 }),
              (bytes[first] == UInt8(ascii: "{") && last == UInt8(ascii: "}")) || (bytes[first] == UInt8(ascii: "[") && last == UInt8(ascii: "]")) else { return false }
        return bytes[bytes.index(after: first)...].first(where: { $0 > 32 }) != last
    }

    func preview(limit: Int) -> [NestedRun] {
        let start = text.utf8.prefix(limit * 4)
        let prefix = String(decoding: start, as: UTF8.self)
        return [NestedRun(CellText.oneLine(prefix, limit: limit, truncated: start.endIndex != text.endIndex), prefix == "null" ? .null : .value)]
    }

    func children(path: String, limit: Int) -> [NestedNode] {
        guard hasChildren else { return [] }
        var scanner = Scanner(text: text)
        let object = scanner.take() == UInt8(ascii: "{")
        let close: UInt8 = object ? UInt8(ascii: "}") : UInt8(ascii: "]")
        var nodes: [NestedNode] = []
        var occurrences: [Data: Int] = [:]
        let decoder = JSONDecoder()
        while let next = scanner.peek, next != close {
            guard nodes.count < limit else {
                nodes.append(NestedNode(label: [NestedRun("… more", .more)], value: .truncated, path: path, childLimit: limit, isNote: true))
                break
            }
            let label: String
            if object {
                guard let key = scanner.value(), key.utf8.first == UInt8(ascii: "\""),
                      let name = try? decoder.decode(String.self, from: Data(key.utf8)), scanner.take() == UInt8(ascii: ":") else { return [] }
                label = name
            } else {
                label = String(nodes.count + (kind == .variant ? 1 : 0))
            }
            guard let raw = scanner.value() else { return [] }
            let childPath: String
            if kind == .variant {
                childPath = path + (object ? "[" + Self.literal(label) + "]" : "[\(label)]")
            } else {
                // JSON Pointer also addresses empty keys and names containing dots, quotes and brackets.
                let key = Data(label.utf8)
                let previous = object ? occurrences[key, default: 0] : 0
                if object { occurrences[key] = previous + 1 }
                if previous == 0 {
                    let pointer = "/" + label.replacingOccurrences(of: "~", with: "~0", options: .literal).replacingOccurrences(of: "/", with: "~1", options: .literal)
                    childPath = "json_extract(\(path), \(Self.literal(pointer)))"
                } else {
                    // JSON Pointer resolves the first occurrence of a repeated object key.
                    childPath = "(SELECT e.value FROM json_each(\(path)) e WHERE e.key = \(Self.literal(label)) ORDER BY e.id LIMIT 1 OFFSET \(previous))"
                }
            }
            let name = object && label.isEmpty ? "\"\"" : CellText.oneLine(label, limit: NestedFormatter.leafLimit)
            nodes.append(NestedNode(label: [NestedRun(name, object ? .fieldName : .more)], json: JSONOutlineValue(text: raw, kind: kind), path: childPath, childLimit: limit))
            if scanner.peek == close { break }
            guard scanner.take() == UInt8(ascii: ",") else { return [] }
        }
        return nodes
    }

    /// The first levels of the value as a typed value, for a summary on one line (`NestedFormatter.summary`):
    /// of each level as many members as `counts` says and one more, so that it shows when there are more;
    /// what lies deeper is a container without content. Also reads a text that was cut: what is whole of it.
    func summaryValue(counts: [Int], level: Int = 0) -> NestedValue {
        var scanner = Scanner(text: text)
        guard let first = scanner.peek, first == UInt8(ascii: "{") || first == UInt8(ascii: "[") else {
            let leaf = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return leaf == "null" ? .null : .scalar(text: leaf, kind: .json)
        }
        let object = first == UInt8(ascii: "{")
        let close: UInt8 = object ? UInt8(ascii: "}") : UInt8(ascii: "]")
        _ = scanner.take()
        guard level < counts.count else {
            // Too deep to be written: only whether there is anything inside.
            let isEmpty = scanner.peek == close
            return object ? .map([], count: isEmpty ? 0 : NestedFormatter.unknownCount) : .list([], count: isEmpty ? 0 : NestedFormatter.unknownCount)
        }
        // (A list at the top goes on as far as the cell has room, when its elements are plain.)
        let wanted = level == 0 && !object ? 200 : counts[level] + 1
        var fields: [NestedField] = [], elements: [NestedValue] = []
        var count = 0
        var isWhole = false
        let decoder = JSONDecoder()
        while let next = scanner.peek {
            if next == close { isWhole = true; break }
            var name = ""
            if object {
                guard let key = scanner.value(), key.utf8.first == UInt8(ascii: "\""), scanner.take() == UInt8(ascii: ":") else { break }
                if count < wanted { name = (try? decoder.decode(String.self, from: Data(key.utf8))) ?? String(key.dropFirst().dropLast()) }
            }
            // (A value at which the text ends may be the beginning of one: of an object or array, what is there is read.)
            let start = scanner.position
            guard let raw = scanner.value(), scanner.peek != nil else {
                let rest = JSONOutlineValue(text: text[start...], kind: kind)
                if count < wanted, let first = rest.text.utf8.first, first == UInt8(ascii: "{") || first == UInt8(ascii: "[") {
                    let value = rest.summaryValue(counts: counts, level: level + 1)
                    if object { fields.append(NestedField(name: name, value: value)) } else { elements.append(value) }
                    count += 1
                }
                break
            }
            if count < wanted {
                let value = JSONOutlineValue(text: raw, kind: kind).summaryValue(counts: counts, level: level + 1)
                if object { fields.append(NestedField(name: name, value: value)) } else { elements.append(value) }
            }
            count += 1
            if scanner.peek == close { isWhole = true; break }
            guard scanner.take() == UInt8(ascii: ",") else { break }
        }
        if object {
            if !isWhole, fields.count == count { fields.append(NestedField(name: "", value: .truncated)) }
            return .structure(fields)
        }
        return .list(elements, count: isWhole ? count : NestedFormatter.unknownCount)
    }

    /// A JSON key can contain a NUL byte. DuckDB SQL needs a string expression for that byte.
    private static func literal(_ key: String) -> String {
        key.components(separatedBy: "\0").map(AskSQL.literal).joined(separator: " || chr(0) || ")
    }

    /// Find the end of a JSON value without converting numbers or descending recursively.
    private struct Scanner {
        let bytes: Substring.UTF8View
        let text: Substring
        var position: String.Index

        init(text: Substring) {
            self.text = text
            bytes = text.utf8
            position = bytes.startIndex
            skipSpaces()
        }

        var peek: UInt8? { position < bytes.endIndex ? bytes[position] : nil }

        mutating func skipSpaces() {
            while let byte = peek, byte <= 32 { bytes.formIndex(after: &position) }
        }

        mutating func take() -> UInt8? {
            guard let byte = peek else { return nil }
            bytes.formIndex(after: &position)
            skipSpaces()
            return byte
        }

        mutating func value() -> Substring? {
            let start = position
            var depth = 0, quoted = false
            while let byte = peek {
                if !quoted, depth == 0, byte <= 32 || byte == UInt8(ascii: ",") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}") { break }
                bytes.formIndex(after: &position)
                if quoted {
                    if byte == UInt8(ascii: "\"") { quoted = false }
                    if byte == UInt8(ascii: "\\") {
                        guard position < bytes.endIndex else { return nil }
                        bytes.formIndex(after: &position)
                    }
                } else {
                    switch byte {
                    case UInt8(ascii: "\""): quoted = true
                    case UInt8(ascii: "["), UInt8(ascii: "{"): depth += 1
                    case UInt8(ascii: "]"), UInt8(ascii: "}"): depth -= 1
                    default: break
                    }
                }
            }
            guard position > start, depth == 0, !quoted else { return nil }
            let value = text[start..<position]
            skipSpaces()
            return value
        }
    }
}
