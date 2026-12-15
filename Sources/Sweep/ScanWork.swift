import Foundation

/// Carries cancellation into detached scans and their parallel filesystem workers.
enum ScanWork {
    /// Keep only the newest pending value. If a burst ends with a new phase,
    /// the consumer still displays it even when the worker goes silent.
    final class ProgressFeed<Value: Sendable>: Sendable {
        private let stream: AsyncStream<Value>
        private let continuation: AsyncStream<Value>.Continuation

        init() {
            (stream, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        }

        func send(_ value: Value) { continuation.yield(value) }
        func finish() { continuation.finish() }

        @MainActor
        func observe(_ display: @escaping @MainActor (Value) -> Void) -> Task<Void, Never> {
            Task {
                for await value in stream {
                    guard !Task.isCancelled else { return }
                    display(value)
                    do { try await Task.sleep(for: .milliseconds(67)) } catch { return }
                }
            }
        }
    }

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
        // A detached worker may start before the cancellation handler is installed.
        if Task.isCancelled { token.cancel() }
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
