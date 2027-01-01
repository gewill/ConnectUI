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

  enum SyncState { case idle, reading, checked, conflict, failed }
  @Published private(set) var syncState = SyncState.idle
  private var revision = UUID()
  private var readingAccounts = false

  @MainActor private func commit(_ next: AccountBook) throws {
    guard let vault = CredentialVault.current else { throw CredentialVault.Failure.unavailable }
    try vault.write(next)
    revision = UUID()
    UserDefaults.standard.removeObject(forKey: UserDefaultsKeys.connectKeyModel.rawValue)
    if next.current == book.current { book = next }
    else { activate(next) }
  }

  @MainActor func update(_ change: (inout AccountBook) throws -> Void) throws {
    guard demoTeam == nil, !clearing, !vaultUnavailable else { throw CredentialVault.Failure.unavailable }
    var next = book
    try change(&next)
    // Check again at commit, before any Keychain write. Sync and migration
    // preserve all records, even while StoreKit is resolving ownership.
    try AccountAccess.validate(pro: Purchases.shared.pro, selected: book.selected, previousCount: book.keys.count,
                               nextSelection: next.selected, nextIDs: next.keys.map(\.id))
    for old in book.keys {
      guard let token = old.cloudID else { continue }
      let replacement = next.keys.first { $0.id == old.id }
      guard replacement != old else { continue }
      guard let sync = AccountSync.current else { throw AccountSync.Failure.unavailable }
      if let replacement { try sync.replace(old, with: replacement) }
      else { try sync.delete(token) }
    }
    try commit(next)
  }

  @MainActor func setSync(_ enabled: Bool, for key: ConnectKeyModel) throws {
    guard demoTeam == nil, !clearing, !vaultUnavailable, book.keys.contains(key), let sync = AccountSync.current else {
      throw AccountSync.Failure.conflict
    }
    var next = book
    if enabled {
      guard key.cloudID == nil else { return }
      let id = try sync.publish(key)
      try next.link(key.id, to: id)
      try commit(next)
    } else if let id = key.cloudID {
      let state = try sync.snapshot()
      guard !state.deleted.contains(id), state.records[id] == key else { throw AccountSync.Failure.conflict }
      // Persist the retained copy before a deletion can arrive via Keychain.
      try next.link(key.id, to: nil)
      try commit(next)
      do { try sync.markDeleted(id) }
      catch {
        var retry = next
        try retry.link(key.id, to: id)
        try commit(retry)
        throw error
      }
      // Once marked, never relink the retained copy. Refresh retries password removal.
      try sync.removePassword(id)
    }
  }

  @MainActor func refreshAccounts(silently: Bool = false) async {
    guard demoTeam == nil, !clearing, !vaultUnavailable, !readingAccounts, let sync = AccountSync.current else { return }
    readingAccounts = true
    defer { readingAccounts = false }
    if !silently { syncState = .reading }
    let start = revision
    do {
      let snapshot = try await Task.detached(priority: .utility) { try sync.snapshot() }.value
      guard !clearing, start == revision else {
        if !silently { syncState = .idle }
        return
      }
      let merged = try snapshot.merge(into: book)
      if merged.book != book { try commit(merged.book) }
      for id in snapshot.deleted where snapshot.records[id] != nil { try sync.removePassword(id) }
      let result: SyncState = merged.conflict ? .conflict : .checked
      if syncState != result { syncState = result }
    } catch {
      guard start == revision, demoTeam == nil, !clearing else { return }
      if syncState != .failed { syncState = .failed }
    }
  }

  @MainActor func retryRestore() {
    guard demoTeam == nil, vaultUnavailable, let vault = CredentialVault.current, let saved = try? vault.restore() else { return }
    vaultUnavailable = false
    activate(saved)
  }

  @MainActor private func activate(_ next: AccountBook) {
    let old = book
    book = next
    updateAPIProvider()
    AlertCenter.shared.accountChanged(from: old, to: next)
  }

  static let shared = Store()

  private var disk: OverviewCache?
  private(set) var buildIcons: BuildIconCache?
  var buildIconSize: Int64 { disk?.iconSize ?? 0 }

  private(set) var demoTeam = DemoWorkspace.saved

  @MainActor func switchDemo(to team: Int?) {
    guard !clearing, team != demoTeam else { return }
    let next: AccountBook
    if let team {
      guard DemoWorkspace.teams.indices.contains(team) else { return }
      next = DemoWorkspace.book(team)
    } else {
      do { next = try CredentialVault.current?.restore() ?? AccountBook() }
      catch { vaultUnavailable = true; return }
    }
    revision = UUID()
    syncState = .idle
    vaultUnavailable = false
    demoTeam = team
    UserDefaults.standard.set(team, forKey: DemoWorkspace.preference)
    book = next
    updateAPIProvider()
    AlertCenter.shared.changeWorkspace()
  }

  private init() {
    if let demoTeam { book = DemoWorkspace.book(demoTeam); return }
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
    guard demoTeam == nil, session == sessionID, !clearing, connectKeyModel.hasAccount else { throw CancellationError() }
    clearing = true
    if kind != .icons { DashboardWriter.reset() }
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
    let inbox = ReviewInbox(disk: disk) { [api = provider, demo = demoTeam != nil] id in
      if demo { return ReviewFeed(sample: id) }
      return ReviewFeed(appID: id, api: api, limit: 200)
    }
    sessionInbox = inbox
    return inbox
  }

  @MainActor func updateAPIProvider() {
    WorkspaceSession.rotate()
    let previousIcons = publicIcons
    Task { await previousIcons.cancelPending() }
    disk?.retire(purge: false)
    sessionInbox?.invalidate()
    catalogFreshness.reset()
    publicIcons = .scoped(to: connectKeyModel.id)
    sessionID = UUID()
    DashboardWriter.reset()
    disk = OverviewCache(connectKeyModel)
    buildIcons = disk.map { BuildIconCache(disk: $0) }
    catalogFreshness = CatalogFreshness(disk: disk)
    sessionInbox = nil
    provider = makeProvider(connectKeyModel)
  }
}

#if DEBUG
// Opt-in, process-local QA. Never log a URL, query, header, account ID or response.
final class ReportProbe: RequestExecutor {
  private static let mode = ProcessInfo.processInfo.environment["CONNECTUI_REPORT_PROBE"]
  static let enabled = mode == "offline" || mode == "count"
  private let base = DefaultRequestExecutor()

  static func allow(_ kind: String) -> Bool {
    guard enabled else { return true }
    let offline = mode == "offline"
    NSLog("ReportProbe %@ %@", kind, offline ? "blocked" : "sent")
    return !offline
  }

  func execute(_ request: URLRequest, completion: @escaping (Result<Response<Data>, Error>) -> Void) {
    guard Self.allow(request.url?.lastPathComponent == "salesReports" ? "sales" : "asc") else {
      return completion(.failure(URLError(.notConnectedToInternet)))
    }
    base.execute(request, completion: completion)
  }

  func download(_ request: URLRequest, completion: @escaping (Result<Response<URL>, Error>) -> Void) {
    guard Self.allow("download") else { return completion(.failure(URLError(.notConnectedToInternet))) }
    base.download(request, completion: completion)
  }
}
#endif
