import Foundation

/// A client of the License API.
///
/// The client sends the publishable key, a new nonce and the key ID of the signing key with every
/// request. It verifies the signature of every answer before it decodes the answer.
///
/// ```swift
/// let client = try LicenseClient(
///     publishableKey: "sfy_pk_...",
///     signingKeyID: "<key id>",
///     signingKeys: ["<key id>": "<public key in Base64>"]
/// )
/// let ping = try await client.ping()
/// ```
public struct LicenseClient: Sendable {
    let publishableKey: String
    let signingKeyID: String
    let baseURL: URL
    let deviceIdentity: any DeviceIdentity
    let deviceDetails: DeviceDetails
    let verifier: ResponseVerifier
    let transport: any HTTPTransport
    let makeNonce: @Sendable () -> String
    let now: @Sendable () -> Date

    /// Creates a client that sends the ``DeviceDetails/platform`` and the
    /// ``DeviceDetails/application`` details.
    ///
    /// - Parameters:
    ///   - publishableKey: The publishable key of the product.
    ///   - signingKeyID: The key ID that the client sends in `Seatify-Signing-Key`. Seatify signs
    ///     the answers with this key. Use the ID of the newest key in `signingKeys`.
    ///   - signingKeys: The embedded public keys. Each key ID maps to an Ed25519 public key in
    ///     Base64. Keep an old key in the map after a rotation.
    ///   - baseURL: The address of the License API.
    ///   - deviceIdentity: The source of the device that the client sends. The default is
    ///     ``SystemDeviceIdentity``.
    ///   - session: The session that sends the requests.
    ///   - maximumClockSkew: The largest difference in seconds between the signed date of an answer
    ///     and the clock of the device. The default is `nil`, and the client then does not check
    ///     the date. The signature of each answer covers the new nonce of its request, so an old
    ///     answer cannot be used again.
    /// - Throws: ``SeatifyError/invalidSigningKey(id:)`` when a key is not a Base64 Ed25519 public
    ///   key, or when `signingKeys` has no key with the ID `signingKeyID`.
    public init(
        publishableKey: String,
        signingKeyID: String,
        signingKeys: [String: String],
        baseURL: URL = URL(string: "https://license.seatify.dev")!,
        deviceIdentity: any DeviceIdentity = SystemDeviceIdentity(),
        session: URLSession = .shared,
        maximumClockSkew: TimeInterval? = nil
    ) throws {
        try self.init(
            publishableKey: publishableKey,
            signingKeyID: signingKeyID,
            signingKeys: signingKeys,
            baseURL: baseURL,
            deviceIdentity: deviceIdentity,
            deviceDetails: [.platform, .application],
            session: session,
            maximumClockSkew: maximumClockSkew
        )
    }

    /// Creates a client that sends the given device details.
    ///
    /// - Parameters:
    ///   - publishableKey: The publishable key of the product.
    ///   - signingKeyID: The key ID that the client sends in `Seatify-Signing-Key`. Seatify signs
    ///     the answers with this key. Use the ID of the newest key in `signingKeys`.
    ///   - signingKeys: The embedded public keys. Each key ID maps to an Ed25519 public key in
    ///     Base64. Keep an old key in the map after a rotation.
    ///   - baseURL: The address of the License API.
    ///   - deviceIdentity: The source of the device that the client sends. The default is
    ///     ``SystemDeviceIdentity``.
    ///   - deviceDetails: The details that the client sends about the device and the application.
    ///     Pass an empty set to send no details.
    ///   - session: The session that sends the requests.
    ///   - maximumClockSkew: The largest difference in seconds between the signed date of an answer
    ///     and the clock of the device. The default is `nil`, and the client then does not check
    ///     the date. The signature of each answer covers the new nonce of its request, so an old
    ///     answer cannot be used again.
    /// - Throws: ``SeatifyError/invalidSigningKey(id:)`` when a key is not a Base64 Ed25519 public
    ///   key, or when `signingKeys` has no key with the ID `signingKeyID`.
    public init(
        publishableKey: String,
        signingKeyID: String,
        signingKeys: [String: String],
        baseURL: URL = URL(string: "https://license.seatify.dev")!,
        deviceIdentity: any DeviceIdentity = SystemDeviceIdentity(),
        deviceDetails: DeviceDetails,
        session: URLSession = .shared,
        maximumClockSkew: TimeInterval? = nil
    ) throws {
        try self.init(
            publishableKey: publishableKey,
            signingKeyID: signingKeyID,
            signingKeys: signingKeys,
            baseURL: baseURL,
            deviceIdentity: deviceIdentity,
            deviceDetails: deviceDetails,
            maximumClockSkew: maximumClockSkew,
            transport: URLSessionTransport(session: session),
            makeNonce: { UUID().uuidString },
            now: { Date() }
        )
    }

