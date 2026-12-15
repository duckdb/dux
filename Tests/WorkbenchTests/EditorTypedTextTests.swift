// What is typed is what stands in the text: every character once, in its place, whatever the editor does by
// itself around it (the layout while typing, the partner of a bracket or a quote, the closing one that is typed
// over). The text control is stood in for as in EditorSessionTests; here the keys come quickly, several at a
// time, and a change the editor wanted to make after a key is sometimes not made, because the next key was there
// first (the window of DUX for Windows leaves such a change alone).
import Foundation
import Testing
import DuckDBEngine
@testable import Workbench

private struct Dice {
    var state: UInt64
    mutating func roll(_ sides: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(sides))
    }
}

private final class QuickDesk {
    let session = EditorSession(syntax: editorSyntax)
    var text = ""
    var selection = NSRange(location: 0, length: 0)
    var dice: Dice
    /// One time in so many, the change the editor makes after a key is left out (0: never).
    let leaves: Int

    init(seed: UInt64, leaves: Int) {
        dice = Dice(state: seed)
        self.leaves = leaves
        session.autoFormat = .asYouType
        session.autoClosePairs = true
    }

    private func put(_ edit: TextEdit, origin: EditorSession.Origin) {
        text = edit.applied(to: text)
        selection = edit.selection
        guard let more = session.edited(text, selection: selection, origin: origin) else { return }
        if leaves > 0, dice.roll(leaves) == 0 { return }
        text = more.applied(to: text)
        selection = more.selection
        #expect(session.edited(text, selection: selection, origin: .formatter) == nil)
    }

    /// One key: a bracket or a quote may bring its partner or step over the one that is there.
    func strike(_ typed: String) {
        if let pair = session.pair(typed: typed, selection: selection) { return put(pair, origin: .typed(typed)) }
        put(TextEdit(range: selection, replacement: typed, selection: NSRange(location: selection.location + typed.utf16.count, length: 0)), origin: .person)
        #expect(session.text == text)
    }

    /// Several characters that reach the text in one piece.
    func arrive(_ piece: String) {
        put(TextEdit(range: selection, replacement: piece, selection: NSRange(location: selection.location + piece.utf16.count, length: 0)), origin: .person)
        #expect(session.text == text)
    }
}

/// A text without its white space and without the case of its letters: what was typed, however it was laid out.
private func squeezed(_ text: String) -> String { String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }).lowercased() }

@Suite struct WhatIsTypedIsInTheText {
    static let statements = [
        "create table towns as select * from 'cities.csv';",
        "select city, upper(country) as land, population from towns where population > 400000 order by population desc;",
        "with big as (select city, population from towns where population > 400000) select count(*) as n, max(population) from big where city like 'A%';",
        "select [1, 2, 3] as list, {'a': 1, 'b': [4, 5]} as both, coalesce(nullif(trim(city), ''), 'none') from (select * from towns where (population > 1 and (founded < 0 or founded > 1000))) t;",
        "select \"city\", case when population > 1000000 then 'large' else 'small' end as size from towns where city in (select city from towns where country = 'Germany');",
    ]

    /// A subquery's closing bracket stands on a line of its own once the statement is laid out; the one that is
    /// typed then goes over it, as it does when the two are side by side. (Seen as a second bracket at the end.)
    @Test func theBracketThatClosesASubqueryIsTypedOverWhereTheLayoutPutIt() {
        let desk = QuickDesk(seed: 1, leaves: 0)
        for character in "with big as (select city from towns where population > 400000" { desk.strike(String(character)) }
        #expect(desk.text.hasSuffix("400000\n    )"))
        desk.strike(")")
        #expect(desk.text.hasSuffix("400000\n    )") && desk.selection.location == (desk.text as NSString).length)
        for character in " select count(*) from big;" { desk.strike(String(character)) }
        #expect(desk.text == "WITH big AS (\n        SELECT city\n        FROM towns\n        WHERE population > 400000\n    )\nSELECT count(*)\nFROM big;")
        // Somebody who is missing a bracket gets one.
        let short = QuickDesk(seed: 1, leaves: 0)
        short.arrive("select ((1 + 2\n)")
        short.selection = NSRange(location: 14, length: 0)
        short.strike(")")
        #expect(squeezed(short.text) == "select((1+2))")
    }

    @Test func keyByKey() {
        for statement in WhatIsTypedIsInTheText.statements {
            let desk = QuickDesk(seed: 7, leaves: 0)
            for character in statement { desk.strike(String(character)) }
            #expect(squeezed(desk.text) == squeezed(statement), "\(desk.text)")
        }
    }

    /// Keys that come faster than the editor answers: some arrive together, and some of the editor's own changes
    /// are not made because the text has gone on.
    @Test func quicklyInPiecesAndWithChangesLeftOut() {
        for seed in 1...40 {
            for statement in WhatIsTypedIsInTheText.statements {
                let desk = QuickDesk(seed: UInt64(seed), leaves: seed % 2 == 0 ? 3 : 0)
                let characters = Array(statement)
                var at = 0
                while at < characters.count {
                    // (A bracket or a quote is a key of its own: its partner comes, or is typed over, at that key.)
                    var count = desk.dice.roll(4) == 0 ? min(characters.count - at, 2 + desk.dice.roll(3)) : 1
                    if let half = characters[at..<(at + count)].firstIndex(where: { "()[]{}'\"".contains($0) }) { count = max(1, half - at) }
                    if count == 1 { desk.strike(String(characters[at])) } else { desk.arrive(String(characters[at..<(at + count)])) }
                    at += count
                }
                #expect(squeezed(desk.text) == squeezed(statement), "seed \(seed): \(desk.text)")
            }
        }
    }
}
