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
            appendError(error.localizedDescription)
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
        _ = console.subscribe(showsProgress: terminalSize != nil) { continuation.yield($0) }
        let writer = Task {
            for await chunk in output {
                try? await standardOutput.write(chunk)
            }
        }
        let task = Task { try await operation() }
        let terminal = Task {
            guard terminalSize != nil else { return }
            async let resizing: Void = {
                for await size in terminalResizes {
                    await console.resize(columns: size.columns, rows: size.rows)
                }
            }()
            var iterator = input?.makeAsyncIterator()
            while !Task.isCancelled {
                let bytes = input != nil ? await iterator?.next() : try? await standardInput.read()
                guard let bytes else { break }
                guard bytes.contains(0x03) else { continue }
                task.cancel()
                console.appendStep(String(localized: "Canceling"))
                break
            }
            await resizing
        }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        terminal.cancel()
        continuation.finish()
        await writer.value
        return try result.get()
    }
}
