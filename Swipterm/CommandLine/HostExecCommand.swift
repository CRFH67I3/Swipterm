#if JAILBREAK
    import Foundation
    import SwiptermKit

    nonisolated extension HostCommands {
        private static let execOptions: [(short: Character, long: String, value: String?, description: String)] = [
            ("d", "dir", "<dir>", "Working directory in the container"),
            ("u", "user", "<name>", "Run as a user (default: the default user)"),
            ("h", "help", nil, "Show help"),
        ]

        static let execUsage = usage("swipterm exec [options] [--] [<command> [arg...]]", [
            ("options", execOptions.map { option in
                ("-\(option.short), --\(option.long)" + (option.value.map { " \($0)" } ?? ""), option.description)
            }),
        ])

        func handleExec(_ invocation: Invocation, arguments: ArraySlice<String>) async throws -> Int32 {
            guard case let .host(descriptors) = invocation.origin else { preconditionFailure() }
            var directory = "~"
            var user: String?
            var rest = arguments
            while let argument = rest.first, argument.hasPrefix("-"), argument.count > 1 {
                rest.removeFirst()
                if argument == "--" {
                    break
                }
                switch argument {
                case "-h", "--help":
                    try await invocation.standardOutput.write(Data(Self.execUsage.utf8))
                    return 0
                case "-d", "--dir", "-u", "--user":
                    guard let value = rest.popFirst() else {
                        try await invocation.standardError.write(Data("swipterm exec: missing value for \(argument)\n\(Self.execUsage)".utf8))
                        return 2
                    }
                    if argument == "-d" || argument == "--dir" {
                        directory = invocation.guestPath(value)
                    } else {
                        user = value
                    }
                default:
                    try await invocation.standardError.write(Data("swipterm exec: unknown option: \(argument)\n\(Self.execUsage)".utf8))
                    return 2
                }
            }
            let command = rest.isEmpty ? nil : rest.map(Self.shellQuote).joined(separator: " ")

            do {
                let runtime = try await system.bootedRuntime()
                if let user, try await runtime.fileSystem.homeDirectory(of: user) == nil {
                    throw Failure(message: "no such user: \(user)")
                }
                let account = if let user { user } else { await MainActor.run { store.activeContainer!.metadata.defaultUser } }
                guard let size = try await invocation.enableRawTerminal() else {
                    return try await runtime.run(command, as: account, in: directory, standardIO: descriptors)
                }
                let session = try await runtime.openSession(GuestSession.Request(
                    id: UUID(),
                    user: account,
                    size: size,
                    workingDirectory: directory,
                    command: command
                ))
                return await Self.attach(session, to: invocation)
            } catch is CancellationError {
                return 1
            } catch {
                try await invocation.standardError.write(Data("swipterm exec: \(error.localizedDescription)\n".utf8))
                return 1
            }
        }

        private static func attach(_ session: GuestSession, to invocation: Invocation) async -> Int32 {
            let terminal = session.terminal
            let input = Task {
                while let data = try await invocation.standardInput.read() {
                    await terminal.write(data)
                }
            }
            let output = Task {
                while let data = await terminal.read() {
                    try await invocation.standardOutput.write(data)
                }
            }
            let resizes = Task {
                for await size in invocation.terminalResizes {
                    terminal.resize(size)
                }
            }
            let termination = await withTaskCancellationHandler {
                await session.process.termination
            } onCancel: {
                terminal.close()
            }
            terminal.close()
            _ = await output.result
            input.cancel()
            resizes.cancel()
            return termination.exitStatus
        }

        static func execCompletionCandidates(for words: [String]) -> [(value: String, description: String)] {
            let current = words[words.count - 1]
            guard current.hasPrefix("-"), words.dropLast().allSatisfy({ $0.hasPrefix("-") }) else { return [] }
            return execOptions
                .flatMap { [("-\($0.short)", $0.description), ("--\($0.long)", $0.description)] }
                .filter { $0.0.hasPrefix(current) }
        }
    }
#endif
