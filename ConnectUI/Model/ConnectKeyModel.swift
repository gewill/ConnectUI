import Foundation
import Security
import SwiftyUserDefaults

struct ConnectKeyModel: Codable, DefaultsSerializable, Equatable {
  var issuerID = ""
  var vendorNumber = ""
  var privateKeyID = ""
  var privateKey = ""
  var isValid = false
  var nickname: String?
  // Missing in legacy items. Only an explicit user action may assign this.
  var cloudID: UUID?
  var displayName: String {
    if let nickname, !nickname.isEmpty { return nickname }
    return vendorNumber.isEmpty ? privateKeyID : vendorNumber
  }

  var truePrivateKey: String {
    privateKey.replacingOccurrences(of: "-----BEGIN PRIVATE KEY-----", with: "")
      .replacingOccurrences(of: "-----END PRIVATE KEY-----", with: "")
      .filter { !$0.isWhitespace }
  }

  var id: String { issuerID + "_" + vendorNumber + "_" + privateKeyID }
  var hasAccount: Bool { !issuerID.isEmpty && !privateKeyID.isEmpty }
}

// Commit the complete local account set and its selection in one Keychain update.
// Keep the existing service and item to migrate without a second copy of the secret.
struct AccountBook: Codable, Equatable {
  enum Failure: Error { case duplicate, missing, damaged, changeIdentity }
  private(set) var keys: [ConnectKeyModel] = []
  private(set) var selected: String?
  var current: ConnectKeyModel { keys.first { $0.id == selected } ?? ConnectKeyModel() }

  init(keys: [ConnectKeyModel] = [], selected: String? = nil) { self.keys = keys; self.selected = selected }

  static func decode(_ data: Data) throws -> Self {
    let decoder = JSONDecoder()
    if let legacy = try? decoder.decode(ConnectKeyModel.self, from: data) {
      return Self(keys: [legacy], selected: legacy.id)
    }
    let book = try decoder.decode(Self.self, from: data)
    let links = book.keys.compactMap(\.cloudID)
    guard Set(links).count == links.count, Set(book.keys.map(\.id)).count == book.keys.count,
          book.keys.isEmpty ? book.selected == nil : book.keys.contains(where: { $0.id == book.selected })
    else { throw Failure.damaged }
    return book
  }

  mutating func save(_ key: ConnectKeyModel, replacing original: String?) throws {
    guard !keys.contains(where: { $0.id == key.id && $0.id != original }) else { throw Failure.duplicate }
    if let original {
      guard let index = keys.firstIndex(where: { $0.id == original }) else { throw Failure.missing }
      if keys[index].cloudID != nil && original != key.id { throw Failure.changeIdentity }
      var replacement = key
      replacement.cloudID = keys[index].cloudID
      keys[index] = replacement
    } else { keys.append(key) }
    selected = key.id
  }

  mutating func link(_ id: String, to cloudID: UUID?) throws {
    guard let index = keys.firstIndex(where: { $0.id == id }) else { throw Failure.missing }
    keys[index].cloudID = cloudID
  }

  mutating func select(_ id: String) throws {
    guard keys.contains(where: { $0.id == id }) else { throw Failure.missing }
    selected = id
  }

  mutating func rename(_ id: String, to name: String) throws {
    guard let index = keys.firstIndex(where: { $0.id == id }) else { throw Failure.missing }
    keys[index].nickname = name.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  mutating func remove(_ id: String) throws {
    guard let index = keys.firstIndex(where: { $0.id == id }) else { throw Failure.missing }
    keys.remove(at: index)
    if selected == id { selected = keys.first?.id }
  }
}

struct CredentialVault {
  enum Failure: Error { case unavailable }
  private let service: String
  init(service: String) { self.service = service }

  private var query: [String: Any] {
    var attributes: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: "active"
    ]
    // Preserve the original Mac login Keychain item. Never query synced rows here.
    #if !os(macOS)
    attributes[kSecUseDataProtectionKeychain as String] = true
    #endif
    return attributes
  }

  func read() throws -> AccountBook? {
    var request = query
    request[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data else { throw Failure.unavailable }
    return try AccountBook.decode(bytes)
  }

  func write(_ key: AccountBook) throws {
    var values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(key)]
    #if !os(macOS)
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    #endif
    let status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      guard SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil) == errSecSuccess
      else { throw Failure.unavailable }
    } else if status != errSecSuccess { throw Failure.unavailable }
  }

  static var current: Self? {
    guard let bundle = Bundle.main.bundleIdentifier, Bundle.main.bundleURL.pathExtension == "app",
          ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else { return nil }
    return Self(service: bundle + ".asc.credentials")
  }

  func restore() throws -> AccountBook {
    let legacyKey = UserDefaultsKeys.connectKeyModel.rawValue
    if let saved = try read() {
      UserDefaults.standard.removeObject(forKey: legacyKey)
      return saved
    }
    let legacy = appDefaults[\.connectKeyModel]
    guard !legacy.privateKey.isEmpty else { return AccountBook() }
    let book = AccountBook(keys: [legacy], selected: legacy.id)
    try write(book)
    guard try read() == book else { throw Failure.unavailable }
    UserDefaults.standard.removeObject(forKey: legacyKey)
    return book
  }
}
