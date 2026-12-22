import Foundation
import SwiptermKit

nonisolated enum HostFetchCommand {
    static let name = "swipterm-fetch"
    static let creationVariable = "SWIPTERM_CREATION"

    private struct Options {
        var url: URL?
        var digest: String?
        var decompresses = false
        var showsProgress = false
    }

    private static let usage = """
    usage: swipterm-fetch [options] <url>

    Download a URL on the host and write it to standard output.

    options:
      -d, --decompress     Decompress gzip, xz or zstd content
      -p, --progress       Show progress in the initialization console
      --sha256 <hex>       Verify the SHA-256 digest of the download
      --integrity <sri>    Verify a Subresource Integrity digest (sha256 or sha512)

    """
    private static let chunkSize = 1 << 20

    static func register(on runtime: any HostCommandRegistry, store: ContainerStore) async throws {
        try await runtime.registerCommand(named: name) { invocation in
            try await run(invocation, store: store)
        }
    }

    private static func run(_ invocation: HostCommandInvocation, store: ContainerStore) async throws -> Int32 {
        var options = Options()
        var arguments = invocation.arguments[...]
        while let argument = arguments.popFirst() {
            switch argument {
            case "-h", "--help":
                try await invocation.standardOutput.write(Data(usage.utf8))
                return 0
            case "-d", "--decompress":
                options.decompresses = true
            case "-p", "--progress":
                options.showsProgress = true
            case "--sha256":
                guard let hex = arguments.popFirst() else {
                    return try await fail(invocation, "missing value for \(argument)")
                }
                options.digest = "sha256:" + hex.lowercased()
            case "--integrity":
                guard let value = arguments.popFirst(), let digest = Self.digest(integrity: value) else {
                    return try await fail(invocation, "invalid value for \(argument)")
                }
                options.digest = digest
            default:
                guard !argument.hasPrefix("-"), options.url == nil,
                      let url = URL(string: argument), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil
                else {
                    return try await fail(invocation, "unexpected argument: \(argument)")
                }
                options.url = url
            }
        }
        guard let url = options.url else {
            return try await fail(invocation, "missing URL")
        }

        let console: ConsoleBuffer? = if options.showsProgress, let id = invocation.environment[creationVariable] {
            await MainActor.run { store.creations.first { $0.id == id }?.console }
        } else {
            nil
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let file = directory.appendingPathComponent("download")
        let name = url.lastPathComponent.isEmpty ? url.host! : url.lastPathComponent
        try await withProgress(on: console) { start, epoch in
            try await HTTPClient.download(for: URLRequest(url: url), to: file, digest: options.digest) { bytesWritten, totalBytes in
                guard let console else { return }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        console.updateDownload(bytesWritten: bytesWritten, totalBytes: totalBytes, name: name, start: start, epoch: epoch)
                    }
                }
            }.requireSuccess()
        }

        if options.decompresses {
            let reader = try LinuxArchiveReader(decompressing: file)
            while true {
                let chunk = try reader.read(upToCount: chunkSize)
                if chunk.isEmpty {
                    break
                }
                try await invocation.standardOutput.write(chunk)
            }
        } else {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                try await invocation.standardOutput.write(chunk)
            }
        }
        return 0
    }

    private static func fail(_ invocation: HostCommandInvocation, _ message: String) async throws -> Int32 {
        try await invocation.standardError.write(Data("\(name): \(message)\n\(usage)".utf8))
        return 2
    }

    private static func withProgress(
        on console: ConsoleBuffer?,
        _ body: (_ start: TimeInterval, _ epoch: UInt64) async throws -> Void
    ) async throws {
        let epoch = await console?.progressEpoch ?? 0
        do {
            try await body(ProcessInfo.processInfo.systemUptime, epoch)
        } catch {
            await console?.endProgress()
            throw error
        }
        await console?.endProgress()
    }

    private static func digest(integrity: String) -> String? {
        let parts = integrity.split(separator: "-", maxSplits: 1)
        guard parts.count == 2, ["sha256", "sha512"].contains(parts[0]), let data = Data(base64Encoded: String(parts[1])) else {
            return nil
        }
        return "\(parts[0]):" + data.map { String(format: "%02x", $0) }.joined()
    }
}