    init(
        publishableKey: String,
        signingKeyID: String,
        signingKeys: [String: String],
        baseURL: URL,
        deviceIdentity: any DeviceIdentity,
        deviceDetails: DeviceDetails = [],
        maximumClockSkew: TimeInterval?,
        transport: any HTTPTransport,
        makeNonce: @escaping @Sendable () -> String,
        now: @escaping @Sendable () -> Date
    ) throws {
        guard signingKeys[signingKeyID] != nil else {
            throw SeatifyError.invalidSigningKey(id: signingKeyID)
        }
        self.publishableKey = publishableKey
        self.signingKeyID = signingKeyID
        self.baseURL = baseURL
        self.deviceIdentity = deviceIdentity
        self.deviceDetails = deviceDetails
        self.verifier = try ResponseVerifier(signingKeys: signingKeys, maximumClockSkew: maximumClockSkew)
        self.transport = transport
        self.makeNonce = makeNonce
        self.now = now
    }

    /// Checks that the publishable key is valid and that the License API can be reached.
    ///
    /// - Returns: The product of the publishable key.
    /// - Throws: A ``SeatifyError``. ``SeatifyError/invalidPublishableKey(message:)`` means that
    ///   no product has the key.
    public func ping() async throws -> Ping {
        let (body, signedAt) = try await send("GET", path: "v1/ping", as: PingBody.self)
        return Ping(product: body.product, signedAt: signedAt)
    }

