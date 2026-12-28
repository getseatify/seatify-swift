import Foundation
import Observation
import Security
#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Keeps the license of the application on this device.
///
/// The manager stores the license key, the user and the license file in one Keychain item. It
/// confirms the license with the License API. When the License API cannot be reached, it checks
/// the stored license file instead.
///
/// ```swift
/// let manager = try LicenseManager(
///     productID: "<product id>",
///     publishableKey: "sfy_pk_...",
///     signingKeyID: "<key id>",
///     signingKeys: ["<key id>": "<public key in Base64>"],
///     licenseFileAlgorithm: .encrypted
/// )
/// await manager.start()
///
/// if case .licensed(let license) = manager.state {
///     print(license.entitlements)
/// }
/// ```
///
/// The manager keeps the license valid while the application runs. It validates the license at
/// each start and again after `refreshInterval`. It also validates the license when the license
/// reaches its expiry date and when its grace period ends. Without a network, it checks the stored
/// license file at these times instead. A validation checks out a new license file only when the
/// stored file is old or no longer shows the license. When the policy requires
/// heartbeats, the manager sends them. When the policy counts concurrent runs, the manager spawns
/// the process of this copy of the application and sends process heartbeats. A device lease that
/// ended is claimed again.
///
/// The manager uses its own time for every decision. This time continues from the latest time
/// that the manager has seen, so a clock that is set back does not make an old license file valid
/// again.
///
/// The manager also runs the work that is due when the application becomes active and, on macOS,
/// after the Mac wakes. When the network comes back, the manager immediately sends a request again
/// that failed on the network. When the application quits on macOS, the manager reports the exit
/// of the process. Under a policy with heartbeats, it releases the device slot instead and keeps
/// the license key, so the next start claims the license again. An application that allows sudden
/// termination gets no notice of the quit. Its slots are then free when their leases end.
///
/// The manager runs one call at a time. A call that starts while another call runs waits until
/// that call has finished.
@available(macOS 14, iOS 17, *)
@MainActor
@Observable
public final class LicenseManager {
    /// The state of the stored license. Only ``licensed(_:)`` and ``trial(_:)`` grant access.
    ///
    /// A later version of the SDK can add a state. Add `@unknown default` to a `switch` that lists
    /// every state:
    ///
    /// ```swift
    /// switch manager.state {
    /// case .licensed, .trial:
    ///     showMainWindow()
    /// case .loading, .unlicensed, .trialEnded, .refused, .unverified, .storageUnavailable:
    ///     showLicenseWindow()
    /// @unknown default:
    ///     showLicenseWindow()
    /// }
    /// ```
    public enum State: Sendable, Equatable {
        /// ``LicenseManager/start()`` has not finished yet.
        case loading

        /// No license is stored. Ask the user for a license key, and call
        /// ``LicenseManager/activate(licenseKey:user:)``. To start a trial, call
        /// ``LicenseManager/startTrial(user:)``. When the application stored a license before
        /// it used the manager, call
        /// ``LicenseManager/importLicense(licenseKey:user:licenseFile:latestSeenAt:)``.
        case unlicensed

        /// The License API or a valid license file confirmed the license. The license is not a
        /// trial license.
        case licensed(License)

        /// The License API or a valid license file confirmed a trial that still runs. The trial
        /// grants access, as ``licensed(_:)`` does.
        ///
        /// ``License/expiresAt`` is the end of the trial. Show the user the days that are left and
        /// a way to buy. When the trial ends, the state becomes ``trialEnded(_:)`` without a
        /// request.
        case trial(License)

        /// The trial has ended. It does not grant access. The license key stays stored.
        ///
        /// Ask the user to buy a license, and call ``LicenseManager/activate(licenseKey:user:)``
        /// with the paid license key. The manager validates the trial license on its schedule, so a
        /// trial that the vendor extends becomes ``trial(_:)`` again.
        case trialEnded(License)

        /// The License API refused the stored license, or the stored license file shows that the
        /// license has expired. The license key stays stored. An ended trial is
        /// ``trialEnded(_:)`` and not this state.
        ///
        /// The license is the license as Seatify showed it with the refusal, such as an expired
        /// license with its expiry date. It is `nil` when the refusal has no license, such as
        /// ``LicenseReason/licenseNotFound``.
        ///
        /// Show the user a message for the reason. The user can activate another key or release the
        /// license. The manager stores the refusal, so a later start without a network shows the
        /// same state.
        ///
        /// ``LicenseReason/processLimitReached`` means that the device already runs as many copies
        /// of the application as the policy allows. The license file stays stored. Ask the user to
        /// close another copy. The manager spawns the process again when the application becomes
        /// active, after `retryInterval` and on ``LicenseManager/refresh()``. The manager does not
        /// store this refusal.
        case refused(LicenseReason, License?)

        /// A license is stored, but neither the License API nor a license file confirmed it.
        ///
        /// The error says why. ``SeatifyError/network(_:)`` means that the License API cannot be
        /// reached and that no license file is stored. ``SeatifyError/licenseFileExpired(expiresAt:)``
        /// means that the stored license file has expired. ``SeatifyError/clockMovedBack(latestSeenAt:)``
        /// means that the clock of the device is wrong. Ask the user to connect to the internet,
        /// and call ``LicenseManager/refresh()``. Your application decides whether it runs in this
        /// state.
        ///
        /// Under a policy that requires heartbeats or counts concurrent runs, the state is also
        /// unverified when the License API has not confirmed the lease of this device or of this
        /// process, also with a valid license file. The error is then the error of the last
        /// request. The manager keeps sending the heartbeats, and the state becomes
        /// ``licensed(_:)`` when the License API confirms the lease.
        ///
        /// When a custom ``DeviceIdentity`` throws an error of its own type, the error is
        /// ``SeatifyError/fingerprintUnavailable(status:)`` with the status 0.
        case unverified(SeatifyError)

        /// The Keychain cannot be read or written. `status` is the status of the Keychain.
        ///
        /// The status `errSecInteractionNotAllowed` means that the device has not been unlocked
        /// since it started. Ask the user to unlock the device, and call
        /// ``LicenseManager/start()`` again.
        ///
        /// The status `errSecDecode` means that the stored license cannot be read. A new
        /// ``LicenseManager/activate(licenseKey:user:)`` replaces the stored license.
        /// ``LicenseManager/forget()`` removes it.
        case storageUnavailable(status: Int32)
    }

    /// A license that the License API or a license file confirmed.
    public struct License: Sendable, Equatable {
        /// The license key, without spaces around it and in upper case.
        public let licenseKey: String

        /// The user of the activation, or `nil` when the activation had no user.
        public let user: LicenseUser?

        /// The earlier name of ``user``.
        @available(*, deprecated, renamed: "user")
        public var customer: LicenseUser? { user }

        /// The ID of the license.
        public let id: String

        /// The name of the license, or `nil` when the license has no name.
        public let name: String?

        /// The status of the license.
        public let status: LicenseStatus

        /// `true` when the expiry date and the grace period have passed. An expired license is
        /// still licensed when the policy uses Keep access or Perpetual fallback.
        public let expired: Bool

        /// The expiry date of the license, or `nil` when the license has no expiry date.
        public let expiresAt: Date?

        /// The entitlements of the license.
        public let entitlements: [LicenseCheck.Entitlement]

        /// The limits of the license.
        public let limits: LicenseCheck.Limits

        /// The time when Seatify last confirmed the license. This is the signed date of the last
        /// validation, or the issue time of the license file when the License API could not be
        /// reached.
        public let verifiedAt: Date

        /// The time when the stored license file expires, or `nil` when no license file is stored.
        /// Until this time, the license works without the License API.
        public let licenseFileExpiresAt: Date?

        /// Creates a license for a SwiftUI preview or a test of your application.
        ///
        /// The state of the manager cannot be set from outside the manager, so a license that the
        /// application creates grants no access.
        ///
        /// ```swift
        /// #Preview {
        ///     LicenseView(state: .licensed(LicenseManager.License(licenseKey: "DEMO-KEY", id: "demo")))
        /// }
        /// ```
        public init(
            licenseKey: String,
            user: LicenseUser? = nil,
            id: String,
            name: String? = nil,
            status: LicenseStatus = .active,
            expired: Bool = false,
            expiresAt: Date? = nil,
            entitlements: [LicenseCheck.Entitlement] = [],
            limits: LicenseCheck.Limits = LicenseCheck.Limits(),
            verifiedAt: Date = Date(),
            licenseFileExpiresAt: Date? = nil
        ) {
            self.licenseKey = licenseKey
            self.user = user
            self.id = id
            self.name = name
            self.status = status
            self.expired = expired
            self.expiresAt = expiresAt
            self.entitlements = entitlements
            self.limits = limits
            self.verifiedAt = verifiedAt
            self.licenseFileExpiresAt = licenseFileExpiresAt
        }

        /// The earlier form of
        /// ``init(licenseKey:user:id:name:status:expired:expiresAt:entitlements:limits:verifiedAt:licenseFileExpiresAt:)``.
        @available(*, deprecated, renamed: "init(licenseKey:user:id:name:status:expired:expiresAt:entitlements:limits:verifiedAt:licenseFileExpiresAt:)")
        public init(
            licenseKey: String,
            customer: LicenseUser?,
            id: String,
            name: String? = nil,
            status: LicenseStatus = .active,
            expired: Bool = false,
            expiresAt: Date? = nil,
            entitlements: [LicenseCheck.Entitlement] = [],
            limits: LicenseCheck.Limits = LicenseCheck.Limits(),
            verifiedAt: Date = Date(),
            licenseFileExpiresAt: Date? = nil
        ) {
            self.init(
                licenseKey: licenseKey,
                user: customer,
                id: id,
                name: name,
                status: status,
                expired: expired,
                expiresAt: expiresAt,
                entitlements: entitlements,
                limits: limits,
                verifiedAt: verifiedAt,
                licenseFileExpiresAt: licenseFileExpiresAt
            )
        }
    }

