// Isolated, offline checks for cache persistence. No user account or network access.
@testable import ConnectUI
import AppStoreConnect_Swift_SDK
import Foundation
import RealmSwift

private actor IconServer {
  var requests = 0
  var offline = false

  func disconnect() { offline = true }

  func fetch(_ url: URL) async throws -> Data {
    requests += 1
    try await Task.sleep(nanoseconds: 10_000_000)
    if offline { throw URLError(.notConnectedToInternet) }
    if url.host == "itunes.apple.com" {
      return Data("""
        {"resultCount":1,"results":[{"trackId":1,"bundleId":"example","artworkUrl512":"https://example.mzstatic.com/test.png"}]}
        """.utf8)
    }
    return Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
  }
}

@main @MainActor
struct CacheChecks {
  static func checkBuildIcons(root: URL, key: ConnectKeyModel) async throws {
    let app = IconRequest(id: "15", bundle: "example")
    let missing = IconRequest(id: "16", bundle: "missing")
    let start = Date()
    func asset(_ id: String, _ state: String?, age: TimeInterval = 0) -> BuildArtwork {
      BuildArtwork(id: id, uploaded: start.addingTimeInterval(-age), state: state,
                   url: BuildArtwork.imageURL("https://example.mzstatic.com/" + id + "/{w}x{h}.{f}")!)
    }
    let review = asset("old", "IN_REVIEW", age: 60)
    let draft = asset("new", "PREPARE_FOR_SUBMISSION", age: 10)
    let beta = asset("beta", nil)
    precondition(review.preferred(to: draft) && draft.preferred(to: beta))
    precondition(asset("live", "READY_FOR_DISTRIBUTION", age: 100).preferred(to: review))
    precondition(beta.preferred(to: asset("prior", nil, age: 10)))
    precondition(review.url.lastPathComponent == "128x128.png")
    precondition(BuildArtwork.imageURL("https://example.mzstatic.com.invalid/1.png") == nil)
    let server = IconServer()
    let disk = OverviewCache(key, root: root)!
    var cache = BuildIconCache(disk: disk)
    var hits: [Data] = []
    let receive: @MainActor ([IconRequest: Data]) -> Void = { values in
      if let value = values[app] { hits.append(value) }
    }
    let download: BuildIconCache.Download = { try await server.fetch($0) }
    let resolve: BuildIconCache.Resolve = { requests in
      precondition(Set(requests) == [app, missing])
      return [app: review]
    }
    await cache.load([app, missing], force: false, now: start, resolve: resolve, download: download, receive: receive)
    precondition(hits.count == 1 && disk.iconSize > 0)
    cache = BuildIconCache(disk: OverviewCache(key, root: root)!)
    await cache.load([app, missing], force: false, now: start.addingTimeInterval(599),
                     resolve: { _ in fatalError("Fresh cache hit expected") }, download: download, receive: receive)
    precondition(hits.count == 2)
    await cache.load([app, missing], force: false, now: start.addingTimeInterval(600),
                     resolve: resolve, download: download, receive: receive)
    let count = await server.requests
    precondition(count == 1)
    let later = start.addingTimeInterval(601)
    await cache.load([app], force: true, now: later, resolve: { _ in [app: draft] },
                     download: download, receive: receive)
    let replaced = await server.requests
    precondition(replaced == 2)
    let offline: BuildIconCache.Resolve = { _ in throw URLError(.notConnectedToInternet) }
    hits = []
    await cache.load([app], force: false, now: later.addingTimeInterval(600),
                     resolve: offline, download: download, receive: receive)
    precondition(hits.count == 1)
    var other = key
    other.vendorNumber = "other"
    let isolated = BuildIconCache(disk: OverviewCache(other, root: root)!)
    await isolated.load([app], force: false, now: later, resolve: offline, download: download, receive: receive)
    precondition(hits.count == 1)
    await cache.load([app], force: true, now: later, resolve: { _ in [:] }, download: download, receive: receive)
    precondition(hits.last?.isEmpty == true)
    let current = cache
    let delayed = Task {
      await current.load([app], force: true, now: later, resolve: { _ in [app: review] },
                         download: download, receive: receive)
    }
    while await server.requests < 3 { await Task.yield() }
    await current.clear()
    await delayed.value
    precondition(disk.iconSize == 0 && hits.last?.isEmpty == true)
    print("Build priority, identity, expiry, reuse, removal, isolation, offline fallback and clear during download passed")
  }

