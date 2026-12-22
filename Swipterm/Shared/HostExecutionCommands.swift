#if DEBUG || SIDELOAD
    import Darwin
    import Foundation
    import SwiptermKit

    nonisolated enum HostExecution {
        private static let terminalHelperFlag = "--swipterm-host-terminal"

        static var isAvailable: Bool {
            #if targetEnvironment(simulator)
                true
            #else
                UnsandboxedPlatform.isActive
            #endif
        }

        static let searchPath = [
            "/var/jb/usr/local/sbin", "/var/jb/usr/local/bin", "/var/jb/usr/sbin", "/var/jb/usr/bin", "/var/jb/sbin", "/var/jb/bin",
            "/usr/local/sbin", "/usr/local/bin", "/usr/sbin", "/usr/bin", "/sbin", "/bin",
        ].joined(separator: ":")

        static func account() -> (user: String, home: String, shell: String) {
            let uid = getuid()
            if let passwd = try? String(contentsOfFile: "/var/jb/etc/passwd", encoding: .utf8) {
                for line in passwd.split(separator: "\n") {
                    let fields = line.split(separator: ":", omittingEmptySubsequences: false)
                    if fields.count >= 7, uid_t(fields[2]) == uid {
                        return (String(fields[0]), String(fields[5]), String(fields[6]))
                    }
                }
            }
            let entry = getpwuid(uid)!.pointee
            return (String(cString: entry.pw_name), String(cString: entry.pw_dir), String(cString: entry.pw_shell))
        }

        static func runTerminalHelperIfNeeded() {
            let argv = CommandLine.unsafeArgv
            guard CommandLine.argc > 3, String(cString: argv[1]!) == terminalHelperFlag else {
                return
            }
            #if targetEnvironment(simulator)
                unsetenv("DYLD_ROOT_PATH")
            #endif
            _ = ioctl(STDIN_FILENO, TIOCSCTTY)
            execv(argv[2], argv + 3)
            let code = errno
            fputs("swipterm host: \(String(cString: argv[2]!)): \(String(cString: strerror(code)))\n", stderr)
            exit(code == ENOENT ? 127 : 126)
        }

        static func defaultShell() -> String? {
            let shell = account().shell
            return isExecutable(shell) ? shell : nil
        }

        static func isExecutable(_ path: String) -> Bool {
            var info = stat()
            return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && access(path, X_OK) == 0
        }

        static func isDirectory(_ path: String) -> Bool {
            var info = stat()
            return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        }

        static func expandPath(_ path: String, relativeTo base: String, home: String) -> String {
            let expanded = path == "~" ? home : path.hasPrefix("~/") ? home + path.dropFirst() : path
            return URL(fileURLWithPath: expanded, relativeTo: URL(fileURLWithPath: base, isDirectory: true)).standardizedFileURL.path
        }

        static func resolveExecutable(_ command: String, directory: String, home: String, path: String) throws -> String {
            if command.contains("/") {
                return expandPath(command, relativeTo: directory, home: home)
            }
            for entry in path.split(separator: ":") {
                let candidate = "\(entry)/\(command)"
                if isExecutable(candidate) {
                    return candidate
                }
            }
            throw HostCommands.Failure(message: "\(command): command not found", status: 127)
        }

        static func run(
            _ invocation: HostCommandInvocation,
            executable: String,
            arguments: [String],
            environment: [String: String],
            directory: String
        ) async throws -> Int32 {
            if let size = try await invocation.enableRawTerminal() {
                return try await runInTerminal(invocation, size: size, executable: executable, arguments: arguments, environment: environment, directory: directory)
            }
            let pipes = try (0 ..< 3).map { _ in try makePipe() }
            let childEnds = [pipes[0].read, pipes[1].write, pipes[2].write]
            let pid: pid_t
            do {
                pid = try spawn(executable, arguments: arguments, environment: environment, directory: directory, flags: 0) { actions in
                    for (target, descriptor) in childEnds.enumerated() {
                        posix_spawn_file_actions_adddup2(&actions, descriptor, Int32(target))
                    }
                }
            } catch {
                for pipe in pipes {
                    Darwin.close(pipe.read)
                    Darwin.close(pipe.write)
                }
                throw error
            }
            for descriptor in childEnds {
                Darwin.close(descriptor)
            }
            return await relay(
                invocation,
                pid: pid,
                input: PipeWriter(fileDescriptor: pipes[0].write),
                outputs: [
                    (PipeReader(fileDescriptor: pipes[1].read), invocation.standardOutput),
                    (PipeReader(fileDescriptor: pipes[2].read), invocation.standardError),
                ],
                terminate: { _ = kill(pid, SIGTERM) }
            )
        }

        private static func runInTerminal(
            _ invocation: HostCommandInvocation,
            size: TerminalSize,
            executable: String,
            arguments: [String],
            environment: [String: String],
            directory: String
        ) async throws -> Int32 {
            var master: Int32 = -1
            var slave: Int32 = -1
            var name = [CChar](repeating: 0, count: 128)
            var windowSize = winsize(ws_row: size.rows, ws_col: size.columns, ws_xpixel: 0, ws_ypixel: 0)
            guard openpty(&master, &slave, &name, nil, &windowSize) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno)!)
            }
            let (masterFD, slaveFD) = (master, slave)
            let helper = Bundle.main.executablePath!
            var helperEnvironment = environment
            #if targetEnvironment(simulator)
                helperEnvironment["DYLD_ROOT_PATH"] = ProcessInfo.processInfo.environment["DYLD_ROOT_PATH"]
            #endif
            let pid: pid_t
            do {
                pid = try spawn(
                    helper,
                    arguments: [helper, terminalHelperFlag, executable] + arguments,
                    environment: helperEnvironment,
                    directory: directory,
                    flags: POSIX_SPAWN_SETSID
                ) { actions in
                    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, name, O_RDWR, 0)
                    posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDOUT_FILENO)
                    posix_spawn_file_actions_adddup2(&actions, STDIN_FILENO, STDERR_FILENO)
                }
            } catch {
                Darwin.close(masterFD)
                Darwin.close(slaveFD)
                throw error
            }
            let resizeTask = Task {
                for await size in invocation.terminalResizes {
                    var windowSize = winsize(ws_row: size.rows, ws_col: size.columns, ws_xpixel: 0, ws_ypixel: 0)
                    _ = ioctl(slaveFD, TIOCSWINSZ, &windowSize)
                }
            }
            return await relay(
                invocation,
                pid: pid,
                input: PipeWriter(fileDescriptor: dup(masterFD)),
                outputs: [(PipeReader(fileDescriptor: masterFD), invocation.standardOutput)],
                terminate: { _ = kill(-pid, SIGHUP) },
                exited: {
                    resizeTask.cancel()
                    await resizeTask.value
                    Darwin.close(slaveFD)
                }
            )
        }

        private static func relay(
            _ invocation: HostCommandInvocation,
            pid: pid_t,
            input: PipeWriter,
            outputs: [(source: PipeReader, destination: PipeWriter)],
            terminate: @escaping @Sendable () -> Void,
            exited: () async -> Void = {}
        ) async -> Int32 {
            let inputTask = Task {
                defer { input.close() }
                while let data = try await invocation.standardInput.read() {
                    try await input.write(data)
                }
            }
            let outputTasks = outputs.map { output in
                Task {
                    defer { output.source.close() }
                    while let data = try await output.source.read() {
                        try await output.destination.write(data)
                    }
                }
            }
            let status = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global().async {
                        var status: Int32 = 0
                        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
                        continuation.resume(returning: status)
                    }
                }
            } onCancel: {
                terminate()
            }
            inputTask.cancel()
            await exited()
            for task in outputTasks {
                _ = await task.result
            }
            let signal = status & 0x7F
            return signal == 0 ? status >> 8 & 0xFF : 128 + signal
        }

        private static func spawn(
            _ executable: String,
            arguments: [String],
            environment: [String: String],
            directory: String,
            flags: Int32,
            fileActions: (inout posix_spawn_file_actions_t?) -> Void
        ) throws -> pid_t {
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            fileActions(&actions)
            typealias AddChdir = @convention(c) (UnsafeMutablePointer<posix_spawn_file_actions_t?>, UnsafePointer<CChar>) -> Int32
            let addChdir = unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "posix_spawn_file_actions_addchdir_np"), to: AddChdir.self)
            _ = addChdir(&actions, directory)

            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            var defaultSignals = sigset_t()
            sigemptyset(&defaultSignals)
            for signal in [SIGHUP, SIGINT, SIGQUIT, SIGPIPE, SIGALRM, SIGTERM, SIGCHLD, SIGTSTP, SIGTTIN, SIGTTOU, SIGWINCH] {
                sigaddset(&defaultSignals, signal)
            }
            var mask = sigset_t()
            sigemptyset(&mask)
            posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
            posix_spawnattr_setsigmask(&attributes, &mask)
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | flags))

            var pid: pid_t = 0
            let status = withCStrings(arguments) { argv in
                withCStrings(environment.map { "\($0.key)=\($0.value)" }) { envp in
                    posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
                }
            }
            guard status == 0 else {
                throw HostCommands.Failure(
                    message: "\(executable): \(String(cString: strerror(status)))",
                    status: status == ENOENT ? 127 : 126
                )
            }
            return pid
        }

        private static func withCStrings<Result>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> Result) -> Result {
            let pointers = strings.map { strdup($0) } + [nil]
            defer {
                for pointer in pointers {
                    free(pointer)
                }
            }
            return body(pointers)
        }

        private static func makePipe() throws -> (read: Int32, write: Int32) {
            var descriptors: [Int32] = [-1, -1]
            guard pipe(&descriptors) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno)!)
            }
            return (descriptors[0], descriptors[1])
        }
    }

    nonisolated extension HostCommands {
        static let hostOptions: [(short: Character, long: String, value: String?, description: String)] = [
            ("d", "dir", "<dir>", "Host working directory"),
            ("e", "env", "<KEY=VALUE>", "Set host environment variable"),
            ("i", "ignore-env", nil, "Start with an empty host environment"),
            ("h", "help", nil, "Show help"),
        ]

        static let hostUsage = usage("swipterm host [options] [--] [<command> [arg...]]", [
            ("options", hostOptions.map { option in
                ("-\(option.short), --\(option.long)" + (option.value.map { " \($0)" } ?? ""), option.description)
            }),
        ])

        private struct HostOptions {
            var directory: String?
            var environment: [String: String] = [:]
            var ignoreEnvironment = false
            var help = false
            var command: [String] = []
        }

        func handleHost(_ invocation: HostCommandInvocation, arguments: ArraySlice<String>) async throws -> Int32 {
            let options: HostOptions
            do {
                options = try Self.parseHostOptions(arguments)
            } catch let error as Failure {
                try await invocation.standardError.write(Data("swipterm host: \(error.message)\n\(Self.hostUsage)".utf8))
                return 2
            }
            if options.help {
                try await invocation.standardOutput.write(Data(Self.hostUsage.utf8))
                return 0
            }

            do {
                let account = HostExecution.account()
                let fileSystem = await MainActor.run { system.guestFileSystem }
                let base = (try? await fileSystem?.hostURL(for: invocation.workingDirectory, writable: false, followingLast: true))?.path ?? account.home
                var directory = base
                if let requested = options.directory {
                    directory = HostExecution.expandPath(requested, relativeTo: base, home: account.home)
                    guard HostExecution.isDirectory(directory) else {
                        throw Failure(message: "\(requested): Not a directory")
                    }
                }

                var environment: [String: String] = [:]
                if !options.ignoreEnvironment {
                    environment = invocation.environment.filter { key, _ in
                        ["TERM", "COLORTERM", "LANG", "LANGUAGE", "TZ"].contains(key) || key.hasPrefix("LC_")
                    }
                    environment["PATH"] = HostExecution.searchPath
                    environment["HOME"] = account.home
                    environment["USER"] = account.user
                    environment["LOGNAME"] = account.user
                    environment["SHELL"] = HostExecution.defaultShell()
                }
                environment.merge(options.environment) { $1 }

                let executable: String
                let commandArguments: [String]
                if let command = options.command.first {
                    executable = try HostExecution.resolveExecutable(
                        command,
                        directory: directory,
                        home: account.home,
                        path: environment["PATH"] ?? HostExecution.searchPath
                    )
                    commandArguments = options.command
                } else {
                    guard let shell = HostExecution.defaultShell() else {
                        throw Failure(message: "no host shell found")
                    }
                    executable = shell
                    commandArguments = ["-" + (shell as NSString).lastPathComponent]
                }

                return try await HostExecution.run(
                    invocation,
                    executable: executable,
                    arguments: commandArguments,
                    environment: environment,
                    directory: directory
                )
            } catch let error as POSIXError where error.code == .EPIPE {
                return 0
            } catch is CancellationError {
                return 130
            } catch let error as Failure {
                try await invocation.standardError.write(Data("swipterm host: \(error.message)\n".utf8))
                return error.status
            } catch {
                try await invocation.standardError.write(Data("swipterm host: \(error.localizedDescription)\n".utf8))
                return 1
            }
        }

        private static func parseHostOptions(_ arguments: ArraySlice<String>) throws -> HostOptions {
            var options = HostOptions()
            var index = arguments.startIndex

            func nextValue(for flag: String) throws -> String {
                guard index < arguments.endIndex else {
                    throw Failure(message: "missing value for \(flag)")
                }
                defer { index += 1 }
                return arguments[index]
            }

            func setEnvironment(_ assignment: String) throws {
                guard let separator = assignment.firstIndex(of: "="), separator != assignment.startIndex else {
                    throw Failure(message: "invalid environment assignment: \(assignment) (expected KEY=VALUE)")
                }
                options.environment[String(assignment[..<separator])] = String(assignment[assignment.index(after: separator)...])
            }

            while index < arguments.endIndex {
                let argument = arguments[index]
                index += 1
                if argument == "--" {
                    break
                }
                if argument.hasPrefix("--") {
                    let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                    let inline = parts.count == 2 ? String(parts[1]) : nil
                    switch parts[0] {
                    case "--dir":
                        options.directory = try inline ?? nextValue(for: "--dir")
                    case "--env":
                        try setEnvironment(inline ?? nextValue(for: "--env"))
                    case "--ignore-env" where inline == nil:
                        options.ignoreEnvironment = true
                    case "--help" where inline == nil:
                        options.help = true
                        return options
                    default:
                        throw Failure(message: "unknown option: \(argument)")
                    }
                } else if argument.hasPrefix("-"), argument.count > 1 {
                    var flags = argument.dropFirst()
                    while let flag = flags.popFirst() {
                        switch flag {
                        case "i":
                            options.ignoreEnvironment = true
                        case "h":
                            options.help = true
                            return options
                        case "d", "e":
                            let value = try flags.isEmpty ? nextValue(for: "-\(flag)") : String(flags)
                            flags = ""
                            if flag == "d" {
                                options.directory = value
                            } else {
                                try setEnvironment(value)
                            }
                        default:
                            throw Failure(message: "unknown option: -\(flag)")
                        }
                    }
                } else {
                    index -= 1
                    break
                }
            }
            options.command = Array(arguments[index...])
            return options
        }

        static func hostCompletionCandidates(for words: [String]) -> [(value: String, description: String)] {
            let current = words.last ?? ""
            var pendingValue: Character?
            for token in words.dropLast() {
                if pendingValue != nil {
                    pendingValue = nil
                } else if token == "--dir" || token == "--env" {
                    pendingValue = token == "--dir" ? "d" : "e"
                } else if token.hasPrefix("-"), !token.hasPrefix("--"), token.count > 1 {
                    if let flag = token.dropFirst().firstIndex(where: { $0 == "d" || $0 == "e" }), token.index(after: flag) == token.endIndex {
                        pendingValue = token[flag]
                    }
                } else if !token.hasPrefix("-") {
                    return []
                }
            }

            switch pendingValue {
            case "d":
                return completeHostPaths(prefix: current, directoriesOnly: true)
            case "e":
                return []
            default:
                break
            }
            if current.hasPrefix("--dir=") {
                return completeHostPaths(prefix: String(current.dropFirst("--dir=".count)), directoriesOnly: true)
                    .map { ("--dir=\($0.value)", $0.description) }
            }
            if current.hasPrefix("-d"), current.count > 2 {
                return completeHostPaths(prefix: String(current.dropFirst(2)), directoriesOnly: true)
                    .map { ("-d\($0.value)", $0.description) }
            }
            if current.hasPrefix("-") {
                return hostOptions
                    .flatMap { option -> [(value: String, description: String)] in
                        [("-\(option.short)", option.description), ("--\(option.long)", option.description)]
                    }
                    .filter { $0.value.hasPrefix(current) }
            }
            if current.contains("/") || current.hasPrefix("~") {
                return completeHostPaths(prefix: current, directoriesOnly: false)
            }
            var seen: Set<String> = []
            var results: [(value: String, description: String)] = []
            for directory in HostExecution.searchPath.split(separator: ":").map(String.init) {
                for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
                    where name.hasPrefix(current) && !seen.contains(name) && HostExecution.isExecutable("\(directory)/\(name)")
                {
                    seen.insert(name)
                    results.append((name, directory))
                }
            }
            return results.sorted { $0.value < $1.value }
        }

        private static func completeHostPaths(prefix: String, directoriesOnly: Bool) -> [(value: String, description: String)] {
            if prefix == "~" {
                return [("~/", "Directory")]
            }
            let home = HostExecution.account().home
            let slash = prefix.lastIndex(of: "/")
            let directoryPrefix = slash.map { String(prefix[...$0]) } ?? ""
            let namePrefix = slash.map { String(prefix[prefix.index(after: $0)...]) } ?? prefix
            let directory = HostExecution.expandPath(directoryPrefix.isEmpty ? "." : directoryPrefix, relativeTo: home, home: home)
            var results: [(value: String, description: String)] = []
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []).sorted()
                where name.hasPrefix(namePrefix) && (namePrefix.hasPrefix(".") || !name.hasPrefix("."))
            {
                let path = "\(directory)/\(name)"
                if HostExecution.isDirectory(path) {
                    results.append((directoryPrefix + name + "/", "Directory"))
                } else if !directoriesOnly, HostExecution.isExecutable(path) {
                    results.append((directoryPrefix + name, "Executable"))
                }
            }
            return results
        }
    }
#endif
