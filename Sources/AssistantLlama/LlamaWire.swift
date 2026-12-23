// The helper's HTTP interface on Windows, over a socket of this file's own.
//
// Elsewhere the requests to the helper go through URLSession. On Windows, URLSession watches
// its sockets with Dispatch sources, and Dispatch for Windows (swift-corelibs-libdispatch,
// seen with Swift 6.4.3) takes such a source apart unsafely: the system's thread pool can
// still call Dispatch's socket callback after Dispatch has closed the wait the callback
// belongs to. The process then ends inside dispatch.dll or the thread pool (an access
// violation in dispatch.dll, or STATUS_INVALID_PARAMETER from SetThreadpoolWait, by the
// version of Windows). A program that only makes, reads and cancels Dispatch sources on
// sockets ends that way within a minute or two; the tests of this target, which make some
// hundred requests of a helper, did in one run of some dozens.
//
// So the two requests that are made of the helper, again and again while the app runs (its
// /health and the streamed chat completion), are made here: one socket to 127.0.0.1 per
// request, on a thread of its own, waited for with Winsock events. No Dispatch source is
// involved. The helper is HTTP/1.1 without TLS on the loopback interface, and what is needed
// of HTTP is little: a request with a body of known length, and an answer whose body is
// counted, chunked, or ends with the connection.
#if os(Windows)
import Foundation
import FoundationNetworking
import WinSDK

/// One request to the helper and its answer.
final class LlamaWire: @unchecked Sendable {
    /// The pieces of the answer's body, as they arrive.
    private enum Framing {
        case counted(Int)
        case chunked
        case untilClosed
    }

    private let request: URLRequest
    /// How long nothing may happen (no connection, no byte), in seconds.
    private let patience: Double
    /// Set to give up: whatever the thread waits for, it stops waiting. (A Winsock event, which is not reset.)
    private let stop: HANDLE?
    /// Set by the socket: connected, readable, writable, closed.
    private let ready: HANDLE?
    private let lock = NSLock()
    private var cancelled = false
    private var socket: SOCKET = LlamaWire.none
    /// What was read and not used yet.
    private var buffer = Data()
    private var framing = Framing.untilClosed

    /// (All bits set: INVALID_SOCKET.)
    private static let none = ~SOCKET(0)
    // (The bits of WSAEventSelect: FD_READ, FD_WRITE, FD_CONNECT, FD_CLOSE; FD_CONNECT is bit 4 of the errors.)
    private static let reading: Int32 = 1, writing: Int32 = 2, connecting: Int32 = 16, closing: Int32 = 32
    /// Winsock is asked for once and kept for as long as the process runs. (0x0202: version 2.2.)
    private static let winsock: Bool = {
        var data = WSADATA()
        return WSAStartup(0x0202, &data) == 0
    }()

    init(_ request: URLRequest, patience: Double) {
        self.request = request
        self.patience = patience
        _ = LlamaWire.winsock
        stop = WSACreateEvent()
        ready = WSACreateEvent()
    }

    deinit {
        if socket != LlamaWire.none { closesocket(socket) }
        if let stop { WSACloseEvent(stop) }
        if let ready { WSACloseEvent(ready) }
    }