    /// Claims the license for the user and the device.
    ///
    /// The policy of the license decides what the claim binds. A claim can take a seat for the
    /// user, bind the device, or both. The License API ignores a user or a device that the
    /// policy does not bind, so the application can send both in every claim.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the user entered.
    ///   - user: The person who uses the license. The claim answers
    ///     ``LicenseReason/customerRequired`` when the policy binds users and `user` is
    ///     `nil`.
    ///   - device: The device to bind. Pass `nil` to use the device identity of the client.
    /// - Returns: The license check. Decide on ``LicenseCheck/valid``. A refused claim is not an
    ///   error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func claim(licenseKey: String, user: LicenseUser? = nil, device: Device? = nil) async throws -> LicenseCheck {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device(), user: user, details: SystemDetails(deviceDetails))
        let (body, signedAt) = try await send("POST", path: "v1/licenses/claim", body: request, as: LicenseCheckBody.self)
        return LicenseCheck(body, signedAt: signedAt)
    }

    /// The earlier name of ``claim(licenseKey:user:device:)``.
    @available(*, deprecated, renamed: "claim(licenseKey:user:device:)")
    public func claim(licenseKey: String, customer: LicenseUser?, device: Device? = nil) async throws -> LicenseCheck {
        try await claim(licenseKey: licenseKey, user: customer, device: device)
    }

    /// Checks that the license can be used on the device.
    ///
    /// Validate the license on each start. When the policy binds devices, the device must claim
    /// the license first. A validation does not start the heartbeat lease again.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the device claimed.
    ///   - device: The device to check. Pass `nil` to use the device identity of the client.
    /// - Returns: The license check. Decide on ``LicenseCheck/valid``. A refused validation is not
    ///   an error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func validate(licenseKey: String, device: Device? = nil) async throws -> LicenseCheck {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device(), details: SystemDetails(deviceDetails))
        let (body, signedAt) = try await send("POST", path: "v1/licenses/validate", body: request, as: LicenseCheckBody.self)
        return LicenseCheck(body, signedAt: signedAt)
    }

    /// Starts the heartbeat lease of the device again.
    ///
    /// Send a heartbeat every ``LicenseCheck/Heartbeat/intervalSeconds`` while the application
    /// runs. When the lease ends, Seatify releases the device, and the heartbeat answers
    /// ``LicenseReason/notClaimed``. The application must then claim the license again.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the device claimed.
    ///   - device: The device that claimed the license. Pass `nil` to use the device identity of
    ///     the client.
    /// - Returns: The license check. Its ``LicenseCheck/entitlements`` array is always empty. A
    ///   refused heartbeat is not an error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func heartbeat(licenseKey: String, device: Device? = nil) async throws -> LicenseCheck {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device(), details: SystemDetails(deviceDetails))
        let (body, signedAt) = try await send("POST", path: "v1/licenses/heartbeat", body: request, as: LicenseCheckBody.self)
        return LicenseCheck(body, signedAt: signedAt)
    }

    /// Starts a trial of the product on the device, or returns the trial that the device already
    /// started.
    ///
    /// The product needs a trial, which the vendor sets up in the Seatify dashboard. Seatify
    /// creates a trial license, claims the license for the device and answers with the license key.
    /// Each device gets one trial of the product. A second start on the same device returns the
    /// same license key and the same expiry date, also after the application is installed again.
    /// Store the license key. Then validate the key and check out a license file as for any other
    /// license.
    ///
    /// The start needs a network. The device of a trial license cannot be released.
    ///
    /// - Parameters:
    ///   - user: The person who starts the trial, or `nil`. Seatify stores the user on the
    ///     trial license when the trial is created. A trial takes no seat.
    ///   - device: The device of the trial. Pass `nil` to use the device identity of the client.
    /// - Returns: The trial start. Decide on ``LicenseCheck/valid`` of ``TrialStart/check``. The
    ///   start answers ``LicenseReason/trialNotEnabled`` when the product has no trial or does not
    ///   allow new trials, and ``LicenseReason/trialLimitReached`` when the vendor has reached the
    ///   trial limit of its plan. An ended trial answers ``LicenseReason/expired``. A refused start
    ///   is not an error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func startTrial(user: LicenseUser? = nil, device: Device? = nil) async throws -> TrialStart {
        let request = TrialStartRequestBody(device: try device ?? deviceIdentity.device(), user: user, details: SystemDetails(deviceDetails))
        let (body, signedAt) = try await send("POST", path: "v1/licenses/start-trial", body: request, as: TrialStartBody.self)
        return TrialStart(licenseKey: body.key, check: LicenseCheck(body.check, signedAt: signedAt))
    }

    /// The earlier name of ``startTrial(user:device:)``.
    @available(*, deprecated, renamed: "startTrial(user:device:)")
    public func startTrial(customer: LicenseUser?, device: Device? = nil) async throws -> TrialStart {
        try await startTrial(user: customer, device: device)
    }

    /// Removes the binding of the device from the license. The device slot is then free for
    /// another device.
    ///
    /// Release the license when the user signs out or moves the license to another device. The
    /// release also works on an expired or suspended license. The seat of the user stays. The
    /// release of a trial license answers ``LicenseReason/releaseNotAllowed``.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the device claimed.
    ///   - device: The device to release. Pass `nil` to use the device identity of the client.
    /// - Returns: The result of the release. A refused release is not an error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func release(licenseKey: String, device: Device? = nil) async throws -> LicenseRelease {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device())
        let (body, signedAt) = try await send("POST", path: "v1/licenses/release", body: request, as: LicenseReleaseBody.self)
        return LicenseRelease(released: body.released, reason: body.reason, signedAt: signedAt)
    }

    /// Returns a signed license file. The application can check the license from the file when
    /// the License API cannot be reached.
    ///
    /// Check out a new file after each successful validation. The policy of the license must allow
    /// offline validation. When the policy binds devices, the device must claim the license first,
    /// and the file is valid on this device only. Seatify signs the file with the key that
    /// `signingKeyID` names.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the device claimed.
    ///   - device: The device of the file. Pass `nil` to use the device identity of the client.
    /// - Returns: The check-out. Decide on ``LicenseCheckOut/valid``. A refused check-out is not an
    ///   error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func checkOut(licenseKey: String, device: Device? = nil) async throws -> LicenseCheckOut {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device(), details: SystemDetails(deviceDetails))
        let (body, signedAt) = try await send("POST", path: "v1/licenses/check-out", body: request, as: LicenseCheckOutBody.self)
        return LicenseCheckOut(
            valid: body.valid,
            reason: body.reason,
            licenseFile: body.certificate,
            issuedAt: body.issued,
            expiresAt: body.expiresAt,
            ttl: body.ttl,
            signedAt: signedAt
        )
    }

    /// Registers this copy of the application on the device and starts the lease of the process.
    ///
    /// Spawn the process each time the application starts, after the device claimed the license.
    /// The policy must count concurrent runs. The claim shows this in
    /// ``LicenseCheck/ProcessHeartbeat/tracked``. A spawn with a process ID that is already
    /// running starts its lease again and does not take another process slot.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the device claimed.
    ///   - processID: The ID of this copy of the application on the device. The default is the
    ///     process ID from the operating system. Send the same ID in the process heartbeats and in
    ///     the exit.
    ///   - device: The device that claimed the license. Pass `nil` to use the device identity of
    ///     the client.
    /// - Returns: The license check. Its ``LicenseCheck/process`` holds the process, and its
    ///   ``LicenseCheck/entitlements`` array is always empty. The spawn answers
    ///   ``LicenseReason/processLimitReached`` when all process slots of the device are taken. A
    ///   refused spawn is not an error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func spawnProcess(
        licenseKey: String,
        processID: String = String(ProcessInfo.processInfo.processIdentifier),
        device: Device? = nil
    ) async throws -> LicenseCheck {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device(), processID: processID)
        let (body, signedAt) = try await send("POST", path: "v1/processes/spawn", body: request, as: LicenseCheckBody.self)
        return LicenseCheck(body, signedAt: signedAt)
    }

    /// Starts the lease of the process again.
    ///
    /// Send a process heartbeat every ``LicenseCheck/ProcessHeartbeat/intervalSeconds`` while the
    /// application runs. When the lease ends, the process heartbeat answers
    /// ``LicenseReason/processNotSpawned``. The application must then spawn the process again. A
    /// process heartbeat does not start the heartbeat lease of the device again.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the device claimed.
    ///   - processID: The process ID of the spawn. The default is the process ID from the
    ///     operating system.
    ///   - device: The device that claimed the license. Pass `nil` to use the device identity of
    ///     the client.
    /// - Returns: The license check. Its ``LicenseCheck/process`` holds the process with the end of
    ///   the new lease. Its ``LicenseCheck/entitlements`` array is always empty. A refused process
    ///   heartbeat is not an error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func processHeartbeat(
        licenseKey: String,
        processID: String = String(ProcessInfo.processInfo.processIdentifier),
        device: Device? = nil
    ) async throws -> LicenseCheck {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device(), processID: processID)
        let (body, signedAt) = try await send("POST", path: "v1/processes/heartbeat", body: request, as: LicenseCheckBody.self)
        return LicenseCheck(body, signedAt: signedAt)
    }

    /// Removes the process. The process slot is then free for another copy of the application.
    ///
    /// Report the exit when the application closes. The exit also works on an expired or
    /// suspended license. When the application stops without an exit, the slot is free after the
    /// lease of the process ends.
    ///
    /// - Parameters:
    ///   - licenseKey: The license key that the device claimed.
    ///   - processID: The process ID of the spawn. The default is the process ID from the
    ///     operating system.
    ///   - device: The device that claimed the license. Pass `nil` to use the device identity of
    ///     the client.
    /// - Returns: The result of the exit. A refused exit is not an error.
    /// - Throws: A ``SeatifyError``, or the error of the device identity.
    public func exitProcess(
        licenseKey: String,
        processID: String = String(ProcessInfo.processInfo.processIdentifier),
        device: Device? = nil
    ) async throws -> ProcessExit {
        let request = LicenseRequestBody(key: licenseKey, device: try device ?? deviceIdentity.device(), processID: processID)
        let (body, signedAt) = try await send("POST", path: "v1/processes/exit", body: request, as: ProcessExitBody.self)
        return ProcessExit(exited: body.exited, reason: body.reason, signedAt: signedAt)
    }

    private func send<Answer: Decodable>(
        _ method: String,
        path: String,
        body: (any Encodable)? = nil,
        as: Answer.Type
    ) async throws -> (Answer, Date) {
        let nonce = makeNonce()

        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue(publishableKey, forHTTPHeaderField: "Seatify-Publishable-Key")
        request.setValue(signingKeyID, forHTTPHeaderField: "Seatify-Signing-Key")
        request.setValue(nonce, forHTTPHeaderField: "Seatify-Nonce")
        request.setValue("seatify-swift/\(sdkVersion)", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            // The bodies hold only strings, so the encoder does not fail in practice.
            guard let encoded = try? JSONEncoder().encode(body) else {
                throw SeatifyError.unreadableAnswer
            }
            request.httpBody = encoded
        }

        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.send(request)
        } catch let error as URLError {
            throw SeatifyError.network(error)
        } catch is CancellationError {
            throw SeatifyError.network(URLError(.cancelled))
        } catch {
            throw SeatifyError.network(URLError(.unknown, userInfo: [NSUnderlyingErrorKey: error]))
        }

        guard (200...299).contains(response.statusCode) else {
            throw Self.error(for: response, data: data)
        }

        let signedAt = try verifier.verify(data, of: response, to: request, nonce: nonce, now: now())

        do {
            return (try Self.decoder.decode(Answer.self, from: data), signedAt)
        } catch {
            throw SeatifyError.unreadableAnswer
        }
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            guard let date = parseRFC3339(value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "The date is not an RFC 3339 date.")
            }
            return date
        }
        return decoder
    }()

    // Go writes a time with fractional seconds only when the time has them, so both forms occur.
    static func parseRFC3339(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: value) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)
    }

    private struct ErrorBody: Decodable {
        let message: String
        let errors: [String: String]?
    }

    private static func error(for response: HTTPURLResponse, data: Data) -> SeatifyError {
        let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
        let message = body?.message ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)

        switch response.statusCode {
        case 400:
            return .invalidRequest(message: message, fields: body?.errors ?? [:])
        case 401:
            return .invalidPublishableKey(message: message)
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) }
            return .rateLimited(retryAfter: retryAfter)
        default:
            return .unexpectedStatus(status: response.statusCode, message: message)
        }
    }
}
