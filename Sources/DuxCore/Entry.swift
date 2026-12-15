// The C interface of the core (DuxCore.dll), as the window (Windows/DUX, WinUI 3) calls it. All of it on the
// window's thread, which is the process's main thread and so the main actor's.
//
//   dux_start(argumentsJSON, callback)   begins: argumentsJSON is an array of the program's arguments (files to open);
//                                        callback gets events as JSON, on the same thread. 0: started; 1: not, and
//                                        dux_last_error says why
//   dux_call(commandJSON)                a command; the answer is JSON, to be given back with dux_free
//   dux_pump()                           lets what waits for the main actor run; the window calls it on a timer
#if os(Windows)
import Foundation
import WinSDK

/// libdispatch's own way of running what waits on the main queue (Foundation's run loop calls the same).
@_silgen_name("_dispatch_main_queue_callback_4CF")
private func dispatchMainQueueCallback(_ message: UnsafeMutableRawPointer?)

nonisolated(unsafe) private var lastError = ""

@_cdecl("dux_free")
public func dux_free(_ pointer: UnsafeMutablePointer<CChar>?) { free(pointer) }

@_cdecl("dux_last_error")
public func dux_last_error() -> UnsafeMutablePointer<CChar>? { _strdup(lastError) }

@_cdecl("dux_start")
public func dux_start(_ arguments: UnsafePointer<CChar>?, _ callback: DuxEventCallback?) -> Int32 {
    MainActor.assumeIsolated {
        // (What the runtime says when it stops goes beside the log: a program of the desktop has no console.)
        if let log = ProcessInfo.processInfo.environment["DUX_LOG"], !log.isEmpty { _ = freopen(log + ".err", "w", stderr) }
        let list = arguments.flatMap { try? JSONSerialization.jsonObject(with: Data(String(cString: $0).utf8)) } as? [String] ?? []
        do {
            Core.shared = try Core(arguments: list, callback: callback)
            return 0
        } catch {
            lastError = "DuckDB could not be started: \(error)"
            return 1
        }
    }
}

@_cdecl("dux_call")
public func dux_call(_ command: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    MainActor.assumeIsolated {
        guard let command, let core = Core.shared,
              let object = try? JSONSerialization.jsonObject(with: Data(String(cString: command).utf8)) as? [String: Any] else { return _strdup("{}") }
        let answer = core.call(object)
        guard let data = try? JSONSerialization.data(withJSONObject: answer), let text = String(data: data, encoding: .utf8) else { return _strdup("{}") }
        return _strdup(text)
    }
}

@_cdecl("dux_pump")
public func dux_pump() {
    MainActor.assumeIsolated {
        dispatchMainQueueCallback(nil)
        Core.shared?.flush()
    }
}
#endif
