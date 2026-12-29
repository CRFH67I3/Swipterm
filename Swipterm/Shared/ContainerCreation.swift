import Foundation
import GRDB
import Perception
import SwiptermKit

@Perceptible
final class ContainerCreation: Identifiable {
    nonisolated enum Request: Sendable {
        struct Creation: Sendable {
            enum System: Sendable {
                case linux(Linux)
                case macOS(MacOS)
            }

            struct Linux: Sendable {
                enum Source: Sendable {
                    case catalog(LinuxReleaseImage)
                    case localArchive(URL)
                    case remoteArchive(URL)
                    case image(OCIReference)
                }

                let source: Source
                let software: ContainerSoftware
                let kernel: ContainerKernel
            }

            struct MacOS: Sendable {
                let software: ContainerSoftware
            }

            let containerName: String
            let user: String
            let password: String?
            let system: System
        }

        case create(Creation)
        case importArchive(URL)
    }

    nonisolated struct Job: Codable, Sendable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "container_jobs"

        enum Source: Codable, Sendable {
            case catalog(LinuxReleaseImage)
            case remoteArchive(URL)
            case localArchive(bookmark: Data, name: String)
            case image(OCIReference)
            case macOS

            var displayName: String {
                switch self {
                case let .catalog(release):
                    release.displayTitle
                case let .remoteArchive(url):
                    ContainerCreation.archiveStem(of: url.lastPathComponent)
                case let .localArchive(_, name):
                    ContainerCreation.archiveStem(of: name)
                case let .image(reference):
                    reference.description
                case .macOS:
                    ContainerPlatform.macOS.displayName
                }
            }
        }