  static func main() async throws {
    UserDefaults.standard.setVolatileDomain([UserDefaultsKeys.requestDataIgnoreCaches.rawValue: false],
                                            forName: UserDefaults.argumentDomain)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("Icons")
    let server = IconServer()
    func makeIcons() -> AppIconCache {
      AppIconCache(directory: directory) { try await server.fetch($0) }
    }
    let icons = makeIcons()
    let apps = [IconRequest(id: "1", bundle: "example"), IconRequest(id: "2", bundle: "missing")]
    var hits = 0
    let receive: @MainActor ([IconRequest: Data]) -> Void = { batch in
      precondition(batch.count == 1 && batch[apps[0]] != nil)
      hits += 1
    }
    async let list: Void = icons.load(apps, receive: receive)
    // A detail opened after the list starts must join the existing batch.
    while await server.requests == 0 { await Task.yield() }
    async let detail: Void = icons.load([apps[0]], receive: receive)
    _ = await (list, detail)
    await makeIcons().load(apps, receive: receive)
    let requests = await server.requests
    precondition(hits == 3 && requests == 2)
    await server.disconnect()
    for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) {
      try FileManager.default.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: file.path)
    }
    await icons.load(apps, receive: receive)
    precondition(hits == 4)
    await icons.clearCache()
    await icons.load(apps, receive: receive)
    await icons.load(apps, receive: receive)
    let retried = await server.requests
    precondition(hits == 4 && retried == 5)
    print("Icon sharing, positive and negative disk hits, offline fallback, clearing and retries passed")

    let key = ConnectKeyModel(issuerID: "test", vendorNumber: "123", privateKeyID: "test",
                              privateKey: UUID().uuidString, isValid: true)
    try await checkBuildIcons(root: root, key: key)
    func disk() -> OverviewCache { OverviewCache(key, root: root)! }
    var clock = Date()
    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString, objectTypes: [AppModel.self]))
    var calls = 0
    let catalog = AppCatalog(apps: {
      calls += 1
      return [CatalogApp(type: .apps, id: "42", attributes: .init(name: "Test"))]
    }, versions: { _ in calls += 1; return [:] })
    func reopen() -> AppsListViewModel {
      AppsListViewModel(realm: db, accountID: key.id, freshness: CatalogFreshness(disk: disk()), now: { clock })
    }
    await reopen().loadApps(using: catalog)
    await reopen().loadApps(using: catalog)
    precondition(calls == 2)
    clock.addTimeInterval(600)
    await reopen().loadApps(using: catalog)
    precondition(calls == 4)
    print("Catalog and empty version snapshot restart and expiry passed")

    let sample = CustomerReview(type: .customerReviews, id: "sample", attributes: .init(
      rating: 5, body: "Never save this in plaintext", createdDate: clock))
    var reads = 0
    var denied = false
    var offline = false
    func inbox() -> ReviewInbox {
      ReviewInbox(disk: disk(), now: { clock }) { id in
        ReviewFeed { _ in
          reads += 1
          if offline { throw URLError(.notConnectedToInternet) }
          if denied { throw APIProvider.Error.requestFailure(403, nil, nil) }
          return CustomerReviewsResponse(data: [sample], links: .init(this: id))
        }
      }
    }
    let names = [("42", "Example")]
    await inbox().load(names)
    let restored = inbox()
    await restored.load(names)
    precondition(reads == 1 && restored.items.first?.review.body == sample.attributes?.body)
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    let url = (files.allObjects as! [URL]).first { $0.lastPathComponent == "inbox" }!
    var ciphertext = try Data(contentsOf: url)
    precondition(ciphertext.range(of: Data("Never save this".utf8)) == nil)
    ciphertext[0] ^= 1
    try ciphertext.write(to: url)
    await inbox().load(names)
    precondition(reads == 2)
    let payload = Data("session".utf8)
    await disk().write(payload, to: .catalog)
    let same = await disk().read(.catalog, as: Data.self)
    precondition(same == payload)
    var other = key
    other.vendorNumber = "456"
    let separate = await OverviewCache(other, root: root)!.read(.catalog, as: Data.self)
    precondition(separate == nil)
    other = key
    other.privateKey = UUID().uuidString
    let wrong = await OverviewCache(other, root: root)!.read(.catalog, as: Data.self)
    precondition(wrong == nil)
    await inbox().load(names)
    precondition(reads == 2)
    clock.addTimeInterval(600)
    offline = true
    let expired = inbox()
    await expired.load(names)
    precondition(reads == 3 && expired.showingCachedReviews && expired.failure != nil)
    precondition(expired.items.count == 1)
    let offlineRestart = inbox()
    await offlineRestart.load(names)
    precondition(offlineRestart.items.count == 1 && reads == 4)
    clock.addTimeInterval(86400 - 600)
    let tooOld = inbox()
    await tooOld.load(names)
    precondition(tooOld.items.isEmpty && reads == 5)
    offline = false
    await tooOld.load(names)
    precondition(tooOld.items.count == 1 && !tooOld.showingCachedReviews && reads == 6)
    print("Expired display, offline restart, 24-hour cutoff and recovery passed")
    denied = true
    await restored.load(names, force: true)
    precondition(restored.items.isEmpty && !FileManager.default.fileExists(atPath: url.path))
    let retired = disk()
    retired.retire(purge: true)
    await retired.write("ignored", to: .catalog)
    precondition(retired.size == 0)
    print("Encrypted inbox, corruption, changed credentials, expiry, 403 and retired writes passed")
  }
}
