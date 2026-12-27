#if DEBUG || SIDELOAD
    import Foundation
    import Perception
    import SwiptermDarwin
    import UIKit

    @Perceptible
    final class DeveloperCertificateStore {
        static let shared = DeveloperCertificateStore()

        private static let preferenceKey = "developerCertificate"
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

        @PerceptionIgnored private let validator = DeveloperCertificate.Validator()
        @PerceptionIgnored private var expiration: Task<Void, Never>?
        private var certificate: DeveloperCertificate? {
            didSet {
                expiration?.cancel()
                guard let date = certificate?.validity.upperBound else { return }
                expiration = Task {
                    try? await Task.sleep(seconds: max(0, date.timeIntervalSinceNow))
                    guard !Task.isCancelled else { return }
                    await refresh()
                }
            }
        }

        private(set) var hasStoredCertificate = false
        private(set) var revision = 0
        var importFailure: String?

        private init() {}

        var isConfigured: Bool {
            certificate?.validity.contains(Date()) == true
        }

        func refresh() async {
            let revision = revision
            if let certificate, await certificate.isUsable() { return }
            guard revision == self.revision else { return }
            let archive: DeveloperCertificate.Archive?
            do {
                archive = try AppDatabase.preferences.read(DeveloperCertificate.Archive.self, for: Self.preferenceKey)
            } catch {
                certificate = nil
                hasStoredCertificate = true
                AlertState.report(String(localized: "Couldn’t Read Developer Certificate"), error: error)
                return
            }
            hasStoredCertificate = archive != nil
            guard let archive else {
                certificate = nil
                return
            }
            let result = try? await validator.validate(archive)
            if revision == self.revision {
                certificate = result
            }
        }

        func requireSigner() async throws -> DarwinSigner {
            await refresh()
            guard let certificate, isConfigured else { throw DarwinExtensionError.missingCertificate }
            return certificate.signer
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
            Task {
                do {
                    try await saveImportedCertificate(pkcs12, password: password)
                } catch is CancellationError {
                    return
                } catch {
                    importFailure = error.diagnosticMessage
                }
            }
        }

        func saveImportedCertificate(_ pkcs12: Data, password: String) async throws {
            let revision = revision
            let archive = DeveloperCertificate.Archive(pkcs12: pkcs12, password: password)
            let validated = try await validator.validate(archive)
            try Task.checkCancellation()
            guard revision == self.revision else { throw CancellationError() }
            try AppDatabase.preferences.update(archive, for: Self.preferenceKey)
            self.revision += 1
            certificate = validated
            hasStoredCertificate = true
        }

        func delete() throws {
            try AppDatabase.preferences.update(nil, for: Self.preferenceKey)
            revision += 1
            certificate = nil
            hasStoredCertificate = false
        }
    }
#endif
