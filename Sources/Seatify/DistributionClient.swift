import CryptoKit
import Foundation

/// A client of the Distribution API.
///
/// The client sends a new nonce and the key ID of the signing key with every request. It verifies
/// the signature of every answer before it decodes the answer.
///
/// ```swift
/// let client = try DistributionClient(
///     productID: "<product id>",
///     signingKeyID: "<key id>",
///     signingKeys: ["<key id>": "<public key in Base64>"]
/// )
/// let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
/// let check = try await client.checkForUpdate(version: version, licenseKey: licenseKey)
/// ```
public struct DistributionClient: Sendable {
    let productID: String
    let signingKeyID: String
    let baseURL: URL
    let verifier: ResponseVerifier
    let transport: any HTTPTransport
    let makeNonce: @Sendable () -> String
    let now: @Sendable () -> Date

    /// Creates a client.
    ///
    /// - Parameters:
    ///   - productID: The ID of the product.
    ///   - signingKeyID: The key ID that the client sends in `Seatify-Signing-Key`. Seatify signs
    ///     the answers with this key. Use the ID of the newest key in `signingKeys`.
    ///   - signingKeys: The embedded public keys. Each key ID maps to an Ed25519 public key in
    ///     Base64. Keep an old key in the map after a rotation, because a file keeps the signature
    ///     of the key that was active when its upload finished.
    ///   - baseURL: The address of the Distribution API.
    ///   - session: The session that sends the requests.
    ///   - maximumClockSkew: The largest difference in seconds between the signed date of an answer
    ///     and the clock of the device. The default is `nil`, and the client then does not check
    ///     the date. The signature of each answer covers the new nonce of its request, so an old
    ///     answer cannot be used again.
    /// - Throws: ``SeatifyError/invalidSigningKey(id:)`` when a key is not a Base64 Ed25519 public
    ///   key, or when `signingKeys` has no key with the ID `signingKeyID`.
    public init(
        productID: String,
        signingKeyID: String,
        signingKeys: [String: String],
        baseURL: URL = URL(string: "https://dist.seatify.dev")!,
        session: URLSession = .shared,
        maximumClockSkew: TimeInterval? = nil
    ) throws {
        try self.init(
            productID: productID,
            signingKeyID: signingKeyID,
            signingKeys: signingKeys,
            baseURL: baseURL,
            maximumClockSkew: maximumClockSkew,
            transport: URLSessionTransport(session: session),
            makeNonce: { UUID().uuidString },
            now: { Date() }
        )
    }

    init(
        productID: String,
        signingKeyID: String,
        signingKeys: [String: String],
        baseURL: URL,
        maximumClockSkew: TimeInterval?,
        transport: any HTTPTransport,
        makeNonce: @escaping @Sendable () -> String,
        now: @escaping @Sendable () -> Date
    ) throws {
        guard signingKeys[signingKeyID] != nil else {
            throw SeatifyError.invalidSigningKey(id: signingKeyID)
        }
        self.productID = productID
        self.signingKeyID = signingKeyID
        self.baseURL = baseURL
        self.verifier = try ResponseVerifier(signingKeys: signingKeys, maximumClockSkew: maximumClockSkew)
        self.transport = transport
        self.makeNonce = makeNonce
        self.now = now
    }

    /// Asks which release the application should install instead of the version that it runs.
    ///
    /// The check offers the newest release with a higher version that has a file for the
    /// platform and the architecture. It never offers a lower version. The check does not claim
    /// the license.
    ///
    /// The check does not name the device. To show the device in the activity of the license, use
    /// ``checkForUpdate(version:licenseKey:device:channel:constraint:platform:arch:filetype:)``.
    ///
    /// - Parameters:
    ///   - version: The semantic version that the application runs, such as `1.1.0` or
    ///     `1.2.0-beta.1`, without a `v` prefix.
    ///   - licenseKey: The license key of the user. A `licensed` product requires a key. Pass
    ///     `nil` for an `open` product.
    ///   - channel: The channel that the check uses. The check sees this channel and every more
    ///     stable channel. Pass `nil` to use the channel of `version`.
    ///   - constraint: A major version, such as `2`, or a major and minor version, such as `2.1`.
    ///     The check then offers only versions on this line.
    ///   - platform: The platform of the file. The default is the platform of the running build.
    ///   - arch: The architecture of the file. The default is the architecture of the running
    ///     build. Pass `nil` for both `platform` and `arch` to match files of every platform.
    ///   - filetype: The file type, such as `dmg` or `zip`. Use it when a release has several files
    ///     for one platform and architecture.
    /// - Returns: The update check. Decide on ``UpdateCheck/valid``. A refused license is not an
    ///   error.
    /// - Throws: A ``SeatifyError``. ``SeatifyError/invalidLicenseKey(message:)`` means that the
    ///   key is missing or not known. ``SeatifyError/productNotFound`` means that no product has
    ///   the product ID of the client.
    public func checkForUpdate(
        version: String,
        licenseKey: String? = nil,
        channel: ReleaseChannel? = nil,
        constraint: String? = nil,
        platform: Platform? = .current,
        arch: Architecture? = .current,
        filetype: String? = nil
    ) async throws -> UpdateCheck {
        try await checkForUpdate(
            version: version,
            licenseKey: licenseKey,
            device: nil,
            channel: channel,
            constraint: constraint,
            platform: platform,
            arch: arch,
            filetype: filetype
        )
    }

