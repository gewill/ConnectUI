import Combine
import ConnectivityCore
import AppStoreConnect_Swift_SDK
import RealmSwift
import SwiftUI

typealias CatalogApp = AppStoreConnect_Swift_SDK.App

struct CatalogBatch {
  static let limit = 50
  var apps: [CatalogApp] = []
  var versions: [String: PlatformVersions] = [:]
  var truncated: [String: [AppStoreVersion]] = [:]

  mutating func append(_ page: AppsResponse) {
    apps.append(contentsOf: page.data)
    var included: [String: AppStoreVersion] = [:]
    for item in page.included ?? [] {
      if case .appStoreVersion(let version) = item { included[version.id] = version }
    }
    for app in page.data {
      guard let relationship = app.relationships?.appStoreVersions,
            let paging = relationship.meta?.paging, let ids = relationship.data?.map(\.id) else { continue }
      if Self.complete(ids, paging: paging, included: included) {
        versions[app.id] = ids.compactMap { included[$0] }.getVersionsByPlatform()
      } else if ids.count == Self.limit, let total = paging.total, total >= ids.count,
                Self.validRows(ids, included: included) {
        truncated[app.id] = ids.compactMap { included[$0] }
      }
    }
  }

  static func complete(_ ids: [String], paging: PagingInformation.Paging,
                       included: [String: AppStoreVersion]) -> Bool {
    // ASC can report total == limit even when the relationship is truncated.
    guard ids.count < min(limit, paging.limit), paging.nextCursor == nil,
          paging.total == ids.count else { return false }
    return validRows(ids, included: included)
  }

  private static func validRows(_ ids: [String], included: [String: AppStoreVersion]) -> Bool {
    guard Set(ids).count == ids.count else { return false }
    return ids.allSatisfy { id in
      guard let attributes = included[id]?.attributes else { return false }
      return attributes.platform != nil && attributes.versionString?.isEmpty == false &&
        (attributes.appStoreState != nil || attributes.appVersionState != nil)
    }
  }
}

struct AppCatalog {
  var apps: () async throws -> [CatalogApp]
  var versions: (String) async throws -> PlatformVersions
  var batch: (([String]?) async throws -> CatalogBatch)? = nil

  static func live(_ provider: APIProvider) -> Self {
    Self(apps: {
      let request = APIEndpoint.v1.apps.get(parameters: .init(
        sort: [.bundleID], fieldsApps: [.name, .bundleID, .sku]
      ))
      var apps: [CatalogApp] = []
      for try await page in provider.paged(request) {
        apps.append(contentsOf: page.data)
      }
      try Task.checkCancellation()
      return apps
    }, versions: provider.versions(for:), batch: { ids in
      let request = APIEndpoint.v1.apps.get(parameters: .init(
        filterID: ids, sort: [.bundleID], fieldsApps: [.name, .bundleID, .sku, .appStoreVersions],
        fieldsAppStoreVersions: [.platform, .versionString, .appStoreState, .appVersionState],
        limit: 50, include: [.appStoreVersions], limitAppStoreVersions: CatalogBatch.limit
      ))
      var result = CatalogBatch()
      for try await page in provider.paged(request) { result.append(page) }
      try Task.checkCancellation()
      return result
    })
  }
}

// Never infer version freshness from a directory or icon write.
final class CatalogFreshness {
  var accountID: String?
  var membership: Set<String> = []
  var directoryDate: Date?
  var versionDates: [String: Date] = [:]

  private struct Record: Codable {
    let accountID: String
    let membership: Set<String>
    let directoryDate: Date?
    let versionDates: [String: Date]
  }
  private let disk: OverviewCache?
  private var restored = false
  private(set) var revision = UUID()

  func detailIsFresh(_ app: AppModel, account: String, at now: Date) -> Bool {
    guard !app.isInvalidated, !app.isArchived, app.accountID == account,
          accountID == account, membership.contains(app.appId),
          !app.name.isEmpty, !app.bundleID.isEmpty,
          valid(directoryDate, at: now), valid(versionDates[app.appId], at: now) else { return false }
    return app.cachedVersions != nil
  }

  typealias Detail = (AppStoreConnect_Swift_SDK.App, PlatformVersions)
  private var details: [String: Task<Detail, Error>] = [:]

