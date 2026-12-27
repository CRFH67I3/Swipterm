#if JAILBREAK
    import Foundation
    import os
    import SwiptermKit

    final class CommandLineServer {
        private nonisolated static let logger = Logger(subsystem: CommandLineConnection.bundleIdentifier, category: "command-line")

        private let services: AppServices
        private var listener: (any DispatchSourceRead)?

        init(services: AppServices) {
            self.services = services
            do {
                let descriptor = try CommandLineConnection.listen()
                let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global())
                source.setEventHandler { @Sendable [self] in
                    let connection = accept(descriptor, nil, nil)
                    guard connection >= 0 else {
                        if errno != EINTR, errno != EAGAIN, errno != ECONNABORTED {
                            let error = CommandLineConnection.lastError
                            Self.logger.error("accept: \(error.diagnosticMessage, privacy: .public)")
                        }
                        return
                    }
                    DispatchQueue.global().async {
                        do {
                            try CommandLineConnection.configure(connection)
                            let (request, descriptors) = try CommandLineConnection.receive(from: connection)
                            Task { await self.serve(request, descriptors: descriptors, over: connection) }
                        } catch {
                            Self.logger.error("receive request: \(error.diagnosticMessage, privacy: .public)")
                            close(connection)
                        }
                    }
                }
                source.activate()
                listener = source
            } catch {
                AlertState.report(String(localized: "Command Line Error"), error: error)
            }
        }

        private func serve(_ request: CommandLineRequest, descriptors: StandardDescriptors, over connection: Int32) async {
            let (resizes, resizeContinuation) = AsyncStream.makeStream(of: TerminalSize.self, bufferingPolicy: .bufferingNewest(1))
            let invocation = HostCommands.Invocation(
                arguments: request.arguments,
                environment: request.environment,
                workingDirectory: request.workingDirectory,
                descriptors: descriptors,
                terminalResizes: resizes
            )
            let command = Task {
                await services.location.withBackgroundAssertion {
                    await run(invocation)
                }
            }
            let events = PipeReader(fileDescriptor: connection)
            let monitor = Task {
                do {
                    while try await events.read() != nil {
                        guard isatty(descriptors.input) != 0 else { continue }
                        try resizeContinuation.yield(TerminalSize(of: descriptors.input))
                    }
                } catch POSIXError.ECONNRESET {
                } catch {
                    await invocation.standardError.report(error, for: "swipterm")
                }
                command.cancel()
            }
            let status = await command.value
            do {
                try CommandLineConnection.send(status: status, over: connection)
            } catch POSIXError.EPIPE, POSIXError.ECONNRESET {
            } catch {
                Self.logger.error("send status: \(error.diagnosticMessage, privacy: .public)")
            }
            events.close()
            await monitor.value
            resizeContinuation.finish()
            invocation.standardInput.close()
            invocation.standardOutput.close()
            invocation.standardError.close()
        }

        private func run(_ invocation: HostCommands.Invocation) async -> Int32 {
            do {
                try await services.bootstrap()
                let platform = services.containers.activeContainer?.metadata.platform ?? .linux
                return try await services.host.commands(for: platform, caller: .host, system: services.system).run(invocation)
            } catch POSIXError.EPIPE {
                return 1
            } catch {
                return await invocation.standardError.report(error, for: "swipterm")
            }
        }
    }
#endif