    private struct Schedule {
        var refreshAt: Date?
        var heartbeatAt: Date?
        var spawnAt: Date?
        var processHeartbeatAt: Date?
        var spawned = false
        var deviceLeaseEndsAt: Date?
        var processLeaseEndsAt: Date?
        var waitsForLease = false
        // Each time is the time of the next try after a failure on the network. The time moves to
        // the moment when the network comes back, unless other work has set the time since.
        var networkRetries: [WritableKeyPath<Schedule, Date?>: Date] = [:]
    }

    private struct PendingTrialStart {
        var user: LicenseUser?
        var retryAt: Date
        // After the status 429, the License API refuses each request until Retry-After has passed.
        var mayRetrySooner: Bool
    }

    private enum FileOutcome {
        case none
        case checked(License, LicenseFileCheck)
        case failed(SeatifyError)
    }

    // The clock of the device can change while the schedule sleeps. The schedule reads the clock
    // again at least once an hour.
    private static let longestSleep: TimeInterval = 3_600
    // Work that is due within this time runs together with the work that is due now.
    private static let shortestSleep: TimeInterval = 1
    // The status 429 has no signature. A wrong Retry-After must not stop the validations for good.
    private static let longestRetryAfter: TimeInterval = 86_400
    // The application ends when the notification of the quit returns. The exit or the release gets
    // this many seconds to finish.
    private static let quitTimeout: TimeInterval = 2

    // A start without a valid license file waits for the License API. A network that does not
    // answer must not keep the state at loading for the default 60 seconds of URLSession.
    private static let requestTimeout: TimeInterval = 15

    /// The state of the stored license. The state is ``State/loading`` until ``start()`` has
    /// finished.
    public private(set) var state: State = .loading {
        didSet {
            if state != oldValue {
                updates.send(state)
            }
            showStoredLicense()
        }
    }

    /// The states of the manager as a stream, for an application that does not use SwiftUI.
    ///
    /// Each access returns a new stream. The stream starts with the current state, and then it
    /// gives each new state. The stream ends when the manager is released.
    ///
    /// ```swift
    /// for await state in manager.stateUpdates {
    ///     updateWindow(for: state)
    /// }
    /// ```
    public var stateUpdates: AsyncStream<State> {
        updates.stream(startingWith: state)
    }

    /// The license key of the stored license, or `nil` when no license is stored.
    ///
    /// The key is known in every state that has a stored license, also in ``State/refused(_:_:)``,
    /// ``State/unverified(_:)`` and ``State/trialEnded(_:)``. Seatify has not necessarily confirmed
    /// the key. The key is `nil` until ``start()`` has loaded the stored license, and in
    /// ``State/storageUnavailable(status:)``.
    ///
    /// After ``LicenseReason/notClaimed``, this device was released, for example from the
    /// dashboard. Activate the device again with the stored license:
    ///
    /// ```swift
    /// if case .refused(.notClaimed, _) = manager.state, let licenseKey = manager.storedLicenseKey {
    ///     try await manager.activate(licenseKey: licenseKey, user: manager.storedUser)
    /// }
    /// ```
    public private(set) var storedLicenseKey: String?

    /// The user of the stored license, or `nil` when no license is stored or the stored license
    /// has no user. The user is known in the same states as ``storedLicenseKey``.
    public private(set) var storedUser: LicenseUser?

    /// The earlier name of ``storedUser``.
    @available(*, deprecated, renamed: "storedUser")
    public var storedCustomer: LicenseUser? { storedUser }

    /// The error of the latest validation or license file check-out that failed, or `nil` when the
    /// latest one succeeded.
    ///
    /// While a valid license file is stored, a validation that fails does not change the state. The
    /// state stays ``State/licensed(_:)`` or ``State/trial(_:)`` until the file expires. Warn the
    /// user when this property is not `nil` and ``License/licenseFileExpiresAt`` is near:
    ///
    /// ```swift
    /// if manager.lastError != nil, case .licensed(let license) = manager.state,
    ///    let expiry = license.licenseFileExpiresAt, expiry.timeIntervalSinceNow < 3 * 86_400 {
    ///     showWarning(connectBefore: expiry)
    /// }
    /// ```
    ///
    /// A signed answer of the License API clears the error, also a refusal. The errors of the
    /// heartbeats and of the process requests are not in this property. The state shows them
    /// through ``State/unverified(_:)`` when a lease ends. ``activate(licenseKey:user:)``,
    /// ``startTrial(user:)`` and
    /// ``importLicense(licenseKey:user:licenseFile:latestSeenAt:)`` throw their errors and do
    /// not set the property. Each of them clears it when it succeeds, and so do ``release()`` and
    /// ``forget()``.
    public private(set) var lastError: SeatifyError?

    /// `true` while the manager sends a trial start again that failed because the License API could
    /// not be reached.
    ///
    /// The state stays ``State/unlicensed`` while the start is pending. Show the user that the trial
    /// starts when the device is online. The property becomes `false` when the trial has started,
    /// and also when Seatify refused the trial. Call ``startTrial(user:)`` again to get the
    /// error of a refusal. See ``startTrial(user:)`` for the rules of the retry.
    public private(set) var isTrialStartPending = false

    let client: LicenseClient
    private let signingKeys: [String: String]
    private let licenseFileAlgorithm: LicenseFileAlgorithm?
    private let store: LicenseStore
    private let refreshInterval: TimeInterval
    private let retryInterval: TimeInterval
    private let clock: any ScheduleClock
    private let networkMonitor: (any NetworkMonitor)?
    private let lifetime = ScheduleLifetime()
    private let updates = StateBroadcast<State>()
    @ObservationIgnored private var timeAnchor: (date: Date, uptime: TimeInterval)
    @ObservationIgnored private var lastNetworkError: SeatifyError?
    @ObservationIgnored private var stored: StoredLicense? {
        didSet {
            showStoredLicense()
        }
    }
    @ObservationIgnored private var pendingTrialStart: PendingTrialStart? {
        didSet {
            if isTrialStartPending != (pendingTrialStart != nil) {
                isTrialStartPending = pendingTrialStart != nil
            }
        }
    }
    @ObservationIgnored private var lastCall: Task<Void, Never>?
    @ObservationIgnored private var schedule = Schedule()
    @ObservationIgnored private var confirmedLicense: License?
    @ObservationIgnored private var isStopped = false

    /// Creates a manager that sends the ``DeviceDetails/platform`` and the
    /// ``DeviceDetails/application`` details. Call ``start()`` next.
    ///
    /// - Parameters:
    ///   - productID: The ID of the product. The manager stores the license of each product in its
    ///     own Keychain item.
    ///   - publishableKey: The publishable key of the product.
    ///   - signingKeyID: The key ID that the manager sends in `Seatify-Signing-Key`. Seatify signs
    ///     the answers and the license files with this key. Use the ID of the newest key in
    ///     `signingKeys`.
    ///   - signingKeys: The embedded public keys. Each key ID maps to an Ed25519 public key in
    ///     Base64. Keep an old key in the map after a rotation.
    ///   - licenseFileAlgorithm: The algorithm of the license files of the policy. Pass `nil` when
    ///     the policy does not allow offline validation. The manager then checks out no license
    ///     file.
    ///   - refreshInterval: The number of seconds after which the manager validates the license
    ///     again. The default is seven days. The manager also validates the license when a quarter
    ///     of the lifetime of the stored license file is left, at the expiry date of the license and
    ///     at the end of its grace period. Without a license file, the manager does not know the
    ///     length of the grace period, so it validates the license after each `retryInterval` of
    ///     the grace period. A validation checks out a new license file when the stored file is
    ///     older than `refreshInterval`, when a quarter of its lifetime is left, or when the license
    ///     has changed since the check-out.
    ///   - retryInterval: The number of seconds that the manager waits after a validation that
    ///     failed, and after the refusal ``LicenseReason/processLimitReached``. The manager also
    ///     checks out a license file again after this time when a check-out failed and no license
    ///     file is stored. The default is one hour. After ``SeatifyError/rateLimited(retryAfter:)``,
    ///     the manager waits at least `retryAfter` seconds before the next request, but it follows
    ///     a `retryAfter` for at most 24 hours. When the network comes back, the manager
    ///     immediately sends a request again that failed on the network.
    ///   - baseURL: The address of the License API.
    ///   - deviceIdentity: The source of the device that the manager sends. The default is
    ///     ``SystemDeviceIdentity``.
    ///   - keychainAccessGroup: The Keychain access group of the stored license, or `nil` for the
    ///     default access group of the application.
    ///   - session: The session that sends the requests. Pass `nil` to use a session whose requests
    ///     stop waiting after 15 seconds.
    /// - Throws: ``SeatifyError/invalidSigningKey(id:)`` when a key is not a Base64 Ed25519 public
    ///   key, or when `signingKeys` has no key with the ID `signingKeyID`.
    public convenience init(
        productID: String,
        publishableKey: String,
        signingKeyID: String,
        signingKeys: [String: String],
        licenseFileAlgorithm: LicenseFileAlgorithm?,
        refreshInterval: TimeInterval = 7 * 86_400,
        retryInterval: TimeInterval = 3_600,
        baseURL: URL = URL(string: "https://license.seatify.dev")!,
        deviceIdentity: any DeviceIdentity = SystemDeviceIdentity(),
        keychainAccessGroup: String? = nil,
        session: URLSession? = nil
    ) throws {
        try self.init(
            productID: productID,
            publishableKey: publishableKey,
            signingKeyID: signingKeyID,
            signingKeys: signingKeys,
            licenseFileAlgorithm: licenseFileAlgorithm,
            refreshInterval: refreshInterval,
            retryInterval: retryInterval,
            baseURL: baseURL,
            deviceIdentity: deviceIdentity,
            deviceDetails: [.platform, .application],
            keychainAccessGroup: keychainAccessGroup,
            session: session
        )
    }

