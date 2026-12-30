import FileKit
import Foundation
import RealmSwift

enum RealmProvider {
  static func configuration(at url: URL) -> Realm.Configuration {
    // Schema 3 adds an optional summary to schema 2 sales rows. Existing
    // rows are backfilled on demand. Never replace an unreadable database.
    Realm.Configuration(
      fileURL: url,
      schemaVersion: 3,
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
