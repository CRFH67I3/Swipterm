#if DEBUG || SIDELOAD
    import Foundation
    import SwiptermDarwin

    nonisolated enum DarwinExtensionError: LocalizedError {
        case missingExtension
        case missingAppGroup
        case appGroupMismatch
        case missingCertificate
        case missingAppGroupsReply

        var errorDescription: String? {
            switch self {
            case .missingExtension:
                String(localized: "This copy of Swipterm doesn’t include the app extension that runs macOS programs.")
            case .missingAppGroup:
                String(localized: "Swipterm wasn’t signed with the App Group that macOS containers require.")
            case .appGroupMismatch:
                String(localized: "Swipterm and its app extension weren’t signed with the same App Group.")
            case .missingCertificate:
                String(localized: "macOS containers require a developer certificate.")
            case .missingAppGroupsReply:
                "DarwinWorker.appGroups: extension request ended without an XPC reply"
            }
        }
    }

    /// Runs containers in app extensions, for devices that aren’t jailbroken.
    actor DarwinExtensionBackend {
        private nonisolated let launcher = DarwinExtensionLauncher()
        private var isAppGroupVerified = false

        nonisolated var configurationFailure: DarwinExtensionError? {
            if launcher == nil {
                return .missingExtension
            }
            if AppSigning.appGroup == nil {
                return .missingAppGroup
            }
            return nil
        }

        @MainActor
        func requireConfiguration() throws {
            if let configurationFailure { throw configurationFailure }
            guard DeveloperCertificateStore.shared.isConfigured else { throw DarwinExtensionError.missingCertificate }
        }

        func makeWorkers() async throws -> DarwinWorkers {
            if let configurationFailure { throw configurationFailure }
            let signer = try await DeveloperCertificateStore.shared.requireSigner()
            let launcher = launcher!
            if !isAppGroupVerified {
                guard try await launcher.appGroups().contains(AppSigning.appGroup!.identifier) else {
                    throw DarwinExtensionError.appGroupMismatch
                }
                isAppGroupVerified = true
            }
            return try DarwinWorkers(
                launcher: launcher,
                signer: signer,
                jit: ExtensionJIT.shared,
                jitHistory: Self.caches.appendingPathComponent("DarwinJITHistory")
            )
        }

        static var caches: URL {
            AppSigning.appGroup?.containerURL.appendingPathComponent("Library/Caches", isDirectory: true)
                ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        }
    }
#endif
