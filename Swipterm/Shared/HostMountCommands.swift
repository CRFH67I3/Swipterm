import Foundation
import SwiptermKit
import UIKit
import UniformTypeIdentifiers

nonisolated extension HostCommands {
    private static let mountOptions: [(short: Character, long: String, description: String)] = [
        ("c", "pick", "Choose a host folder interactively"),
        ("r", "ro", "Mount read-only"),
        ("w", "rw", "Mount read-write (default)"),
        ("p", "persist", "Mount automatically on startup"),
        ("h", "help", "Show help"),
    ]

    static let mountCommandArguments: String = HostMount.allowsArbitraryPaths
        ? "[options] [<host-dir> [<dir>]]"
        : "[options] [<dir>]"

    static let mountUsage: String = usage("swipterm mount \(mountCommandArguments)", [
        ("options", mountOptions.map { ("-\($0.short), --\($0.long)", $0.description) }),
    ])

    static let umountUsage = "usage: swipterm umount <dir>\n"

    func handleMount(_ invocation: Invocation, arguments: ArraySlice<String>) async throws -> Int32 {
        var pick = false
        var readOnly = false
        var persist = false
        var help = false
        var hasFlags = false
        var positional: [String] = []
        var parsingOptions = true

        do {
            for argument in arguments {
                if parsingOptions, argument == "--" {
                    parsingOptions = false
                    continue
                }
                if parsingOptions, argument.hasPrefix("--") {
                    switch argument {
                    case "--pick", "--choose":
                        pick = true
                        hasFlags = true
                    case "--ro":
                        readOnly = true
                        hasFlags = true
                    case "--rw":
                        readOnly = false
                        hasFlags = true
                    case "--persist":
                        persist = true
                        hasFlags = true
                    case "--help":
                        help = true
                    default:
                        throw Failure(message: "unknown option: \(argument)\n\(Self.mountUsage)", status: 2)
                    }
                    continue
                }
                if parsingOptions, argument.hasPrefix("-"), argument.count > 1 {
                    for flag in argument.dropFirst() {
                        switch flag {
                        case "c":
                            pick = true
                            hasFlags = true
                        case "r":
                            readOnly = true
                            hasFlags = true
                        case "w":
                            readOnly = false
                            hasFlags = true
                        case "p":
                            persist = true
                            hasFlags = true
                        case "h":
                            help = true
                        default:
                            throw Failure(message: "unknown option: -\(flag)\n\(Self.mountUsage)", status: 2)
                        }
                    }
                    continue
                }
                positional.append(argument)
            }

            if help {
                try await invocation.standardOutput.write(Data(Self.mountUsage.utf8))
                return 0
            }

            if positional.isEmpty, !hasFlags {
                let output = await MainActor.run { listHostMounts() }
                if !output.isEmpty {
                    try await invocation.standardOutput.write(Data(output.utf8))
                }
                return 0
            }

            if !HostMount.allowsArbitraryPaths || pick {
                guard positional.count <= 1 else {
                    try await invocation.standardError.write(Data(Self.mountUsage.utf8))
                    return 2
                }
                let explicitGuestPath: String?
                if let rawGuest = positional.first {
                    guard let normalized = HostMount.normalizedGuestPath(rawGuest, relativeTo: invocation.guestWorkingDirectory) else {
                        throw HostMountError.invalidGuestPath(rawGuest)
                    }
                    explicitGuestPath = normalized
                } else {
                    explicitGuestPath = nil
                }

                guard let url = try await HostModalPresenter.presentDocumentPicker(.openFolder)?.first else {
                    return 1
                }
                let (hostPath, displayName, bookmark) = try url.withSecurityScopedAccess {
                    let bookmark = try url.bookmarkData(
                        options: .minimalBookmark,
                        includingResourceValuesForKeys: nil,
                        relativeTo: nil
                    )
                    let name = (try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName) ?? url.lastPathComponent
                    return (url.path, name.isEmpty ? url.lastPathComponent : name, bookmark)
                }
                let guestPath = explicitGuestPath ?? HostMount.defaultGuestPath(forHostPath: hostPath, displayName: displayName)
                let item = HostMount(
                    hostPath: hostPath,
                    guestPath: guestPath,
                    isReadOnly: readOnly,
                    displayName: HostMount.allowsArbitraryPaths ? nil : displayName,
                    bookmark: bookmark
                )
                try await hostMounts.mount(item, persist: persist)
                try await invocation.standardOutput.write(
                    Data("Mounted \(item.displayHost) \(item.isReadOnly ? "read-only" : "read-write") at \(item.guestPath)\n".utf8)
                )
                return 0
            }

            guard !positional.isEmpty, positional.count <= 2 else {
                try await invocation.standardError.write(Data(Self.mountUsage.utf8))
                return 2
            }

            guard let hostPath = HostMount.normalizedHostPath(caller == .host ? invocation.path(positional[0]) : positional[0]) else {
                throw HostMountError.invalidHostPath(positional[0])
            }
            let guestPath: String
            if positional.count == 2 {
                guard let normalized = HostMount.normalizedGuestPath(positional[1], relativeTo: invocation.guestWorkingDirectory) else {
                    throw HostMountError.invalidGuestPath(positional[1])
                }
                guestPath = normalized
            } else {
                guestPath = HostMount.defaultGuestPath(forHostPath: hostPath)
            }

            let item = HostMount(hostPath: hostPath, guestPath: guestPath, isReadOnly: readOnly)
            try await hostMounts.mount(item, persist: persist)
            try await invocation.standardOutput.write(
                Data("Mounted \(item.hostPath) \(item.isReadOnly ? "read-only" : "read-write") at \(item.guestPath)\n".utf8)
            )
            return 0
        } catch let error as POSIXError where error.code == .EPIPE {
            return 0
        } catch is CancellationError {
            return 1
        } catch let error as Failure {
            try await invocation.standardError.write(Data("swipterm mount: \(error.message)".utf8))
            return error.status
        } catch {
            try await invocation.standardError.write(Data("swipterm mount: \(HostMountStore.describe(error))\n".utf8))
            return 1
        }
    }

    func handleUnmount(_ invocation: Invocation, arguments: ArraySlice<String>) async throws -> Int32 {
        var positional: [String] = []
        var parsingOptions = true

        do {
            for argument in arguments {
                if parsingOptions, argument == "--" {
                    parsingOptions = false
                    continue
                }
                if parsingOptions, argument == "-h" || argument == "--help" {
                    try await invocation.standardOutput.write(Data(Self.umountUsage.utf8))
                    return 0
                }
                if parsingOptions, argument.hasPrefix("-"), argument.count > 1 {
                    throw Failure(message: "unknown option: \(argument)\n\(Self.umountUsage)", status: 2)
                }
                positional.append(argument)
            }

            guard positional.count == 1 else {
                try await invocation.standardError.write(Data(Self.umountUsage.utf8))
                return 2
            }

            let guestPath = try await MainActor.run {
                guard store.activeContainerID != nil else {
                    throw ContainerError.noMachine
                }
                return try hostMounts.resolveUnmountTarget(
                    positional[0],
                    workingDirectory: invocation.guestWorkingDirectory
                )
            }
            try await hostMounts.unmount(guestPath: guestPath, removeSaved: true)
            return 0
        } catch let error as POSIXError where error.code == .EPIPE {
            return 0
        } catch is CancellationError {
            return 1
        } catch let error as Failure {
            try await invocation.standardError.write(Data("swipterm umount: \(error.message)".utf8))
            return error.status
        } catch {
            try await invocation.standardError.write(Data("swipterm umount: \(HostMountStore.describe(error))\n".utf8))
            return 1
        }
    }

    @MainActor
    private func listHostMounts() -> String {
        guard store.activeContainerID != nil else { return "" }
        let entries = hostMounts.entries
        guard !entries.isEmpty else { return "" }
        var rows = [["HOST", "GUEST", "MODE", "PERSIST"]]
        for entry in entries {
            let mode = entry.isMounted ? (entry.mount.isReadOnly ? "ro" : "rw") : "unmounted"
            rows.append([
                entry.mount.displayHost,
                entry.mount.guestPath,
                mode,
                entry.isSaved ? "yes" : "no",
            ])
        }
        let widths = (0 ..< 4).map { column in rows.map { $0[column].count }.max()! }
        return rows.map { row in
            zip(row, widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) }
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces) + "\n"
        }.joined()
    }

    static func mountCompletionCandidates(for words: [String]) -> [(value: String, description: String)] {
        let current = words[words.count - 1]
        let prior = words.dropLast()
        if current.hasPrefix("-") {
            let includeShort = !current.hasPrefix("--")
            var candidates: [(value: String, description: String)] = []
            for option in mountOptions {
                let long = "--\(option.long)"
                let used = prior.contains(long) || prior.contains { token in
                    token.hasPrefix("-") && !token.hasPrefix("--") && token.dropFirst().contains(option.short)
                }
                guard !used else { continue }
                if includeShort {
                    candidates.append(("-\(option.short)", option.description))
                }
                candidates.append((long, option.description))
            }
            return candidates.filter { $0.value.hasPrefix(current) }
        }
        let usedPick = prior.contains("--pick") || prior.contains("--choose") || prior.contains { token in
            token.hasPrefix("-") && !token.hasPrefix("--") && token.dropFirst().contains("c")
        }
        guard HostMount.allowsArbitraryPaths, !usedPick, prior.filter({ !$0.hasPrefix("-") }).isEmpty else {
            return []
        }
        return hostDirectoryCandidates(for: current)
    }

    static func unmountCompletionCandidates(
        for words: [String],
        mounts: [(guestPath: String, hostLabel: String)]
    ) -> [(value: String, description: String)] {
        let current = words[words.count - 1]
        let prior = words.dropLast()
        if current.hasPrefix("-") {
            return [("-h", "Show help"), ("--help", "Show help")].filter { $0.0.hasPrefix(current) }
        }
        guard prior.filter({ !$0.hasPrefix("-") }).isEmpty else {
            return []
        }
        return mounts.filter { $0.guestPath.hasPrefix(current) }.map { ($0.guestPath, $0.hostLabel) }
    }

    private static func hostDirectoryCandidates(for prefix: String) -> [(value: String, description: String)] {
        let fm = FileManager.default
        if prefix.isEmpty {
            var defaults: [(String, String)] = [
                ("/var/mobile/Documents", "Host Documents"),
                ("/var/mobile", "Host home directory"),
            ]
            if fm.fileExists(atPath: "/var/jb") {
                defaults.append(("/var/jb", "Jailbreak root"))
            }
            return defaults.filter { fm.fileExists(atPath: $0.0) }
        }
        guard prefix.hasPrefix("/") else { return [] }
        let directory: String
        let namePrefix: String
        if prefix.hasSuffix("/") {
            directory = prefix.count > 1 ? String(prefix.dropLast()) : "/"
            namePrefix = ""
        } else {
            let ns = prefix as NSString
            let parent = ns.deletingLastPathComponent
            directory = parent.isEmpty ? "/" : parent
            namePrefix = ns.lastPathComponent
        }
        guard let names = try? fm.contentsOfDirectory(atPath: directory) else { return [] }
        let showHidden = namePrefix.hasPrefix(".")
        var matches: [(String, String)] = []
        for name in names.sorted() {
            if !showHidden, name.hasPrefix(".") {
                continue
            }
            guard name.hasPrefix(namePrefix) else { continue }
            let full = directory == "/" ? "/\(name)" : "\(directory)/\(name)"
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: full, isDirectory: &isDir), isDir.boolValue {
                matches.append((full, "Host directory"))
                if matches.count >= 64 {
                    break
                }
            }
        }
        return matches
    }
}
