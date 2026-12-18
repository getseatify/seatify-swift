import CryptoKit
import Foundation

struct ResponseVerifier: Sendable {
    static let signedHeaders = "(request-target) host date digest seatify-nonce"

    let publicKeys: [String: Data]
    let maximumClockSkew: TimeInterval?

    init(signingKeys: [String: String], maximumClockSkew: TimeInterval?) throws {
        var publicKeys: [String: Data] = [:]
        for (id, encodedKey) in signingKeys {
            guard let keyData = Data(base64Encoded: encodedKey),
                  (try? Curve25519.Signing.PublicKey(rawRepresentation: keyData)) != nil
            else { throw SeatifyError.invalidSigningKey(id: id) }
            publicKeys[id] = keyData
        }
        self.publicKeys = publicKeys
        self.maximumClockSkew = maximumClockSkew
    }

    func verify(_ data: Data, of response: HTTPURLResponse, to request: URLRequest, nonce: String, now: Date) throws -> Date {
        // The digest is computed from the received bytes, and the signing string is built from the
        // request that was sent. Only the date is taken from the answer.
        let digest = "sha-256=" + Data(SHA256.hash(data: data)).base64EncodedString()
        guard response.value(forHTTPHeaderField: "Digest") == digest,
              let header = response.value(forHTTPHeaderField: "Seatify-Signature"),
              let parameters = Self.parameters(of: header),
              parameters["algorithm"] == "ed25519",
              parameters["headers"] == Self.signedHeaders,
              let keyData = parameters["keyid"].flatMap({ publicKeys[$0] }),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let signature = parameters["signature"].flatMap({ Data(base64Encoded: $0) }),
              let date = response.value(forHTTPHeaderField: "Date"),
              let signedAt = Self.parseHTTPDate(date),
              case let (requestTarget, host)? = Self.requestTargetAndHost(of: request)
        else { throw SeatifyError.invalidSignature }

        let signingString = [
            "(request-target): \(requestTarget)",
            "host: \(host)",
            "date: \(date)",
            "digest: \(digest)",
            "seatify-nonce: \(nonce)",
        ].joined(separator: "\n")

        guard publicKey.isValidSignature(signature, for: Data(signingString.utf8)) else {
            throw SeatifyError.invalidSignature
        }

        if let maximumClockSkew, abs(signedAt.timeIntervalSince(now)) > maximumClockSkew {
            throw SeatifyError.clockMismatch(signedAt: signedAt)
        }

        return signedAt
    }

    private static func parameters(of header: String) -> [String: String]? {
        var parameters: [String: String] = [:]
        for parameter in header.split(separator: ",", omittingEmptySubsequences: false).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            guard let separator = parameter.firstIndex(of: "=") else { return nil }
            let value = parameter[parameter.index(after: separator)...]
            guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
            parameters[String(parameter[..<separator])] = String(value.dropFirst().dropLast())
        }
        return parameters
    }

    private static func requestTargetAndHost(of request: URLRequest) -> (String, String)? {
        guard let url = request.url,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var host = components.percentEncodedHost
        else { return nil }

        // The API signs the Host header that it received, and URLSession puts a port that is not
        // the default one in that header.
        if let port = components.port {
            host += ":\(port)"
        }

        var requestTarget = (request.httpMethod ?? "GET").lowercased() + " " + components.percentEncodedPath
        if let query = components.percentEncodedQuery {
            requestTarget += "?" + query
        }

        return (requestTarget, host)
    }

    static func parseHTTPDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: value)
    }
}
