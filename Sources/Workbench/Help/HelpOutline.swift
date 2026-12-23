// The built-in help as values, for a window that is not the Mac's: the list of topics, a page as its pieces
// (the same pieces an answer in Ask is made of, with links), and what a search finds. The pages, the checks of
// what they name and the search are the ones the Mac's help window has (HelpDocument.swift); the pages for
// Windows are files of their own (`Resources/Help/windows`), because what they describe is another window.
import Foundation

extension HelpContent {
    /// The help's files for Windows: beside the program (`Help`), or `Resources/Help/windows` of a checkout.
    public static func windowsDirectory(besideProgram: URL? = Bundle.main.executableURL?.deletingLastPathComponent(), checkout: URL? = checkoutDirectory) -> URL? {
        let probe = HelpTopic.gettingStarted.rawValue + ".md"
        for folder in [besideProgram?.appendingPathComponent("Help", isDirectory: true), checkout?.appendingPathComponent("windows", isDirectory: true)] {
            if let folder, FileManager.default.fileExists(atPath: folder.appendingPathComponent(probe).path) { return folder }
        }
        return nil
    }
}

public enum HelpOutline {
    private static func runs(_ inline: [ProseInline]) -> [[String: Any]] {
        inline.map { piece in
            switch piece {
            case .text(let text): return ["k": "text", "s": text]
            case .code(let text): return ["k": "code", "s": text]
            case .bold(let text): return ["k": "bold", "s": text]
            case .italic(let text): return ["k": "italic", "s": text]
            case .citation(_, let number): return ["k": "text", "s": "[\(number)]"]
            case .link(let words, let to): return ["k": "link", "s": words, "to": to]
            }
        }
    }

    /// The topics in the list's order: `{id, title}`.
    public static func topics() -> [[String: Any]] {
        HelpTopic.onWindows.map { ["id": $0.rawValue, "title": $0.title] }
    }

    /// A page: `{id, title, pieces}`; a piece is `{kind: p|h|list|code|table, …}`, a heading with its `anchor`. What
    /// is text in it is `{runs, marks}`: the words with what they are (bold, code, a link), and where the words of
    /// a search stand in them (pairs of a start and a length, in UTF-16 units of the runs' text put together).
    public static func page(_ topic: HelpTopic, _ document: HelpDocument, marking words: [String] = []) -> [String: Any] {
        func unit(_ inline: [ProseInline]) -> [String: Any] {
            var out: [String: Any] = ["runs": runs(inline)]
            if !words.isEmpty {
                let found = HelpSearch.ranges(of: words, in: HelpDocument.plain(inline))
                if !found.isEmpty { out["marks"] = found.flatMap { [$0.location, $0.length] } }
            }
            return out
        }
        let pieces = document.pieces.map { piece -> [String: Any] in
            var out: [String: Any]
            switch piece.block {
            case .paragraph(let inline):
                out = unit(inline)
                out["kind"] = "p"
            case .heading(let level, let inline):
                out = unit(inline)
                out["kind"] = "h"
                out["level"] = level
                out["text"] = HelpDocument.plain(inline)
            case .list(let ordered, let items, let start): out = ["kind": "list", "ordered": ordered, "start": start, "items": items.map(unit)]
            case .code(_, let text): out = ["kind": "code", "text": text]
            case .table(let table):
                out = ["kind": "table", "rows": table.rows.map { $0.map(unit) }]
                if let header = table.header { out["header"] = header.map(unit) }
            }
            if let anchor = piece.anchor { out["anchor"] = anchor }
            return out
        }
        return ["id": topic.rawValue, "title": document.title, "pieces": pieces]
    }

    /// What a search finds, best first: `{topic, title, heading, piece, snippet}`; and the words to mark on a page.
    public static func search(_ query: String, in documents: [HelpTopic: HelpDocument]) -> [String: Any] {
        let hits = HelpSearch.hits(for: query, in: documents).map { hit -> [String: Any] in
            var out: [String: Any] = ["topic": hit.topic.rawValue, "title": hit.topic.title, "piece": hit.piece, "snippet": hit.snippet]
            if let heading = hit.heading { out["heading"] = heading }
            return out
        }
        return ["hits": hits, "words": HelpSearch.words(query)]
    }

    /// Where a link of a page leads: a place in the help `{topic, piece}`, or an address for the browser `{url}`;
    /// nothing for anything else (a page cannot make the app open a file or a program).
    public static func destination(_ written: String, in documents: [HelpTopic: HelpDocument]) -> [String: Any] {
        if let link = HelpLink(written) {
            var out: [String: Any] = ["topic": link.topic.rawValue]
            if let anchor = link.anchor, let piece = documents[link.topic]?.anchors[anchor] { out["piece"] = piece }
            return out
        }
        if written.hasPrefix("https://"), URL(string: written) != nil { return ["url": written] }
        return [:]
    }
}
