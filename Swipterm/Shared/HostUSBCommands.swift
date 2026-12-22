import Foundation
import SwiptermKit

nonisolated extension HostCommands {
    struct USBCompletionState: Sendable {
        struct Device: Sendable {
            let id: String
            let name: String
            let isLocal: Bool
            let isAttached: Bool
            let isExported: Bool
        }

        let devices: [Device]
        let servers: [String]
    }

    private static var exportsUSB: Bool {
        #if DEBUG || SIDELOAD
            USBHelper.isAvailable
        #else
            false
        #endif
    }

    static var usbCommands: [(name: String, arguments: String, description: String)] {
        var list: [(name: String, arguments: String, description: String)] = [
            ("list", "", "List USB devices"),
            ("attach", "<device>", "Attach a device to the container"),
            ("detach", "<device>", "Detach a device from the container"),
            ("server", "[<command>]", "Manage USB/IP servers"),
        ]
        if exportsUSB {
            list.append(("export", "<device>", "Export a device over USB/IP"))
            list.append(("unexport", "<device>", "Stop exporting a device"))
        }
        return list
    }

    static let usbServerCommands: [(name: String, arguments: String, description: String)] = [
        ("list", "", "List USB/IP servers"),
        ("add", "<address>", "Add a USB/IP server"),
        ("remove", "<address>", "Remove a USB/IP server"),
    ]

    static var usbUsage: String {
        usage("swipterm usb [<command>]", [
            ("commands", usbCommands.map { ($0.arguments.isEmpty ? $0.name : "\($0.name) \($0.arguments)", $0.description) }),
        ])
    }

    static let usbServerUsage = usage("swipterm usb server [<command>]", [
        ("commands", usbServerCommands.map { ($0.arguments.isEmpty ? $0.name : "\($0.name) \($0.arguments)", $0.description) }),
    ])

    func handleUSB(_ invocation: HostCommandInvocation, arguments: ArraySlice<String>) async throws -> Int32 {
        let subcommand = arguments.first
        let rest = Array(arguments.dropFirst())
        do {
            switch subcommand {
            case nil, "list", "ls":
                if try await Self.showsHelp(invocation, rest, usage: Self.usbUsage) {
                    return 0
                }
                let output = await MainActor.run { listUSBDevices() }
                if !output.isEmpty {
                    try await invocation.standardOutput.write(Data(output.utf8))
                }
                return 0
            case "-h", "--help", "help":
                try await invocation.standardOutput.write(Data(Self.usbUsage.utf8))
                return 0
            case "attach":
                guard let device = try await usbDevice(invocation, rest, verb: "attach", where: { !$0.isAttached }) else { return 0 }
                do {
                    try await system.usb.attach(device)
                } catch USBError.deviceInUse {
                    throw Failure(message: "device is in use")
                } catch {
                    throw Failure(message: USBMonitor.describe(error))
                }
                return 0
            case "detach":
                guard let device = try await usbDevice(invocation, rest, verb: "detach", where: { $0.isAttached }) else { return 0 }
                try await system.usb.detach(device).value
                return 0
            case "server", "servers":
                return try await handleUSBServer(invocation, arguments: rest)
            #if DEBUG || SIDELOAD
                case "export" where Self.exportsUSB:
                    guard let device = try await usbDevice(invocation, rest, verb: "export", where: { $0.device.source == .local && !$0.isExported }) else { return 0 }
                    guard await system.usb.isExportEnabled else { throw Failure(message: "USB/IP server is disabled") }
                    try await system.usb.setExported(device, true)
                    return 0
                case "unexport" where Self.exportsUSB:
                    guard let device = try await usbDevice(invocation, rest, verb: "unexport", where: { $0.isExported }) else { return 0 }
                    try await system.usb.setExported(device, false)
                    return 0
            #endif
            default:
                throw Failure(message: "unknown command: \(subcommand!)\n\(Self.usbUsage)", status: 2)
            }
        } catch let error as POSIXError where error.code == .EPIPE {
            return 0
        } catch is CancellationError {
            return 1
        } catch let error as Failure {
            let suffix = error.message.hasSuffix("\n") ? "" : "\n"
            try await invocation.standardError.write(Data("swipterm usb: \(error.message)\(suffix)".utf8))
            return error.status
        }
    }

    private func handleUSBServer(_ invocation: HostCommandInvocation, arguments: [String]) async throws -> Int32 {
        let rest = Array(arguments.dropFirst())
        switch arguments.first {
        case nil, "list", "ls":
            if try await Self.showsHelp(invocation, rest, usage: Self.usbServerUsage) {
                return 0
            }
            let output = await MainActor.run {
                system.usb.servers.map { server in
                    guard server.isEnabled else { return "\(server.address)  disabled\n" }
                    return system.usb.serverStatus[server.address]?.failure.map { "\(server.address)  failed (\($0))\n" } ?? "\(server.address)\n"
                }.joined()
            }
            if !output.isEmpty {
                try await invocation.standardOutput.write(Data(output.utf8))
            }
            return 0
        case "-h", "--help", "help":
            try await invocation.standardOutput.write(Data(Self.usbServerUsage.utf8))
            return 0
        case "add":
            guard let address = try await Self.singleArgument(invocation, rest, usage: "usage: swipterm usb server add <address>\n") else { return 0 }
            do {
                try await system.usb.addServer(address)
            } catch {
                throw Failure(message: USBMonitor.describe(error))
            }
            return 0
        case "remove", "rm":
            guard let address = try await Self.singleArgument(invocation, rest, usage: "usage: swipterm usb server remove <address>\n") else { return 0 }
            try await MainActor.run {
                let normalized = (try? USBHost.normalizedAddress(address)) ?? address
                guard system.usb.servers.contains(where: { $0.address == normalized }) else {
                    throw Failure(message: "no such server: \(address)")
                }
                system.usb.removeServer(normalized)
            }
            return 0
        default:
            throw Failure(message: "unknown command: \(arguments[0])\n\(Self.usbServerUsage)", status: 2)
        }
    }

    private static func showsHelp(_ invocation: HostCommandInvocation, _ arguments: [String], usage: String) async throws -> Bool {
        guard let first = arguments.first else { return false }
        guard arguments.count == 1, first == "-h" || first == "--help" else {
            throw Failure(message: usage, status: 2)
        }
        try await invocation.standardOutput.write(Data(usage.utf8))
        return true
    }

    private static func singleArgument(_ invocation: HostCommandInvocation, _ arguments: [String], usage: String) async throws -> String? {
        guard arguments.count == 1 else {
            throw Failure(message: usage, status: 2)
        }
        if arguments[0] == "-h" || arguments[0] == "--help" {
            try await invocation.standardOutput.write(Data(usage.utf8))
            return nil
        }
        return arguments[0]
    }

    private func usbDevice(
        _ invocation: HostCommandInvocation,
        _ arguments: [String],
        verb: String,
        where isCandidate: @Sendable (USBMonitor.Entry) -> Bool
    ) async throws -> USBDevice? {
        guard let name = try await Self.singleArgument(invocation, arguments, usage: "usage: swipterm usb \(verb) <device>\n") else {
            return nil
        }
        return try await MainActor.run {
            let entries = system.usb.entries
            let matchers: [(USBDevice) -> Bool] = [
                { $0.hardwareID == name.lowercased() },
                { $0.serial == name },
                { $0.name == name },
            ]
            guard let matches = matchers.lazy.map({ matcher in entries.filter { matcher($0.device) } }).first(where: { !$0.isEmpty }) else {
                throw Failure(message: "no such device: \(name)")
            }
            let candidates = matches.filter(isCandidate)
            switch candidates.count {
            case 1:
                return candidates[0].device
            case 0:
                throw Failure(message: "device is \(Self.usbState(matches[0])): \(name)")
            default:
                throw Failure(message: "ambiguous device: \(name)\n\(Self.usbTable(candidates))")
            }
        }
    }

    @MainActor
    private func listUSBDevices() -> String {
        let entries = system.usb.entries
        return entries.isEmpty ? "" : Self.usbTable(entries)
    }

    private static func usbState(_ entry: USBMonitor.Entry) -> String {
        if entry.isAttached {
            "attached"
        } else if let failure = entry.failure {
            "failed (\(failure))"
        } else if entry.isExported {
            "exported"
        } else if entry.device.isBusy {
            "in-use"
        } else {
            "not attached"
        }
    }

    private static func usbTable(_ entries: [USBMonitor.Entry]) -> String {
        var rows = [["ID", "NAME", "SOURCE", "STATE"]]
        for entry in entries {
            let state = usbState(entry)
            rows.append([
                entry.device.hardwareID,
                entry.device.name ?? "-",
                entry.device.source.address ?? "local",
                state == "not attached" ? "" : state,
            ])
        }
        let widths = (0 ..< 4).map { column in rows.map { $0[column].count }.max()! }
        return rows.map { row in
            zip(row, widths).map { $0.padding(toLength: $1, withPad: " ", startingAt: 0) }
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces) + "\n"
        }.joined()
    }

    @MainActor
    func usbCompletionState() -> USBCompletionState {
        USBCompletionState(
            devices: system.usb.entries.map { entry in
                USBCompletionState.Device(
                    id: entry.device.hardwareID,
                    name: entry.device.name ?? entry.device.source.address ?? "",
                    isLocal: entry.device.source == .local,
                    isAttached: entry.isAttached,
                    isExported: entry.isExported
                )
            },
            servers: system.usb.servers.map(\.address)
        )
    }

    static func usbCompletionCandidates(for words: [String], state: USBCompletionState) -> [(value: String, description: String)] {
        let current = words[words.count - 1]
        if current.hasPrefix("-") {
            return helpFlags.filter { $0.value.hasPrefix(current) }
        }
        if words.count == 1 {
            return usbCommands.map { ($0.name, $0.description) }.filter { $0.0.hasPrefix(current) }
        }
        let devices: [USBCompletionState.Device]
        switch (words[0], words.count) {
        case ("attach", 2):
            devices = state.devices.filter { !$0.isAttached }
        case ("detach", 2):
            devices = state.devices.filter(\.isAttached)
        case ("export", 2) where exportsUSB:
            devices = state.devices.filter { $0.isLocal && !$0.isExported }
        case ("unexport", 2) where exportsUSB:
            devices = state.devices.filter(\.isExported)
        case ("server", 2), ("servers", 2):
            return usbServerCommands.map { ($0.name, $0.description) }.filter { $0.0.hasPrefix(current) }
        case ("server", 3), ("servers", 3):
            guard words[1] == "remove" || words[1] == "rm" else { return [] }
            return state.servers.filter { $0.hasPrefix(current) }.map { ($0, "") }
        default:
            return []
        }
        return devices.filter { $0.id.hasPrefix(current) }.map { ($0.id, $0.name) }
    }
}
