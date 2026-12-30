import AppStoreConnect_Swift_SDK
import Foundation

struct BuildArtwork: Sendable {
  let id: String
  let uploaded: Date
  let state: String?
  let url: URL

  var priority: Int {
    switch state {
    case "READY_FOR_SALE", "READY_FOR_DISTRIBUTION": return 3
    case "IN_REVIEW", "WAITING_FOR_REVIEW", "PENDING_APPLE_RELEASE", "PENDING_DEVELOPER_RELEASE",
         "ACCEPTED", "PROCESSING_FOR_DISTRIBUTION", "PROCESSING_FOR_APP_STORE": return 2
    case "PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW": return 1
    default: return 0
    }
  }

  func preferred(to other: Self) -> Bool {
    (priority, uploaded, id) > (other.priority, other.uploaded, other.id)
  }

  static func imageURL(_ template: String) -> URL? {
    let path = template.replacingOccurrences(of: "{w}", with: "128")
      .replacingOccurrences(of: "{h}", with: "128").replacingOccurrences(of: "{f}", with: "png")
    guard let url = URL(string: path), url.scheme == "https", url.host?.hasSuffix(".mzstatic.com") == true,
          url.user == nil, url.password == nil else { return nil }
    return url
  }

  static func resolve(_ apps: [IconRequest], using api: APIProvider,
                      versions: [String: PlatformVersions]) async throws -> [IconRequest: Self] {
    // Reuse the catalog's version IDs. Fetch history only for apps with
    // no linked build, including old snapshots without version IDs.
    let ids = apps.flatMap { app in
      versions[app.id]?.values.flatMap { [$0.liveID, $0.upcomingID].compactMap { $0 } } ?? []
    }
    var result: [IconRequest: Self] = [:]
    for i in stride(from: 0, to: ids.count, by: 40) {
      let chunk = Array(ids[i..<min(i + 40, ids.count)])
      let linked = try await query(apps, using: api, versionIDs: chunk)
      result.merge(linked) { $0.preferred(to: $1) ? $0 : $1 }
    }
    let remaining = apps.filter { result[$0] == nil }
    if remaining.count > 10 {
      // Two bounded queries avoid serial page walks for large cold catalogs.
      let ordered = remaining.sorted { $0.id < $1.id }
      let middle = ordered.count / 2
      async let first = query(Array(ordered.prefix(middle)), using: api, versionIDs: nil)
      async let second = query(Array(ordered.dropFirst(middle)), using: api, versionIDs: nil)
      for page in try await [first, second] {
        result.merge(page) { existing, _ in existing }
      }
    } else if !remaining.isEmpty {
      let latest = try await query(remaining, using: api, versionIDs: nil)
      result.merge(latest) { first, _ in first }
    }
    return result
  }

  private static func query(_ apps: [IconRequest], using api: APIProvider,
                            versionIDs: [String]?) async throws -> [IconRequest: Self] {
    let requested = Set(apps)
    var result: [IconRequest: Self] = [:]
    let request = APIEndpoint.v1.builds.get(parameters: .init(
      filterProcessingState: [.valid], filterApp: versionIDs == nil ? apps.map(\.id) : nil,
      filterAppStoreVersion: versionIDs, sort: [.minusuploadedDate],
      fieldsBuilds: [.app, .appStoreVersion, .iconAssetToken, .uploadedDate, .processingState],
      fieldsApps: [.bundleID], fieldsAppStoreVersions: [.appVersionState, .appStoreState],
      limit: 200, include: [.app, .appStoreVersion]))
    for try await page in api.paged(request) {
      var bundles: [String: String] = [:]
      var states: [String: String] = [:]
      for resource in page.included ?? [] {
        switch resource {
        case .app(let app): bundles[app.id] = app.attributes?.bundleID
        case .appStoreVersion(let version):
          states[version.id] = version.attributes?.appVersionState?.rawValue ?? version.attributes?.appStoreState?.rawValue
        default: break
        }
      }
      for build in page.data {
        guard let id = build.relationships?.app?.data?.id, let bundle = bundles[id],
              let attributes = build.attributes, attributes.processingState == .valid,
              let uploaded = attributes.uploadedDate, let template = attributes.iconAssetToken?.templateURL,
              let url = imageURL(template) else { continue }
        let app = IconRequest(id: id, bundle: bundle)
        guard requested.contains(app) else { continue }
        let state = build.relationships?.appStoreVersion?.data.flatMap { states[$0.id] }
        let candidate = Self(id: build.id, uploaded: uploaded, state: state, url: url)
        if result[app].map({ candidate.preferred(to: $0) }) ?? true { result[app] = candidate }
      }
    }
    try Task.checkCancellation()
    return result
  }
}

