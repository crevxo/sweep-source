import Foundation

/// Carries cancellation into detached scans and their parallel filesystem workers.
enum ScanWork {
    final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.withLock { cancelled } }
        func cancel() { lock.withLock { cancelled = true } }
    }

    @TaskLocal static var cancellation: Cancellation?
    static var isCancelled: Bool { Task.isCancelled || cancellation?.isCancelled == true }

    static func run<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        let token = Cancellation()
        let worker = Task.detached(priority: .userInitiated) {
            $cancellation.withValue(token) { body() }
        }
        return await withTaskCancellationHandler {
            if Task.isCancelled { token.cancel() }
            return await worker.value
        } onCancel: {
            token.cancel()
            worker.cancel()
        }
    }
}
