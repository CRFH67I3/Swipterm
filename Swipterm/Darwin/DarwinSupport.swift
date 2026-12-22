#if JAILBREAK
    import Foundation
    import SwiptermDarwin

    nonisolated struct DarwinSupport: MacOSSupport {
        static let userID: uid_t = 501
        static let groupID: gid_t = 20

        private let runs: URL
        private let previousRuns: PreviousRuns

        init?() {
            guard UnsandboxedPlatform.isActive, DarwinRuntime.isSupported else {
                return nil
            }
            runs = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("DarwinRun", isDirectory: true)
            previousRuns = PreviousRuns(directory: runs)
        }

        func createVolume(at url: URL) throws {
            _ = try DarwinDataVolume.create(at: url)
        }

        func importVolume(from archive: URL, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
            _ = try await DarwinDataVolume.create(at: url, importing: archive, progress: progress)
        }

        func exportVolume(at url: URL, to archive: URL, metadata: Data, progress: @escaping @Sendable (Double) -> Void) async throws {
            try await DarwinDataVolume(url: url).export(
                to: archive,
                adding: [ContainerStore.macOSArchiveMetadataPath: metadata],
                progress: progress
            )
        }

        func volumeSize(at url: URL) throws -> Int64 {
            try DarwinDataVolume(url: url).size
        }

        func boot(volume: URL, hostname: String) async throws -> any ContainerRuntime {
            try await start(volume, hostname: hostname)
        }

        @concurrent
        func start(_ volume: URL, hostname: String) async throws -> DarwinContainerRuntime {
            UnsandboxedPlatform.removeMemoryLimit()
            try await previousRuns.remove()
            try Task.checkCancellation()
            return try DarwinContainerRuntime(DarwinRuntime(DarwinRuntime.Configuration(
                data: volume,
                run: runs.appendingPathComponent(volume.lastPathComponent, isDirectory: true),
                hostname: hostname
            )))
        }

        @concurrent
        func createUser(_ name: String, password: String?, shell: String, in volume: URL) async throws {
            try await previousRuns.remove()
            try DarwinDataVolume(url: volume).createUser(
                name: name,
                realName: name,
                userID: Self.userID,
                groupID: Self.groupID,
                shell: shell,
                password: password,
                administrator: true
            )
        }

        private actor PreviousRuns {
            private let directory: URL
            private var areRemoved = false

            init(directory: URL) {
                self.directory = directory
            }

            func remove() throws {
                guard !areRemoved else { return }
                var directory = directory
                let fileManager = FileManager.default
                try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try directory.setResourceValues(values)
                for run in try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
                    try DarwinRuntime.cleanup(run: run)
                }
                areRemoved = true
            }
        }
    }
#endif
