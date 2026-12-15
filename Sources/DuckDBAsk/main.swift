// `duckdb-ask`: the Ask agent of the dux app as a command-line program, for where the app is
// not (a Linux host with a GPU, for the evaluation rounds; it builds on a Mac as well).
//
//   duckdb-ask "<question>" [--then "<follow-up>"]... [--database <file>] [--model <file.gguf>]
//                [--rows <n>] [--steps <n>] [--pipeline] [--json <file>] [--json-rows <n>]
//                [--llama-server <file>] [--knowledge <folder>] [--models <folder>] [--cache <folder>] [--gpu-layers <n>]
//
// It is the app's `DuckDB --ask` and nothing else: the same code (Sources/AskCommandLine),
// the same options, the same printed lines and the same JSON, so that an evaluation can drive
// either. `duckdb-ask --ask "<question>" ...`, the app's spelling, works too.
//
// What it needs and where it looks is at the head of Sources/AssistantLlama/LlamaRuntime.swift;
// docs/DEVELOPING.md, "duckdb-ask on Linux", has the build and the options.
import AskCommandLine
import Foundation

#if os(Windows)
if let problem = EngineLibrary.problem() {
    FileHandle.standardError.write(Data("failed: \(problem)\n".utf8))
    exit(1)
}
#endif

var arguments = Array(CommandLine.arguments.dropFirst())
if arguments.first == AskCommand.argument { arguments.removeFirst() }

// The home folder in effect, as the app has it (Surroundings.home): what the environment
// says, when it is a path; else the account's.
let environment = ProcessInfo.processInfo.environment
#if os(Windows)
// (On Windows the account's folder is %USERPROFILE%; written with "/" between its parts, as
// the rest of Ask writes paths. DuckDB and Foundation read both strokes there.)
let home = (environment["USERPROFILE"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()).replacingOccurrences(of: "\\", with: "/")
#else
let home = ["CFFIXED_USER_HOME", "HOME"].lazy.compactMap { environment[$0] }.first { $0.hasPrefix("/") } ?? NSHomeDirectory()
#endif

AskCommand.run(arguments, home: home, program: "duckdb-ask")