  @MainActor func detail(_ id: String, fetch: @escaping @MainActor () async throws -> Detail) async throws -> Detail {
    if let existing = details[id] { return try await existing.value }
    let token = revision
    let request = Task { try await fetch() }
    details[id] = request
    defer { if token == revision { details[id] = nil } }
    return try await request.value
  }

  init(disk: OverviewCache? = nil) { self.disk = disk }

  func restore(for account: String, at now: Date) async {
    guard !restored, let disk else { return }
    let token = revision
    guard let record = await disk.read(.catalog, as: Record.self), token == revision,
          record.accountID == account, record.directoryDate.map({ $0 <= now }) ?? true else { return }
    restored = true
    accountID = account
    membership = record.membership
    directoryDate = record.directoryDate
    versionDates = record.versionDates
  }

  func reset() {
    for task in details.values { task.cancel() }
    details.removeAll()
    revision = UUID()
    restored = true
    disk?.remove(.catalog)
    directoryDate = nil
    versionDates.removeAll()
  }

  func save() async {
    restored = true
    guard let accountID else { return }
    await disk?.write(Record(accountID: accountID, membership: membership,
                             directoryDate: directoryDate, versionDates: versionDates), to: .catalog)
  }

  func valid(_ date: Date?, at now: Date) -> Bool {
    guard let date else { return false }
    return (0..<600).contains(now.timeIntervalSince(date))
  }
}

@MainActor final class AppsListViewModel: ObservableObject {
  @Published var searchText = ""
  @Published var selectedAppID: String?
  @Published private(set) var appIcons: [String: PlatformImage] = [:]
  @Published private(set) var versionDetails: [String: PlatformVersions] = [:]
  @Published private(set) var isLoading = false
  @Published private(set) var waitingForSummary = false
  @Published private(set) var lastUpdated: Date?
  @Published private(set) var loadError: LocalizedStringKey?

  @Published private(set) var recoveryID: UUID?
  private let recovery = RecoveryCoordinator()
  private let freshness: CatalogFreshness
  private let now: () -> Date
  private let realm: Realm
  let accountID: String
  private let sessionID = Store.shared.sessionID
  private(set) var iconTask: Task<Void, Never>?
  private var displayedIcons: [IconRequest: Data] = [:]
  private var token: NotificationToken?
  let appModels: Results<AppModel>

  var filteredApps: Results<AppModel> {
    if searchText.isEmpty { return appModels }
    return appModels.filter("name CONTAINS[cd] %@ OR bundleID CONTAINS[cd] %@ OR sku CONTAINS[cd] %@", searchText, searchText, searchText)
  }

  init(realm: Realm, accountID: String, freshness: CatalogFreshness = Store.shared.catalogFreshness,
       now: @escaping () -> Date = Date.init) {
    self.freshness = freshness
    self.now = now
    self.realm = realm
    self.accountID = accountID
    appModels = realm.objects(AppModel.self)
      .filter("isArchived == false AND accountID == %@", accountID)
      .sorted(byKeyPath: "bundleID")
    restoreCache()
    token = appModels.observe(keyPaths: ["versionSnapshot"]) { [weak self] changes in
      guard let self, case let .update(models, deletions, insertions, changes) = changes else { return }
      if !deletions.isEmpty || !insertions.isEmpty {
        self.restoreCache()
      } else {
        // The detail screen may have refreshed a snapshot while the list was hidden.
        for index in changes {
          let app = models[index]
          let versions = app.cachedVersions
          if self.versionDetails[app.appId] != versions { self.versionDetails[app.appId] = versions }
        }
      }
    }
  }

  private func restoreCache() {
    var icons = appIcons.filter { cachedApp($0.key) != nil }
    var versions: [String: PlatformVersions] = [:]
    for app in appModels {
      if icons[app.appId] == nil, let data = app.iconData { icons[app.appId] = PlatformImage(data: data) }
      versions[app.appId] = app.cachedVersions
    }
    appIcons = icons
    versionDetails = versions
  }

  private let reconnect = ReadRecovery<String>()
  private var waitingForAvailability: UUID?

