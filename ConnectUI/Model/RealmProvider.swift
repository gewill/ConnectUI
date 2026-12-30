import FileKit
import Foundation
import RealmSwift

enum RealmProvider {
  static func configuration(at url: URL) -> Realm.Configuration {
    // v1.1 used schema 1. Realm adds AppModel and its optional cache fields
    // automatically. Never replace a database that cannot be migrated.
    Realm.Configuration(
      fileURL: url,
      schemaVersion: 2,
      deleteRealmIfMigrationNeeded: false,
      objectTypes: [SaleModel.self, CurrencyModel.self, AppModel.self]
    )
  }

  static func open() throws -> Realm {
    let url = (Path.userDocuments + "ConnectUI.realm").url
    return try Realm(configuration: configuration(at: url))
  }

  #if DEBUG
  static var preview: Realm? {
    try? Realm(configuration: .init(inMemoryIdentifier: "Preview"))
  }
  #endif
}
