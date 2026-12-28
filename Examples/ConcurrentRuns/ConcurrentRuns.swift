import Foundation
import Seatify

@main
struct ConcurrentRuns {
    static func main() async {
        do {
            try await run()
        } catch {
            print("The program failed:", error.localizedDescription)
        }
    }

    static func run() async throws {
        guard CommandLine.arguments.count == 2 else {
            print("Pass the license key.")
            return
        }
        let licenseKey = CommandLine.arguments[1]

        let client = try LicenseClient(
            publishableKey: "<publishable key>",
            signingKeyID: "<key id>",
            signingKeys: ["<key id>": "<public key in Base64>"]
        )

        let check = try await client.claim(licenseKey: licenseKey)
        guard check.valid else {
            print("The license was refused:", check.reason?.rawValue ?? "unknown")
            return
        }

        if check.processHeartbeat?.tracked == true {
            guard try await spawn(licenseKey, client: client) else {
                return
            }
        }

        print("The application runs. Press Return to close it.")
        let heartbeats = Task {
            await sendHeartbeats(licenseKey, every: check.heartbeat?.intervalSeconds, client: client)
        }
        let processHeartbeats = Task {
            await sendProcessHeartbeats(licenseKey, every: check.processHeartbeat?.intervalSeconds, client: client)
        }
        await waitForReturn()
        heartbeats.cancel()
        processHeartbeats.cancel()

        if check.processHeartbeat?.tracked == true {
            let exit = try await client.exitProcess(licenseKey: licenseKey)
            print(exit.exited ? "The slot is free for another copy." : "The process had already ended.")
        }
    }

    static func spawn(_ licenseKey: String, client: LicenseClient) async throws -> Bool {
        let check = try await client.spawnProcess(licenseKey: licenseKey)
        if check.reason == .processLimitReached {
            print("Close another copy of the application first.")
        } else if !check.valid {
            print("The license cannot be used:", check.reason?.rawValue ?? "unknown")
        }
        return check.valid
    }

    // The interval is nil when the policy does not require heartbeats.
    static func sendHeartbeats(_ licenseKey: String, every interval: Int?, client: LicenseClient) async {
        guard let interval else { return }

        while (try? await Task.sleep(for: .seconds(interval))) != nil {
            do {
                let check = try await client.heartbeat(licenseKey: licenseKey)
                if check.reason == .notClaimed {
                    // The lease of the device ended, such as while the device was asleep.
                    _ = try await client.claim(licenseKey: licenseKey)
                }
            } catch {
                print("The heartbeat failed:", error.localizedDescription)
            }
        }
    }

    // The interval is nil when the policy does not count concurrent runs.
    static func sendProcessHeartbeats(_ licenseKey: String, every interval: Int?, client: LicenseClient) async {
        guard let interval else { return }

        while (try? await Task.sleep(for: .seconds(interval))) != nil {
            do {
                let check = try await client.processHeartbeat(licenseKey: licenseKey)
                if check.reason == .processNotSpawned {
                    _ = try await spawn(licenseKey, client: client)
                }
            } catch {
                print("The process heartbeat failed:", error.localizedDescription)
            }
        }
    }

    static func waitForReturn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                _ = readLine()
                continuation.resume()
            }
        }
    }
}