    /// Gives the request up, from any thread: the thread that reads stops at once and closes the connection.
    func cancel() {
        lock.withLock { cancelled = true }
        if let stop { WSASetEvent(stop) }
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    // MARK: The two requests

    /// A small request and its whole answer.
    static func data(for request: URLRequest, patience: Double) async throws -> (Data, URLResponse) {
        let wire = LlamaWire(request, patience: patience)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(Data, URLResponse), Error>) in
                Thread.detachNewThread {
                    defer { wire.close() }
                    do {
                        let response = try wire.open()
                        var body = Data()
                        while let piece = try wire.read() { body.append(piece) }
                        continuation.resume(returning: (body, response))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            wire.cancel()
        }
    }

    /// The lines of an answer as they arrive. Returns when the answer's head is there (or throws when there is
    /// none); ending the iteration of the lines, or cancelling the task that iterates, closes the connection.
    static func lines(for request: URLRequest, patience: Double) async throws -> (AsyncThrowingStream<String, Error>, URLResponse) {
        let wire = LlamaWire(request, patience: patience)
        var made: AsyncThrowingStream<String, Error>.Continuation!
        let lines = AsyncThrowingStream<String, Error> { made = $0 }
        let out: AsyncThrowingStream<String, Error>.Continuation = made
        out.onTermination = { _ in wire.cancel() }
        do {
            let response = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URLResponse, Error>) in
                    Thread.detachNewThread {
                        defer { wire.close() }
                        let response: URLResponse
                        do { response = try wire.open() } catch { return continuation.resume(throwing: error) }
                        continuation.resume(returning: response)
                        // Cut at the bytes of a line's end, then read as text: a character may arrive in two pieces.
                        var rest = Data()
                        func yield(_ line: Data) {
                            var line = line
                            if line.last == 0x0D { line.removeLast() }
                            if !line.isEmpty { out.yield(String(decoding: line, as: UTF8.self)) }
                        }
                        do {
                            while let piece = try wire.read() {
                                rest.append(piece)
                                while let end = rest.firstIndex(of: 0x0A) {
                                    yield(Data(rest[rest.startIndex..<end]))
                                    rest = Data(rest[rest.index(after: end)...])
                                }
                            }
                            yield(rest)
                            out.finish()
                        } catch {
                            out.finish(throwing: error)
                        }
                    }
                }
            } onCancel: {
                wire.cancel()
            }
            return (lines, response)
        } catch {
            out.finish(throwing: error)
            throw error
        }
    }

    // MARK: The connection

    /// Waits until the socket says something. Throws when the request was given up or nothing came in time.
    private func wait() throws {
        var events: [HANDLE?] = [stop, ready]
        // (Not all of them, not alertable. 0: the first event, `stop`; 1: `ready`; 258: WSA_WAIT_TIMEOUT.)
        let result = WSAWaitForMultipleEvents(2, &events, false, DWORD(max(1, min(patience, 86_400)) * 1_000), false)
        if result == 0 || isCancelled { throw URLError(.cancelled) }
        if result == 258 { throw URLError(.timedOut) }
        if result != 1 { throw URLError(.networkConnectionLost) }
    }

    /// What the socket said since it was last asked; asking makes it say the next thing.
    private func said() throws -> WSANETWORKEVENTS {
        var events = WSANETWORKEVENTS()
        guard WSAEnumNetworkEvents(socket, ready, &events) == 0 else { throw URLError(.networkConnectionLost) }
        return events
    }

    /// Connects, sends the request and reads the answer's head.
    private func open() throws -> URLResponse {
        guard let url = request.url, let port = url.port, stop != nil, let ready else { throw URLError(.badURL) }
        if isCancelled { throw URLError(.cancelled) }
        // (0x01: WSA_FLAG_OVERLAPPED, as `socket` makes them; 0x80: WSA_FLAG_NO_HANDLE_INHERIT. A program that is
        // started while this request is under way, another helper for one, must not get the socket too: the
        // connection would stay open, however often it is closed here, until that program ends.)
        let made = WSASocketW(AF_INET, Int32(SOCK_STREAM), 0, nil, 0, DWORD(0x01 | 0x80))
        guard made != LlamaWire.none else { throw URLError(.cannotConnectToHost) }
        socket = made
        // (From here on the socket does not block: every wait is in `wait()`, where giving up is heard.)
        guard WSAEventSelect(socket, ready, LlamaWire.reading | LlamaWire.writing | LlamaWire.connecting | LlamaWire.closing) == 0 else { throw URLError(.cannotConnectToHost) }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        address.sin_port = UInt16(port).bigEndian
        let begun = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(socket, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        if begun != 0 {
            guard WSAGetLastError() == WSAEWOULDBLOCK else { throw URLError(.cannotConnectToHost) }
            while true {
                try wait()
                let events = try said()
                guard events.lNetworkEvents & LlamaWire.connecting != 0 else { continue }
                guard events.iErrorCode.4 == 0 else { throw URLError(.cannotConnectToHost) }
                break
            }
        }

        // The request. (The helper is asked to close when it has answered: one request, one connection.)
        let body = request.httpBody ?? Data()
        let path = url.path.isEmpty ? "/" : url.path
        var head = "\(request.httpMethod ?? "GET") \(path)\(url.query.map { "?" + $0 } ?? "") HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nAccept: */*\r\nConnection: close\r\n"
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) where !["host", "connection", "content-length"].contains(name.lowercased()) {
            head += "\(name): \(value)\r\n"
        }
        if request.httpBody != nil || request.httpMethod == "POST" { head += "Content-Length: \(body.count)\r\n" }
        try write(Data((head + "\r\n").utf8) + body)

        // The answer's head.
        var end: Range<Data.Index>?
        while true {
            end = buffer.range(of: Data("\r\n\r\n".utf8))
            if end != nil { break }
            guard buffer.count < 65_536, try fill() else { throw URLError(buffer.isEmpty ? .networkConnectionLost : .badServerResponse) }
        }
        guard let end else { throw URLError(.badServerResponse) }
        let lines = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        buffer = Data(buffer[end.upperBound...])
        let first = lines[0].split(separator: " ", maxSplits: 2)
        guard first.count >= 2, first[0].hasPrefix("HTTP/"), let status = Int(first[1]) else { throw URLError(.badServerResponse) }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            fields[String(line[..<colon]).trimmingCharacters(in: .whitespaces)] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        func field(_ name: String) -> String? { fields.first { $0.key.lowercased() == name }?.value }
        if field("transfer-encoding")?.lowercased().contains("chunked") == true {
            framing = .chunked
        } else if let length = field("content-length").flatMap({ Int($0) }) {
            framing = .counted(length)
        } else {
            framing = .untilClosed
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: String(first[0]), headerFields: fields) else { throw URLError(.badServerResponse) }
        return response
    }

    /// Sends all of it.
    private func write(_ data: Data) throws {
        var sent = 0
        while sent < data.count {
            let count = data.withUnsafeBytes { bytes in
                send(socket, bytes.baseAddress?.advanced(by: sent).assumingMemoryBound(to: CChar.self), Int32(min(data.count - sent, 1 << 20)), 0)
            }
            if count > 0 {
                sent += Int(count)
            } else {
                guard WSAGetLastError() == WSAEWOULDBLOCK else { throw URLError(.networkConnectionLost) }
                // (Its buffer is full: the socket says when there is room again.)
                try wait()
                _ = try said()
            }
        }
    }

    /// Reads what is there into the buffer, waiting for it. `false`: the other side has closed.
    private func fill() throws -> Bool {
        var bytes = [CChar](repeating: 0, count: 16_384)
        while true {
            if isCancelled { throw URLError(.cancelled) }
            let count = recv(socket, &bytes, Int32(bytes.count), 0)
            if count > 0 {
                bytes.withUnsafeBytes { buffer.append(contentsOf: $0.prefix(Int(count))) }
                return true
            }
            if count == 0 { return false }
            guard WSAGetLastError() == WSAEWOULDBLOCK else { throw URLError(.networkConnectionLost) }
            try wait()
            _ = try said()
        }
    }

    /// Takes up to `count` bytes out of the buffer.
    private func take(_ count: Int) -> Data {
        let piece = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(piece.count))
        return piece
    }

    /// The next piece of the answer's body; `nil` when it is over.
    private func read() throws -> Data? {
        switch framing {
        case .untilClosed:
            if buffer.isEmpty, try !fill() { return nil }
            return take(buffer.count)
        case .counted(let left):
            if left == 0 { return nil }
            if buffer.isEmpty, try !fill() { throw URLError(.networkConnectionLost) }
            let piece = take(left)
            framing = .counted(left - piece.count)
            return piece
        case .chunked:
            // A line with the chunk's length in hexadecimal, the chunk, an empty line; a chunk of no length ends it.
            while true {
                if let end = buffer.range(of: Data("\r\n".utf8)) {
                    let line = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
                    guard let length = Int(line.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? "", radix: 16) else { throw URLError(.badServerResponse) }
                    if length == 0 { return nil }
                    let whole = line.utf8.count + 2 + length + 2
                    while buffer.count < whole { guard try fill() else { throw URLError(.networkConnectionLost) } }
                    let start = buffer.index(buffer.startIndex, offsetBy: line.utf8.count + 2)
                    let piece = Data(buffer[start..<buffer.index(start, offsetBy: length)])
                    buffer = Data(buffer.dropFirst(whole))
                    return piece
                }
                guard buffer.count < 65_536, try fill() else { throw URLError(.networkConnectionLost) }
            }
        }
    }

    /// Closes the connection. (Only the thread that reads does: nobody else uses the socket.)
    private func close() {
        if socket != LlamaWire.none {
            closesocket(socket)
            socket = LlamaWire.none
        }
    }
}
#endif
