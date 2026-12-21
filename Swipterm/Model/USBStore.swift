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
        var vendorID: Int
        var productID: Int
        var serial: String
        var busID: String
        var isAttached: Bool?
        var isSeen: Bool

        var key: USBDeviceKey {
            USBDeviceKey(source: source, vendorID: UInt16(vendorID), productID: UInt16(productID), serial: serial, busID: busID)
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
        get { preferences.value(Bool.self, for: "usbExportEnabled") ?? false }
        set { preferences.set(newValue, for: "usbExportEnabled") }
    }

    var exportPort: UInt16 {
        get { preferences.value(UInt16.self, for: "usbExportPort") ?? USBHost.defaultPort }
        set { preferences.set(newValue, for: "usbExportPort") }
    }

    var exportedDevices: Set<USBDeviceKey> {
        get { preferences.value(Set<USBDeviceKey>.self, for: "usbExportedDevices") ?? [] }
        set { preferences.set(newValue, for: "usbExportedDevices") }
    }

    var servers: [Server] {
        try! database.read { try Server.order(Column("address")).fetchAll($0) }
    }

    func saveServer(_ server: Server) {
        try! database.write { try server.save($0) }
    }

    func removeServer(_ address: String) {
        try! database.write { db in
            _ = try Server.deleteOne(db, key: address)
            _ = try Item.filter(Column("source") == address).deleteAll(db)
        }
    }

    func attachedDevices(in containerID: String) -> Set<USBDeviceKey> {
        Set(items(in: containerID).filter { $0.isAttached == true }.map(\.key))
    }

    func seenDevices(in containerID: String) -> Set<USBDeviceKey> {
        Set(items(in: containerID).filter(\.isSeen).map(\.key))
    }

    func setAttached(_ attached: Bool, for device: USBDeviceKey, in containerID: String) {
        update([device], in: containerID) {
            $0.isAttached = attached
            $0.isSeen = !attached
        }
    }

    func markSeen(_ devices: [USBDeviceKey], in containerID: String) {
        update(devices, in: containerID) { $0.isSeen = true }
    }

    func removeAll(in containerID: String) {
        _ = try! database.write { try Item.filter(Column("containerID") == containerID).deleteAll($0) }
    }

    private func items(in containerID: String) -> [Item] {
        try! database.read { try Item.filter(Column("containerID") == containerID).fetchAll($0) }
    }

    private func update(_ devices: [USBDeviceKey], in containerID: String, _ change: (inout Item) -> Void) {
        try! database.write { db in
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
                    vendorID: Int(device.vendorID),
                    productID: Int(device.productID),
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