    /// Creates a manager that sends the given device details. Call ``start()`` next.
    ///
    /// - Parameters:
    ///   - productID: The ID of the product. The manager stores the license of each product in its
    ///     own Keychain item.
    ///   - publishableKey: The publishable key of the product.
    ///   - signingKeyID: The key ID that the manager sends in `Seatify-Signing-Key`. Seatify signs
    ///     the answers and the license files with this key. Use the ID of the newest key in
    ///     `signingKeys`.
    ///   - signingKeys: The embedded public keys. Each key ID maps to an Ed25519 public key in
    ///     Base64. Keep an old key in the map after a rotation.
    ///   - licenseFileAlgorithm: The algorithm of the license files of the policy. Pass `nil` when
    ///     the policy does not allow offline validation. The manager then checks out no license
    ///     file.
    ///   - refreshInterval: The number of seconds after which the manager validates the license
    ///     again. The default is seven days. The manager also validates the license when a quarter
    ///     of the lifetime of the stored license file is left, at the expiry date of the license and
    ///     at the end of its grace period. Without a license file, the manager does not know the
    ///     length of the grace period, so it validates the license after each `retryInterval` of
    ///     the grace period. A validation checks out a new license file when the stored file is
    ///     older than `refreshInterval`, when a quarter of its lifetime is left, or when the license
    ///     has changed since the check-out.
    ///   - retryInterval: The number of seconds that the manager waits after a validation that
    ///     failed, and after the refusal ``LicenseReason/processLimitReached``. The manager also
    ///     checks out a license file again after this time when a check-out failed and no license
    ///     file is stored. The default is one hour. After ``SeatifyError/rateLimited(retryAfter:)``,
    ///     the manager waits at least `retryAfter` seconds before the next request, but it follows
    ///     a `retryAfter` for at most 24 hours. When the network comes back, the manager
    ///     immediately sends a request again that failed on the network.
    ///   - baseURL: The address of the License API.
    ///   - deviceIdentity: The source of the device that the manager sends. The default is
    ///     ``SystemDeviceIdentity``.
    ///   - deviceDetails: The details that the manager sends about the device and the application.
    ///     Pass an empty set to send no details.
    ///   - keychainAccessGroup: The Keychain access group of the stored license, or `nil` for the
    ///     default access group of the application.
    ///   - session: The session that sends the requests. Pass `nil` to use a session whose requests
    ///     stop waiting after 15 seconds.
    /// - Throws: ``SeatifyError/invalidSigningKey(id:)`` when a key is not a Base64 Ed25519 public
    ///   key, or when `signingKeys` has no key with the ID `signingKeyID`.
    public convenience init(
        productID: String,
        publishableKey: String,
        signingKeyID: String,
        signingKeys: [String: String],
        licenseFileAlgorithm: LicenseFileAlgorithm?,
        refreshInterval: TimeInterval = 7 * 86_400,
        retryInterval: TimeInterval = 3_600,
        baseURL: URL = URL(string: "https://license.seatify.dev")!,
        deviceIdentity: any DeviceIdentity = SystemDeviceIdentity(),
        deviceDetails: DeviceDetails,
        keychainAccessGroup: String? = nil,
        session: URLSession? = nil
    ) throws {
        let client = try LicenseClient(
            publishableKey: publishableKey,
            signingKeyID: signingKeyID,
            signingKeys: signingKeys,
            baseURL: baseURL,
            deviceIdentity: deviceIdentity,
            deviceDetails: deviceDetails,
            session: session ?? Self.makeSession()
        )
        self.init(
            client: client,
            signingKeys: signingKeys,
            licenseFileAlgorithm: licenseFileAlgorithm,
            refreshInterval: refreshInterval,
            retryInterval: retryInterval,
            store: LicenseStore(productID: productID, accessGroup: keychainAccessGroup),
            clock: SystemScheduleClock(),
            networkMonitor: SystemNetworkMonitor()
        )
    }

