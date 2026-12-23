// A stand-in for llama-server, for the tests of AssistantLlama: the same command line, the
// same endpoints (GET /health, GET /v1/models, POST /v1/chat/completions as server-sent events), the same
// key check, and the ways the real one fails. A program of its own, as the real helper is,
// built for the system the tests run on; it listens on 127.0.0.1.
//
// Environment:
//   LLAMA_API_KEY        the key every /v1 request must carry (as the real server)
//   FAKE_LLAMA_MODE      ok (default) | oom | badmodel | port-once | die-once | hang | context | slow | deaf | stall | dies | reads
//                        (slow: the model is "loading" for FAKE_LLAMA_LOAD seconds, 0.6 when not said; stall: it
//                        neither listens nor writes anything; dies: it says that it is loading and ends after half a
//                        second; reads: before an answer it says twice how far it is with reading the prompt)
//                        (deaf: does not end when asked to, SIGTERM, as a helper that is busy with a model may not
//                        for a while; on Windows, where a helper is never asked, it is `ok`)
//   FAKE_LLAMA_LATE      a port: started on that one, it does not get to it for half a minute, and then finds it
//                        taken (as a helper that is slow to start finds a port that another program took meanwhile)
//   FAKE_LLAMA_ANSWERS   a JSON file with a list of answers, given in order (the last one repeats)
//   FAKE_LLAMA_STATE     a directory: requests.jsonl (every start and request), and counters
import Foundation
import TestServer

let environment = ProcessInfo.processInfo.environment
let mode = environment["FAKE_LLAMA_MODE"] ?? "ok"
let state = environment["FAKE_LLAMA_STATE"] ?? ""
let key = environment["LLAMA_API_KEY"] ?? ""
let arguments = Array(CommandLine.arguments.dropFirst())
func argument(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
let port = Int(argument("--port") ?? "0") ?? 0
let host = argument("--host") ?? "127.0.0.1"

let lock = NSLock()
func json(_ object: Any) -> String {
    String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("null".utf8), as: UTF8.self)
}
func say(_ line: String) { FileHandle.standardOutput.write(Data((line + "\n").utf8)) }
func note(_ object: [String: Any]) {
    guard !state.isEmpty else { return }
    let file = state + "/requests.jsonl"
    lock.withLock {
        if !FileManager.default.fileExists(atPath: file), !FileManager.default.createFile(atPath: file, contents: nil) { return }
        guard let handle = FileHandle(forWritingAtPath: file) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((json(object) + "\n").utf8))
        try? handle.close()
    }
}
/// How often this was reached before, across launches.
func count(_ name: String) -> Int {
    let file = state + "/" + name
    let before = (try? String(contentsOfFile: file, encoding: .utf8)).flatMap { Int($0) } ?? 0
    try? String(before + 1).write(toFile: file, atomically: true, encoding: .utf8)
    return before
}

#if !os(Windows)
// (A client that hung up must not end this process.)
signal(SIGPIPE, SIG_IGN)
#endif
// (As the helper says which instructions of the processor it computes with.)
// (With the line ends of Windows, which the real helper writes there.)
FileHandle.standardOutput.write(Data("starting\r\nsystem_info: n_threads = 4 (n_threads_batch = 4) / 8 | CPU : SSE3 = 1 | AVX2 = 1 | AVX512 = 0 | NEON = 0 |\r\n".utf8))
note(["start": arguments, "key_in_arguments": !key.isEmpty && arguments.joined(separator: " ").contains(key), "has_key": !key.isEmpty,
      "environment": environment.keys.sorted()])
if mode == "oom" {
    say("ggml_metal_buffer_init: error: failed to allocate buffer, size = 5417.32 MiB")
    say("llama_model_load: error loading model: unable to allocate Metal buffer")
    exit(1)
}
if mode == "badmodel" {
    say("gguf_init_from_file_impl: invalid magic characters: 'NOPE', expected 'GGUF'")
    say("srv    load_model: failed to load model, '\(argument("-m") ?? "None")'")
    exit(1)
}
if mode == "port-once", count("port") == 0 {
    say("srv  start: couldn't bind HTTP server socket, hostname: \(host), port: \(port)")
    exit(1)
}
if port != 0, environment["FAKE_LLAMA_LATE"] == String(port) {
    Thread.sleep(forTimeInterval: 30)
    say("srv  start: couldn't bind HTTP server socket, hostname: \(host), port: \(port)")
    exit(1)
}
#if !os(Windows)
if mode == "deaf" { signal(SIGTERM, SIG_IGN) }
#endif
if mode == "stall" {
    while true { Thread.sleep(forTimeInterval: 1) }
}
let loadedAt = Date().addingTimeInterval(mode == "slow" ? Double(environment["FAKE_LLAMA_LOAD"] ?? "") ?? 0.6 : mode == "dies" ? 3_600 : 0)
if mode == "dies" {
    Thread.detachNewThread {
        Thread.sleep(forTimeInterval: 0.5)
        say("llama_model_load: something went wrong half way")
        exit(3)
    }
}
let answers: [Any] = environment["FAKE_LLAMA_ANSWERS"].flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }
    .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [Any] } ?? ["```sql\nSELECT 42 AS answer\n```"]