    /// Asks which release the application should install instead of the version that it runs, and
    /// names the device that asks.
    ///
    /// The check offers the newest release with a higher version that has a file for the
    /// platform and the architecture. It never offers a lower version. The check does not claim
    /// the license.
    ///
    /// - Parameters:
    ///   - version: The semantic version that the application runs, such as `1.1.0` or
    ///     `1.2.0-beta.1`, without a `v` prefix.
    ///   - licenseKey: The license key of the user. A `licensed` product requires a key. Pass
    ///     `nil` for an `open` product.
    ///   - device: The device that the application claims the license with, such as
    ///     `try? SystemDeviceIdentity().device()`. The activity of the license then shows the device
    ///     when the device has an active binding on the license. The device never changes the
    ///     answer. The check sends only the fingerprint, and it sends the fingerprint only with a
    ///     license key. A fingerprint with characters other than printable ASCII is not sent. Pass
    ///     `nil` to send no device.
    ///   - channel: The channel that the check uses. The check sees this channel and every more
    ///     stable channel. Pass `nil` to use the channel of `version`.
    ///   - constraint: A major version, such as `2`, or a major and minor version, such as `2.1`.
    ///     The check then offers only versions on this line.
    ///   - platform: The platform of the file. The default is the platform of the running build.
    ///   - arch: The architecture of the file. The default is the architecture of the running
    ///     build. Pass `nil` for both `platform` and `arch` to match files of every platform.
    ///   - filetype: The file type, such as `dmg` or `zip`. Use it when a release has several files
    ///     for one platform and architecture.
    /// - Returns: The update check. Decide on ``UpdateCheck/valid``. A refused license is not an
    ///   error.
    /// - Throws: A ``SeatifyError``. ``SeatifyError/invalidLicenseKey(message:)`` means that the
    ///   key is missing or not known. ``SeatifyError/productNotFound`` means that no product has
    ///   the product ID of the client.
    public func checkForUpdate(
        version: String,
        licenseKey: String? = nil,
        device: Device?,
        channel: ReleaseChannel? = nil,
        constraint: String? = nil,
        platform: Platform? = .current,
        arch: Architecture? = .current,
        filetype: String? = nil
    ) async throws -> UpdateCheck {
        let parameters = [
            ("version", version),
            ("channel", channel?.rawValue),
            ("constraint", constraint),
            ("platform", platform?.rawValue),
            ("arch", arch?.rawValue),
            ("filetype", filetype),
        ]

        // The API reads a plus sign in a query as a space. The plus sign of build metadata, such
        // as 2.1.0+42, must therefore be encoded.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")

        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1/products/\(productID)/update"),
            resolvingAgainstBaseURL: false
        )!
        components.percentEncodedQuery = parameters
            .compactMap { name, value in value.map { "\(name)=\($0.addingPercentEncoding(withAllowedCharacters: allowed)!)" } }
            .joined(separator: "&")

