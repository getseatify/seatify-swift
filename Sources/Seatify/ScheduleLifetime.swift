import Foundation

// The deinit of a main actor class cannot reach its isolated properties. The manager keeps its
// schedule task, its network monitor and its observers here, so they end together with the
// manager.
final class ScheduleLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var loop: Task<Void, Never>?
    private var networkMonitor: (any NetworkMonitor)?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

    var isObserving: Bool {
        locked { !observers.isEmpty }
    }

    func replaceLoop(with task: Task<Void, Never>) {
        locked {
            loop?.cancel()
            loop = task
        }
    }

    func cancelLoop() {
        locked {
            loop?.cancel()
            loop = nil
            networkMonitor?.cancel()
            networkMonitor = nil
        }
    }

    func monitorNetwork(with monitor: any NetworkMonitor, onAvailable: @escaping @Sendable () -> Void) {
        let isMonitoring = locked {
            guard networkMonitor == nil else {
                return true
            }
            networkMonitor = monitor
            return false
        }
        if !isMonitoring {
            monitor.start(onAvailable: onAvailable)
        }
    }

    func observe(_ center: NotificationCenter, _ name: Notification.Name, using block: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated(block)
        }
        locked {
            observers.append((center, token))
        }
    }

    deinit {
        loop?.cancel()
        networkMonitor?.cancel()
        for observer in observers {
            observer.center.removeObserver(observer.token)
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
