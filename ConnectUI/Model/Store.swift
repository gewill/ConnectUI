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
      updateAPIProvider()
    }
  }

  static let shared = Store()

  private init() {}

  private(set) var sessionID = UUID()
  private(set) var catalogFreshness = CatalogFreshness()
  private var sessionInbox: ReviewInbox?

  @MainActor func reviewInbox() -> ReviewInbox {
    if let sessionInbox { return sessionInbox }
    let inbox = ReviewInbox { [api = provider] id in
      ReviewFeed(appID: id, api: api, limit: 200)
    }
    sessionInbox = inbox
    return inbox
  }

  func updateAPIProvider() {
    sessionID = UUID()
    catalogFreshness = CatalogFreshness()
    sessionInbox = nil
    provider = try? APIProvider(
      configuration: APIConfiguration(
        issuerID: store.connectKeyModel.issuerID,
        privateKeyID: store.connectKeyModel.privateKeyID,
        privateKey: store.connectKeyModel.truePrivateKey
      ))
  }
}
