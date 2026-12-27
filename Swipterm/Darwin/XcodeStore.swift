#if DEBUG || SIDELOAD
    import Foundation
    import Perception
    import SwiptermDarwin
    import SwiptermKit

    nonisolated extension DarwinVirtualMac {
        var usesAnisetteServer: Bool {
            isRegistered || !SystemAnisette.isAvailable
        }
    }

    @Perceptible
    final class XcodeStore {
        /// Apple accepts identities created by servers running the macOS software.
        nonisolated static let anisetteServers: [(value: String, description: String)] = [
            ("ani.iloader.app", "iloader"),
            ("ani3.stikstore.app", "StikStore"),
            ("mac-ani.jkcoxson.com", "jkcoxson"),
            ("new.ani.sidestore.io", "SideStore"),
        ]

        private enum Failure: LocalizedError {
            case alreadyInstalling
            case accountNotFound(String)
            case noCompatibleVersions
            case installationNotFound(String)

            var errorDescription: String? {
                switch self {
                case .alreadyInstalling:
                    String(localized: "Xcode is already being installed.")
                case let .accountNotFound(username):
                    String(localized: "“\(username)” isn’t signed in.")
                case .noCompatibleVersions:
                    "The Xcode catalog contains no compatible versions."
                case let .installationNotFound(path):
                    "No Xcode installation was found at \(path)."
                }
            }
        }

        private(set) var installed: [DarwinXcode]?
        private(set) var releases: [XcodeRelease]?
        private(set) var deleting: Set<DarwinXcode.ID> = []
        private(set) var preparing: XcodeInstallation.Source?
        private(set) var installation: Task<DarwinXcode, any Error>?
        private var container: DarwinContainerRuntime?

        @PerceptionIgnored private let containers: ContainerStore

        init(containers: ContainerStore) {
            self.containers = containers
        }

        var isAvailable: Bool {
            container != nil
        }

        var isInstalling: Bool {
            preparing != nil || installation != nil
        }

        func attach(_ runtime: any ContainerRuntime) {
            container = runtime as? DarwinContainerRuntime
            installed = nil
        }

        func runtimeDidStop() {
            container = nil
            installed = nil
            installation?.cancel()
        }

        @discardableResult
        func refresh() async throws -> [DarwinXcode] {
            let container = try requireContainer()
            let installed = try await container.runtime.installedXcodes()
            try Task.checkCancellation()
            guard container === self.container else { throw ContainerError.noMachine }
            self.installed = installed
            return installed
        }

        @discardableResult
        func refreshReleases() async throws -> [XcodeRelease] {
            let releases = try await XcodeRelease.available()
            try Task.checkCancellation()
            guard !releases.isEmpty else { throw Failure.noCompatibleVersions }
            self.releases = releases
            return releases
        }

        private func accountContext() throws -> (container: DarwinContainerRuntime, user: String) {
            let container = try requireContainer()
            guard let user = containers.activeContainer?.metadata.defaultUser else { throw ContainerError.noMachine }
            return (container, user)
        }

        func accounts() async throws -> [String] {
            let (container, user) = try accountContext()
            return try await container.runtime.xcodeAccounts(as: user)
        }

        func portal(for account: String) throws -> XcodeDeveloperPortal {
            let (container, user) = try accountContext()
            return XcodeDeveloperPortal(container: container, user: user, account: account)
        }

        func virtualMac() async throws -> DarwinVirtualMac {
            let (container, user) = try accountContext()
            return try await container.runtime.virtualMac(of: user)
        }

        func setAnisetteServer(_ server: String) async throws {
            let (container, user) = try accountContext()
            try await container.runtime.setAnisetteServer(server, for: user)
        }

        @discardableResult
        func signIn(using prompt: any AppleDeveloperPrompt, anisetteServer: String? = nil) async throws -> String {
            let (container, user) = try accountContext()
            let anisette: any AnisetteProvider
            if let anisetteServer {
                try await container.runtime.setAnisetteServer(anisetteServer, for: user)
                anisette = VirtualMacAnisette(runtime: container.runtime, user: user)
            } else {
                let mac = try await container.runtime.virtualMac(of: user)
                anisette = mac.usesAnisetteServer
                    ? VirtualMacAnisette(runtime: container.runtime, user: user)
                    : try SystemAnisette()
            }
            let credentials = try await XcodeAccountAuth.signIn(anisette: anisette, prompt: prompt)
            try Task.checkCancellation()
            try await container.runtime.saveXcodeAccount(
                username: credentials.username,
                alternateDSID: credentials.alternateDSID,
                token: credentials.token,
                as: user
            )
            return credentials.username
        }

        func signOut(_ username: String) async throws -> String {
            let (container, user) = try accountContext()
            guard let removed = try await container.runtime.removeXcodeAccount(username: username, as: user) else {
                throw Failure.accountNotFound(username)
            }
            return removed
        }

        private func installedPath(for xcode: DarwinXcode) throws -> String {
            guard let current = installed?.first(where: { $0.build == xcode.build }) else {
                throw Failure.installationNotFound(xcode.path)
            }
            return current.path
        }

        func select(_ xcode: DarwinXcode) async throws {
            try await requireContainer().runtime.selectXcode(at: installedPath(for: xcode))
            try await refresh()
        }

        func delete(_ xcode: DarwinXcode) async throws {
            deleting.insert(xcode.id)
            defer { deleting.remove(xcode.id) }
            try await requireContainer().runtime.removeXcode(at: installedPath(for: xcode))
            try await refresh()
        }

        func prepare(_ source: XcodeInstallation.Source, authentication: AppleDeveloperAuth) async throws -> XcodeInstallation.Input {
            let (container, user) = try accountContext()
            guard !isInstalling else { throw Failure.alreadyInstalling }
            preparing = source
            defer { preparing = nil }
            let input = try await XcodeInstallation.prepare(
                source, container: container, user: user, authentication: authentication
            )
            try Task.checkCancellation()
            guard container === self.container else { throw ContainerError.noMachine }
            return input
        }

        func install(_ input: XcodeInstallation.Input, console: ConsoleBuffer) async throws -> DarwinXcode {
            let (container, user) = try accountContext()
            guard !isInstalling else { throw Failure.alreadyInstalling }
            let installer = XcodeInstallation(input: input, container: container, user: user, console: console)
            let task = Task {
                let path = try await installer.run()
                try Task.checkCancellation()
                guard container === self.container else { throw ContainerError.noMachine }
                guard let xcode = try await refresh().first(where: { $0.path == path }) else {
                    throw Failure.installationNotFound(path)
                }
                return xcode
            }
            installation = task
            defer { installation = nil }
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        }

        private func requireContainer() throws -> DarwinContainerRuntime {
            guard let container else { throw ContainerError.noMachine }
            return container
        }
    }
#endif
