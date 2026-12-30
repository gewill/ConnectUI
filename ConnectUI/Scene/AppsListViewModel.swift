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

// Realm owns the data. Only successful reads in this credential session grant freshness.
final class CatalogFreshness {
  var accountID: String?
  var membership: Set<String> = []
  var directoryDate: Date?
  var versionDates: [String: Date] = [:]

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
  private lazy var iconCache = AppIconCache.shared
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
    var icons: [String: PlatformImage] = [:]
    var versions: [String: PlatformVersions] = [:]
    for app in appModels {
      if let data = app.iconData { icons[app.appId] = PlatformImage(data: data) }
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
      let ids = Set(appModels.map(\.appId))
      var fetched: [CatalogApp] = []
      if bypass || freshness.accountID != accountID || freshness.membership != ids ||
          !freshness.valid(freshness.directoryDate, at: instant) {
        freshness.directoryDate = nil
        if bypass || freshness.accountID != accountID { freshness.versionDates.removeAll() }
        fetched = try await catalog.apps()
        try Task.checkCancellation()
        try saveApps(fetched)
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
      let iconApps = fetched
      async let icons: Void = loadIcons(iconApps)
      await withTaskGroup(of: Void.self) { group in
        for (index, id) in pending.enumerated() {
          if index >= 8 { await group.next() }
          guard !Task.isCancelled else { break }
          group.addTask(priority: .utility) { await self.refreshVersions(id, using: catalog) }
        }
      }
      await icons
      try Task.checkCancellation()
      if loadError == nil { lastUpdated = freshness.directoryDate }
    } catch {
      if !Task.isCancelled {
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

  private func updateIcon(appId: String, image: PlatformImage, data: Data?) {
    guard !Task.isCancelled, let model = cachedApp(appId) else { return }
    appIcons[appId] = image
    if let data, model.iconData != data {
      do { try realm.write { model.iconData = data } }
      catch { loadError = "Could not save the app icon cache." }
    }
  }

  private func loadIcons(_ apps: [CatalogApp]) async {
    await withTaskGroup(of: Void.self) { group in
      for app in apps {
        guard !Task.isCancelled else { break }
        group.addTask(priority: .utility) { await self.loadAppIcon(app: app) }
      }
    }
  }

  private func loadAppIcon(app: AppStoreConnect_Swift_SDK.App) async {
    let bundleID = app.attributes?.bundleID ?? ""
    let appId = app.id

    guard !Task.isCancelled, !bundleID.isEmpty else { return }
    if let cachedIcon = iconCache.getIcon(for: bundleID) {
      updateIcon(appId: appId, image: cachedIcon, data: cachedIcon.pngData)
      return
    }

    // Fetch icon from iTunes API with timeout handling
    do {
      let itunesURL = "https://itunes.apple.com/lookup?bundleId=\(bundleID)&limit=1"
      guard let url = URL(string: itunesURL) else { return }

      // Configure session with timeout
      let sessionConfig = URLSessionConfiguration.default
      sessionConfig.timeoutIntervalForRequest = 10
      sessionConfig.timeoutIntervalForResource = 30
      let session = URLSession(configuration: sessionConfig)

      let (data, _) = try await session.data(from: url)

      struct iTunesResponse: Codable {
        let results: [iTunesResult]
      }

      struct iTunesResult: Codable {
        let artworkUrl512: String?
      }

      if let response = try? JSONDecoder().decode(iTunesResponse.self, from: data),
         let artworkURL = response.results.first?.artworkUrl512,
         let iconURL = URL(string: artworkURL) {

        // Download icon with timeout handling
        let iconSessionConfig = URLSessionConfiguration.default
        iconSessionConfig.timeoutIntervalForRequest = 10
        iconSessionConfig.timeoutIntervalForResource = 30
        let iconSession = URLSession(configuration: iconSessionConfig)

        let (iconData, _) = try await iconSession.data(from: iconURL)
        if let image = PlatformImage(data: iconData) {
          iconCache.saveIcon(image, for: bundleID)
          updateIcon(appId: appId, image: image, data: iconData)
        }
      }
    } catch {
      print("Failed to load icon from iTunes API for \(bundleID): \(error.localizedDescription)")
    }
  }
}
