import Foundation
import Perception
import SwiptermKit

@Perceptible
final class NetworkMonitor {
    typealias Failure = (port: ContainerPort, state: ContainerNetworkStatus.Binding.State)

    private(set) var ports: [ContainerNetworkStatus.Port] = [] {
        didSet {
            let failing = Set(ports.filter { $0.failure != nil }.map(\.id))
            seenFailures = seenFailures.filter { failing.contains($0.key) }
            let recovered = ports.filter { $0.isForwarded && $0.failure == nil && seenPorts.contains($0.id) }.map(\.id)
            if !recovered.isEmpty {
                seenPorts.subtract(recovered)
                if let containerID {
                    store.setSeen(false, for: recovered, in: containerID)
                }
            }
        }
    }

    private var seenPorts: Set<ContainerPort> = []
    private var seenFailures: [ContainerPort: ContainerNetworkStatus.Binding.State] = [:]

    @PerceptionIgnored private let store: PortForwardingStore
    @PerceptionIgnored private var network: ContainerNetwork?
    @PerceptionIgnored private var containerID: String?

    init(store: PortForwardingStore) {
        self.store = store
    }

    var hasNewPorts: Bool {
        ports.contains(where: isNew)
    }

    private func isNew(_ port: ContainerNetworkStatus.Port) -> Bool {
        if let failure = port.failure {
            return seenFailures[port.id] != failure
        }
        guard !port.isForwarded, !seenPorts.contains(port.id) else {
            return false
        }
        return port.processes.contains { $0.isSession || $0.isUnspecified }
    }

    func attach(_ network: ContainerNetwork?, containerID: String?) {
        guard network !== self.network else { return }
        self.network = network
        self.containerID = containerID
        seenPorts = []
        seenFailures = [:]
        guard let network else {
            ports = []
            return
        }
        if let containerID {
            do {
                seenPorts = try store.seenPorts(in: containerID)
            } catch {
                AppDatabase.report(error)
            }
        }
        network.observe { [weak network] in
            Task { @MainActor in
                guard let network, network === self.network else { return }
                self.ports = network.status.ports
            }
        }
        ports = network.status.ports
    }

    func setForwarding(_ port: ContainerPort, enabled: Bool) -> ContainerNetworkStatus.Binding.State? {
        guard let network, let containerID else { return .failed(ContainerError.noMachine.diagnosticMessage) }
        let wasForwarded: Bool
        do {
            wasForwarded = try network.status.ports.first { $0.id == port }?.isForwarded
                ?? store.forwarding(in: containerID)[port] ?? false
        } catch {
            return .failed(error.diagnosticMessage)
        }
        network.setForwarding(port, enabled: enabled)
        let updated = network.status.ports
        if enabled, let failure = updated.first(where: { $0.id == port })?.failure {
            if wasForwarded {
                seenFailures[port] = failure
            } else {
                network.setForwarding(port, enabled: false)
            }
            ports = network.status.ports
            return failure
        }
        do {
            try store.setForwarding(enabled, for: port, in: containerID)
        } catch {
            network.setForwarding(port, enabled: wasForwarded)
            ports = network.status.ports
            return .failed(error.diagnosticMessage)
        }
        if enabled {
            seenPorts.remove(port)
        } else {
            seenPorts.insert(port)
        }
        ports = updated
        return nil
    }

    func markSeen() -> [Failure] {
        let unseen = ports.filter(isNew)
        guard !unseen.isEmpty else { return [] }
        var failures: [Failure] = []
        var ids: [ContainerPort] = []
        for port in unseen {
            if let failure = port.failure {
                seenFailures[port.id] = failure
                failures.append((port.id, failure))
            } else {
                ids.append(port.id)
            }
        }
        seenPorts.formUnion(ids)
        if let containerID, !ids.isEmpty {
            store.setSeen(true, for: ids, in: containerID)
        }
        return failures
    }

    func isAvailable(_ port: ContainerPort) -> Bool {
        ports.contains { $0.id == port && $0.bindings.contains { $0.state == .bound } } || Self.canBind(port)
    }

    private static func canBind(_ port: ContainerPort) -> Bool {
        let type = port.transportProtocol == .tcp ? SOCK_STREAM : SOCK_DGRAM
        return [AF_INET, AF_INET6].allSatisfy { family in
            let descriptor = socket(family, type, 0)
            guard descriptor >= 0 else { return false }
            defer { close(descriptor) }
            if family == AF_INET {
                var address = sockaddr_in()
                address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                address.sin_family = sa_family_t(AF_INET)
                address.sin_port = port.number.bigEndian
                return withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                } == 0
            }
            var only: Int32 = 1
            guard setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &only, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return false }
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.number.bigEndian
            return withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
            } == 0
        }
    }
}

extension ContainerNetworkStatus.Port {
    var failure: ContainerNetworkStatus.Binding.State? {
        guard isForwarded else { return nil }
        let failed = bindings.filter { $0.state != .bound && $0.state != .pending }
        guard failed.count > 1, !failed.allSatisfy({ $0.state == .addressInUse }) else { return failed.first?.state }
        return .failed(failed.map { binding in
            let reason = if case let .failed(message) = binding.state { message } else { String(localized: "Port in Use") }
            return "\(binding.address): \(reason)"
        }.joined(separator: "\n"))
    }
}

private extension ContainerNetworkStatus.Process {
    var isUnspecified: Bool {
        address == "0.0.0.0" || address == "::"
    }
}
