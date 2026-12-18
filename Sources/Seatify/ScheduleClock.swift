import Foundation

protocol ScheduleClock: Sendable {
    var now: Date { get }
    var uptime: TimeInterval { get }
    func sleep(for seconds: TimeInterval) async throws
}

struct SystemScheduleClock: ScheduleClock {
    var now: Date {
        Date()
    }

    // CLOCK_MONOTONIC keeps counting while the device sleeps, and a change of the clock of the
    // device does not move it.
    var uptime: TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
    }

    func sleep(for seconds: TimeInterval) async throws {
        try await Task.sleep(nanoseconds: UInt64(max(seconds, 0) * 1_000_000_000))
    }
}
