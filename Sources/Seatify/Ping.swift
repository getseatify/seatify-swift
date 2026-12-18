import Foundation

/// The answer of ``LicenseClient/ping()``.
public struct Ping: Sendable, Equatable {
    /// The product of a publishable key.
    public struct Product: Sendable, Equatable, Decodable {
        /// The ID of the product.
        public let id: String

        /// The name of the product, such as "Atlas Server".
        public let name: String

        /// The code of the product, such as "ATLAS".
        public let code: String
    }

    /// The product that the publishable key belongs to.
    public let product: Product

    /// The date that the License API signed the answer. You can store it as the latest time that
    /// the application has seen.
    public let signedAt: Date
}

struct PingBody: Decodable {
    let product: Ping.Product
}
