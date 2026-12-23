// The functions of a spreadsheet that a formula may call: their names and arguments as Excel
// has them, for reading a formula, for the hint while one is typed and for the help. What
// each becomes in SQL is `FormulaSQL.swift`. A name that is not here goes to DuckDB as it is,
// so that every function of DuckDB's can be used as well.
import Foundation

public struct FormulaFunction: Equatable, Sendable {
    public enum Group: String, Sendable, CaseIterable {
        case sums = "Adding up", conditions = "Conditions", lookup = "Looking up", numbers = "Numbers", text = "Text", dates = "Dates"
    }
    public var name: String
    public var arguments: String
    public var summary: String
    public var group: Group
    /// How many arguments it takes.
    public var count: ClosedRange<Int>

    /// `ROUND(number, digits)`
    public var signature: String { "\(name)(\(arguments))" }

    private static func of(_ group: Group, _ list: [(String, String, ClosedRange<Int>, String)]) -> [FormulaFunction] {
        list.map { FormulaFunction(name: $0.0, arguments: $0.1, summary: $0.3, group: group, count: $0.2) }
    }
    private static let many = 255

    public static let all: [FormulaFunction] =
        of(.sums, [
            ("SUM", "numbers or ranges, …", 1...many, "The sum. Empty cells and text do not count."),
            ("AVERAGE", "numbers or ranges, …", 1...many, "The average."),
            ("COUNT", "values or ranges, …", 1...many, "How many are numbers or dates."),
            ("COUNTA", "values or ranges, …", 1...many, "How many are not empty."),
            ("COUNTBLANK", "range", 1...1, "How many are empty."),
            ("COUNTUNIQUE", "range", 1...1, "How many different values there are."),
            ("MIN", "values or ranges, …", 1...many, "The smallest."),
            ("MAX", "values or ranges, …", 1...many, "The largest."),
            ("MEDIAN", "numbers or ranges, …", 1...many, "The middle value."),
            ("MODE", "numbers or ranges, …", 1...many, "The most frequent value."),
            ("STDEV", "numbers or ranges, …", 1...many, "The standard deviation of a sample."),
            ("STDEV.S", "numbers or ranges, …", 1...many, "The standard deviation of a sample."),
            ("STDEV.P", "numbers or ranges, …", 1...many, "The standard deviation of a whole population."),
            ("VAR", "numbers or ranges, …", 1...many, "The variance of a sample."),
            ("VAR.S", "numbers or ranges, …", 1...many, "The variance of a sample."),
            ("VAR.P", "numbers or ranges, …", 1...many, "The variance of a whole population."),
            ("PRODUCT", "numbers or ranges, …", 1...many, "The product."),
            ("SUMPRODUCT", "range, range, …", 1...many, "The sum of the products, row by row."),
            ("SUMSQ", "numbers or ranges, …", 1...many, "The sum of the squares."),
            ("LARGE", "range, k", 2...2, "The k-th largest."),
            ("SMALL", "range, k", 2...2, "The k-th smallest."),
            ("PERCENTILE", "range, fraction", 2...2, "The value below which a fraction (0 to 1) of the values lies."),
            ("PERCENTILE.INC", "range, fraction", 2...2, "The value below which a fraction (0 to 1) of the values lies."),
            ("QUARTILE", "range, quarter", 2...2, "The value below which so many quarters (0 to 4) of the values lie."),
            ("RANK", "number, range, [ascending]", 2...3, "The place of a number among the others, the largest first."),
        ])
        + of(.conditions, [
            ("IF", "condition, then, [else]", 2...3, "One value or the other."),
            ("IFS", "condition, value, …", 2...many, "The value of the first condition that holds."),
            ("SWITCH", "value, case, result, …, [otherwise]", 3...many, "The result of the case that equals the value."),
            ("CHOOSE", "number, first, second, …", 2...many, "The first, second … of the values."),
            ("AND", "condition, …", 1...many, "Whether all hold."),
            ("OR", "condition, …", 1...many, "Whether any holds."),
            ("XOR", "condition, condition", 2...2, "Whether one of the two holds."),
            ("NOT", "condition", 1...1, "Whether it does not hold."),
            ("IFERROR", "value, otherwise", 2...2, "The value, or the other when there is none."),
            ("IFNA", "value, otherwise", 2...2, "The value, or the other when nothing was found."),
            ("ISBLANK", "value", 1...1, "Whether it is empty."),
            ("ISERROR", "value", 1...1, "Whether there is no value."),
            ("ISNUMBER", "value", 1...1, "Whether it is a number."),
            ("SUMIF", "range, criterion, [sum range]", 2...3, "The sum of the rows that meet a criterion, like \">5\" or \"a*\"."),
            ("SUMIFS", "sum range, range, criterion, …", 3...many, "The sum of the rows that meet every criterion."),
            ("COUNTIF", "range, criterion", 2...2, "How many rows meet a criterion."),
            ("COUNTIFS", "range, criterion, …", 2...many, "How many rows meet every criterion."),
            ("AVERAGEIF", "range, criterion, [average range]", 2...3, "The average of the rows that meet a criterion."),
            ("AVERAGEIFS", "average range, range, criterion, …", 3...many, "The average of the rows that meet every criterion."),
            ("MINIFS", "min range, range, criterion, …", 3...many, "The smallest of the rows that meet every criterion."),
            ("MAXIFS", "max range, range, criterion, …", 3...many, "The largest of the rows that meet every criterion."),
        ])
        + of(.lookup, [
            ("XLOOKUP", "value, lookup range, return range, [if not found]", 3...5, "Finds a value in one column and gives the cell of another in that row."),
            ("VLOOKUP", "value, range, column number, FALSE", 3...4, "Finds a value in the first column of a range."),
            ("INDEX", "range, row, [column]", 2...3, "The cell in a row of a range. The row may be a MATCH."),
            ("MATCH", "value, range, 0", 2...3, "The row of a range in which a value is."),
            ("ROW", "[cell]", 0...1, "The number of a row."),
            ("COLUMN", "[cell]", 0...1, "The number of a column."),
            ("ROWS", "range", 1...1, "How many rows a range has."),
            ("COLUMNS", "range", 1...1, "How many columns a range has."),
        ])
        + of(.numbers, [
            ("ROUND", "number, [digits]", 1...2, "Rounded to so many digits."),
            ("ROUNDUP", "number, [digits]", 1...2, "Rounded away from zero."),
            ("ROUNDDOWN", "number, [digits]", 1...2, "Rounded towards zero."),
            ("TRUNC", "number, [digits]", 1...2, "Without the digits behind."),
            ("INT", "number", 1...1, "Rounded down to a whole number."),
            ("CEILING", "number, [step]", 1...2, "Rounded up to a multiple."),
            ("FLOOR", "number, [step]", 1...2, "Rounded down to a multiple."),
            ("MROUND", "number, step", 2...2, "Rounded to the nearest multiple."),
            ("ABS", "number", 1...1, "Without its sign."),
            ("SIGN", "number", 1...1, "1, 0 or -1."),
            ("MOD", "number, divisor", 2...2, "The remainder of a division."),
            ("QUOTIENT", "number, divisor", 2...2, "The whole part of a division."),
            ("SQRT", "number", 1...1, "The square root."),
            ("POWER", "number, power", 2...2, "Raised to a power."),
            ("EXP", "number", 1...1, "e raised to a power."),
            ("LN", "number", 1...1, "The natural logarithm."),
            ("LOG", "number, [base]", 1...2, "The logarithm, to the base 10 or another."),
            ("LOG10", "number", 1...1, "The logarithm to the base 10."),
            ("PI", "", 0...0, "3.14159…"),
            ("RAND", "", 0...0, "A random number between 0 and 1."),
            ("RANDBETWEEN", "lowest, highest", 2...2, "A random whole number."),
            ("N", "value", 1...1, "The number, 0 for an empty cell."),
        ])
        + of(.text, [
            ("CONCAT", "values or ranges, …", 1...many, "Everything in one text."),
            ("CONCATENATE", "values, …", 1...many, "Everything in one text."),
            ("TEXTJOIN", "separator, ignore empty, values or ranges, …", 3...many, "Everything in one text, with a separator."),
            ("LEFT", "text, [characters]", 1...2, "The first characters."),
            ("RIGHT", "text, [characters]", 1...2, "The last characters."),
            ("MID", "text, start, characters", 3...3, "Characters from the middle."),
            ("LEN", "text", 1...1, "How many characters."),
            ("UPPER", "text", 1...1, "In capitals."),
            ("LOWER", "text", 1...1, "In small letters."),
            ("PROPER", "text", 1...1, "Each Word With a Capital."),
            ("TRIM", "text", 1...1, "Without spaces around it and doubled ones inside."),
            ("SUBSTITUTE", "text, old, new", 3...3, "With every occurrence replaced."),
            ("REPLACE", "text, start, characters, new", 4...4, "With characters in the middle replaced."),
            ("FIND", "what, text, [start]", 2...3, "Where a text begins in another."),
            ("SEARCH", "what, text, [start]", 2...3, "The same, whatever the case."),
            ("REPT", "text, times", 2...2, "Repeated."),
            ("EXACT", "text, text", 2...2, "Whether two texts are the same, capitals too."),
            ("VALUE", "text", 1...1, "The number a text says."),
            ("TEXT", "value, format", 2...2, "A number or a date as text: \"0.00\", \"#,##0\", \"0%\", \"yyyy-mm-dd\"."),
            ("CHAR", "number", 1...1, "The character of a number."),
            ("CODE", "text", 1...1, "The number of a character."),
        ])
        + of(.dates, [
            ("TODAY", "", 0...0, "The day on which it was calculated."),
            ("NOW", "", 0...0, "The moment at which it was calculated."),
            ("DATE", "year, month, day", 3...3, "A date."),
            ("DATEVALUE", "text", 1...1, "The date a text says."),
            ("YEAR", "date", 1...1, "The year."),
            ("MONTH", "date", 1...1, "The month, 1 to 12."),
            ("DAY", "date", 1...1, "The day of the month."),
            ("HOUR", "time", 1...1, "The hour."),
            ("MINUTE", "time", 1...1, "The minute."),
            ("SECOND", "time", 1...1, "The second."),
            ("WEEKDAY", "date, [type]", 1...2, "The day of the week: 1 is Sunday, with the type 2 Monday."),
            ("WEEKNUM", "date", 1...1, "The week of the year (ISO 8601)."),
            ("ISOWEEKNUM", "date", 1...1, "The week of the year (ISO 8601)."),
            ("DAYS", "end, start", 2...2, "The days between two dates."),
            ("DATEDIF", "start, end, unit", 3...3, "Whole years (\"Y\"), months (\"M\") or days (\"D\") between two dates."),
            ("EDATE", "date, months", 2...2, "So many months later."),
            ("EOMONTH", "date, months", 2...2, "The last day of a month."),
        ])