  func updateRecovery(available: Bool, sales: ReportViewModel) {
    guard available else {
      waitingForAvailability = recoveryID
      reconnect.setAvailable(false)
      return
    }
    guard let id = recoveryID else {
      waitingForAvailability = nil
      reconnect.cancel(accountID)
      return
    }
    reconnect.enqueue(accountID, ticket: id, eligible: { [weak self] in
      self?.sessionID == store.sessionID && self?.recoveryID == id
    }) { [weak self, weak sales] in
      guard let self, let provider, let sales else { return true }
      // A cancelled SDK request may still be unwinding after a quick path flap.
      // Wait for it to release the loader instead of dropping this wake-up.
      if self.isLoading {
        for await busy in self.$isLoading.values where !busy { break }
      }
      guard !Task.isCancelled, self.sessionID == store.sessionID, self.recoveryID == id else { return true }
      let resumed = self.waitingForAvailability == id
      self.waitingForAvailability = nil
      await self.recoverDirectory(id, using: .live(provider), delays: Self.recoveryDelays(resumed: resumed),
                                  prioritizeSummary: sales.prioritizeSummary)
      return self.recoveryID != id
    }
    reconnect.setAvailable(true)
  }

  // A foreground/path transition already supplied a readiness signal. If the
  // path never went down (DNS, permissions), retain the initial backoff.
  static func recoveryDelays(resumed: Bool) -> [UInt64] {
    [resumed ? 0 : 500_000_000, 1_500_000_000, 4_000_000_000]
  }

  func recoverDirectory(_ id: UUID, using catalog: AppCatalog,
                        delays: [UInt64],
                        prioritizeSummary: (@MainActor () async -> Void)? = nil) async {
    let policy = ReadRetryPolicy(delaysNanoseconds: delays)
    let exhausted = await recovery.recover(ticket: id, policy: policy, eligible: {
      recoveryID == id && !isLoading && sessionID == store.sessionID
    }) {
      await loadApps(using: catalog, recovering: true, prioritizeSummary: prioritizeSummary)
    }
    if exhausted { loadError = "Network request failed." }
  }

  func loadApps(using catalog: AppCatalog?, force: Bool = false, recovering: Bool = false,
                prioritizeSummary: (@MainActor () async -> Void)? = nil) async {
    guard sessionID == store.sessionID, !isLoading, !Task.isCancelled else { return }
    if realm.demoScope != nil { lastUpdated = now(); return }
    if !recovering {
      reconnect.cancel(accountID)
      recoveryID = nil
    }
    let bypass = force || UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue)
    let instant = now()
    if !bypass, catalog != nil, loadError == nil, lastUpdated != nil,
       freshness.accountID == accountID, freshness.directoryDate == lastUpdated,
       freshness.valid(lastUpdated, at: instant), appModels.count == freshness.membership.count,
       appModels.allSatisfy({ freshness.membership.contains($0.appId) &&
         freshness.valid(freshness.versionDates[$0.appId], at: instant) && $0.cachedVersions != nil }) {
      loadIcons()
      return
    }
    loadError = nil
    guard let catalog else {
      loadError = "Connect your API key to see your apps"
      return
    }
    isLoading = true
    waitingForSummary = prioritizeSummary != nil && appModels.isEmpty
    defer {
      waitingForSummary = false
      isLoading = false
    }

