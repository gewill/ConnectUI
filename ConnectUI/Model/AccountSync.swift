import Foundation
import Security

// Each explicit upload has its own lifetime. A deletion marker for that UUID
// wins over stale edits, even if the old password reappears after an offline edit.
struct AccountSnapshot: Sendable {
  var records: [UUID: ConnectKeyModel] = [:]
  var deleted: Set<UUID> = []

  func merge(into book: AccountBook) throws -> (book: AccountBook, conflict: Bool) {
    var result = book
    var conflict = false
    for key in book.keys {
      guard let token = key.cloudID else { continue }
      if deleted.contains(token) {
        try result.remove(key.id)
      } else if let remote = records[token] {
        guard remote.id == key.id else { throw AccountBook.Failure.damaged }
        try result.save(remote, replacing: key.id)
      }
      // An empty query is not a deletion: the device may just be offline.
    }
    let groups = Dictionary(grouping: records.values.filter {
      guard let token = $0.cloudID else { return false }
      return !deleted.contains(token)
    }, by: \.id)
    for id in groups.keys.sorted() {
      guard let candidates = groups[id], candidates.count == 1, let key = candidates.first else {
        conflict = true
        continue
      }
      if let existing = result.keys.first(where: { $0.id == id }) {
        // Identical credentials can coexist without opting a local copy into sync.
        // Never attach a cloud deletion token or replace the device's nickname.
        if existing.cloudID != key.cloudID {
          let sameLocalKey = existing.cloudID == nil && !existing.truePrivateKey.isEmpty
            && existing.truePrivateKey == key.truePrivateKey
          if !sameLocalKey { conflict = true }
        }
      } else {
        try result.save(key, replacing: nil)
      }
    }
    if let original = book.selected, result.keys.contains(where: { $0.id == original }) {
      try result.select(original)
    } else if let first = result.keys.first {
      try result.select(first.id)
    }
    return (result, conflict)
  }
}

struct AccountSync: Sendable {
  enum Failure: Error { case unavailable, conflict }
  let service: String

  static var current: Self? {
    guard CredentialVault.current != nil, let bundle = Bundle.main.bundleIdentifier else { return nil }
    return Self(service: bundle + ".asc.sync.v1")
  }

  private func query(_ name: String? = nil) -> [String: Any] {
    var q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecUseDataProtectionKeychain as String: true,
      kSecAttrSynchronizable as String: true
    ]
    if let name { q[kSecAttrAccount as String] = name }
    return q
  }

  // Redact the original row in place. Either the update or the independent
  // marker can arrive first. A concurrent stale update cannot erase both.
  static let redaction = Data("ConnectUI.deleted.v1".utf8)

  func snapshot() throws -> AccountSnapshot {
    var q = query()
    q[kSecMatchLimit as String] = kSecMatchLimitAll
    q[kSecReturnAttributes as String] = true
    q[kSecReturnData as String] = true
    var value: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &value)
    if status == errSecItemNotFound { return AccountSnapshot() }
    guard status == errSecSuccess, let rows = value as? [[String: Any]] else { throw Failure.unavailable }
    return try Self.decode(rows)
  }

  static func decode(_ rows: [[String: Any]]) throws -> AccountSnapshot {
    var state = AccountSnapshot()
    for row in rows {
      guard let name = row[kSecAttrAccount as String] as? String else { throw Failure.unavailable }
      if name.hasPrefix("deleted."), let id = UUID(uuidString: String(name.dropFirst(8))) {
        state.deleted.insert(id)
      } else {
        guard let id = UUID(uuidString: name), let data = row[kSecValueData as String] as? Data else {
          throw Failure.unavailable
        }
        if data == Self.redaction {
          state.deleted.insert(id)
          continue
        }
        let key = try JSONDecoder().decode(ConnectKeyModel.self, from: data)
        guard key.cloudID == id, key.hasAccount, key.isValid, !key.truePrivateKey.isEmpty else {
          throw AccountBook.Failure.damaged
        }
        state.records[id] = key
      }
    }
    return state
  }

  private func add(_ name: String, data: Data, allowExisting: Bool = false) throws {
    var q = query(name)
    q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
    q[kSecValueData as String] = data
    let status = SecItemAdd(q as CFDictionary, nil)
    guard status == errSecSuccess || (allowExisting && status == errSecDuplicateItem) else {
      throw Failure.unavailable
    }
  }

  func publish(_ key: ConnectKeyModel) throws -> UUID {
    guard key.hasAccount, key.isValid, !key.truePrivateKey.isEmpty else { throw Failure.unavailable }
    let state = try snapshot()
    let matches = state.records.filter { $0.value.id == key.id && !state.deleted.contains($0.key) }
    if let match = matches.first {
      guard matches.count == 1, key.truePrivateKey == match.value.truePrivateKey else { throw Failure.conflict }
      return match.key
    }
    let id = UUID()
    var remote = key
    remote.cloudID = id
    try add(id.uuidString, data: JSONEncoder().encode(remote))
    return id
  }

  func replace(_ previous: ConnectKeyModel, with key: ConnectKeyModel) throws {
    let state = try snapshot()
    guard let id = previous.cloudID, key.cloudID == id, key.id == previous.id,
          !state.deleted.contains(id), state.records[id] == previous else { throw Failure.conflict }
    let update = [kSecValueData as String: try JSONEncoder().encode(key)]
    guard SecItemUpdate(query(id.uuidString) as CFDictionary, update as CFDictionary) == errSecSuccess
    else { throw Failure.unavailable }
  }

  func markDeleted(_ id: UUID) throws {
    try add("deleted." + id.uuidString, data: Data([1]), allowExisting: true)
  }

  func delete(_ id: UUID) throws {
    try markDeleted(id)
    try removePassword(id)
  }

  func removePassword(_ id: UUID) throws {
    let row = query(id.uuidString) as CFDictionary
    let update = [kSecValueData as String: Self.redaction] as CFDictionary
    let status = SecItemUpdate(row, update)
    if status == errSecSuccess || status == errSecItemNotFound { return }
    // The durable marker already exists. Never leave a secret solely because
    // this device could not replace its payload.
    let removed = SecItemDelete(row)
    guard removed == errSecSuccess || removed == errSecItemNotFound else { throw Failure.unavailable }
  }
}