    private static let byName: [String: FormulaFunction] = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
    public static func named(_ name: String) -> FormulaFunction? { byName[name.uppercased()] }

    /// Functions of Excel's that are not here, with what does the same.
    static let instead: [String: String] = [
        "OFFSET": "name the cells themselves, like B2:B9", "INDIRECT": "name the cell itself", "HLOOKUP": "use XLOOKUP on a column", "LOOKUP": "use XLOOKUP",
        "XMATCH": "use MATCH(value, range, 0)", "SUBTOTAL": "use SUM, AVERAGE or COUNT", "AGGREGATE": "use SUM, AVERAGE or COUNT",
        "FILTER": "write a query in the SQL editor", "UNIQUE": "write SELECT DISTINCT in the SQL editor", "SORT": "sort the sheet by a column", "SORTBY": "sort the sheet by a column",
        "PIVOTBY": "write a PIVOT in the SQL editor", "GROUPBY": "write a GROUP BY in the SQL editor", "SEQUENCE": "fill a series with the fill handle",
        "LET": "put the parts into columns of their own", "LAMBDA": "put the parts into columns of their own", "NETWORKDAYS": "count with COUNTIFS on a column of dates",
        "WORKDAY": "add days to the date", "TRANSPOSE": "write a PIVOT in the SQL editor",
    ]

