import Foundation
import SwiptermKit

extension ConsoleBuffer {
    func runCommand<Success>(_ operation: @MainActor (ConsoleBuffer) async throws -> Success) async throws -> Success {
        defer { close() }
        do {
            try Task.checkCancellation()
            return try await operation(self)
        } catch {
            if Task.isCancelled || error is CancellationError {
                appendStep(String(localized: "Canceled"))
                throw CancellationError()
            }
            throw error
        }
    }
}

@MainActor
extension HostCommands.Invocation {
    func show<Success: Sendable>(
        _ console: ConsoleBuffer,
        in session: TerminalSession? = nil,
        during operation: @escaping @Sendable () async throws -> Success
    ) async throws -> Success {
        let terminalSize = try await enableRawTerminal()
        let input = terminalSize == nil ? nil : session?.commandInput()
        defer { if input != nil { session?.endCommandInput() } }
        let (output, continuation) = AsyncStream.makeStream(of: Data.self)
        if let terminalSize {
            console.resize(columns: terminalSize.columns, rows: terminalSize.rows)
        }
        let subscription = console.subscribe(showsProgress: terminalSize != nil) { continuation.yield($0) }
        defer { console.unsubscribe(subscription) }
        let task = Task { try await operation() }
        let writer = Task {
            do {
                for await chunk in output {
                    try await standardOutput.write(chunk)
                }
            } catch {
                task.cancel()
                throw error
            }
        }
        let terminal = Task {
            guard terminalSize != nil else { return }
            async let resizing: Void = {
                for await size in terminalResizes {
                    await console.resize(columns: size.columns, rows: size.rows)
                }
            }()
            do {
                var iterator = input?.makeAsyncIterator()
                while !Task.isCancelled {
                    let bytes = input != nil ? await iterator?.next() : try await standardInput.read()
                    guard let bytes else { break }
                    guard bytes.contains(0x03) else { continue }
                    task.cancel()
                    console.appendStep(String(localized: "Canceling"))
                    break
                }
                await resizing
            } catch is CancellationError {
                return
            } catch {
                task.cancel()
                throw error
            }
        }
        return try await withTaskCancellationHandler {
            let result = await task.result
            terminal.cancel()
            continuation.finish()
            let inputResult = await terminal.result
            try await writer.value
            try inputResult.get()
            return try result.get()
        } onCancel: {
            task.cancel()
            terminal.cancel()
            writer.cancel()
        }
    }
}
