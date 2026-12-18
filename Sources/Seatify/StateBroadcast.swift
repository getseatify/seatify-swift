import Foundation

// The deinit of a main actor class cannot reach its isolated properties. The manager keeps the
// continuations of its state streams here, so the streams end together with the manager.
final class StateBroadcast<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Value>.Continuation] = [:]

    func stream(startingWith value: Value) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.locked { self?.continuations[id] = nil }
        }
        continuation.yield(value)
        locked { continuations[id] = continuation }
        return stream
    }

    func send(_ value: Value) {
        for continuation in locked({ Array(continuations.values) }) {
            continuation.yield(value)
        }
    }

    deinit {
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    private func locked<Result>(_ body: () -> Result) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