    /// The functions whose names begin with what is being typed, for a list below the cell.
    public static func suggestions(for prefix: String, limit: Int = 8) -> [FormulaFunction] {
        guard !prefix.isEmpty else { return [] }
        let upper = prefix.uppercased()
        return Array(all.filter { $0.name.hasPrefix(upper) }.sorted { ($0.name.count, $0.name) < ($1.name.count, $1.name) }.prefix(limit))
    }
}

/// The formats of TEXT(value, format), as DuckDB's own formatting functions take them.
enum FormulaFormat {
    /// A number's format: "0", "0.00", "#,##0.00", "0%", with text before and after ("€ 0.00").
    /// Gives the format for `format('{…}', value)`; `nil` for anything else.
    static func number(_ format: String) -> (pattern: String, isPercent: Bool)? {
        let marks: Set<Character> = ["0", "#", ",", "."]
        guard let start = format.firstIndex(where: marks.contains), let end = format.lastIndex(where: marks.contains) else { return nil }
        let core = format[start...end]
        guard core.allSatisfy(marks.contains), core.contains("0") || core.contains("#") else { return nil }
        let halves = core.split(separator: ".", omittingEmptySubsequences: false)
        guard halves.count <= 2, halves.count == 1 || !halves[1].contains(",") else { return nil }
        let decimals = halves.count == 2 ? halves[1].count : 0
        func plain(_ text: Substring) -> String {
            text.replacingOccurrences(of: "\"", with: "").replacingOccurrences(of: "{", with: "{{").replacingOccurrences(of: "}", with: "}}")
        }
        let before = format[..<start], after = format[format.index(after: end)...]
        guard !(before + after).contains(where: { "yYmMdDhHsS".contains($0) }) || format.contains("\"") else { return nil }
        return (plain(before) + "{:" + (halves[0].contains(",") ? "," : "") + ".\(decimals)f}" + plain(after), after.contains("%"))
    }

