import Foundation
import GRDB
import SwiptermKit

nonisolated struct USBDeviceKey: Hashable, Codable {
    let source: String
    let vendorID: UInt16
    let productID: UInt16
    let serial: String
    let busID: String

    init(_ device: USBDevice) {
        source = device.source.address ?? ""
        vendorID = device.vendorID
        productID = device.productID
        serial = device.serial ?? ""
        busID = device.serial == nil ? device.busID : ""
    }

    fileprivate init(source: String, vendorID: UInt16, productID: UInt16, serial: String, busID: String) {
        self.source = source
        self.vendorID = vendorID
        self.productID = productID
        self.serial = serial
        self.busID = busID
    }
}

final class USBStore {
    private nonisolated struct Item: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "usb_devices"

        var containerID: String
        var source: String
        var vendorID: UInt16
        var productID: UInt16
        var serial: String
        var busID: String
        var isAttached: Bool?
        var isSeen: Bool

        var key: USBDeviceKey {
            USBDeviceKey(source: source, vendorID: vendorID, productID: productID, serial: serial, busID: busID)
        }
    }

    nonisolated struct Server: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "usb_servers"

        let address: String
        var isEnabled: Bool
    }

    private let database: DatabaseQueue
    private let preferences: PreferenceStore

    init(database: DatabaseQueue, preferences: PreferenceStore) {
        self.database = database
        self.preferences = preferences
    }

    var isExportEnabled: Bool {
        get throws { try preferences.read(Bool.self, for: "usbExportEnabled") ?? false }
    }

    func setExportEnabled(_ enabled: Bool) throws {
        try preferences.update(enabled, for: "usbExportEnabled")
    }

    var exportPort: UInt16 {
        get throws { try preferences.read(UInt16.self, for: "usbExportPort") ?? USBHost.defaultPort }
    }

    func setExportPort(_ port: UInt16) throws {
        try preferences.update(port, for: "usbExportPort")
    }

    var exportedDevices: Set<USBDeviceKey> {
        get throws { try preferences.read(Set<USBDeviceKey>.self, for: "usbExportedDevices") ?? [] }
    }

    func setExportedDevices(_ devices: Set<USBDeviceKey>) throws {
        try preferences.update(devices, for: "usbExportedDevices")
    }

    var servers: [Server] {
        get throws {
            let servers = try database.read { try Server.order(Column("address")).fetchAll($0) }
            for server in servers {
                guard try USBHost.normalizedAddress(server.address) == server.address else {
                    throw USBError.failed("usb_servers: invalid address \(server.address)")
                }
            }
            return servers
        }
    }

    func saveServer(_ server: Server) throws {
        try database.write { try server.save($0) }
    }

    func removeServer(_ address: String) throws {
        try database.write { db in
            _ = try Server.deleteOne(db, key: address)
            _ = try Item.filter(Column("source") == address).deleteAll(db)
        }
    }

    func devices(in containerID: String) throws -> (attached: Set<USBDeviceKey>, seen: Set<USBDeviceKey>) {
        let items = try database.read { try Item.filter(Column("containerID") == containerID).fetchAll($0) }
        return (Set(items.filter { $0.isAttached == true }.map(\.key)), Set(items.filter(\.isSeen).map(\.key)))
    }

    func setAttached(
        _ attached: Bool, for device: USBDeviceKey, in containerID: String, exportedDevices: Set<USBDeviceKey>? = nil
    ) throws {
        try update([device], in: containerID, exportedDevices: exportedDevices) {
            $0.isAttached = attached
            $0.isSeen = !attached
        }
    }

    func markSeen(_ devices: [USBDeviceKey], in containerID: String) {
        do {
            try update(devices, in: containerID) { $0.isSeen = true }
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

    private func update(
        _ devices: [USBDeviceKey], in containerID: String, exportedDevices: Set<USBDeviceKey>? = nil,
        _ change: (inout Item) -> Void
    ) throws {
        try database.write { db in
            if let exportedDevices {
                try PreferenceStore.update(exportedDevices, for: "usbExportedDevices", in: db)
            }
            for device in devices {
                let key: [String: (any DatabaseValueConvertible)?] = [
                    "containerID": containerID,
                    "source": device.source,
                    "vendorID": Int(device.vendorID),
                    "productID": Int(device.productID),
                    "serial": device.serial,
                    "busID": device.busID,
                ]
                var item = try Item.fetchOne(db, key: key) ?? Item(
                    containerID: containerID,
                    source: device.source,
                    vendorID: device.vendorID,
                    productID: device.productID,
                    serial: device.serial,
                    busID: device.busID,
                    isAttached: nil,
                    isSeen: false
                )
                change(&item)
                try item.save(db)
            }
        }
    }
}
