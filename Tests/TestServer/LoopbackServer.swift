// A small web server for tests, on 127.0.0.1 only: it listens, hands every connection to a
// closure on a thread of its own, and reads one request from it. With the sockets of the
// system it is built for (a Mac, Linux, Windows), and nothing else: the stand-in for the
// model's helper (Tests/FakeLlamaServer) is made of it, and on Windows the servers of the
// tests that have another one elsewhere.
import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public final class LoopbackServer: @unchecked Sendable {
    #if os(Windows)
    typealias Handle = SOCKET
    #else
    typealias Handle = Int32
    #endif

    public struct Problem: Error, CustomStringConvertible {
        public var description: String
    }

    /// A request as it came: the names of the headers in small letters.
    public struct Request: Sendable {
        public var method: String
        public var path: String
        public var headers: [String: String]
        public var body: Data
        /// "GET /data.csv HTTP/1.1".
        public var line: String
    }

    /// One connection: what came in, and a way to answer.
    public final class Connection: @unchecked Sendable {
        let handle: Handle
        init(_ handle: Handle) { self.handle = handle }

        /// The request, read to the end of its body; nil when none came in time or the other side hung up.
        public func request() -> Request? {
            var bytes = [UInt8]()
            var end: Int?
            while end == nil, bytes.count < 1 << 20 {
                guard let more = receive() else { return nil }
                bytes.append(contentsOf: more)
                end = Self.endOfHead(bytes)
            }
            guard let end else { return nil }
            let lines = String(decoding: bytes[..<end], as: UTF8.self).components(separatedBy: "\r\n")
            let parts = (lines.first ?? "").split(separator: " ")
            guard parts.count >= 2 else { return nil }
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            var body = Array(bytes[(end + 4)...])
            let length = Int(headers["content-length"] ?? "") ?? 0
            while body.count < length {
                guard let more = receive() else { return nil }
                body.append(contentsOf: more)
            }
            return Request(method: String(parts[0]), path: String(parts[1]), headers: headers, body: Data(body.prefix(length)), line: lines.first ?? "")
        }

        /// Where the empty line after the head begins.
        private static func endOfHead(_ bytes: [UInt8]) -> Int? {
            guard bytes.count >= 4 else { return nil }
            for index in 0...(bytes.count - 4) where bytes[index] == 13 && bytes[index + 1] == 10 && bytes[index + 2] == 13 && bytes[index + 3] == 10 { return index }
            return nil
        }

        private func receive() -> [UInt8]? {
            var buffer = [UInt8](repeating: 0, count: 16_384)
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                #if os(Windows)
                return Int(recv(handle, raw.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(raw.count), 0))
                #else
                return recv(handle, raw.baseAddress, raw.count, 0)
                #endif
            }
            return count > 0 ? Array(buffer.prefix(count)) : nil
        }

        /// Sends all of it; false when the other side is gone.
        @discardableResult public func send(_ data: Data) -> Bool {
            var sent = 0
            let bytes = [UInt8](data)
            while sent < bytes.count {
                let count = bytes.withUnsafeBytes { raw -> Int in
                    #if os(Windows)
                    return Int(WinSDK.send(handle, raw.baseAddress?.advanced(by: sent).assumingMemoryBound(to: CChar.self), Int32(raw.count - sent), 0))
                    #elseif canImport(Darwin)
                    return Darwin.send(handle, raw.baseAddress?.advanced(by: sent), raw.count - sent, 0)
                    #else
                    return Glibc.send(handle, raw.baseAddress?.advanced(by: sent), raw.count - sent, Int32(MSG_NOSIGNAL))
                    #endif
                }
                if count <= 0 { return false }
                sent += count
            }
            return true
        }
        @discardableResult public func send(_ text: String) -> Bool { send(Data(text.utf8)) }

        /// A whole answer with its length, after which the connection is closed.
        public func reply(_ status: Int, _ reason: String = "OK", type: String = "application/json", headers: [String] = [], body: Data, headOnly: Bool = false) {
            let head = (["HTTP/1.1 \(status) \(reason)", "Content-Type: \(type)", "Content-Length: \(body.count)", "Connection: close"] + headers).joined(separator: "\r\n") + "\r\n\r\n"
            send(headOnly ? Data(head.utf8) : Data(head.utf8) + body)
        }

        func shut() {
            #if os(Windows)
            // (1: SD_SEND. What was sent goes out before the socket is closed.)
            shutdown(handle, 1)
            closesocket(handle)
            #else
            shutdown(handle, Int32(SHUT_WR))
            close(handle)
            #endif
        }
    }

    private let listener: Handle
    public let port: Int
    private let lock = NSLock()
    private var stopped = false

    /// Listens on 127.0.0.1, on `port` or, with 0, on one the system picks.
    public init(port wanted: Int = 0) throws {
        #if os(Windows)
        // (0x0202: Winsock 2.2. All bits set: INVALID_SOCKET.)
        var winsock = WSADATA()
        guard WSAStartup(0x0202, &winsock) == 0 else { throw Problem(description: "no Winsock") }
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        guard handle != ~SOCKET(0) else { throw Problem(description: "no socket") }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        #else
        #if canImport(Darwin)
        let handle = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let handle = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard handle >= 0 else { throw Problem(description: "no socket") }
        var yes: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_port = UInt16(wanted).bigEndian
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(handle, $0, length) == 0 && listen(handle, 64) == 0 && getsockname(handle, $0, &length) == 0 }
        }
        guard bound else {
            #if os(Windows)
            closesocket(handle)
            #else
            close(handle)
            #endif
            throw Problem(description: "could not listen on 127.0.0.1:\(wanted)")
        }
        listener = handle
        port = Int(UInt16(bigEndian: address.sin_port))
    }

    /// Takes connections until `stop`, each on a thread of its own; this call returns when the server is stopped.
    /// A connection that says nothing is given up after `patience` seconds.
    public func serve(patience: Int = 20, _ answer: @escaping @Sendable (Connection) -> Void) {
        while true {
            let client = accept(listener, nil, nil)
            #if os(Windows)
            let failed = client == ~SOCKET(0)
            #else
            let failed = client < 0
            #endif
            if failed {
                if lock.withLock({ stopped }) { return }
                Thread.sleep(forTimeInterval: 0.001)
                continue
            }
            #if os(Windows)
            // (On Windows the time is a number of milliseconds.)
            var timeout = DWORD(patience * 1000)
            withUnsafeBytes(of: &timeout) { raw in
                _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, raw.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(raw.count))
                _ = setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, raw.baseAddress?.assumingMemoryBound(to: CChar.self), Int32(raw.count))
            }
            #else
            var timeout = timeval(tv_sec: patience, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            #if canImport(Darwin)
            // (A client that hung up must not end the process: on Linux `send` is told so each time.)
            var noSignal: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
            #endif
            #endif
            let connection = Connection(client)
            Thread.detachNewThread {
                answer(connection)
                connection.shut()
            }
        }
    }

    /// The same on a thread of its own: returns at once.
    public func start(patience: Int = 20, _ answer: @escaping @Sendable (Connection) -> Void) {
        Thread.detachNewThread { [self] in serve(patience: patience, answer) }
    }

    public func stop() {
        lock.withLock { stopped = true }
        #if os(Windows)
        closesocket(listener)
        #else
        close(listener)
        #endif
    }
}
