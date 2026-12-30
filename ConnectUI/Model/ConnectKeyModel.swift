import Foundation
import Security
import SwiftyUserDefaults

struct ConnectKeyModel: Codable, DefaultsSerializable, Equatable {
  var issuerID = ""
  var vendorNumber = ""
  var privateKeyID = ""
  var privateKey = ""
  var isValid = false

  var truePrivateKey: String {
    privateKey.replacingOccurrences(of: "-----BEGIN PRIVATE KEY-----", with: "")
      .replacingOccurrences(of: "-----END PRIVATE KEY-----", with: "")
      .filter { !$0.isWhitespace }
  }

  var id: String { issuerID + "_" + vendorNumber + "_" + privateKeyID }
  var hasAccount: Bool { !issuerID.isEmpty && !vendorNumber.isEmpty && !privateKeyID.isEmpty }
}

// Keep identity and secret in one item. An unsuccessful replacement must leave
// the previously saved account usable. Do not share items with previews or QA.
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
    // macOS uses the login keychain. Data protection on Mac would also
    // require a provisioned keychain access group for local development.
    #if !os(macOS)
    attributes[kSecUseDataProtectionKeychain as String] = true
    #endif
    return attributes
  }

  func read() throws -> ConnectKeyModel? {
    var request = query
    request[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let bytes = result as? Data else { throw Failure.unavailable }
    return try JSONDecoder().decode(ConnectKeyModel.self, from: bytes)
  }

  func write(_ key: ConnectKeyModel) throws {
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

  func restore() throws -> ConnectKeyModel {
    let legacyKey = UserDefaultsKeys.connectKeyModel.rawValue
    if let saved = try read() {
      UserDefaults.standard.removeObject(forKey: legacyKey)
      return saved
    }
    let legacy = appDefaults[\.connectKeyModel]
    guard !legacy.privateKey.isEmpty else { return legacy }
    try write(legacy)
    guard try read() == legacy else { throw Failure.unavailable }
    UserDefaults.standard.removeObject(forKey: legacyKey)
    return legacy
  }
}