    init(
        client: LicenseClient,
        signingKeys: [String: String],
        licenseFileAlgorithm: LicenseFileAlgorithm?,
        refreshInterval: TimeInterval = 7 * 86_400,
        retryInterval: TimeInterval = 3_600,
        store: LicenseStore,
        clock: any ScheduleClock,
        networkMonitor: (any NetworkMonitor)? = nil
    ) {
        self.client = client
        self.signingKeys = signingKeys
        self.licenseFileAlgorithm = licenseFileAlgorithm
        self.refreshInterval = refreshInterval
        self.retryInterval = retryInterval
        self.store = store
        self.clock = clock
        self.networkMonitor = networkMonitor
        timeAnchor = (clock.now, clock.uptime)
    }

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = requestTimeout
        return URLSession(configuration: configuration)
    }

    /// Loads the stored license and decides the state.
    ///
    /// The manager checks the stored license file first. A valid file grants access without
    /// waiting for the network, and the manager validates the license right after the method
    /// returns. A refusal then changes the state and removes the file. Without a valid file, the
    /// manager validates the license with the License API before the method returns, as
    /// ``refresh()`` does.
    ///
    /// When the policy requires heartbeats, the manager sends the first heartbeat before the method
    /// returns. When the policy counts concurrent runs, the manager also spawns the process first.
    /// Then the manager keeps the license valid on a schedule until ``stop()``.
    ///
    /// Call this method when the application starts. Call it again after
    /// ``State/storageUnavailable(status:)``.
    public func start() async {
        isStopped = false
        observeApplication()
        try? await serialized { [self] in
            schedule = Schedule()
            confirmedLicense = nil
            do {
                stored = try store.load()
            } catch {
                stored = nil
                state = .storageUnavailable(status: Self.keychainStatus(of: error))
                return
            }
            guard stored != nil else {
                state = .unlicensed
                return
            }

            let file = checkStoredFile()
            if case .checked(let license, let check) = file, check.valid {
                // A license file cannot show a suspension or a release. The validation right after
                // the start lets a revocation reach a device that has a network.
                schedule.refreshAt = now
                try persist()
                try await grant(license)
                return
            }
            try await confirm(otherwise: file)
        }
        startSchedule()
    }

    /// Activates a license on this device and stores the license.
    ///
    /// The manager claims the license, checks out a license file and opens the file. Then it
    /// stores the license key, the user and the file, and the state becomes
    /// ``State/licensed(_:)``. When the check-out fails, the manager stores the license without a
    /// file and checks out a file again after `retryInterval`. When the policy counts concurrent
    /// runs, the manager spawns the process too. A spawn that answers
    /// ``LicenseReason/processLimitReached`` is not an error. The license stays stored, and the
    /// state becomes ``State/refused(_:_:)``.
    ///
    /// A failed activation does not change the state or the stored license. An activation
    /// replaces a stored license of another key without a release. Call ``release()`` first to
    /// free the device slot of the stored license. The activation of a paid key replaces a stored
    /// trial.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the user entered. The manager ignores spaces around
    ///     the key and its case.
    ///   - user: The person who uses the license. Pass a user when the policy binds
    ///     users. The manager stores the user and sends it again in a later claim.
    /// - Throws: ``SeatifyError/licenseRefused(reason:)`` when the License API refuses the claim
    ///   or the check-out. ``SeatifyError/invalidLicenseFile`` when the checked-out license file
    ///   fails a check, such as when `licenseFileAlgorithm` differs from the policy.
    ///   ``SeatifyError/storageUnavailable(status:)`` when the Keychain cannot be written. Another
    ///   ``SeatifyError`` when the License API cannot be reached or answers with an error, or the
    ///   error of the device identity.
    public func activate(licenseKey: String, user: LicenseUser? = nil) async throws {
        try await serialized { [self] in
            pendingTrialStart = nil
            let licenseKey = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let sentAt = clock.uptime
            let check = try await client.claim(licenseKey: licenseKey, user: user)
            anchorTime(to: check.signedAt)
            guard check.valid else {
                throw Self.refusal(check.reason)
            }

            var activated = StoredLicense(
                licenseKey: licenseKey,
                user: user,
                latestSeenAt: check.signedAt,
                licenseFile: nil
            )
            Self.applySettings(of: check, to: &activated)
            var checkOutError: (any Error)?
            if let licenseFileAlgorithm {
                let checkOut: LicenseCheckOut?
                do {
                    checkOut = try await client.checkOut(licenseKey: licenseKey)
                } catch {
                    checkOut = nil
                    checkOutError = error
                }
                if let checkOut {
                    anchorTime(to: checkOut.signedAt)
                    activated.latestSeenAt = checkOut.signedAt
                    if checkOut.valid {
                        activated.licenseFile = try checkedOutFile(checkOut, licenseKey: licenseKey, algorithm: licenseFileAlgorithm)
                    } else if checkOut.reason != .offlineValidationNotEnabled {
                        throw Self.refusal(checkOut.reason)
                    }
                }
            }

            let license = try license(from: check, stored: activated)
            try store.save(activated)
            stored = activated
            showLastError(nil)
            schedule = Schedule()
            markClaimed(check, sentAt: sentAt)
            scheduleRefresh(licenseFile: licenseFileContents(of: activated)?.meta, checkOutError: checkOutError)
            try await grant(license)
        }
        isStopped = false
        startSchedule()
    }

    /// The earlier name of ``activate(licenseKey:user:)``.
    @available(*, deprecated, renamed: "activate(licenseKey:user:)")
    public func activate(licenseKey: String, customer: LicenseUser?) async throws {
        try await activate(licenseKey: licenseKey, user: customer)
    }

    /// Starts the trial of the product on this device and stores the trial license.
    ///
    /// Call this method on the first launch, or when the user asks for a trial. The request needs
    /// a network. Each device gets one trial of the product. A device that starts the trial again
    /// gets the same trial license with its original end. Deleting the application or its stored
    /// data therefore never gives the device a new trial.
    ///
    /// When the trial runs, the manager checks out a license file and stores the license key, the
    /// user and the file, as ``activate(licenseKey:user:)`` does. The state becomes
    /// ``State/trial(_:)``. When the trial has ended, the manager stores the license key, and the
    /// state becomes ``State/trialEnded(_:)``. When the vendor suspended the trial, the manager
    /// stores the license key, and the state becomes ``State/refused(_:_:)``. These two cases are
    /// not errors.
    ///
    /// A start that throws does not change the state or the stored license.
    ///
    /// When the License API cannot be reached, the method throws the error, and the start stays
    /// pending. ``isTrialStartPending`` is then `true`. The manager sends the start again when the
    /// network comes back, when the application becomes active and after `retryInterval`, until
    /// Seatify answers. After ``SeatifyError/rateLimited(retryAfter:)``, the manager waits at least
    /// `retryAfter` seconds, but it follows a `retryAfter` for at most 24 hours.
    /// ``activate(licenseKey:user:)``,
    /// ``importLicense(licenseKey:user:licenseFile:latestSeenAt:)``, ``release()``, ``forget()``
    /// and ``stop()`` end a pending start. The manager does not store a pending start, so call this
    /// method again after the next launch.
    ///
    /// - Parameter user: The person who uses the trial, such as the email address that the
    ///   user entered. Seatify stores the user with the trial license when the trial starts.
    /// - Throws: ``SeatifyError/licenseAlreadyStored`` when the manager stores a license that is
    ///   not a trial. ``SeatifyError/licenseRefused(reason:)`` when the device has no trial and
    ///   Seatify refuses a new one, with ``LicenseReason/trialNotEnabled`` or
    ///   ``LicenseReason/trialLimitReached``. ``SeatifyError/invalidLicenseFile`` when the
    ///   checked-out license file fails a check. ``SeatifyError/storageUnavailable(status:)`` when
    ///   the Keychain cannot be read or written. Another ``SeatifyError`` when the License API
    ///   cannot be reached or answers with an error, or the error of the device identity.
    public func startTrial(user: LicenseUser? = nil) async throws {
        do {
            try await serialized { [self] in
                pendingTrialStart = nil
                do {
                    try await beginTrial(user: user)
                } catch {
                    pendTrialStart(user: user, after: error)
                    throw error
                }
            }
        } catch {
            if isTrialStartPending {
                isStopped = false
                startSchedule()
            }
            throw error
        }
        isStopped = false
        startSchedule()
    }

    /// The earlier name of ``startTrial(user:)``.
    @available(*, deprecated, renamed: "startTrial(user:)")
    public func startTrial(customer: LicenseUser?) async throws {
        try await startTrial(user: customer)
    }

    private func beginTrial(user: LicenseUser?) async throws {
        // The application can call this method before start() has loaded the stored license.
        let current = try store.load()
        if let current, !current.trial {
            throw SeatifyError.licenseAlreadyStored
        }
        let sentAt = clock.uptime
        let start = try await client.startTrial(user: user)
        let check = start.check
        anchorTime(to: check.signedAt)
        guard let licenseKey = start.licenseKey else {
            throw Self.refusal(check.reason)
        }

        var started = StoredLicense(
            licenseKey: licenseKey,
            user: user ?? (current?.licenseKey == licenseKey ? current?.user : nil),
            latestSeenAt: check.signedAt,
            licenseFile: nil,
            trial: true
        )
        Self.applySettings(of: check, to: &started)
        guard check.valid else {
            guard check.reason != nil else {
                throw SeatifyError.unreadableAnswer
            }
            try store.save(started)
            stored = started
            showLastError(nil)
            schedule = Schedule()
            schedule.refreshAt = now.addingTimeInterval(refreshInterval)
            try refuse(check.reason, check: check)
            return
        }

        var checkOutError: (any Error)?
        if let licenseFileAlgorithm {
            let checkOut: LicenseCheckOut?
            do {
                checkOut = try await client.checkOut(licenseKey: licenseKey)
            } catch {
                checkOut = nil
                checkOutError = error
            }
            if let checkOut {
                anchorTime(to: checkOut.signedAt)
                started.latestSeenAt = checkOut.signedAt
                if checkOut.valid {
                    started.licenseFile = try checkedOutFile(checkOut, licenseKey: licenseKey, algorithm: licenseFileAlgorithm)
                } else if checkOut.reason != .offlineValidationNotEnabled {
                    throw Self.refusal(checkOut.reason)
                }
            }
        }

        let license = try license(from: check, stored: started)
        try store.save(started)
        stored = started
        showLastError(nil)
        schedule = Schedule()
        markClaimed(check, sentAt: sentAt)
        scheduleRefresh(licenseFile: licenseFileContents(of: started)?.meta, checkOutError: checkOutError)
        try await grant(license)
    }

    // A trial start at the first launch often runs before the network is ready. Only a failure
    // that a later try can fix keeps the start pending.
    private func pendTrialStart(user: LicenseUser?, after error: any Error) {
        let now = now
        switch error as? SeatifyError {
        case .network, .invalidSignature:
            pendingTrialStart = PendingTrialStart(user: user, retryAt: now.addingTimeInterval(retryInterval), mayRetrySooner: true)
        case .rateLimited(let retryAfter):
            pendingTrialStart = PendingTrialStart(user: user, retryAt: now.addingTimeInterval(max(retryInterval, min(retryAfter ?? 0, Self.longestRetryAfter))), mayRetrySooner: false)
        default:
            pendingTrialStart = nil
        }
    }

    private func retryTrialStart() async {
        guard let pending = pendingTrialStart else {
            return
        }
        do {
            try await beginTrial(user: pending.user)
            pendingTrialStart = nil
        } catch {
            pendTrialStart(user: pending.user, after: error)
        }
    }

    /// The earlier name of ``importLicense(licenseKey:user:licenseFile:latestSeenAt:)``.
    @available(*, deprecated, renamed: "importLicense(licenseKey:user:licenseFile:latestSeenAt:)")
    public func importLicense(licenseKey: String, customer: LicenseUser?, licenseFile: String, latestSeenAt: Date? = nil) async throws {
        try await importLicense(licenseKey: licenseKey, user: customer, licenseFile: licenseFile, latestSeenAt: latestSeenAt)
    }

    /// Takes over a license that this device has already claimed, such as a license that the
    /// application stored before it used the manager.
    ///
    /// The manager opens the license file and checks it, as ``start()`` checks a stored file. The
    /// checks are the signature, the license key, the device and the clock. Then the manager stores
    /// the license key, the user and the file, and the state follows the file. The method sends
    /// no claim, and it needs no network. The manager validates the license right after the method
    /// returns, as it does after ``start()``. When the policy requires heartbeats, the manager sends
    /// the first heartbeat before the method returns.
    ///
    /// Use ``activate(licenseKey:user:)`` for a new license. After an error, keep the license
    /// that the application stores, and call ``activate(licenseKey:user:)`` when the network is
    /// available. A claim from a device that already holds a device slot uses the same slot.
    ///
    /// A failed import does not change the state or the stored license.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key. The manager ignores spaces around the key and its case.
    ///   - user: The user of the activation. Pass the user when the policy binds
    ///     users. The manager sends it again in a later claim.
    ///   - licenseFile: The license file that the application stored.
    ///   - latestSeenAt: The latest time that the application has seen, or `nil` when the
    ///     application has not stored one. The manager continues from the later of this time and
    ///     the issue time of the file.
    /// - Throws: ``SeatifyError/licenseAlreadyStored`` when the manager already stores a license.
    ///   ``SeatifyError/invalidLicenseFile`` when the file fails a check, or when
    ///   `licenseFileAlgorithm` is `nil`. ``SeatifyError/licenseFileExpired(expiresAt:)`` and
    ///   ``SeatifyError/clockMovedBack(latestSeenAt:)`` when the file cannot be used at the current
    ///   time. ``SeatifyError/licenseRefused(reason:)`` when the file shows that the license has
    ///   expired. ``SeatifyError/storageUnavailable(status:)`` when the Keychain cannot be read or
    ///   written. The error of the device identity when a file for one device cannot read the
    ///   device.
    public func importLicense(licenseKey: String, user: LicenseUser? = nil, licenseFile: String, latestSeenAt: Date? = nil) async throws {
        try await serialized { [self] in
            pendingTrialStart = nil
            // The application can call this method before start() has loaded the stored license.
            guard try store.load() == nil else {
                throw SeatifyError.licenseAlreadyStored
            }
            guard let licenseFileAlgorithm else {
                throw SeatifyError.invalidLicenseFile
            }
            let licenseKey = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let contents = try open(licenseFile, licenseKey: licenseKey, algorithm: licenseFileAlgorithm)
            let check = try contents.check(now: now, latestSeenAt: latestSeenAt)
            guard check.valid else {
                throw Self.refusal(check.reason)
            }

            let imported = StoredLicense(
                licenseKey: licenseKey,
                user: user,
                latestSeenAt: check.latestSeenAt,
                licenseFile: licenseFile,
                heartbeatInterval: contents.heartbeat.required ? contents.heartbeat.intervalSeconds : nil,
                processHeartbeatInterval: contents.processHeartbeat?.tracked == true ? contents.processHeartbeat?.intervalSeconds : nil,
                trial: contents.license.trial
            )
            try store.save(imported)
            stored = imported
            showLastError(nil)
            schedule = Schedule()
            confirmedLicense = nil
            schedule.refreshAt = now
            try await grant(license(from: contents, check: check, stored: imported))
        }
        isStopped = false
        startSchedule()
    }

    /// Validates the stored license with the License API and checks out a new license file when
    /// the stored file is old or no longer shows the license.
    ///
    /// A refusal is not an error. The state becomes ``State/refused(_:_:)``. After a reason such as
    /// ``LicenseReason/suspended``, the manager also removes the stored license file. When the
    /// License API cannot be reached, the manager checks the stored license file, and the state
    /// follows the file. Without a file, the state shows the stored refusal. When the check-out fails, the manager keeps the stored license file.
    /// Without a stored license file, the manager tries the check-out again after `retryInterval`.
    ///
    /// The manager calls this method on its schedule. Call it yourself when the user asks to check
    /// the license again. After ``LicenseReason/processLimitReached``, the method also spawns the
    /// process again.
    ///
    /// The method does nothing when no license is stored.
    ///
    /// - Throws: ``SeatifyError/storageUnavailable(status:)`` when the Keychain cannot be written.
    ///   Another ``SeatifyError`` when the License API cannot be reached or answers with an error,
    ///   or the error of the device identity.
    public func refresh() async throws {
        try await serialized { [self] in
            guard stored != nil else {
                return
            }
            schedule.spawnAt = nil
            try await confirm(otherwise: checkStoredFile())
        }
    }

    /// Releases the license on this device and removes the stored license.
    ///
    /// The device slot is then free for another device. The manager also removes the stored
    /// license after ``LicenseReason/notClaimed`` and ``LicenseReason/licenseNotFound``, because the
    /// device holds no device slot. The state becomes ``State/unlicensed``.
    ///
    /// A trial license stays on its device, and the License API refuses its release. The manager
    /// therefore removes a stored trial without a request. A later
    /// ``startTrial(user:)`` gives the same trial again.
    ///
    /// The method does nothing when no license is stored.
    ///
    /// - Throws: ``SeatifyError/licenseRefused(reason:)`` for another refusal.
    ///   ``SeatifyError/storageUnavailable(status:)`` when the Keychain cannot be written. Another
    ///   ``SeatifyError`` when the License API cannot be reached or answers with an error, or the
    ///   error of the device identity. After an error, the stored license stays, so the user can
    ///   release the device slot later.
    public func release() async throws {
        try await serialized { [self] in
            pendingTrialStart = nil
            guard let stored else {
                return
            }
            if !stored.trial {
                let release = try await client.release(licenseKey: stored.licenseKey)
                // release_not_allowed means that the license is a trial license, although the
                // stored license does not show it.
                guard release.released || [.notClaimed, .licenseNotFound, .releaseNotAllowed].contains(release.reason) else {
                    trust(release.signedAt)
                    try persist()
                    throw Self.refusal(release.reason)
                }
            }

            do {
                try store.delete()
            } catch {
                state = .storageUnavailable(status: Self.keychainStatus(of: error))
                throw error
            }
            self.stored = nil
            schedule = Schedule()
            confirmedLicense = nil
            showLastError(nil)
            state = .unlicensed
        }
    }

    /// Removes the stored license without a request.
    ///
    /// The state becomes ``State/unlicensed``. The device keeps its device slot on the server, and
    /// a later activation of the same license on this device uses the same slot. Call
    /// ``release()`` instead when the user moves the license to another device.
    ///
    /// The method also removes a stored license that cannot be read, so it ends
    /// ``State/storageUnavailable(status:)`` with the status `errSecDecode`.
    ///
    /// - Throws: ``SeatifyError/storageUnavailable(status:)`` when the Keychain cannot be written.
    ///   The state then becomes ``State/storageUnavailable(status:)``.
    public func forget() async throws {
        try await serialized { [self] in
            pendingTrialStart = nil
            do {
                try store.delete()
            } catch {
                state = .storageUnavailable(status: Self.keychainStatus(of: error))
                throw error
            }
            stored = nil
            schedule = Schedule()
            confirmedLicense = nil
            lastNetworkError = nil
            showLastError(nil)
            state = .unlicensed
        }
    }

    /// Stops the schedule and gives up the license on this device until the next ``start()``.
    ///
    /// Under a policy with heartbeats, the manager releases the device slot, so another device can
    /// claim it immediately. The license key stays stored, and the next ``start()`` claims the
    /// license again. Under a policy that counts concurrent runs, the manager reports the exit of
    /// the process, so the process slot is free. A request that fails is not repeated, and the
    /// slot is then free when its lease ends.
    ///
    /// On macOS, the manager does this by itself when the application quits. Call this method when
    /// the application stops using the license without a quit, and on iOS. The state does not
    /// change.
    public func stop() async {
        isStopped = true
        lifetime.cancelLoop()
        try? await serialized { [self] in
            pendingTrialStart = nil
            guard let stored else {
                return
            }
            storeTime()
            if stored.heartbeatInterval != nil {
                _ = try? await client.release(licenseKey: stored.licenseKey)
            } else if stored.processHeartbeatInterval != nil, schedule.spawned {
                _ = try? await client.exitProcess(licenseKey: stored.licenseKey)
            }
            schedule = Schedule()
        }
    }

    private func serialized(_ call: @escaping @MainActor @Sendable () async throws -> Void) async throws {
        let previous = lastCall
        let task = Task { @MainActor in
            await previous?.value
            try await call()
        }
        lastCall = Task { _ = await task.result }
        try await task.value
    }

    // Every failure except a Keychain failure falls back to the stored license file. An answer
    // that fails its signature check, such as an answer from a captive portal, is handled like a
    // network error.
    private func confirm(otherwise file: FileOutcome) async throws {
        do {
            try await validate()
        } catch where !Self.isStorageFailure(error) {
            showLastError(Self.seatifyError(error))
            // The stored file grants access until the second of its expiry. The manager tries
            // again right after that second, so the state does not grant access longer.
            var fileExpiresAt: Date?
            if case .checked(let license, let check) = file, check.valid {
                fileExpiresAt = license.licenseFileExpiresAt?.addingTimeInterval(Self.shortestSleep)
            }
            scheduleRetry(\.refreshAt, after: error, wait: retryInterval, notAfter: fileExpiresAt)
            switch file {
            case .checked(let license, let check):
                try persist()
                if check.valid {
                    grantWithoutNetwork(license, error: Self.seatifyError(error))
                } else {
                    schedule.waitsForLease = false
                    state = stored?.trial == true ? .trialEnded(license) : .refused(check.reason ?? .expired, license)
                }
            case .failed(let fileError):
                schedule.waitsForLease = false
                state = storedRefusalState ?? .unverified(fileError)
            case .none:
                schedule.waitsForLease = false
                state = storedRefusalState ?? .unverified(Self.seatifyError(error))
            }
            throw error
        }
    }

    private func validate() async throws {
        guard let licenseKey = stored?.licenseKey else {
            return
        }
        var check = try await client.validate(licenseKey: licenseKey)
        trust(check.signedAt)
        // Under a policy with heartbeats, not_claimed means that the lease ended while the
        // application did not run. Without heartbeats, it means that the device was released, and
        // the device must not take its slot again.
        if check.reason == .notClaimed, check.heartbeat?.required == true {
            let sentAt = clock.uptime
            check = try await client.claim(licenseKey: licenseKey, user: stored?.user)
            trust(check.signedAt)
            if check.valid {
                markClaimed(check, sentAt: sentAt)
            }
        }
        recordSettings(of: check)
        schedule.refreshAt = now.addingTimeInterval(refreshInterval)
        guard check.valid else {
            showLastError(nil)
            try refuse(check.reason, check: check)
            return
        }

        // The validation decides the state. A check-out that fails keeps the stored file until a
        // later check-out replaces it.
        var checkOutError: (any Error)?
        var fileError: SeatifyError?
        if let licenseFileAlgorithm, needsNewLicenseFile(after: check) {
            let checkOut: LicenseCheckOut?
            do {
                checkOut = try await client.checkOut(licenseKey: licenseKey)
            } catch {
                checkOut = nil
                checkOutError = error
            }
            if let checkOut {
                trust(checkOut.signedAt)
                if checkOut.valid {
                    do {
                        stored?.licenseFile = try checkedOutFile(checkOut, licenseKey: licenseKey, algorithm: licenseFileAlgorithm)
                    } catch {
                        fileError = Self.seatifyError(error)
                    }
                } else if checkOut.reason == .offlineValidationNotEnabled {
                    stored?.licenseFile = nil
                } else {
                    showLastError(nil)
                    try refuse(checkOut.reason)
                    return
                }
            }
        }

        guard let stored else {
            return
        }
        let license = try license(from: check, stored: stored)
        scheduleRefresh(licenseFile: licenseFileContents(of: stored)?.meta, checkOutError: checkOutError)
        try persist()
        showLastError(checkOutError.map(Self.seatifyError) ?? fileError)
        try await grant(license)
    }

    // Only a confirmed license reaches this method. The state becomes licensed only after the
    // heartbeat and the spawn that are due, so a copy over the process limit is never licensed.
    private func grant(_ license: License) async throws {
        confirmedLicense = license
        if stored?.refusal != nil {
            stored?.refusal = nil
            try persist()
        }
        guard try await sendHeartbeatIfDue(), try await keepProcessAlive(), let confirmedLicense else {
            return
        }
        guard !leaseHasEnded else {
            waitForLease(after: lastNetworkError ?? .network(URLError(.notConnectedToInternet)))
            return
        }
        schedule.waitsForLease = false
        setState(accessState(confirmedLicense))
    }

    // The License API cannot be reached, so the heartbeat and the spawn wait for their next try.
    // A start without a network then does not wait for more requests that fail.
    private func grantWithoutNetwork(_ license: License, error: SeatifyError) {
        confirmedLicense = license
        if let interval = stored?.heartbeatInterval, isDue(schedule.heartbeatAt) {
            scheduleRetry(\.heartbeatAt, interval: interval, after: error)
        }
        if let interval = stored?.processHeartbeatInterval, !schedule.spawned {
            if isProcessLimitRefusal {
                return
            }
            if isDue(schedule.spawnAt) {
                scheduleRetry(\.spawnAt, interval: interval, after: error)
            }
        }
        guard !leaseHasEnded else {
            waitForLease(after: error)
            return
        }
        setState(accessState(license))
    }

    private func accessState(_ license: License) -> State {
        stored?.trial == true ? .trial(license) : .licensed(license)
    }

    // Under a policy with heartbeats or with processes, Seatify confirms each run through a lease.
    // A license file cannot show that the lease still runs, so the file grants access only until
    // the last confirmed lease ends. Otherwise a user who blocks the License API could run any
    // number of copies, or a device whose slot was released.
    private var leaseHasEnded: Bool {
        guard let stored else {
            return false
        }
        let now = now
        if stored.heartbeatInterval != nil, schedule.deviceLeaseEndsAt.map({ now >= $0 }) ?? true {
            return true
        }
        if stored.processHeartbeatInterval != nil, schedule.processLeaseEndsAt.map({ now >= $0 }) ?? true {
            return true
        }
        return false
    }

    private func waitForLease(after error: SeatifyError) {
        schedule.waitsForLease = true
        setState(.unverified(error))
    }

    // The lease starts when Seatify receives the request. The time of sending is earlier, so the
    // lease of the manager never ends after the lease on the server. The uptime measures the time
    // since the sending, because the answer can correct the time of the manager.
    private func leaseEnd(after sentAt: TimeInterval, intervalSeconds: Int?, graceSeconds: Int?) -> Date? {
        intervalSeconds.map { now.addingTimeInterval(sentAt - clock.uptime + TimeInterval($0 + (graceSeconds ?? 0))) }
    }

    // Returns false when a refusal decided the state.
    private func sendHeartbeatIfDue() async throws -> Bool {
        guard let licenseKey = stored?.licenseKey, let interval = stored?.heartbeatInterval, isDue(schedule.heartbeatAt) else {
            return true
        }
        let sentAt = clock.uptime
        let check: LicenseCheck
        do {
            check = try await client.heartbeat(licenseKey: licenseKey)
        } catch where !Self.isStorageFailure(error) {
            lastNetworkError = Self.seatifyError(error)
            scheduleRetry(\.heartbeatAt, interval: interval, after: error)
            return true
        }
        trust(check.signedAt)
        lastNetworkError = nil
        if recordSettings(of: check) {
            try persist()
        }

        if check.valid {
            schedule.heartbeatAt = beatTime(interval: stored?.heartbeatInterval ?? interval)
            schedule.deviceLeaseEndsAt = leaseEnd(after: sentAt, intervalSeconds: check.heartbeat?.intervalSeconds, graceSeconds: check.heartbeat?.graceSeconds)
            return true
        }
        switch check.reason {
        case .notClaimed where check.heartbeat?.required == true:
            return try await claimAgain()
        case .heartbeatNotRequired:
            return true
        default:
            try refuse(check.reason, check: check)
            return false
        }
    }

    // Returns false when a refusal decided the state.
    private func keepProcessAlive() async throws -> Bool {
        guard let licenseKey = stored?.licenseKey, let interval = stored?.processHeartbeatInterval else {
            return true
        }
        guard schedule.spawned else {
            guard isDue(schedule.spawnAt) else {
                return !isProcessLimitRefusal
            }
            return try await spawn(interval: interval)
        }
        guard isDue(schedule.processHeartbeatAt) else {
            return true
        }

        let sentAt = clock.uptime
        let check: LicenseCheck
        do {
            check = try await client.processHeartbeat(licenseKey: licenseKey)
        } catch where !Self.isStorageFailure(error) {
            lastNetworkError = Self.seatifyError(error)
            scheduleRetry(\.processHeartbeatAt, interval: interval, after: error)
            return true
        }
        trust(check.signedAt)
        lastNetworkError = nil
        if recordSettings(of: check) {
            try persist()
        }

        if check.valid {
            schedule.processHeartbeatAt = beatTime(interval: stored?.processHeartbeatInterval ?? interval)
            schedule.processLeaseEndsAt = leaseEnd(after: sentAt, intervalSeconds: check.processHeartbeat?.intervalSeconds, graceSeconds: check.processHeartbeat?.graceSeconds)
            return true
        }
        switch check.reason {
        case .processNotSpawned:
            schedule.spawned = false
            return try await spawn(interval: interval)
        case .notClaimed where check.heartbeat?.required == true:
            return try await claimAndSpawn(interval: interval)
        case .processTrackingNotEnabled:
            schedule.spawned = false
            return true
        default:
            try refuse(check.reason, check: check)
            return false
        }
    }

    // Returns false when a refusal decided the state.
    private func spawn(interval: Int, afterClaim: Bool = false) async throws -> Bool {
        guard let licenseKey = stored?.licenseKey else {
            return false
        }
        let sentAt = clock.uptime
        let check: LicenseCheck
        do {
            check = try await client.spawnProcess(licenseKey: licenseKey)
        } catch where !Self.isStorageFailure(error) {
            lastNetworkError = Self.seatifyError(error)
            scheduleRetry(\.spawnAt, interval: interval, after: error)
            return true
        }
        trust(check.signedAt)
        lastNetworkError = nil
        if recordSettings(of: check) {
            try persist()
        }

        if check.valid {
            schedule.spawned = true
            schedule.spawnAt = nil
            schedule.processHeartbeatAt = beatTime(interval: stored?.processHeartbeatInterval ?? interval)
            schedule.processLeaseEndsAt = leaseEnd(after: sentAt, intervalSeconds: check.processHeartbeat?.intervalSeconds, graceSeconds: check.processHeartbeat?.graceSeconds)
            return true
        }
        switch check.reason {
        case .processLimitReached:
            schedule.spawnAt = now.addingTimeInterval(retryInterval)
            try refuse(.processLimitReached)
            return false
        case .notClaimed where check.heartbeat?.required == true && !afterClaim:
            return try await claimAndSpawn(interval: interval)
        case .processTrackingNotEnabled:
            return true
        default:
            try refuse(check.reason, check: check)
            return false
        }
    }

    // Returns false when a refusal decided the state.
    private func claimAndSpawn(interval: Int) async throws -> Bool {
        guard try await claimAgain() else {
            return false
        }
        // Without a claim, the spawn would answer not_claimed again, and that would look like a
        // refusal.
        guard lastNetworkError == nil else {
            return true
        }
        return try await spawn(interval: interval, afterClaim: true)
    }

    // Returns false when a refusal decided the state.
    private func claimAgain() async throws -> Bool {
        guard let licenseKey = stored?.licenseKey else {
            return false
        }
        let sentAt = clock.uptime
        let check: LicenseCheck
        do {
            check = try await client.claim(licenseKey: licenseKey, user: stored?.user)
        } catch where !Self.isStorageFailure(error) {
            lastNetworkError = Self.seatifyError(error)
            // The processes of the device ended with the old binding. The next heartbeat claims the
            // license again, so the spawn waits for it.
            schedule.spawned = false
            if let interval = stored?.heartbeatInterval {
                scheduleRetry(\.heartbeatAt, interval: interval, after: error)
                scheduleRetry(\.spawnAt, interval: interval, after: error)
            }
            return true
        }
        trust(check.signedAt)
        lastNetworkError = nil
        if recordSettings(of: check) {
            try persist()
        }
        guard check.valid, let stored else {
            try refuse(check.reason, check: check)
            return false
        }
        markClaimed(check, sentAt: sentAt)
        confirmedLicense = try license(from: check, stored: stored)
        return true
    }

    // A claim starts the device lease. The processes of the device ended with the old binding.
    private func markClaimed(_ check: LicenseCheck, sentAt: TimeInterval) {
        schedule.heartbeatAt = check.heartbeat?.intervalSeconds.map { beatTime(interval: $0) }
        schedule.deviceLeaseEndsAt = leaseEnd(after: sentAt, intervalSeconds: check.heartbeat?.intervalSeconds, graceSeconds: check.heartbeat?.graceSeconds)
        schedule.spawned = false
        schedule.spawnAt = nil
        schedule.processLeaseEndsAt = nil
    }

    private func runScheduledWork() async -> TimeInterval {
        try? await serialized { [self] in
            if let pending = pendingTrialStart, isDue(pending.retryAt) {
                await retryTrialStart()
                return
            }
            guard stored != nil else {
                return
            }
            defer {
                storeTime()
            }
            if case .trial(let license) = state, let end = license.expiresAt, now >= end {
                endTrial(license)
            }
            if case .licensed(let license) = state, let checkTime = expiryCheckTime(of: license), now >= checkTime, !isRateLimited {
                schedule.refreshAt = now
            }
            if let refreshAt = schedule.refreshAt, now >= refreshAt {
                try await confirm(otherwise: checkStoredFile())
            } else if isActive, let confirmedLicense {
                try await grant(confirmedLicense)
            }
        }
        return secondsUntilScheduledWork()
    }

    private func secondsUntilScheduledWork() -> TimeInterval {
        let now = now
        var times = [now.addingTimeInterval(Self.longestSleep)]
        if let pending = pendingTrialStart {
            times.append(pending.retryAt)
        }
        if let stored {
            times.append(contentsOf: [schedule.refreshAt].compactMap { $0 })
            if isActive {
                if stored.heartbeatInterval != nil {
                    times.append(schedule.heartbeatAt ?? now)
                }
                if stored.processHeartbeatInterval != nil {
                    let processTime = schedule.spawned ? schedule.processHeartbeatAt : schedule.spawnAt ?? now
                    times.append(contentsOf: [processTime].compactMap { $0 })
                }
            }
            switch state {
            case .licensed(let license):
                let ends = [schedule.deviceLeaseEndsAt, schedule.processLeaseEndsAt, expiryCheckTime(of: license)].compactMap { $0 }
                times.append(contentsOf: ends.filter { $0 > now })
            case .trial(let license):
                let ends = [schedule.deviceLeaseEndsAt, schedule.processLeaseEndsAt, license.expiresAt].compactMap { $0 }
                times.append(contentsOf: ends.filter { $0 > now })
            default:
                break
            }
        }
        let next = times.min() ?? now
        return max(next.timeIntervalSince(now), Self.shortestSleep)
    }

    private func startSchedule() {
        let clock = clock
        lifetime.replaceLoop(with: Task { [weak self] in
            while !Task.isCancelled {
                guard let delay = await self?.runScheduledWork() else {
                    return
                }
                try? await clock.sleep(for: delay)
            }
        })
        if let networkMonitor {
            lifetime.monitorNetwork(with: networkMonitor) { [weak self] in
                Task { @MainActor in
                    self?.networkBecameAvailable()
                }
            }
        }
    }

    // An application that starts at login often has no network yet. The work that failed on the
    // network runs again when the network comes back, and not only after its wait.
    func networkBecameAvailable() {
        guard !isStopped else {
            return
        }
        let retries = schedule.networkRetries
        schedule.networkRetries = [:]
        let now = now
        var moved = false
        for (work, date) in retries where schedule[keyPath: work] == date && date > now {
            schedule[keyPath: work] = now
            moved = true
        }
        if moveTrialStartToNow() {
            moved = true
        }
        if moved {
            startSchedule()
        }
    }

    private func observeApplication() {
        guard !lifetime.isObserving else {
            return
        }
        #if canImport(AppKit) && !targetEnvironment(macCatalyst)
        lifetime.observe(.default, NSApplication.didBecomeActiveNotification) { [weak self] in
            self?.applicationBecameActive()
        }
        lifetime.observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification) { [weak self] in
            self?.applicationBecameActive()
        }
        lifetime.observe(.default, NSApplication.willTerminateNotification) { [weak self] in
            self?.applicationWillTerminate()
        }
        #elseif canImport(UIKit)
        // iOS stops the schedule while the application is in the background. The heartbeats that
        // became due in that time are sent when the application becomes active.
        lifetime.observe(.default, UIApplication.didBecomeActiveNotification) { [weak self] in
            self?.applicationBecameActive()
        }
        // iOS gives no notice before it ends an application in the background.
        lifetime.observe(.default, UIApplication.didEnterBackgroundNotification) { [weak self] in
            self?.storeTime()
        }
        #endif
    }

    func applicationBecameActive() {
        guard !isStopped else {
            return
        }
        if isProcessLimitRefusal {
            schedule.spawnAt = nil
        }
        moveTrialStartToNow()
        startSchedule()
    }

    @discardableResult
    private func moveTrialStartToNow() -> Bool {
        let now = now
        guard var pending = pendingTrialStart, pending.mayRetrySooner, pending.retryAt > now else {
            return false
        }
        pending.retryAt = now
        pendingTrialStart = pending
        return true
    }

    // The notification of the quit cannot wait for an async call. The request runs off the main
    // actor, and the main thread waits for it for a short time.
    func applicationWillTerminate() {
        lifetime.cancelLoop()
        storeTime()
        guard !isStopped, let stored else {
            return
        }
        let releases = stored.heartbeatInterval != nil
        guard releases || (stored.processHeartbeatInterval != nil && schedule.spawned) else {
            return
        }
        let client = client
        let licenseKey = stored.licenseKey
        let finished = DispatchSemaphore(value: 0)
        Task.detached {
            if releases {
                _ = try? await client.release(licenseKey: licenseKey)
            } else {
                _ = try? await client.exitProcess(licenseKey: licenseKey)
            }
            finished.signal()
        }
        _ = finished.wait(timeout: .now() + Self.quitTimeout)
    }

    private var isActive: Bool {
        switch state {
        case .licensed, .trial, .refused(.processLimitReached, _):
            true
        case .unverified:
            schedule.waitsForLease
        default:
            false
        }
    }

    // The clock of the device can be set back while the application runs. A clock that the user
    // cannot set measures the time since the anchor, so the time of the manager does not move
    // back with the clock of the device.
    private var now: Date {
        max(clock.now, timeAnchor.date.addingTimeInterval(clock.uptime - timeAnchor.uptime))
    }

    // The signed date of an answer is the real time. It can be earlier than the time of the
    // manager when the clock of the device was set forward.
    private func anchorTime(to signedAt: Date) {
        timeAnchor = (signedAt, clock.uptime)
    }

    // The latest seen time also moves back to the signed date. A clock that was set far forward
    // by mistake would otherwise leave a latest seen time in the future, and every later start
    // without a network would refuse the license file.
    private func trust(_ signedAt: Date) {
        anchorTime(to: signedAt)
        stored?.latestSeenAt = signedAt
    }

    // Each run moves the latest seen time forward by its length. A clock that is set to the same
    // date before each start then cannot keep a license file valid.
    func storeTime() {
        guard advanceLatestSeen(to: now), let stored else {
            return
        }
        try? store.save(stored)
    }

    private func isDue(_ date: Date?) -> Bool {
        date.map { now.addingTimeInterval(Self.shortestSleep) >= $0 } ?? true
    }

    // Without a grace period, a lease ends exactly one interval after the heartbeat. Each heartbeat
    // is sent a tenth of the interval early, but at most one minute early, so it arrives in time.
    private func beatTime(interval: Int) -> Date {
        let seconds = TimeInterval(interval)
        return now.addingTimeInterval(seconds - min(seconds / 10, 60))
    }

    // A license file is renewed when a quarter of its lifetime is left, so a short outage before
    // its expiry does not end the access.
    private static func renewalTime(of file: LicenseFileContents.Meta) -> Date {
        file.expiresAt.addingTimeInterval(-file.expiresAt.timeIntervalSince(file.issuedAt) / 4)
    }

    // The status of a license changes at its expiry date and again at the end of its grace period.
    // The state shows the status at the time of the last check, so the license is checked again
    // at each of these times. A check at or after a time moves verifiedAt past it, or changes the
    // status, so the same time is never due twice.
    private func expiryCheckTime(of license: License) -> Date? {
        guard let expiresAt = license.expiresAt else {
            return nil
        }
        switch license.status {
        case .active:
            return expiresAt > license.verifiedAt ? expiresAt : nil
        case .grace:
            if let stored, let seconds = licenseFileContents(of: stored)?.expiration.gracePeriodSeconds {
                let graceEndsAt = expiresAt.addingTimeInterval(TimeInterval(seconds))
                if graceEndsAt > license.verifiedAt {
                    return graceEndsAt
                }
            }
            // Only a license file has the length of the grace period.
            return license.verifiedAt.addingTimeInterval(retryInterval)
        default:
            return nil
        }
    }

    private var isRateLimited: Bool {
        if case .rateLimited = lastError {
            return true
        }
        return false
    }

    // The validation decides the state. A stored file that still shows the license as the
    // validation shows it is kept, so a start sends no check-out and does not write a new file.
    private func needsNewLicenseFile(after check: LicenseCheck) -> Bool {
        guard let stored, let file = licenseFileContents(of: stored) else {
            return true
        }
        let now = now
        guard now < file.meta.issuedAt.addingTimeInterval(refreshInterval), now < Self.renewalTime(of: file.meta) else {
            return true
        }
        guard let license = check.license, let limits = check.limits else {
            return true
        }
        // An older License API writes no process settings into the file. A new file can have them only
        // when the policy tracks processes, so a file without them is otherwise kept.
        let hasNewProcessSettings = file.processHeartbeat == nil
            ? check.processHeartbeat?.tracked == true
            : check.processHeartbeat != file.processHeartbeat
        return hasNewProcessSettings
            || license.id != file.license.id
            || license.name != file.license.name
            || license.expiresAt != file.license.expiresAt
            || license.trial != file.license.trial
            || limits != file.limits
            || check.heartbeat != file.heartbeat
            || check.entitlements.sorted { $0.code < $1.code } != file.entitlements.sorted { $0.code < $1.code }
    }

    private func scheduleRefresh(licenseFile file: LicenseFileContents.Meta?, checkOutError: (any Error)?) {
        let now = now
        if let file, now < Self.renewalTime(of: file) {
            schedule.refreshAt = min(now.addingTimeInterval(refreshInterval), Self.renewalTime(of: file))
            return
        }
        // Without a license file, a start without a network is unverified. A file that is due for
        // renewal expires soon. A check-out that failed is therefore tried again after
        // retryInterval and not after refreshInterval.
        if let checkOutError {
            scheduleRetry(\.refreshAt, after: checkOutError, wait: retryInterval)
            return
        }
        // A checked-out file that fails a check leaves the old file, whose renewal time has
        // passed. A new check-out gives the same file, so it is not tried again sooner.
        let latest = file.map { max($0.expiresAt, now.addingTimeInterval(retryInterval)) } ?? .distantFuture
        schedule.refreshAt = min(now.addingTimeInterval(refreshInterval), latest)
    }

    // A lease lasts for the interval plus the grace. A request that failed is sent again after a
    // quarter of the interval, so a short outage does not end the lease.
    private func scheduleRetry(_ work: WritableKeyPath<Schedule, Date?>, interval: Int, after error: any Error) {
        scheduleRetry(work, after: error, wait: min(TimeInterval(interval) / 4, retryInterval))
    }

    // After the status 429, the License API refuses each request until Retry-After has passed.
    private func scheduleRetry(_ work: WritableKeyPath<Schedule, Date?>, after error: any Error, wait seconds: TimeInterval, notAfter latest: Date? = nil) {
        let now = now
        let date: Date
        if case .rateLimited(let retryAfter?) = error as? SeatifyError {
            date = now.addingTimeInterval(max(seconds, min(retryAfter, Self.longestRetryAfter)))
        } else if let latest, latest > now {
            date = min(now.addingTimeInterval(seconds), latest)
        } else {
            date = now.addingTimeInterval(seconds)
        }
        schedule[keyPath: work] = date
        if case .network = error as? SeatifyError {
            schedule.networkRetries[work] = date
        }
    }

    private func setState(_ newState: State) {
        if state != newState {
            state = newState
        }
    }

    // An observed property notifies its observers at every write, also when the value is the same.
    private func showLastError(_ error: SeatifyError?) {
        if lastError != error {
            lastError = error
        }
    }

    // The Keychain item cannot be read or written in storageUnavailable, so the license in memory
    // is not shown.
    private func showStoredLicense() {
        var shown = stored
        if case .storageUnavailable = state {
            shown = nil
        }
        if storedLicenseKey != shown?.licenseKey {
            storedLicenseKey = shown?.licenseKey
        }
        if storedUser != shown?.user {
            storedUser = shown?.user
        }
    }

    @discardableResult
    private func recordSettings(of check: LicenseCheck) -> Bool {
        guard var updated = stored else {
            return false
        }
        Self.applySettings(of: check, to: &updated)
        guard updated != stored else {
            return false
        }
        stored = updated
        // The stored license file still has the old settings. A validation replaces the file.
        schedule.refreshAt = now
        return true
    }

    private static func applySettings(of check: LicenseCheck, to license: inout StoredLicense) {
        if let checkedLicense = check.license {
            license.trial = checkedLicense.trial
        }
        if let heartbeat = check.heartbeat {
            license.heartbeatInterval = heartbeat.required ? heartbeat.intervalSeconds : nil
        }
        if let processHeartbeat = check.processHeartbeat {
            license.processHeartbeatInterval = processHeartbeat.tracked ? processHeartbeat.intervalSeconds : nil
        }
    }

    // Every refusal removes the license file, so a reason that this version of the SDK does not
    // know cannot leave a file that grants access at the next start. A process limit refuses only
    // this copy of the application and not the license.
    private func refuse(_ reason: LicenseReason?, check: LicenseCheck? = nil) throws {
        guard let reason else {
            throw SeatifyError.unreadableAnswer
        }
        if reason != .processLimitReached {
            stored?.licenseFile = nil
        }
        var refused = stored.flatMap { stored in check.flatMap { try? license(from: $0, stored: stored) } }
        if refused == nil, reason == .expired, stored?.trial == true {
            refused = confirmedLicense.map(endedTrial)
        }
        if reason != .processLimitReached {
            stored?.refusal = StoredRefusal(reason: reason, license: refused.map(Self.refusedLicense))
        }
        schedule.waitsForLease = false
        try persist()
        state = Self.refusalState(reason: reason, license: refused, trial: stored?.trial == true)
    }

    private static func refusalState(reason: LicenseReason, license: License?, trial: Bool) -> State {
        if reason == .expired, trial, let license {
            return .trialEnded(license)
        }
        return .refused(reason, license)
    }

    private var storedRefusalState: State? {
        guard let stored, let refusal = stored.refusal else {
            return nil
        }
        let license = refusal.license.map {
            License(
                licenseKey: stored.licenseKey,
                user: stored.user,
                id: $0.id,
                name: $0.name,
                status: $0.status,
                expired: $0.expired,
                expiresAt: $0.expiresAt,
                entitlements: $0.entitlements,
                limits: $0.limits,
                verifiedAt: $0.verifiedAt,
                licenseFileExpiresAt: nil
            )
        }
        return Self.refusalState(reason: refusal.reason, license: license, trial: stored.trial)
    }

    private static func refusedLicense(_ license: License) -> RefusedLicense {
        RefusedLicense(
            id: license.id,
            name: license.name,
            status: license.status,
            expired: license.expired,
            expiresAt: license.expiresAt,
            entitlements: license.entitlements,
            limits: license.limits,
            verifiedAt: license.verifiedAt
        )
    }

    private var isProcessLimitRefusal: Bool {
        if case .refused(.processLimitReached, _) = state {
            return true
        }
        return false
    }

    // A trial policy has no grace period and always expires, so the trial ends at the expiry date
    // of the license. The validation that follows confirms the end.
    private func endTrial(_ license: License) {
        schedule.waitsForLease = false
        state = .trialEnded(endedTrial(license))
    }

    private func endedTrial(_ license: License) -> License {
        License(
            licenseKey: license.licenseKey,
            user: license.user,
            id: license.id,
            name: license.name,
            status: .expired,
            expired: true,
            expiresAt: license.expiresAt,
            entitlements: license.entitlements,
            limits: license.limits,
            verifiedAt: license.verifiedAt,
            licenseFileExpiresAt: license.licenseFileExpiresAt
        )
    }

    private func checkStoredFile() -> FileOutcome {
        guard let licenseFileAlgorithm, let stored, let certificate = stored.licenseFile else {
            return .none
        }
        do {
            let contents = try open(certificate, licenseKey: stored.licenseKey, algorithm: licenseFileAlgorithm)
            let check = try contents.check(now: now, latestSeenAt: stored.latestSeenAt)
            advanceLatestSeen(to: check.latestSeenAt)
            self.stored?.trial = contents.license.trial
            // Seatify signs the license file, so the file decides whether a lease is needed.
            if contents.heartbeat.required {
                self.stored?.heartbeatInterval = contents.heartbeat.intervalSeconds
            }
            if let processHeartbeat = contents.processHeartbeat, processHeartbeat.tracked {
                self.stored?.processHeartbeatInterval = processHeartbeat.intervalSeconds
            }
            return .checked(license(from: contents, check: check, stored: stored), check)
        } catch SeatifyError.invalidLicenseFile {
            // A damaged file never passes the checks again. Only a new check-out replaces it.
            var repaired = stored
            repaired.licenseFile = nil
            self.stored = repaired
            try? store.save(repaired)
            return .none
        } catch {
            return .failed(Self.seatifyError(error))
        }
    }

    private func licenseFileContents(of license: StoredLicense) -> LicenseFileContents? {
        guard let licenseFileAlgorithm, let certificate = license.licenseFile else {
            return nil
        }
        return try? open(certificate, licenseKey: license.licenseKey, algorithm: licenseFileAlgorithm)
    }

    private func checkedOutFile(_ checkOut: LicenseCheckOut, licenseKey: String, algorithm: LicenseFileAlgorithm) throws -> String {
        guard let certificate = checkOut.licenseFile else {
            throw SeatifyError.unreadableAnswer
        }
        _ = try open(certificate, licenseKey: licenseKey, algorithm: algorithm)
        return certificate
    }

    private func open(_ certificate: String, licenseKey: String, algorithm: LicenseFileAlgorithm) throws -> LicenseFileContents {
        try LicenseFile.open(
            certificate,
            licenseKey: licenseKey,
            signingKeys: signingKeys,
            algorithm: algorithm,
            deviceIdentity: client.deviceIdentity
        )
    }

    private func license(from contents: LicenseFileContents, check: LicenseFileCheck, stored: StoredLicense) -> License {
        License(
            licenseKey: stored.licenseKey,
            user: stored.user,
            id: contents.license.id,
            name: contents.license.name,
            status: check.status,
            expired: check.expired,
            expiresAt: contents.license.expiresAt,
            entitlements: contents.entitlements,
            limits: contents.limits,
            verifiedAt: contents.meta.issuedAt,
            licenseFileExpiresAt: contents.meta.expiresAt
        )
    }

    private func license(from check: LicenseCheck, stored: StoredLicense) throws -> License {
        guard let license = check.license, let status = check.status, let limits = check.limits else {
            throw SeatifyError.unreadableAnswer
        }

        var licenseFileExpiresAt: Date?
        if let licenseFileAlgorithm, let certificate = stored.licenseFile {
            licenseFileExpiresAt = try? open(certificate, licenseKey: stored.licenseKey, algorithm: licenseFileAlgorithm).meta.expiresAt
        }

        return License(
            licenseKey: stored.licenseKey,
            user: stored.user,
            id: license.id,
            name: license.name,
            status: status,
            expired: check.expired,
            expiresAt: license.expiresAt,
            entitlements: check.entitlements,
            limits: limits,
            verifiedAt: check.signedAt,
            licenseFileExpiresAt: licenseFileExpiresAt
        )
    }

    @discardableResult
    private func advanceLatestSeen(to date: Date) -> Bool {
        guard let latestSeenAt = stored?.latestSeenAt, date > latestSeenAt else {
            return false
        }
        stored?.latestSeenAt = date
        return true
    }

    private func persist() throws {
        guard let stored else {
            return
        }
        do {
            try store.save(stored)
        } catch {
            state = .storageUnavailable(status: Self.keychainStatus(of: error))
            throw error
        }
    }

    private static func refusal(_ reason: LicenseReason?) -> SeatifyError {
        reason.map { .licenseRefused(reason: $0) } ?? .unreadableAnswer
    }

    private static func isStorageFailure(_ error: any Error) -> Bool {
        if case .storageUnavailable = error as? SeatifyError {
            return true
        }
        return false
    }

    private static func keychainStatus(of error: any Error) -> Int32 {
        if case .storageUnavailable(let status) = error as? SeatifyError {
            return status
        }
        return errSecInternalError
    }

    // Only a custom DeviceIdentity throws an error that is not a SeatifyError.
    private static func seatifyError(_ error: any Error) -> SeatifyError {
        error as? SeatifyError ?? .fingerprintUnavailable(status: 0)
    }
}
