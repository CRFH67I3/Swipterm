#if JAILBREAK
    import Foundation
    import SwiptermDarwin

    extension DarwinProcess: GuestProcess {}

    final nonisolated class DarwinContainerRuntime: ContainerRuntime {
        let runtime: DarwinRuntime
        let platform = ContainerPlatform.macOS
        let fileSystem: any GuestFileSystem

        init(_ runtime: DarwinRuntime) {
            self.runtime = runtime
            fileSystem = DarwinGuestFileSystem(fileSystem: runtime.fileSystem)
        }

        func connect(clipboard: HostClipboard, pasteStaging _: HostPasteStaging, location: HostLocation) async throws {
            try await mount(HostPasteStaging.hostDirectory, at: HostPasteStaging.guestDirectory, readOnly: true)
            let pasteboard = DarwinPasteboard(clipboard: clipboard)
            try await registerCommand(named: "/usr/local/libexec/swipterm-pasteboard") { invocation in
                try await pasteboard.handleRequest(invocation)
            }
            for name in ["pbcopy", "pbpaste"] {
                try await registerCommand(named: name) { invocation in
                    try await pasteboard.handleCommand(name, invocation)
                }
            }
            try await registerCommand(named: "/usr/local/libexec/swipterm-caffeinate") { invocation in
                try await location.holdBackgroundAssertion(invocation)
            }
        }

        func registerCommand(named name: String, handler: @escaping HostCommandHandler) async throws {
            try await runtime.registerCommand(named: name, handler: handler)
        }

        func mount(_ hostDirectory: URL, at guestPath: String, readOnly: Bool) async throws {
            try await runtime.mount(
                hostDirectory,
                at: guestPath,
                readOnly: readOnly,
                owner: DarwinSupport.userID,
                group: DarwinSupport.groupID
            )
        }

        func unmount(at guestPath: String) async throws {
            try await runtime.unmount(at: guestPath)
        }

        func openSession(_ request: GuestSession.Request) async throws -> GuestSession {
            let account = try await account(named: request.user)
            var environment = try await environment(of: account)
            environment["TERM_SESSION_ID"] = request.id.uuidString
            let directory = request.workingDirectory.map { path in
                path == "~" || path.hasPrefix("~/") ? account.home + path.dropFirst() : path
            }
            let (terminal, slave) = try PTY.open(size: request.size)
            defer { Darwin.close(slave) }
            do {
                let process = try await runtime.spawn(DarwinProcess.Configuration(
                    user: account.name,
                    executablePath: account.shell,
                    arguments: request.command.map { ["-l", "-c", $0] } ?? ["-l"],
                    environment: environment,
                    workingDirectory: directory ?? account.home,
                    standardInput: .fileDescriptor(slave),
                    standardOutput: .fileDescriptor(slave),
                    standardError: .fileDescriptor(slave),
                    startsSession: true
                ))
                return GuestSession(terminal: terminal, process: process)
            } catch {
                terminal.close()
                throw error
            }
        }

        func shutdown() {
            runtime.shutdown()
        }

        func account(named name: String) async throws -> DarwinAccount {
            guard let account = try await runtime.fileSystem.account(named: name) else {
                throw POSIXError(.ENOENT)
            }
            return account
        }

        func environment(of account: DarwinAccount) async throws -> [String: String] {
            // getconf also creates the directory, for the user that runs it.
            let temporaryDirectory = try await runtime.run("/usr/bin/getconf", arguments: ["DARWIN_USER_TEMP_DIR"], as: account.name)
            let homebrew = MacOSSoftware.homebrewPrefix
            var environment = [
                "HOME": account.home,
                "USER": account.name,
                "LOGNAME": account.name,
                "SHELL": account.shell,
                "PATH": "\(homebrew)/bin:\(homebrew)/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                "HOMEBREW_PREFIX": homebrew,
                "HOMEBREW_CELLAR": "\(homebrew)/Cellar",
                "HOMEBREW_REPOSITORY": homebrew,
                "TMPDIR": temporaryDirectory.trimmingCharacters(in: .newlines),
                "TERM": "xterm-256color",
                "COLORTERM": "truecolor",
                "LANG": "en_US.UTF-8",
                "NODE_OPTIONS": "--jitless",
                "TZ": TimeZone.current.identifier,
                "BROWSER": "/usr/local/bin/open",
            ]
            environment["HOMEBREW_FAKE_MACOS"] = try await homebrewSystemVersion()
            return environment
        }

        /// Homebrew builds from source on versions of macOS older than HOMEBREW_MACOS_OLDEST_SUPPORTED. The bottles for that
        /// version are installed when HOMEBREW_FAKE_MACOS names it.
        private func homebrewSystemVersion() async throws -> String? {
            guard let script = try await fileSystem.contentsIfPresent(at: "\(MacOSSoftware.homebrewPrefix)/Library/Homebrew/brew.sh") else {
                return nil
            }
            let declaration = "HOMEBREW_MACOS_OLDEST_SUPPORTED=\""
            let version = try await PropertyListDecoder().decode(
                [String: String].self,
                from: fileSystem.contents(of: "/System/Library/CoreServices/SystemVersion.plist")
            )
            guard let line = String(decoding: script, as: UTF8.self).split(separator: "\n").first(where: { $0.hasPrefix(declaration) }),
                  let oldest = Int(line.dropFirst(declaration.count).prefix(while: \.isNumber)),
                  let current = Int(version["ProductVersion"]!.prefix(while: \.isNumber)),
                  current < oldest
            else { return nil }
            return "\(oldest).0"
        }
    }

    private nonisolated struct DarwinGuestFileSystem: GuestFileSystem {
        let fileSystem: DarwinFileSystem

        func fileType(at path: String) async throws -> GuestFileType? {
            do {
                return try await GuestFileType.hostFileType(at: fileSystem.hostURL(for: path, followingLast: false).path)
            } catch let error as POSIXError where error.code == .ENOENT {
                return nil
            }
        }

        func hostURL(for path: String, writable: Bool, followingLast: Bool) async throws -> URL? {
            try await fileSystem.hostURL(for: path, writable: writable, followingLast: followingLast)
        }

        func contentsIfPresent(at path: String) async throws -> Data? {
            do {
                return try await fileSystem.contents(of: path)
            } catch let error as POSIXError where error.code == .ENOENT {
                return nil
            }
        }

        func writeFile(_ path: String, contents: Data, permissions: UInt32) async throws {
            try await fileSystem.writeFile(path, contents: contents, permissions: mode_t(permissions))
        }

        func createDirectory(_ path: String, permissions: UInt32, withIntermediateDirectories: Bool) async throws {
            try await fileSystem.createDirectory(
                path,
                permissions: mode_t(permissions),
                withIntermediateDirectories: withIntermediateDirectories
            )
        }

        func homeDirectory(of user: String) async throws -> String? {
            try await fileSystem.account(named: user)?.home
        }
    }
#endif