        let id: String
        let source: Source?
        let metadata: ContainerMetadata?
    }

    enum State: Equatable {
        case running
        case failed(String)
        case canceled
        case finished(Container)
    }

    nonisolated enum Failure: LocalizedError {
        case missingInit
        case missingKernel
        case notContainer

        var errorDescription: String? {
            switch self {
            case .notContainer:
                String(localized: "This archive isn’t a Swipterm container.")
            case .missingInit:
                String(localized: "This system has no init system.")
            case .missingKernel:
                String(localized: "No Linux kernel was found in this archive.")
            }
        }
    }

    let id: String
    private(set) var name: String
    let activatesWhenFinished: Bool
    private(set) var state = State.running
    private(set) var attempt = 0
    private(set) var console = ConsoleBuffer()

    @PerceptionIgnored private var job: Job
    @PerceptionIgnored let store: ContainerStore
    @PerceptionIgnored let system: ContainerSystem
    @PerceptionIgnored private var task: Task<Void, Never>?

    init(job: Job, name: String, store: ContainerStore, system: ContainerSystem) {
        id = job.id
        self.name = name
        self.job = job
        self.store = store
        self.system = system
        activatesWhenFinished = store.containers.isEmpty
    }

    convenience init(request: Request, store: ContainerStore, system: ContainerSystem) throws {
        func bookmark(_ url: URL) throws -> Data {
            try url.withSecurityScopedAccess { try url.bookmarkData(options: .minimalBookmark) }
        }

        let source: Job.Source
        let metadata: ContainerMetadata?
        let name: String
        switch request {
        case let .create(creation):
            let configuration: ContainerConfiguration
            let software: ContainerSoftware
            switch creation.system {
            case let .linux(linux):
                var release: LinuxReleaseImage?
                switch linux.source {
                case let .catalog(catalogRelease):
                    source = .catalog(catalogRelease)
                    release = catalogRelease
                case let .remoteArchive(url):
                    source = .remoteArchive(url)
                case let .image(reference):
                    source = .image(reference)
                case let .localArchive(url):
                    source = try .localArchive(bookmark: bookmark(url), name: url.lastPathComponent)
                }
                configuration = .linux(LinuxContainerConfiguration(distributionID: release?.distribution.rawValue, kernel: linux.kernel))
                software = linux.software
            case let .macOS(macOS):
                source = .macOS
                configuration = .macOS(fileSystem: .apfs)
                software = macOS.software
            }
            name = creation.containerName
            metadata = ContainerMetadata(
                name: creation.containerName,
                configuration: configuration,
                installedAt: Date(),
                defaultUser: creation.user,
                setupCompleted: false,
                setup: ContainerSetup(password: creation.password, software: software)
            )
        case let .importArchive(url):
            source = try .localArchive(bookmark: bookmark(url), name: url.lastPathComponent)
            name = source.displayName
            metadata = nil
        }
        let job = Job(id: UUID().uuidString, source: source, metadata: metadata)
        let ssh = metadata?.setup?.software.ssh
        if let ssh {
            try system.portForwarding.setForwarding(true, for: ContainerPort(.tcp, UInt16(ssh.port)), in: job.id)
        }
        do {
            try store.save(job)
        } catch {
            if ssh != nil {
                system.portForwarding.removeAll(in: job.id)
            }
            throw error
        }
        self.init(job: job, name: name, store: store, system: system)
    }

    func start() {
        attempt += 1
        console = ConsoleBuffer(terminalSize: console.terminalSize)
        state = .running
        system.guestActivityDidChange()
        let console = console
        task = Task {
            do {
                let container = try await run(console: console)
                guard !Task.isCancelled else { return }
                console.close()
                state = .finished(container)
                store.register(container)
                store.remove(self)
                if activatesWhenFinished {
                    do {
                        try system.activate(container)
                    } catch {
                        AppDatabase.report(error)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                console.appendError(error)
                console.close()
                state = .failed(error.diagnosticMessage)
            }
            system.guestActivityDidChange()
        }
    }

    func cancel() {
        switch state {
        case .canceled, .finished:
            return
        case .running, .failed:
            break
        }
        let task = task
        task?.cancel()
        console.close()
        state = .canceled
        store.remove(self)
        system.guestActivityDidChange()
        do {
            try store.discard(id)
        } catch {
            AppDatabase.report(error)
            return
        }
        system.portForwarding.removeAll(in: id)
        let id = id
        store.emptyTrash(after: Task {
            await task?.value
            for url in [ContainerStore.installDirectoryURL(for: id), self.rootURL] {
                do {
                    try ContainerStore.moveToTrash(url)
                } catch {
                    AppDatabase.report(error)
                }
            }
        })
    }

    func completion() async -> State {
        await task?.value
        return state
    }

    private func run(console: ConsoleBuffer) async throws -> Container {
        if let source = job.source {
            try await install(from: source, console: console)
        }
        var metadata = job.metadata!
        if !metadata.setupCompleted {
            switch metadata.platform {
            case .linux:
                try await provisionLinux(&metadata, console: console)
            case .macOS:
                try await ContainerPlatform.requireMacOS().provision(metadata, for: self, console: console)
            }
            try Task.checkCancellation()
            metadata = metadata.completed
            try store.update(Container(id: id, metadata: metadata))
        }
        return Container(id: id, metadata: metadata)
    }

    private func install(from source: Job.Source, console: ConsoleBuffer) async throws {
        if case .macOS = source, case let .macOS(fileSystem) = job.metadata!.configuration {
            if fileSystem != .apfs {
                var metadata = job.metadata!
                metadata.configuration = .macOS(fileSystem: .apfs)
                try save(metadata)
            }
            console.appendStep(String(localized: "Installing \("macOS")"))
            // Nothing has used what an interrupted attempt left.
            try ContainerStore.moveToTrash(rootURL)
            try await ContainerPlatform.requireMacOS().createVolume(at: rootURL)
            store.emptyTrash()
        } else if !isInstalled(at: rootURL) {
            let directory = ContainerStore.installDirectoryURL(for: id)
            let imageURL = directory.appendingPathComponent("root", isDirectory: false)
            if !isInstalled(at: imageURL) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                if let metadata = job.metadata, !metadata.setupCompleted {
                    try await buildLinux(metadata, from: source, at: imageURL, console: console)
                } else {
                    try await importContainer(from: source, at: imageURL, console: console)
                }
            }
            try FileManager.default.moveItem(at: imageURL, to: rootURL)
            try ContainerStore.moveToTrash(directory)
            store.emptyTrash()
        }
        try Task.checkCancellation()
        try store.install(job)
        job = Job(id: id, source: nil, metadata: job.metadata)
    }

    private var rootURL: URL {
        ContainerStore.rootURL(for: id, platform: job.metadata?.platform ?? .linux)
    }

    private func isInstalled(at url: URL) -> Bool {
        job.metadata.map { ContainerStore.isInstalled(at: url, platform: $0.platform) } ?? false
    }

    private func importContainer(from source: Job.Source, at imageURL: URL, console: ConsoleBuffer) async throws {
        guard case let .localArchive(bookmark, name) = source else { throw Failure.notContainer }
        let archive = try await copyArchive(bookmark, named: name, into: imageURL.deletingLastPathComponent(), console: console)
        try Task.checkCancellation()
        guard var metadata = try await Self.macOSMetadata(in: archive) else {
            try await importLinux(archive, at: imageURL, console: console)
            return
        }
        guard metadata.platform == .macOS, metadata.setupCompleted, metadata.setup == nil else { throw Failure.notContainer }
        metadata.configuration = .macOS(fileSystem: .apfs)
        let macOS = try ContainerPlatform.requireMacOS()
        console.appendStep(String(localized: "Extracting Archive"))
        let partial = imageURL.appendingPathExtension("partial")
        try ContainerStore.moveToTrash(partial)
        try await unpack(nil, console: console) { progress in
            try await macOS.importVolume(from: archive, to: partial, progress: progress)
        }
        try Task.checkCancellation()
        try save(metadata)
        try FileManager.default.moveItem(at: partial, to: imageURL)
    }

    @concurrent
    private nonisolated static func macOSMetadata(in archive: URL) async throws -> ContainerMetadata? {
        let reader = try LinuxArchiveReader(contentsOf: archive)
        guard try reader.next()?.name == ContainerStore.macOSArchiveMetadataPath else { return nil }
        return try JSONDecoder().decode(ContainerMetadata.self, from: reader.readToEnd())
    }

    func save(_ metadata: ContainerMetadata) throws {
        let updated = Job(id: id, source: job.source, metadata: metadata)
        try store.save(updated)
        name = metadata.name
        job = updated
    }

    func fetchArchive(named name: String, into directory: URL, _ fetch: (URL) async throws -> Void) async throws -> URL {
        let archiveURL = directory.appendingPathComponent("archive" + Self.archiveExtension(of: name))
        if !FileManager.default.fileExists(atPath: archiveURL.path) {
            try await fetch(archiveURL)
        }
        return archiveURL
    }

    func copyArchive(_ bookmark: Data, named name: String, into directory: URL, console: ConsoleBuffer) async throws -> URL {
        try await fetchArchive(named: name, into: directory) { destination in
            console.appendStep(String(localized: "Copying Archive"))
            try await Task.detached {
                var isStale = false
                let url = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale)
                let partial = destination.appendingPathExtension("partial")
                do {
                    try FileManager.default.removeItem(at: partial)
                } catch CocoaError.fileNoSuchFile {}
                try url.withSecurityScopedAccess {
                    try FileManager.default.copyItem(at: url, to: partial)
                }
                try FileManager.default.moveItem(at: partial, to: destination)
            }.value
        }
    }

    func download(_ url: URL, to destination: URL, name: String, console: ConsoleBuffer) async throws {
        let epoch = console.progressEpoch
        let start = ProcessInfo.processInfo.systemUptime
        defer {
            console.endProgress()
        }
        try await HTTPClient.download(from: url, to: destination) { bytesWritten, totalBytes in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    console.updateDownload(bytesWritten: bytesWritten, totalBytes: totalBytes, name: name, start: start, epoch: epoch)
                }
            }
        }.requireSuccess()
    }

    func unpack<Result>(
        _ name: String?,
        console: ConsoleBuffer,
        _ body: (@escaping @Sendable (Double) -> Void) async throws -> Result
    ) async throws -> Result {
        let epoch = console.progressEpoch
        let start = ProcessInfo.processInfo.systemUptime
        defer { console.endProgress() }
        let result = try await body { fraction in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    console.updateProgress(.extraction(name: name, fraction: fraction, elapsed: ProcessInfo.processInfo.systemUptime - start), epoch: epoch)
                }
            }
        }
        console.updateProgress(.extraction(name: name, fraction: 1, elapsed: ProcessInfo.processInfo.systemUptime - start), epoch: epoch)
        return result
    }

    nonisolated static func archiveStem(of name: String) -> String {
        let lower = name.lowercased()
        for suffix in archiveSuffixes where lower.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return (name as NSString).deletingPathExtension
    }

    private nonisolated static let archiveSuffixes = [".tar.xz", ".tar.zst", ".tar.gz", ".tar.bz2", ".tgz", ".txz", ".tzst", ".tbz2", ".tar"]

    private nonisolated static func archiveExtension(of name: String) -> String {
        let lower = name.lowercased()
        for suffix in archiveSuffixes where lower.hasSuffix(suffix) {
            return suffix
        }
        return ".tar"
    }
}