    /// A date's format ("d mmmm yyyy", "yyyy-mm-dd hh:mm") for `strftime`; `nil` when it has none of a date's letters.
    static func date(_ format: String) -> String? {
        var out = "", sawHour = false, found = false
        let characters = Array(format)
        let twelveHours = format.uppercased().contains("AM/PM")
        var at = 0
        while at < characters.count {
            let letter = Character(characters[at].lowercased())
            if twelveHours, String(characters[at...].prefix(5)).uppercased() == "AM/PM" { out += "%p"; at += 5; continue }
            var end = at
            while end < characters.count, Character(characters[end].lowercased()) == letter { end += 1 }
            let count = end - at
            switch letter {
            case "y": out += count > 2 ? "%Y" : "%y"; found = true
            case "m":
                // After hours (or before seconds) an m is a minute.
                let next = characters[end...].first { $0.isLetter }.map { Character($0.lowercased()) }
                if (sawHour || next == "s") && count <= 2 { out += count == 2 ? "%M" : "%-M" } else { out += ["%-m", "%m", "%b", "%B"][min(count, 4) - 1] }
                found = true
            case "d": out += ["%-d", "%d", "%a", "%A"][min(count, 4) - 1]; found = true
            case "h": out += (count > 1 ? "%" : "%-") + (twelveHours ? "I" : "H"); sawHour = true; found = true
            case "s": out += count > 1 ? "%S" : "%-S"; found = true
            case "%": out += String(repeating: "%%", count: count)
            default: out += String(characters[at..<end])
            }
            at = end
        }
        return found ? out : nil
    }
}
