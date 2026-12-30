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

enum PlatformType: String, CaseIterable {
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
    return "appId"
  }

  convenience init(app: AppStoreConnect_Swift_SDK.App) {
    self.init()
    appId = app.id
    name = app.attributes?.name ?? ""
    bundleID = app.attributes?.bundleID ?? ""
    sku = app.attributes?.sku ?? ""
    timestamp = Date()
  }

  func version(for platform: PlatformType) -> String {
    switch platform {
    case .iOS: return iosVersion
    case .mac: return macVersion
    case .appleTV: return tvVersion
    }
  }

  func setVersion(_ version: String, for platform: PlatformType) {
    switch platform {
    case .iOS: iosVersion = version
    case .mac: macVersion = version
    case .appleTV: tvVersion = version
    }
  }
}
