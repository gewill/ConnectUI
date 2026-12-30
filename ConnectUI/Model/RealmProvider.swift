import FileKit
import Foundation
import RealmSwift

enum RealmProvider {
  static func configuration(at url: URL) -> Realm.Configuration {
    // Schema 4 separates apps shared by two teams. Never assign unowned rows
    // to the first account to sign in, or replace an unreadable database.
    Realm.Configuration(
      fileURL: url,
      schemaVersion: 4,
      migrationBlock: { migration, version in
        if version < 4 {
          migration.enumerateObjects(ofType: AppModel.className()) { _, row in
            guard let row, let app = row["appId"] as? String else { return }
            row["cacheID"] = AppModel.key(row["accountID"] as? String, app)
          }
        }
      },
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
