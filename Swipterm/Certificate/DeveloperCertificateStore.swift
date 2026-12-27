#if DEBUG || SIDELOAD
    import Foundation
    import Perception
    import UIKit

    @Perceptible
    final class DeveloperCertificateStore {
        nonisolated enum Status {
            case notConfigured
            case valid
            case expired
            case teamMismatch
        }

        private nonisolated static let preferenceKey = "developerCertificate"
        private static let callbackScheme = "swipterm"
        private static let callbackHost = "certificate"
        private static let sideStoreURL: URL = {
            var components = URLComponents()
            components.scheme = "sidestore"
            components.host = "certificate"
            components.queryItems = [URLQueryItem(
                name: "callback_template",
                value: "\(callbackScheme)://\(callbackHost)?cert=$(BASE64_CERT)&password=$(PASSWORD)"
            )]
            return components.url!
        }()

        private(set) var certificate: DeveloperCertificate?
        private(set) var loadFailure: (any Error)?
        private(set) var importRevision = 0
        var importFailure: String?

        init() {
            do {
                certificate = try Self.load()
            } catch {
                loadFailure = error
                AlertState.report(String(localized: "Couldn’t Read Developer Certificate"), error: error)
            }
        }

        var status: Status {
            Self.status(of: certificate)
        }

        var canImportFromSideStore: Bool {
            UIApplication.shared.canOpenURL(Self.sideStoreURL)
        }

        func importFromSideStore() {
            UIApplication.shared.open(Self.sideStoreURL) { opened in
                if !opened {
                    self.importFailure = String(localized: "iOS couldn’t open SideStore.")
                }
            }
        }

        func handleCallback(_ url: URL) {
            guard url.scheme == Self.callbackScheme, url.host == Self.callbackHost else { return }
            guard let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                  let encoded = items.first(where: { $0.name == "cert" })?.value, !encoded.isEmpty
            else {
                importFailure = "SideStore certificate callback: missing cert parameter"
                return
            }
            guard let pkcs12 = Data(base64Encoded: encoded) else {
                importFailure = "SideStore certificate callback: invalid Base64 in cert parameter"
                return
            }
            guard let password = items.first(where: { $0.name == "password" })?.value else {
                importFailure = "SideStore certificate callback: missing password parameter"
                return
            }
            importCertificate(pkcs12, password: password)
        }

        func importCertificate(_ pkcs12: Data, password: String) {
            do {
                try saveImportedCertificate(pkcs12, password: password)
            } catch {
                importFailure = error.diagnosticMessage
            }
        }

        func saveImportedCertificate(_ pkcs12: Data, password: String) throws {
            let certificate = try DeveloperCertificate(
                pkcs12: pkcs12,
                password: password,
                teamIdentifier: AppSigning.teamIdentifier
            )
            guard certificate.expirationDate > Date() else { throw DarwinExtensionError.expiredCertificate }
            try AppDatabase.preferences.update(certificate, for: Self.preferenceKey)
            self.certificate = certificate
            loadFailure = nil
            importRevision += 1
        }

        func delete() throws {
            try AppDatabase.preferences.update(nil, for: Self.preferenceKey)
            certificate = nil
            loadFailure = nil
        }

        nonisolated static func status(of certificate: DeveloperCertificate?) -> Status {
            guard let certificate else {
                return .notConfigured
            }
            if certificate.teamIdentifier != AppSigning.teamIdentifier {
                return .teamMismatch
            }
            return certificate.expirationDate > Date() ? .valid : .expired
        }

        nonisolated static func load() throws -> DeveloperCertificate? {
            try AppDatabase.preferences.read(DeveloperCertificate.self, for: preferenceKey)
        }
    }
#endif
