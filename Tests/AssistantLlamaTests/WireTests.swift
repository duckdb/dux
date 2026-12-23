// The requests to the helper on Windows, which are made over a socket of our own there
// (Sources/AssistantLlama/LlamaWire.swift says why): an answer in each of the three ways a body
// ends, nobody there, a server that says nothing, and giving up in the middle. The stand-in
// for the helper answers in one of these ways only (HTTP/1.0, to the end of the connection);
// the real helper answers in chunks.
#if os(Windows)
import Assistant
@testable import AssistantLlama
import Foundation
import FoundationNetworking
import Testing
import TestServer

@Suite struct TheWireToTheHelper {
    private func address(_ port: Int, _ path: String = "/") -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }

    @Test func anAnswerInChunksIsReadAsItsLines() async throws {
        let server = try LoopbackServer()
        server.start { connection in
            guard let request = connection.request() else { return }
            connection.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n")
            // (A line over two chunks, two lines in one, a line's end of two bytes, and a last line without an end.)
            let said = "data: \(request.method) \(request.path) \(request.headers["authorization"] ?? "") \(request.body.count)\n"
            for chunk in ["data: one\n\nda", "ta: two\r\n", said, "data: thr", "ee\ndata: four\n", "last"] {
                connection.send(String(chunk.utf8.count, radix: 16) + "\r\n" + chunk + "\r\n")
            }
            connection.send("0\r\n\r\n")
        }
        defer { server.stop() }
        var request = URLRequest(url: address(server.port, "/v1/chat/completions"))
        request.httpMethod = "POST"
        request.setValue("Bearer key", forHTTPHeaderField: "Authorization")
        // (More than a socket takes at once.)
        request.httpBody = Data(repeating: 65, count: 3_000_000)
        let (lines, response) = try await LlamaWire.lines(for: request, patience: 20)
        var seen: [String] = []
        for try await line in lines { seen.append(line) }
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(seen == ["data: one", "data: two", "data: POST /v1/chat/completions Bearer key 3000000", "data: three", "data: four", "last"])
    }

    @Test func anAnswerWithItsLengthAndOneThatEndsWithTheConnection() async throws {
        let server = try LoopbackServer()
        server.start { connection in
            guard let request = connection.request() else { return }
            if request.path == "/counted" { return connection.reply(503, "Service Unavailable", body: Data("{\"error\":\"Loading model\"}".utf8)) }
            connection.send("HTTP/1.0 200 OK\r\nContent-Type: text/plain\r\n\r\n")
            connection.send("to the ")
            connection.send("end")
        }
        defer { server.stop() }
        let (counted, first) = try await LlamaWire.data(for: URLRequest(url: address(server.port, "/counted")), patience: 20)
        #expect((first as? HTTPURLResponse)?.statusCode == 503 && String(decoding: counted, as: UTF8.self) == "{\"error\":\"Loading model\"}")
        let (open, second) = try await LlamaWire.data(for: URLRequest(url: address(server.port, "/open")), patience: 20)
        #expect((second as? HTTPURLResponse)?.statusCode == 200 && String(decoding: open, as: UTF8.self) == "to the end")
    }

    @Test func nobodyThereAndAServerThatSaysNothingAreErrorsInTime() async throws {
        // A port nobody listens on.
        let free = try #require(LlamaHelper.freePort())
        var began = Date()
        await #expect(throws: URLError.self) { _ = try await LlamaWire.data(for: URLRequest(url: address(free)), patience: 1) }
        #expect(Date().timeIntervalSince(began) < 10)
        // A server that takes the request and never answers.
        let server = try LoopbackServer()
        let over = Box(false)
        server.start { connection in
            _ = connection.request()
            while !over.value { Thread.sleep(forTimeInterval: 0.02) }
        }
        defer { over.change { $0 = true }; server.stop() }
        began = Date()
        var failure: URLError?
        do { _ = try await LlamaWire.data(for: URLRequest(url: address(server.port)), patience: 0.5) } catch { failure = error as? URLError }
        #expect(failure?.code == .timedOut)
        #expect(Date().timeIntervalSince(began) < 10)
    }

    @Test func givingUpInTheMiddleClosesTheConnectionAtOnce() async throws {
        let server = try LoopbackServer()
        let gone = Box<Date?>(nil)
        server.start { connection in
            guard connection.request() != nil else { return }
            connection.send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\n\r\ndata: first\n")
            while connection.send(": waiting\n") { Thread.sleep(forTimeInterval: 0.02) }
            gone.change { $0 = Date() }
        }
        defer { server.stop() }
        let (lines, _) = try await LlamaWire.lines(for: URLRequest(url: address(server.port)), patience: 20)
        let reading = Task { () -> Bool in
            do { for try await _ in lines {} } catch { return true }
            return false
        }
        try await Task.sleep(nanoseconds: 200_000_000)
        // A program that is started meanwhile and outlives the request (the helper of another question, in the
        // app) must not hold the connection open: it would, had it been given the socket along with the rest.
        let bystander = WindowlessProcess()
        bystander.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? "C:\\Windows") + "\\System32\\ping.exe")
        bystander.arguments = ["-n", "15", "127.0.0.1"]
        try bystander.run()
        defer { bystander.terminate() }
        let began = Date()
        reading.cancel()
        _ = await reading.value
        #expect(await waitUntil(10) { gone.value != nil })
        #expect((gone.value ?? .distantFuture).timeIntervalSince(began) < 2)
        #expect(bystander.isRunning)
    }
}
#endif
