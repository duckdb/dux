// Room for DuckDB's own recursion. Binding and planning a statement go as deep as the statement is
// wide in places (some hundred frames for some hundred DISTINCT aggregates), and the threads of a
// queue have half a megabyte of stack: a statement that the command line client takes ended the
// process here. What hands a statement to DuckDB does it on a thread with a stack of its own size.
//
// Windows: Foundation's thread there is made with the stack every thread of the program has, whatever size it
// is asked for; the thread is made with the system's own call, which takes the size.
import Foundation
#if os(Windows)
import WinSDK
#endif

enum DeepStack {
    /// The stack of the thread `run` works on. (Address space; only what is used becomes memory.)
    static let size = 32 << 20

    /// What the thread is given, and what it gives back. (The work is let go of before the caller goes on.)
    private final class Hand<T>: @unchecked Sendable {
        var work: (() throws -> T)?
        var result: Result<T, Error>?
    }

    /// Runs `body` to its end on a thread with a deep stack, while the calling thread waits.
    static func run<T>(_ body: () throws -> T) throws -> T {
        if isDeep { return try body() }
        let hand = Hand<T>()
        let done = DispatchSemaphore(value: 0)
        withoutActuallyEscaping(body) { body in
            hand.work = body
            start {
                if let work = hand.work { hand.result = Result { try work() } }
                hand.work = nil
                done.signal()
            }
            done.wait()
        }
        guard let result = hand.result else { throw EngineError.closed }
        return try result.get()
    }

    #if canImport(Darwin)
    /// Whether the calling thread has such a stack already.
    private static var isDeep: Bool { pthread_get_stacksize_np(pthread_self()) >= size }
    #else
    /// Whether the calling thread is one that `run` made. (Asked of the thread itself where the system says how
    /// large a stack is, on a Mac; elsewhere the threads that were made here are known by a mark.)
    private static var isDeep: Bool { deepThreads.withLock { $0.contains(currentThread) } }
    private static let deepThreads = Marks()
    private final class Marks: @unchecked Sendable {
        private let lock = NSLock()
        private var threads: Set<UInt64> = []
        func withLock<R>(_ body: (inout Set<UInt64>) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&threads) }
    }
    private static var currentThread: UInt64 {
        #if os(Windows)
        return UInt64(GetCurrentThreadId())
        #else
        return UInt64(UInt(bitPattern: Unmanaged.passUnretained(Thread.current).toOpaque()))
        #endif
    }
    #endif

    /// A thread with the deep stack, which runs `work` and ends. (When none can be made, the calling thread does the work.)
    private static func start(_ work: @escaping @Sendable () -> Void) {
        #if canImport(Darwin)
        let marked = work
        #else
        let marked: @Sendable () -> Void = {
            let thread = currentThread
            deepThreads.withLock { _ = $0.insert(thread) }
            work()
            deepThreads.withLock { _ = $0.remove(thread) }
        }
        #endif
        #if os(Windows)
        final class Start { let work: @Sendable () -> Void; init(_ work: @escaping @Sendable () -> Void) { self.work = work } }
        let start = Unmanaged.passRetained(Start(marked))
        // (0x10000: STACK_SIZE_PARAM_IS_A_RESERVATION, the size is address space and not memory.)
        let thread = CreateThread(nil, SIZE_T(size), { parameter in
            if let parameter { Unmanaged<Start>.fromOpaque(parameter).takeRetainedValue().work() }
            return 0
        }, start.toOpaque(), DWORD(0x10000), nil)
        if let thread { CloseHandle(thread) } else { start.release(); work() }
        #else
        let thread = Thread(block: marked)
        thread.stackSize = size
        thread.qualityOfService = .userInitiated
        thread.name = "org.duckdb.DuckDB.engine.deep"
        thread.start()
        #endif
    }
}
