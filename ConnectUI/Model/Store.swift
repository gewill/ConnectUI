//
//  Store.swift
//  ConnectUI
//
//  Created by will on 05/08/2023.
//

import AppStoreConnect_Swift_SDK
import Combine
import Foundation
import RealmSwift

class Store: ObservableObject {
  @Published var connectKeyModel: ConnectKeyModel = appDefaults[\.connectKeyModel] {
    didSet {
      appDefaults[\.connectKeyModel] = connectKeyModel
      disk?.retire(purge: !connectKeyModel.isValid || oldValue.id != connectKeyModel.id ||
                     oldValue.truePrivateKey != connectKeyModel.truePrivateKey)
      updateAPIProvider()
    }
  }

  static let shared = Store()

  private var disk: OverviewCache?
  private(set) var buildIcons: BuildIconCache?
  var buildIconSize: Int64 { disk?.iconSize ?? 0 }

  private init() {
    disk = OverviewCache(connectKeyModel)
    buildIcons = disk.map { BuildIconCache(disk: $0) }
    catalogFreshness = CatalogFreshness(disk: disk)
  }

  var overviewCacheSize: Int64 { disk?.size ?? 0 }

  @MainActor func clearOverviewCache() {
    sessionInbox?.invalidate()
    disk?.remove(.inbox)
    catalogFreshness.reset()
  }

  private(set) var sessionID = UUID()
  private(set) var catalogFreshness = CatalogFreshness()
  private var sessionInbox: ReviewInbox?

  @MainActor func reviewInbox() -> ReviewInbox {
    if let sessionInbox { return sessionInbox }
    let inbox = ReviewInbox(disk: disk) { [api = provider] id in
      ReviewFeed(appID: id, api: api, limit: 200)
    }
    sessionInbox = inbox
    return inbox
  }

  func updateAPIProvider() {
    sessionID = UUID()
    disk = OverviewCache(connectKeyModel)
    buildIcons = disk.map { BuildIconCache(disk: $0) }
    catalogFreshness = CatalogFreshness(disk: disk)
    sessionInbox = nil
    provider = try? APIProvider(
      configuration: APIConfiguration(
        issuerID: store.connectKeyModel.issuerID,
        privateKeyID: store.connectKeyModel.privateKeyID,
        privateKey: store.connectKeyModel.truePrivateKey
      ))
  }
}
