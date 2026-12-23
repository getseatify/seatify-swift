/// The person who uses a license. A claim sends the user when the policy binds users.
///
/// Seatify writes the email address and the name only into empty properties of the user. A
/// later claim never changes a value that is already set.
public struct LicenseUser: Sendable, Equatable {
    /// The user ID from your own system. The License API compares the reference as an exact string.
    /// The License API accepts up to 191 characters.
    public var externalRef: String

    /// The email address of the person.
    public var email: String?

    /// The first name of the person.
    public var firstName: String?

    /// The last name of the person.
    public var lastName: String?

    /// - Parameters:
    ///   - externalRef: The user ID from your own system. Use the same value every time.
    ///   - email: The email address of the person.
    ///   - firstName: The first name of the person.
    ///   - lastName: The last name of the person.
    public init(externalRef: String, email: String? = nil, firstName: String? = nil, lastName: String? = nil) {
        self.externalRef = externalRef
        self.email = email
        self.firstName = firstName
        self.lastName = lastName
    }
}

/// The earlier name of ``LicenseUser``.
@available(*, deprecated, renamed: "LicenseUser")
public typealias Customer = LicenseUser