        let (body, signedAt) = try await send(components.url!, licenseKey: licenseKey, fingerprint: device?.fingerprint, as: UpdateCheckBody.self)
        return UpdateCheck(valid: body.valid, reason: body.reason, current: body.current, update: body.update, signedAt: signedAt)
    }

    /// Returns the address of the Sparkle appcast of the product for macOS.
    ///
    /// The method sends no request. Return the address from `feedURLString(for:)` of the Sparkle
    /// updater delegate. For a `licensed` product, put the license key in the `httpHeaders` of the
    /// updater under `Seatify-License-Key`. Set the header only while the state of the
    /// ``LicenseManager`` is `licensed` or `trial`, and remove the header in every other state. The
    /// Distribution API refuses a key that it does not know. It also refuses a suspended license,
    /// and an expired license that does not use Perpetual fallback, also for an `open` product.
    /// The appcast is not signed by Seatify. Sparkle
    /// checks the file with its own EdDSA key.
    ///
    /// To show the device in the activity of the license, also set `Seatify-Device-Fingerprint` in
    /// the `httpHeaders`, next to the license key. Use the fingerprint of the device that the
    /// application claims the license with. Leave this header out when the fingerprint cannot be
    /// read. Do not put the fingerprint in the URL.
    ///
    /// - Parameters:
    ///   - version: The semantic version that the application runs, such as `1.1.0` or
    ///     `1.2.0-beta.1`, without a `v` prefix. The appcast then follows the channel of this
    ///     version. Pass `nil` to get the newest release of the channel.
    ///   - channel: The channel of the appcast. The appcast sees this channel and every more stable
    ///     channel. Pass `nil` to use the channel of `version`, or `stable` without a version.
    ///   - constraint: A major version, such as `2`, or a major and minor version, such as `2.1`.
    ///     The appcast then offers only versions on this line.
    ///   - arch: The architecture of the file. The default is the architecture of the running
    ///     build. A `universal` file matches every architecture. Pass `nil` to match files of every
    ///     architecture.
    ///   - filetype: The file type, such as `zip` or `dmg`. Use it when a release has several files
    ///     for macOS.
    public func appcastURL(
        version: String? = nil,
        channel: ReleaseChannel? = nil,
        constraint: String? = nil,
        arch: Architecture? = .current,
        filetype: String? = nil
    ) -> URL {
        let parameters = [
            ("platform", Platform.darwin.rawValue),
            ("version", version),
            ("channel", channel?.rawValue),
            ("constraint", constraint),
            ("arch", arch?.rawValue),
            ("filetype", filetype),
        ]

        // The API reads a plus sign in a query as a space. The plus sign of build metadata, such
        // as 2.1.0+42, must therefore be encoded.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=")

        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1/products/\(productID)/appcast.xml"),
            resolvingAgainstBaseURL: false
        )!
        components.percentEncodedQuery = parameters
            .compactMap { name, value in value.map { "\(name)=\($0.addingPercentEncoding(withAllowedCharacters: allowed)!)" } }
            .joined(separator: "&")

        return components.url!
    }

    /// Checks that a downloaded file is the file of the artifact and that Seatify signed it.
    ///
    /// The method computes the SHA-256 of the file and compares it with ``Artifact/sha256``. Then
    /// it checks ``Artifact/signature`` with the embedded key that ``Artifact/signingKeyID``
    /// names. The method reads the whole file, so it can take a few seconds for a large file.
    ///
    /// - Parameters:
    ///   - artifact: The artifact from the update check.
    ///   - fileURL: The location of the downloaded file.
    /// - Throws: ``SeatifyError/invalidArtifact`` when the file fails a check. Delete the file,
    ///   and do not install it. The method also throws the error of reading the file.
    public func verify(_ artifact: Artifact, fileAt fileURL: URL) async throws {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hash = SHA256()
        while let chunk = try autoreleasepool(invoking: { try handle.read(upToCount: 1 << 20) }), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        let sha256 = hash.finalize().map { String(format: "%02x", $0) }.joined()

        guard sha256 == artifact.sha256,
              let keyData = verifier.publicKeys[artifact.signingKeyID],
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let signature = Data(base64Encoded: artifact.signature),
              publicKey.isValidSignature(signature, for: Data("artifact/\(sha256)".utf8))
        else { throw SeatifyError.invalidArtifact }
    }

    private func send<Answer: Decodable>(
        _ url: URL,
        licenseKey: String?,
        fingerprint: String?,
        as: Answer.Type
    ) async throws -> (Answer, Date) {
        let nonce = makeNonce()

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        if let licenseKey {
            request.setValue(licenseKey, forHTTPHeaderField: "Seatify-License-Key")

            // The License API trims the fingerprint of a claim. The Distribution API refuses a
            // request with a control character in a header, and URLSession changes characters
            // outside ASCII.
            let fingerprint = fingerprint?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if (1...1024).contains(fingerprint.utf8.count), fingerprint.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) {
                request.setValue(fingerprint, forHTTPHeaderField: "Seatify-Device-Fingerprint")
            }
        }
        request.setValue(signingKeyID, forHTTPHeaderField: "Seatify-Signing-Key")
        request.setValue(nonce, forHTTPHeaderField: "Seatify-Nonce")
        request.setValue("seatify-swift/\(sdkVersion)", forHTTPHeaderField: "User-Agent")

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
            return (try LicenseClient.decoder.decode(Answer.self, from: data), signedAt)
        } catch {
            throw SeatifyError.unreadableAnswer
        }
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
            return .invalidLicenseKey(message: message)
        case 404:
            return .productNotFound
        case 429:
            let retryAfter = response.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0) }
            return .rateLimited(retryAfter: retryAfter)
        default:
            return .unexpectedStatus(status: response.statusCode, message: message)
        }
    }
}
