import Foundation
import GRDB

final nonisolated class PreferenceStore: Sendable {
    private struct Item: Codable, FetchableRecord, PersistableRecord {
        static let databaseTableName = "preferences"

        var name: String
        var data: Data
    }

    private let database: DatabaseQueue

    init(database: DatabaseQueue) {
        self.database = database
    }

    func value<T: Decodable>(_ type: T.Type, for name: String) -> T? {
        do {
            return try read(type, for: name)
        } catch {
            AppDatabase.report(error)
            return nil
        }
    }

    func read<T: Decodable>(_ type: T.Type, for name: String) throws -> T? {
        guard let item = try database.read({ try Item.fetchOne($0, key: name) }) else { return nil }
        do {
            return try JSONDecoder().decode(type, from: item.data)
        } catch {
            throw CocoaError(.coderReadCorrupt, userInfo: [
                NSLocalizedDescriptionKey: name,
                NSUnderlyingErrorKey: error,
            ])
        }
    }

    func update(_ value: (any Encodable)?, for name: String) throws {
        try database.write { db in
            try Self.update(value, for: name, in: db)
        }
    }

    static func update(_ value: (any Encodable)?, for name: String, in db: Database) throws {
        if let value {
            let data = try JSONEncoder().encode(value)
            try Item(name: name, data: data).save(db)
        } else {
            _ = try Item.deleteOne(db, key: name)
        }
    }
}
