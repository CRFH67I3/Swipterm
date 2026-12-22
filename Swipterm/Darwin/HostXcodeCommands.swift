#if JAILBREAK
    import Foundation
    import SwiptermDarwin
    import SwiptermKit
    import UniformTypeIdentifiers

    nonisolated extension HostCommands {
        static let xcodeArguments = "install [<file.xip>]"
        static let xcodeUsage = usage("swipterm xcode \(xcodeArguments)", [
            ("install or update Xcode", [
                ("install", "Choose an Xcode archive in Files"),
                ("install <file.xip>", "Use an archive in this container or a mounted folder"),
            ]),
        ])

        func handleXcode(_ invocation: HostCommandInvocation, arguments: ArraySlice<String>) async throws -> Int32 {
            var rest = arguments
            let command = rest.popFirst()
            let option = command == "install" ? rest.first : command
            if command == "help" || option == "--help" || option == "-h" {
                try await invocation.standardOutput.write(Data(Self.xcodeUsage.utf8))
                return 0
            }
            let endOptions = rest.first == "--"
            if endOptions {
                rest.removeFirst()
            }
            guard command == "install", rest.count <= 1, endOptions || rest.first?.hasPrefix("-") != true else {
                try await invocation.standardError.write(Data(Self.xcodeUsage.utf8))
                return 2
            }

            do {
                let (container, user) = try await MainActor.run {
                    guard let container = system.runtime as? DarwinContainerRuntime, let metadata = store.activeContainer?.metadata else {
                        throw ContainerError.noMachine
                    }
                    return (container, metadata.defaultUser)
                }
                guard let archive = try await xcodeArchive(rest.first, for: invocation, in: container.fileSystem) else {
                    return 1
                }
                let file = try await Self.openArchive(archive)
                try Task.checkCancellation()

                let (progress, updates) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
                async let installation: String = {
                    defer { updates.finish() }
                    return try await container.runtime.installXcode(from: file, as: user) { fraction in
                        updates.yield(Int(fraction * 100))
                    }
                }()
                var last = -1
                for await percent in progress where percent > last {
                    try await invocation.standardError.write(Data("\rInstalling Xcode… \(percent)%".utf8))
                    last = percent
                }
                if last >= 0 {
                    try await invocation.standardError.write(Data("\n".utf8))
                }
                let version = try await installation
                try await invocation.standardOutput.write(Data("Installed Xcode \(version) in /Applications/Xcode.app\n".utf8))
                return 0
            } catch is CancellationError {
                return 1
            } catch {
                try await invocation.standardError.write(Data("swipterm xcode install: \(error.localizedDescription)\n".utf8))
                return 1
            }
        }

        private func xcodeArchive(
            _ path: String?,
            for invocation: HostCommandInvocation,
            in fileSystem: any GuestFileSystem
        ) async throws -> URL? {
            guard let path else {
                let archives = UTType(filenameExtension: "xip")!
                return try await HostModalPresenter.presentDocumentPicker(.openFiles(allowsMultiple: false, contentTypes: [archives]))?.first
            }
            let guestPath = Self.resolveGuestPath(
                path,
                workingDirectory: invocation.workingDirectory,
                home: invocation.environment["HOME"]
            )
            return try await fileSystem.hostURL(for: guestPath, writable: false, followingLast: true)
        }

        /// Coordination downloads the file when a file provider has not done so yet.
        @concurrent
        private static func openArchive(_ url: URL) async throws -> FileHandle {
            try url.withSecurityScopedAccess {
                var coordinationError: NSError?
                var result: Result<FileHandle, any Error>?
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { url in
                    result = Result { try FileHandle(forReadingFrom: url) }
                }
                if let coordinationError {
                    throw coordinationError
                }
                return try result!.get()
            }
        }
    }
#endif
