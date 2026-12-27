import Foundation
import GRDB
import SwiptermKit

final class PortForwardingStore {
    private nonisolated struct Item: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "port_forwarding"

        var containerID: String
        var transportProtocol: ContainerPort.TransportProtocol
        var port: UInt16
        var isForwarded: Bool?
        var isSeen: Bool

        var id: ContainerPort {
            ContainerPort(transportProtocol, port)
        }
    }

    private let database: DatabaseQueue

    init(database: DatabaseQueue) {
        self.database = database
    }

    func forwarding(in containerID: String) throws -> [ContainerPort: Bool] {
        try Dictionary(uniqueKeysWithValues: items(in: containerID).compactMap { item in
            item.isForwarded.map { (item.id, $0) }
        })
    }

    func seenPorts(in containerID: String) throws -> Set<ContainerPort> {
        try Set(items(in: containerID).filter(\.isSeen).map(\.id))
    }

    func setForwarding(_ enabled: Bool, for port: ContainerPort, in containerID: String) throws {
        try update([port], in: containerID) {
            $0.isForwarded = enabled
            $0.isSeen = !enabled
        }
    }

    func setSeen(_ seen: Bool, for ports: [ContainerPort], in containerID: String) {
        do {
            try update(ports, in: containerID) { $0.isSeen = seen }
        } catch {
            AppDatabase.report(error)
        }
    }

    func removeAll(in containerID: String) {
        do {
            _ = try database.write { try Item.filter(Column("containerID") == containerID).deleteAll($0) }
        } catch {
            AppDatabase.report(error)
        }
    }

    private func items(in containerID: String) throws -> [Item] {
        try database.read { try Item.filter(Column("containerID") == containerID).fetchAll($0) }
    }

    private func update(_ ports: [ContainerPort], in containerID: String, _ change: (inout Item) -> Void) throws {
        try database.write { db in
            for port in ports {
                let key: [String: (any DatabaseValueConvertible)?] = [
                    "containerID": containerID,
                    "transportProtocol": port.transportProtocol.rawValue,
                    "port": Int(port.number),
                ]
                var item = try Item.fetchOne(db, key: key) ?? Item(
                    containerID: containerID,
                    transportProtocol: port.transportProtocol,
                    port: port.number,
                    isForwarded: nil,
                    isSeen: false
                )
                change(&item)
                try item.save(db)
            }
        }
    }
}
