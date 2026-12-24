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
                    guard connection >= 0 else { return }
                    CommandLineConnection.configure(connection)
                    DispatchQueue.global().async {
                        do {
                            let (request, descriptors) = try CommandLineConnection.receive(from: connection)
                            Task { await self.serve(request, descriptors: descriptors, over: connection) }
                        } catch {
                            Self.logger.error("receive request: \(error.localizedDescription, privacy: .public)")
                            close(connection)
                        }
                    }
                }
                source.activate()
                listener = source
            } catch {
                Self.logger.error("listen: \(error.localizedDescription, privacy: .public)")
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
                while await (try? events.read()) != nil {
                    resizeContinuation.yield(TerminalSize(of: descriptors.input))
                }
                command.cancel()
            }
            try? await CommandLineConnection.send(status: command.value, over: connection)
            events.close()
            await monitor.value
            resizeContinuation.finish()
            invocation.standardInput.close()
            invocation.standardOutput.close()
            invocation.standardError.close()
        }

        private func run(_ invocation: HostCommands.Invocation) async -> Int32 {
            await services.bootstrap()
            let platform = services.containers.activeContainer?.metadata.platform ?? .linux
            do {
                return try await services.host.commands(for: platform, caller: .host, system: services.system).run(invocation)
            } catch is CancellationError {
                return 1
            } catch {
                try? await invocation.standardError.write(Data("swipterm: \(error.localizedDescription)\n".utf8))
                return 1
            }
        }
    }
#endif