    var revision = freshness.revision
    var fetchingDirectory = false
    var previousDates: [String: Date] = [:]
    do {
      await freshness.restore(for: accountID, at: instant)
      try Task.checkCancellation()
      guard sessionID == store.sessionID, revision == freshness.revision else { return }
      let ids = Set(appModels.map(\.appId))
      var fetched: [CatalogApp] = []
      var refreshed = false
      var truncated: [String: [AppStoreVersion]] = [:]
      var bundled: [String: PlatformVersions] = [:]
      if !ids.isEmpty && !bypass { loadIcons() }
      if bypass || freshness.accountID != accountID || freshness.membership != ids ||
          !freshness.valid(freshness.directoryDate, at: instant) {
        // A forced read still bypasses all versions. Preserve only the dates
        // of this account in case the directory request itself fails offline.
        if bypass && freshness.accountID == accountID { previousDates = freshness.versionDates }
        if bypass || freshness.accountID != accountID { freshness.reset() }
        revision = freshness.revision
        freshness.directoryDate = nil
        fetchingDirectory = true
        if let batch = catalog.batch, !ids.isEmpty {
          do {
            let result = try await batch(nil)
            fetched = result.apps
            bundled = result.versions
            truncated = result.truncated
          } catch {
            guard ReportFailure.classify(error) == .request(400) else { throw error }
            fetched = try await catalog.apps()
          }
        } else {
          // Keep the cold first screen independent of the larger version payload.
          fetched = try await catalog.apps()
        }
        try Task.checkCancellation()
        guard sessionID == store.sessionID, revision == freshness.revision else { return }
        fetchingDirectory = false
        try saveApps(fetched)
        refreshed = true
        freshness.accountID = accountID
        freshness.membership = Set(fetched.map(\.id))
        freshness.versionDates = freshness.versionDates.filter { freshness.membership.contains($0.key) && ids.contains($0.key) }
        freshness.directoryDate = now()
      }
      if waitingForSummary && !fetched.isEmpty {
        await prioritizeSummary?()
        try Task.checkCancellation()
      }
      waitingForSummary = false
      let checkDate = now()
      let pending = Array(appModels).compactMap { app -> String? in
        let id = app.appId
        // Complete rows always supersede a snapshot. A capped relationship
        // can invalidate it but must never replace it or extend its lifetime.
        guard bundled[id] == nil, self.freshness.valid(self.freshness.versionDates[id], at: checkDate),
              let cached = app.cachedVersions else { return id }
        if refreshed {
          guard let page = truncated[id], page.agrees(with: cached) else { return id }
        }
        return nil
      }
      for id in pending { freshness.versionDates[id] = nil }
      if bypass || ids.isEmpty || ids != freshness.membership { loadIcons(force: bypass) }
      if let batch = catalog.batch, pending.count > 1, !refreshed || ids.isEmpty {
        for offset in stride(from: 0, to: pending.count, by: 50) {
          let chunk = Array(pending[offset..<min(offset + 50, pending.count)])
          do {
            let result = try await batch(chunk)
            bundled.merge(result.versions) { _, newer in newer }
          } catch {
            guard ReportFailure.classify(error) == .request(400) else { throw error }
            break
          }
          try Task.checkCancellation()
        }
      }
      let fallback = pending.filter { bundled[$0] == nil }
      guard sessionID == store.sessionID, revision == freshness.revision else { return }
      try applyBatch(bundled, pending: pending)
      await withTaskGroup(of: Void.self) { group in
        for (index, id) in fallback.enumerated() {
          if index >= 8 { await group.next() }
          guard !Task.isCancelled else { break }
          group.addTask(priority: .utility) { await self.refreshVersions(id, using: catalog) }
        }
      }
      try Task.checkCancellation()
      guard sessionID == store.sessionID, revision == freshness.revision else { return }
      if refreshed || !pending.isEmpty { await freshness.save() }
      if loadError == nil { lastUpdated = freshness.directoryDate }
      recoveryID = nil
    } catch {
      if !Task.isCancelled, sessionID == store.sessionID, revision == freshness.revision {
        if fetchingDirectory, APIAccess.classify(error) == .offline {
          if !previousDates.isEmpty {
            freshness.versionDates = previousDates
            // A nil directory date forces a new batch even after relaunch.
            await freshness.save()
            guard !Task.isCancelled, sessionID == store.sessionID, revision == freshness.revision else { return }
          }
          if recoveryID == nil { recoveryID = UUID() }
          loadError = "Waiting for a network connection…"
          return
        }
        recoveryID = nil
        guard sessionID == store.sessionID else { return }
        let failure = ReportFailure.classify(error)
        if failure == .credentials || failure == .forbidden {
          if freshness === Store.shared.catalogFreshness { Store.shared.clearOverviewCache() }
          loadError = failure == .credentials ? "Authentication failed" : "Access denied"
        } else {
          loadError = "Could not refresh apps. Check your connection and API key, then retry."
        }
      }
    }
  }

  private func applyBatch(_ bundled: [String: PlatformVersions], pending: [String]) throws {
    guard !bundled.isEmpty else { return }
    var changes: [(AppModel, PlatformVersions)] = []
    var accepted: [String: PlatformVersions] = [:]
    for id in pending {
      guard let details = bundled[id], let model = cachedApp(id) else { continue }
      if model.cachedVersions != details { changes.append((model, details)) }
      accepted[id] = details
    }
    if !changes.isEmpty {
      try realm.write {
        for (model, details) in changes { try model.applyVersions(details) }
      }
      versionDetails.merge(accepted) { _, updated in updated }
    }
    let timestamp = now()
    for id in accepted.keys { freshness.versionDates[id] = timestamp }
  }

  // Only reconcile membership after every page succeeds. Keep old snapshots
  // until a complete per-app version response is available.
  private func saveApps(_ apps: [CatalogApp]) throws {
    let ids = Set(apps.map(\.id))
    try realm.write {
      for stale in Array(appModels) where !ids.contains(stale.appId) {
        stale.isArchived = true
      }
      for app in apps {
        let existing = realm.object(ofType: AppModel.self, forPrimaryKey: AppModel.key(accountID, app.id))
        if let model = existing, model.accountID == accountID {
          let name = app.attributes?.name ?? model.name
          let bundle = app.attributes?.bundleID ?? model.bundleID
          let sku = app.attributes?.sku ?? model.sku
          if !model.isArchived && model.name == name && model.bundleID == bundle && model.sku == sku { continue }
          model.name = name
          model.bundleID = bundle
          model.sku = sku
          model.isArchived = false
          model.timestamp = Date()
        } else {
          let model = AppModel(app: app)
          model.accountID = accountID
          model.cacheID = AppModel.key(accountID, app.id)
          realm.add(model, update: .modified)
        }
      }
    }
    restoreCache()
  }

  private func refreshVersions(_ id: String, using catalog: AppCatalog) async {
    do {
      let revision = freshness.revision
      let details = try await catalog.versions(id)
      guard sessionID == store.sessionID, revision == freshness.revision else { return }
      try Task.checkCancellation()
      try storeVersions(details, for: id)
    } catch {
      if !Task.isCancelled { loadError = "Some version information could not be updated." }
    }
  }

  private func storeVersions(_ details: PlatformVersions, for id: String) throws {
    guard let model = cachedApp(id) else { return }
    if model.cachedVersions != details {
      try model.saveVersions(details)
      versionDetails[id] = details
    }
    freshness.versionDates[id] = now()
  }

  private func cachedApp(_ id: String) -> AppModel? {
    appModels.filter("appId == %@", id).first
  }

  func resetIcons() {
    iconTask?.cancel()
    displayedIcons.removeAll()
    appIcons.removeAll()
  }

  private func loadIcons(force: Bool = false) {
    guard store.demoTeam == nil else { return }
    guard sessionID == store.sessionID, accountID == store.connectKeyModel.id else { return }
    iconTask?.cancel()
    let requests = Array(appModels).map { IconRequest(id: $0.appId, bundle: $0.bundleID) }
    let active = Set(requests)
    displayedIcons = displayedIcons.filter { active.contains($0.key) }
    // Do not put cold artwork behind the catalog's slowest version request.
    // A restored catalog can already be fresh while loadApps is still running.
    let instant = now()
    let versions = versionDetails.filter { id, _ in
      !force && freshness.accountID == accountID && freshness.membership.contains(id)
        && freshness.valid(freshness.versionDates[id], at: instant)
    }
    let source = BuildIconSource.current(account: accountID, versions: versions)
    let session = store.sessionID
    let icons = store.publicIcons
    iconTask = Task(priority: .utility) { [weak self] in
      await icons.load(requests, builds: source, force: force) { [weak self] batch in
        guard let self, !Task.isCancelled, session == store.sessionID else { return }
        var updates: [String: PlatformImage] = [:]
        for (app, data) in batch where cachedApp(app.id)?.bundleID == app.bundle {
          if data.isEmpty {
            displayedIcons[app] = nil
            if appIcons[app.id] != nil { appIcons[app.id] = nil }
            continue
          }
          guard displayedIcons[app] != data || appIcons[app.id] == nil,
                let image = PlatformImage(data: data) else { continue }
          displayedIcons[app] = data
          updates[app.id] = image
        }
        if !updates.isEmpty { appIcons.merge(updates) { _, new in new } }
      }
    }
  }
}
