// What the start page of a conversation offers (a model is ready, nothing has been asked yet), without its
// views: the heading and the words under it, where files go, the sample that comes with the app when it does,
// and the questions to begin with. The Mac's page (AskStartPage.swift) and the Windows one show the same.
import Foundation

public struct AskStart: Equatable, Sendable {
    public static let heading = "Tell me about my data"
    public static let words = "Ask questions about your data, in plain language. Your data and questions never leave this computer. Or just ask how something works in DuckDB."
    public static let dropWords = "Drop files or folders here"
    public static let dropKinds = "CSV, Parquet, JSON, Excel, archives, DuckDB databases"
    public static let openTitle = "Open…"
    /// The first three are about data that is there; the last is for a window without any.
    public static let suggestions = ["What is in here?", "Anything odd in this data?", "How do these tables relate?", "How do I read a CSV file that uses semicolons?"]

    /// The sample, offered while the window has no data of its own.
    public var sample: AskSample?
    public var questions: [String]

    /// `hasData`: the database has tables, or the conversation is about files already.
    public init(hasData: Bool, sample: AskSample?) {
        self.sample = hasData ? nil : sample
        questions = Self.questions(hasData: hasData)
    }

    public static func questions(hasData: Bool) -> [String] {
        hasData ? Array(suggestions.prefix(3)) : [suggestions[3], "What changed in DuckDB 2.0?"]
    }
}