// One instance per authenticated session. Never write non-public bytes to
// the public lookup cache or to the legacy Realm icon column.
actor BuildIconCache {
  typealias Resolve = ([IconRequest]) async throws -> [IconRequest: BuildArtwork]
  typealias Download = @Sendable (URL) async throws -> Data
  private struct Entry: Codable, Sendable {
    let bundle: String
    let checked: Date
    let build: String?
    let data: Data?
  }

  private let disk: OverviewCache
  private var entries: [String: Entry]?
  private var pending: Task<Void, Never>?
  private var generation = UUID()

  init(disk: OverviewCache) { self.disk = disk }

  func clear() {
    generation = UUID()
    pending?.cancel()
    pending = nil
    entries = [:]
    disk.remove(.icons)
  }

  func load(_ apps: [IconRequest], force: Bool, now: Date = Date(),
            resolve: @escaping Resolve, download: @escaping Download,
            receive: @escaping @MainActor ([IconRequest: Data]) -> Void) async {
    let epoch = generation
    if entries == nil {
      let saved = await disk.read(.icons, as: [String: Entry].self)
      guard epoch == generation else { return }
      if entries == nil { entries = saved ?? [:] }
    }
    func cached(_ app: IconRequest) -> Entry? {
      guard let item = entries?[app.id], item.bundle == app.bundle else { return nil }
      return item
    }
    var hits: [IconRequest: Data] = [:]
    for app in apps {
      if let item = cached(app), (0..<86400).contains(now.timeIntervalSince(item.checked)) {
        hits[app] = item.data
      }
    }
    if !hits.isEmpty { await receive(hits) }
    // A detail opened during a catalog refresh shares its result.
    while let pending {
      await pending.value
      guard epoch == generation, !Task.isCancelled else { return }
    }
    let missing = apps.filter { app in
      guard let entry = cached(app) else { return true }
      return force || !(0..<600).contains(now.timeIntervalSince(entry.checked))
    }
    guard epoch == generation, !Task.isCancelled else { return }
    if !missing.isEmpty {
      let work = Task {
        defer { if generation == epoch { pending = nil } }
        for start in stride(from: 0, to: missing.count, by: 40) {
          let batch = Array(missing[start..<min(start + 40, missing.count)])
          guard let choices = try? await resolve(batch), generation == epoch, !Task.isCancelled else { return }
          await withTaskGroup(of: (IconRequest, Data?).self) { group in
            for app in batch {
              let old = cached(app)
              guard let asset = choices[app] else {
                entries?[app.id] = Entry(bundle: app.bundle, checked: now, build: nil, data: nil)
                continue
              }
              if old?.build == asset.id, let data = old?.data {
                entries?[app.id] = Entry(bundle: app.bundle, checked: now, build: asset.id, data: data)
                continue
              }
              group.addTask { (app, try? await download(asset.url)) }
            }
            for await (app, data) in group {
              guard generation == epoch, !Task.isCancelled, let data, AppIconCache.valid(data) else { continue }
              entries?[app.id] = Entry(bundle: app.bundle, checked: now, build: choices[app]?.id, data: data)
            }
          }
          guard generation == epoch, !Task.isCancelled else { return }
          await disk.write(entries ?? [:], to: .icons)
        }
      }
      pending = work
      await work.value
    }
    guard generation == epoch, !Task.isCancelled else { return }
    var changes: [IconRequest: Data] = [:]
    for app in apps {
      guard let item = cached(app), (0..<86400).contains(now.timeIntervalSince(item.checked)) else { continue }
      if let data = item.data, data != hits[app] { changes[app] = data }
      if item.data == nil { changes[app] = Data() }
    }
    if !changes.isEmpty { await receive(changes) }
  }
}

struct BuildIconSource {
  let cache: BuildIconCache
  let resolve: BuildIconCache.Resolve

  @MainActor static func current(account: String, versions: [String: PlatformVersions]) -> Self? {
    guard store.connectKeyModel.id == account, let cache = store.buildIcons, let api = provider else { return nil }
    return Self(cache: cache, resolve: { apps in
      try await BuildArtwork.resolve(apps, using: api, versions: versions)
    })
  }
}