nonisolated(unsafe) var served = 0

/// A text in pieces of so many characters (Unicode scalars, as the server this stands in for cuts where it likes).
func pieces(_ text: String, of size: Int) -> [String] {
    let scalars = Array(text.unicodeScalars)
    return stride(from: 0, to: scalars.count, by: size).map { start in
        var piece = String.UnicodeScalarView()
        piece.append(contentsOf: scalars[start..<min(start + size, scalars.count)])
        return String(piece)
    }
}

func answer(_ connection: LoopbackServer.Connection) {
    guard let request = connection.request() else { return }
    func reply(_ status: Int, _ object: Any) { connection.reply(status, status == 200 ? "OK" : "Error", body: Data(json(object).utf8)) }
    if request.method == "GET" {
        if request.path == "/health" {
            if Date() < loadedAt { return reply(503, ["error": ["message": "Loading model", "type": "unavailable_error", "code": 503]]) }
            return reply(200, ["status": "ok"])
        }
        if request.path == "/v1/models" {
            // (As the real server: first whether the model is there, then the key.)
            if Date() < loadedAt { return reply(503, ["error": ["message": "Loading model", "type": "unavailable_error", "code": 503]]) }
            if key.isEmpty || request.headers["authorization"] != "Bearer " + key {
                note(["unauthorized": request.path])
                return reply(401, ["error": ["message": "Invalid API Key", "type": "authentication_error", "code": 401]])
            }
            return reply(200, ["object": "list", "data": [["id": argument("-m") ?? "", "object": "model"]]])
        }
        return reply(404, ["error": ["message": "not found"]])
    }
    guard request.method == "POST" else { return reply(501, ["error": ["message": "unsupported method"]]) }
    if key.isEmpty || request.headers["authorization"] != "Bearer " + key {
        note(["unauthorized": request.path])
        return reply(401, ["error": ["message": "Invalid API Key", "type": "authentication_error", "code": 401]])
    }
    let body = (try? JSONSerialization.jsonObject(with: request.body)) ?? NSNull()
    note(["path": request.path, "body": body])
    if mode == "context" {
        return reply(400, ["error": ["code": 400, "message": "request (20000 tokens) exceeds the available context size (16384 tokens), try increasing it", "type": "exceed_context_size_error"]])
    }
    let (given, number): (Any, Int) = lock.withLock {
        let given = answers[min(served, answers.count - 1)]
        served += 1
        return (given, served)
    }
    // (HTTP/1.0: the answer ends where the connection does.)
    connection.send("HTTP/1.0 200 OK\r\nContent-Type: text/event-stream\r\n\r\n")
    @discardableResult func send(_ object: Any) -> Bool { connection.send("data: " + ((object as? String) ?? json(object)) + "\n\n") }
    func delta(_ delta: [String: Any], finish: Any = NSNull()) -> [String: Any] { ["choices": [["index": 0, "delta": delta, "finish_reason": finish]]] }
    func usage(_ completion: Int) -> [String: Any] {
        ["choices": [Any](), "usage": ["prompt_tokens": 100, "completion_tokens": completion, "total_tokens": 100 + completion],
         "timings": ["cache_n": 60, "prompt_n": 40, "prompt_ms": 20.0, "predicted_n": completion, "predicted_ms": 50.0]]
    }
    if mode == "reads" {
        for (processed, time) in [(1_100, 2_500.0), (2_100, 5_000.0)] {
            send(["choices": [Any](), "prompt_progress": ["total": 2_100, "cache": 100, "processed": processed, "time_ms": time]])
        }
    }
    send(delta(["role": "assistant", "content": NSNull()]))
    if let call = given as? [String: Any] {
        // A tool call, as the real server streams it: the name with an id, then the arguments' JSON in pieces.
        let text = json(call["arguments"] ?? [String: Any]())
        if let words = call["say"] as? String, !words.isEmpty { send(delta(["content": words])) }
        send(delta(["tool_calls": [["index": 0, "id": "call_\(number)", "type": "function", "function": ["name": call["tool"] ?? "", "arguments": ""]]]]))
        for piece in pieces(text, of: 9) { send(delta(["tool_calls": [["index": 0, "function": ["arguments": piece]]]])) }
        send(delta([:], finish: "tool_calls"))
        send(usage(10))
        send("[DONE]")
        return
    }
    let parts = pieces(given as? String ?? "", of: 7)
    for (index, piece) in parts.enumerated() {
        send(delta(["content": piece]))
        if mode == "die-once", index == 0, count("die") == 0 { exit(9) }
        if mode == "hang", index == 0 {
            while true {
                Thread.sleep(forTimeInterval: 0.05)
                if !connection.send(": waiting\n\n") { break }
            }
            note(["disconnected": true])
            return
        }
    }
    send(delta([:], finish: "stop"))
    send(usage(parts.count))
    send("[DONE]")
}

let server: LoopbackServer
do { server = try LoopbackServer(port: port) } catch {
    say("srv  start: couldn't bind HTTP server socket, hostname: \(host), port: \(port)")
    exit(1)
}
say("srv  server_on_li: listening on http://\(host):\(server.port)")
server.serve { answer($0) }
