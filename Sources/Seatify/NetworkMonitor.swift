import Foundation
import Network

protocol NetworkMonitor: Sendable {
    func start(onAvailable: @escaping @Sendable () -> Void)
    func cancel()
}

final class SystemNetworkMonitor: NetworkMonitor, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "dev.seatify.network-monitor")
    private var monitor: NWPathMonitor?
    private var wasSatisfied: Bool?

    // A cancelled NWPathMonitor cannot start again, so each start creates a new monitor.
    func start(onAvailable: @escaping @Sendable () -> Void) {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else {
                return
            }
            let isSatisfied = path.status == .satisfied
            // The first update reports the current path. Only a change to a satisfied path means
            // that the network came back.
            if isSatisfied, wasSatisfied == false {
                onAvailable()
            }
            wasSatisfied = isSatisfied
        }
        lock.lock()
        self.monitor?.cancel()
        self.monitor = monitor
        lock.unlock()
        queue.async {
            self.wasSatisfied = nil
        }
        monitor.start(queue: queue)
    }

    func cancel() {
        lock.lock()
        monitor?.cancel()
        monitor = nil
        lock.unlock()
    }
}
