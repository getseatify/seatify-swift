@testable import Seatify

@available(macOS 14, iOS 17, *)
extension LicenseManager.State {
    var refusalReason: LicenseReason? {
        if case .refused(let reason, _) = self {
            return reason
        }
        return nil
    }
}
