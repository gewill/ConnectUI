//
//  AppModel.swift
//  ConnectUI
//
//  Created by RxWill on 2026-03-28.
//

import AppStoreConnect_Swift_SDK
import Foundation
import RealmSwift

// MARK: - Platform Type

enum PlatformType: String, CaseIterable, Codable {
  case iOS = "iOS"
  case mac = "Mac"
  case appleTV = "Apple TV"

  var icon: String {
    switch self {
    case .iOS: return "iphone"
    case .mac: return "desktopcomputer"
    case .appleTV: return "appletv"
    }
  }
}

// MARK: - App Model (Realm)

class AppModel: BaseModel {
  @Persisted var cacheID = ""
  static func key(_ account: String?, _ app: String) -> String {
    guard let account else { return "legacy:" + app }
    return "\(account.utf8.count):\(account):\(app)"
  }

  @Persisted(indexed: true) var appId: String = ""
  @Persisted var name: String = ""
  @Persisted var bundleID: String = ""
  @Persisted var sku: String = ""
  @Persisted var iconData: Data?
  @Persisted var accountID: String?
  @Persisted var versionSnapshot: Data?
  @Persisted var iosVersion: String = ""
  @Persisted var macVersion: String = ""
  @Persisted var tvVersion: String = ""
  @Persisted var timestamp: Date = Date()

  override static func primaryKey() -> String? {
    return "cacheID"
  }

  convenience init(app: AppStoreConnect_Swift_SDK.App) {
    self.init()
    appId = app.id
    name = app.attributes?.name ?? ""
    bundleID = app.attributes?.bundleID ?? ""
    sku = app.attributes?.sku ?? ""
    timestamp = Date()
  }

  var cachedVersions: PlatformVersions? {
    guard let versionSnapshot else { return nil }
    return try? JSONDecoder().decode(PlatformVersions.self, from: versionSnapshot)
  }

  func saveVersions(_ versions: PlatformVersions) throws {
    guard let realm, !isInvalidated else { return }
    try realm.write { try applyVersions(versions) }
  }

  // The caller owns the Realm write so a directory page can commit as one unit.
  func applyVersions(_ versions: PlatformVersions) throws {
    versionSnapshot = try JSONEncoder().encode(versions)
    for platform in PlatformType.allCases {
      setVersion(versions[platform]?.liveVersion ?? "", for: platform)
    }
  }

  private func setVersion(_ version: String, for platform: PlatformType) {
    switch platform {
    case .iOS: iosVersion = version
    case .mac: macVersion = version
    case .appleTV: tvVersion = version
    }
  }
}
