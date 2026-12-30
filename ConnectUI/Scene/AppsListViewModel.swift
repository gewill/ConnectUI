import AppStoreConnect_Swift_SDK
import RealmSwift
import SwiftUI

typealias CatalogApp = AppStoreConnect_Swift_SDK.App

struct AppCatalog {
  var apps: () async throws -> [CatalogApp]
  var versions: (String) async throws -> PlatformVersions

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
    }, versions: provider.versions(for:))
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
    let directoryDate: Date
    let versionDates: [String: Date]
  }
  private let disk: OverviewCache?
  private var restored = false
  private var revision = UUID()

  init(disk: OverviewCache? = nil) { self.disk = disk }

  func restore(for account: String, at now: Date) async {
    guard !restored, let disk else { return }
    let token = revision
    guard let record = await disk.read(.catalog, as: Record.self), token == revision,
          record.accountID == account, valid(record.directoryDate, at: now) else { return }
    restored = true
    accountID = account
    membership = record.membership
    directoryDate = record.directoryDate
    versionDates = record.versionDates
  }

  func reset() {
    revision = UUID()
    restored = true
    disk?.remove(.catalog)
    directoryDate = nil
    versionDates.removeAll()
  }

  func save() async {
    restored = true
    guard let accountID, let directoryDate else { return }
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
  @Published private(set) var appIcons: [String: PlatformImage] = [:]
  @Published private(set) var versionDetails: [String: PlatformVersions] = [:]
  @Published private(set) var isLoading = false
  @Published private(set) var waitingForSummary = false
  @Published private(set) var lastUpdated: Date?
  @Published private(set) var loadError: LocalizedStringKey?

  private let freshness: CatalogFreshness
  private let now: () -> Date
  private let realm: Realm
  private let accountID: String
  private(set) var iconTask: Task<Void, Never>?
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
          self.versionDetails[app.appId] = app.cachedVersions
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

  func loadApps(using catalog: AppCatalog?, force: Bool = false,
                prioritizeSummary: (@MainActor () async -> Void)? = nil) async {
    guard !isLoading, !Task.isCancelled else { return }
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

    do {
      let instant = now()
      let bypass = force || UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue)
      if !bypass { await freshness.restore(for: accountID, at: instant) }
      try Task.checkCancellation()
      let ids = Set(appModels.map(\.appId))
      var fetched: [CatalogApp] = []
      var refreshed = false
      if bypass || freshness.accountID != accountID || freshness.membership != ids ||
          !freshness.valid(freshness.directoryDate, at: instant) {
        if bypass || freshness.accountID != accountID { freshness.reset() }
        freshness.directoryDate = nil
        fetched = try await catalog.apps()
        try Task.checkCancellation()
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
        guard self.freshness.valid(self.freshness.versionDates[app.appId], at: checkDate),
              app.cachedVersions != nil else { return app.appId }
        return nil
      }
      for id in pending { freshness.versionDates[id] = nil }
      loadIcons()
      await withTaskGroup(of: Void.self) { group in
        for (index, id) in pending.enumerated() {
          if index >= 8 { await group.next() }
          guard !Task.isCancelled else { break }
          group.addTask(priority: .utility) { await self.refreshVersions(id, using: catalog) }
        }
      }
      try Task.checkCancellation()
      if refreshed || !pending.isEmpty { await freshness.save() }
      if loadError == nil { lastUpdated = freshness.directoryDate }
    } catch {
      if !Task.isCancelled {
        if ReportFailure.classify(error) == .credentials, freshness === Store.shared.catalogFreshness {
          Store.shared.clearOverviewCache()
        } else if !appModels.isEmpty {
          loadIcons()
        }
        loadError = "Could not refresh apps. Check your connection and API key, then retry."
      }
    }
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
        let existing = realm.object(ofType: AppModel.self, forPrimaryKey: app.id)
        if let model = existing, model.accountID == accountID {
          model.name = app.attributes?.name ?? model.name
          model.bundleID = app.attributes?.bundleID ?? model.bundleID
          model.sku = app.attributes?.sku ?? model.sku
          model.isArchived = false
          model.timestamp = Date()
        } else {
          let model = AppModel(app: app)
          model.accountID = accountID
          realm.add(model, update: .modified)
        }
      }
    }
    restoreCache()
  }

  private func refreshVersions(_ id: String, using catalog: AppCatalog) async {
    do {
      let details = try await catalog.versions(id)
      try Task.checkCancellation()
      guard let model = cachedApp(id) else { return }
      try model.saveVersions(details)
      freshness.versionDates[id] = now()
      versionDetails[id] = details
    } catch {
      if !Task.isCancelled { loadError = "Some version information could not be updated." }
    }
  }

  private func cachedApp(_ id: String) -> AppModel? {
    appModels.filter("appId == %@", id).first
  }

  func resetIcons() {
    iconTask?.cancel()
    appIcons.removeAll()
  }

  private func loadIcons() {
    iconTask?.cancel()
    let requests = Array(appModels).map { IconRequest(id: $0.appId, bundle: $0.bundleID) }
    iconTask = Task(priority: .utility) { [weak self] in
      await AppIconCache.shared.load(requests) { [weak self] batch in
        guard let self, !Task.isCancelled else { return }
        var icons = appIcons
        for (app, data) in batch where cachedApp(app.id)?.bundleID == app.bundle {
          icons[app.id] = PlatformImage(data: data)
        }
        appIcons = icons
      }
    }
  }
}
