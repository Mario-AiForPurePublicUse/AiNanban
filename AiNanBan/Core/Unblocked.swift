import Foundation

/// Runs a call that may block for a long time (a system service that is slow or stuck) without
/// ever blocking the caller.
///
/// The work goes to a background queue. If it has not finished after `timeout` the caller gets
/// `nil` and carries on; the abandoned call finishes or hangs on its own thread and its result
/// is dropped. This exists because some system calls (for example the list of speech voices)
/// wait on an XPC service synchronously. Made on the main thread, a stuck service freezes the
/// whole app with no crash and no CPU use.
enum Unblocked {
    static func run<T: Sendable>(
        timeout: TimeInterval,
        _ work: @escaping @Sendable () -> T
    ) async -> T? {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            let once = Once(continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                once.resume(work())
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout) {
                once.resume(nil)
            }
        }
    }

    /// Resumes its continuation exactly once, whichever caller gets there first.
    private final class Once<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T?, Never>?

        init(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: T?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
}
