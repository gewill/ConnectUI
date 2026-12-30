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
  @Published private(set) var book = AccountBook()
  var connectKeyModel: ConnectKeyModel { book.current }
  @Published private(set) var vaultUnavailable = false
  private(set) var publicIcons = AppIconCache.scoped(to: "")
  @Published private(set) var clearing = false

  @MainActor func update(_ change: (inout AccountBook) throws -> Void) throws {
    guard !clearing, !vaultUnavailable, let vault = CredentialVault.current else { throw CredentialVault.Failure.unavailable }
    var next = book
    try change(&next)
    try vault.write(next)
    UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.connectKeyModel.rawValue)
    if next.current == book.current { book = next }
    else { activate(next) }
  }

  @MainActor func retryRestore() {
    guard vaultUnavailable, let vault = CredentialVault.current, let saved = try? vault.restore() else { return }
    vaultUnavailable = false
    activate(saved)
  }

  @MainActor private func activate(_ next: AccountBook) {
    book = next
    updateAPIProvider()
  }

  static let shared = Store()

  private var disk: OverviewCache?
  private(set) var buildIcons: BuildIconCache?
  var buildIconSize: Int64 { disk?.iconSize ?? 0 }

  private init() {
    do { book = try CredentialVault.current?.restore() ?? AccountBook() }
    catch { vaultUnavailable = true }
    publicIcons = .scoped(to: connectKeyModel.id)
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

  static let clearingSales = Notification.Name("ConnectUI.clearingSales")

  @MainActor func clear(_ kind: AccountCache, in realm: Realm, session: UUID) async throws {
    guard session == sessionID, !clearing, connectKeyModel.hasAccount else { throw CancellationError() }
    clearing = true
    defer { clearing = false }
    let account = connectKeyModel.id
    switch kind {
    case .apps:
      try disk?.delete([.catalog, .inbox])
      clearOverviewCache()
    case .icons:
      try await publicIcons.clearCache()
      try disk?.delete([.icons])
      await buildIcons?.clear()
    case .sales:
      NotificationCenter.default.post(name: Self.clearingSales, object: account)
    }
    try await kind.clearRows(in: realm, account: account)
    if kind == .icons { NotificationCenter.default.post(name: AppIconCache.cleared, object: account) }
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

  @MainActor func updateAPIProvider() {
    disk?.retire(purge: false)
    sessionInbox?.invalidate()
    catalogFreshness.reset()
    publicIcons = .scoped(to: connectKeyModel.id)
    sessionID = UUID()
    disk = OverviewCache(connectKeyModel)
    buildIcons = disk.map { BuildIconCache(disk: $0) }
    catalogFreshness = CatalogFreshness(disk: disk)
    sessionInbox = nil
    provider = try? APIProvider(
      configuration: APIConfiguration(
        issuerID: connectKeyModel.issuerID,
        privateKeyID: connectKeyModel.privateKeyID,
        privateKey: connectKeyModel.truePrivateKey
      ))
  }
}
