struct LicenseRequestBody: Encodable {
    struct DeviceBody: Encodable {
        let fingerprint: String
        let hostname: String?
    }

    struct CustomerBody: Encodable {
        let externalRef: String
        let email: String?
        let firstName: String?
        let lastName: String?

        enum CodingKeys: String, CodingKey {
            case externalRef = "external_ref"
            case email
            case firstName = "first_name"
            case lastName = "last_name"
        }
    }

    struct ProcessBody: Encodable {
        let pid: String
    }

    let key: String
    let device: DeviceBody
    let customer: CustomerBody?
    let process: ProcessBody?

    init(key: String, device: Device, customer: Customer?, processID: String? = nil) {
        self.key = key
        self.device = DeviceBody(fingerprint: device.fingerprint, hostname: device.hostname)
        self.customer = customer.map {
            CustomerBody(externalRef: $0.externalRef, email: $0.email, firstName: $0.firstName, lastName: $0.lastName)
        }
        self.process = processID.map { ProcessBody(pid: $0) }
    }
}
