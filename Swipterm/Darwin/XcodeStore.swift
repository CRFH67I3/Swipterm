#if DEBUG || SIDELOAD
    import Foundation
    import Perception
    import SwiptermDarwin
    import SwiptermKit

    @Perceptible
    final class XcodeStore {
        private enum Failure: LocalizedError {
            case alreadyInstalling

            var errorDescription: String? {
                switch self {
                case .alreadyInstalling:
                    String(localized: "Xcode is already being installed.")
                }
            }
        }

        private(set) var installed: [DarwinXcode] = []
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
            installed = []
        }

        func runtimeDidStop() {
            container = nil
            installation?.cancel()
        }

        func refresh() async throws {
            installed = try await requireContainer().runtime.installedXcodes()
        }

        func refreshReleases() async throws {
            releases = try await XcodeRelease.available()
        }

        private func installedPath(for xcode: DarwinXcode) throws -> String {
            guard let current = installed.first(where: { $0.build == xcode.build }) else { throw POSIXError(.ENOENT) }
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
            let container = try requireContainer()
            guard !isInstalling else { throw Failure.alreadyInstalling }
            preparing = source
            defer { preparing = nil }
            let input = try await XcodeInstallation.prepare(
                source, container: container, user: containers.activeContainer!.metadata.defaultUser, authentication: authentication
            )
            try Task.checkCancellation()
            guard container === self.container else { throw ContainerError.noMachine }
            return input
        }

        func install(_ input: XcodeInstallation.Input, console: ConsoleBuffer) async throws -> DarwinXcode {
            let container = try requireContainer()
            guard !isInstalling else { throw Failure.alreadyInstalling }
            let installer = XcodeInstallation(
                input: input,
                container: container,
                user: containers.activeContainer!.metadata.defaultUser,
                console: console
            )
            let task = Task { try await installer.run() }
            installation = task
            defer { installation = nil }
            let xcode = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try? await refresh()
            return xcode
        }

        private func requireContainer() throws -> DarwinContainerRuntime {
            guard let container else { throw ContainerError.noMachine }
            return container
        }
    }
#endif
