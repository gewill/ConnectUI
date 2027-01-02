// Isolated, offline checks for cache persistence. No user account or network access.
@testable import ConnectUI
import AppStoreConnect_Swift_SDK
import Foundation
import Security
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

  static func checkAccounts() async throws {
    let a = ConnectKeyModel(issuerID: UUID().uuidString, vendorNumber: "11111",
                            privateKeyID: "SYNTHETIC1", privateKey: "fixture", isValid: true)
    var b = a
    b.vendorNumber = "22222"
    let legacy = try JSONEncoder().encode(a)
    var book = try AccountBook.decode(legacy)
    precondition(book.current == a)
    try book.save(b, replacing: nil)
    precondition(book.current == b && book.keys.count == 2)
    do {
      try book.save(a, replacing: b.id)
      fatalError("overwrote a duplicate")
    } catch AccountBook.Failure.duplicate {}
    try book.rename(a.id, to: "  A  ")
    try book.select(a.id)
    book = try AccountBook.decode(JSONEncoder().encode(book))
    precondition(book.current.nickname == "A" && book.current.privateKey == a.privateKey)
    try book.remove(a.id)
    precondition(book.current == b)
    try book.remove(b.id)
    precondition(book.keys.isEmpty && book.selected == nil && book.current.privateKey.isEmpty)
    precondition(APIAccessReport(apps: .allowed, sales: .unavailable).verified)
    precondition(APIAccessReport(apps: .denied, sales: .allowed).verified)
    precondition(!APIAccessReport(apps: .denied, sales: .unavailable).verified)
    precondition(!APIAccessReport(apps: .allowed, sales: .unauthorized).verified)
    for (code, expected) in [(401, APIAccess.unauthorized), (403, .denied), (404, .unavailable), (429, .limited)] {
      precondition(APIAccess.classify(APIProvider.Error.requestFailure(code, nil, nil)) == expected)
    }
    print("Passed legacy Keychain decoding, account selection, rename, duplicate protection and access checks")
    let tokenA = UUID()
    var shared = a
    shared.cloudID = tokenA
    let remote = AccountSnapshot(records: [tokenA: shared])
    let local = AccountBook(keys: [b], selected: b.id)
    let linked = try remote.merge(into: local).book
    precondition(linked.keys.count == 2 && linked.current == b)
    let offlineSnapshot = try AccountSnapshot().merge(into: linked)
    precondition(offlineSnapshot.book == linked)
    let duplicate = try remote.merge(into: AccountBook(keys: [a], selected: a.id))
    precondition(!duplicate.conflict && duplicate.book.current == a)
    var named = a
    named.nickname = "Keep local"
    named.privateKey = "  fixture\n"
    let same = try remote.merge(into: AccountBook(keys: [named], selected: a.id))
    precondition(!same.conflict && same.book.current == named)
    let localAfterDeletion = try AccountSnapshot(deleted: [tokenA]).merge(into: same.book)
    precondition(localAfterDeletion.book == same.book)
    named.privateKey = "different"
    let different = try remote.merge(into: AccountBook(keys: [named], selected: a.id))
    precondition(different.conflict && different.book.current == named)
    var stale = shared
    stale.nickname = "Edited while offline"
    let deletion = AccountSnapshot(records: [tokenA: stale], deleted: [tokenA])
    let erased = [kSecAttrAccount as String: tokenA.uuidString,
                  kSecValueData as String: AccountSync.redaction] as [String: Any]
    let marker = [kSecAttrAccount as String: "deleted." + tokenA.uuidString] as [String: Any]
    let oldRow = [kSecAttrAccount as String: tokenA.uuidString,
                  kSecValueData as String: try JSONEncoder().encode(stale)] as [String: Any]
    for rows in [[erased], [marker], [erased, marker], [oldRow, marker], [marker, oldRow]] {
      let partial = try AccountSync.decode(rows)
      let merged = try partial.merge(into: linked)
      precondition(merged.book == local && !merged.conflict)
    }
    let afterDelete = try deletion.merge(into: linked).book
    precondition(afterDelete == local)
    let retained = try deletion.merge(into: duplicate.book).book
    precondition(retained.current == a)
    var reissued = shared
    let nextToken = UUID()
    reissued.cloudID = nextToken
    let readded = try AccountSnapshot(records: [tokenA: stale, nextToken: reissued], deleted: [tokenA])
      .merge(into: afterDelete).book
    precondition(readded.keys == [b, reissued] && readded.current == b)
    let conflict = try AccountSnapshot(records: [tokenA: stale, nextToken: reissued]).merge(into: local)
    precondition(conflict.conflict && conflict.book == local)
    print("Passed offline mirror, deletion vs stale edit, local-only, re-add and duplicate sync checks")
    let model = ConnectKeyViewModel()
    let token = UUID()
    model.begin(a, session: token)
    precondition(model.draft.privateKey.isEmpty)
    model.draft.privateKeyID = "NEW"
    precondition(model.candidate(using: a) == nil)
    model.draft.privateKeyID = a.privateKeyID
    model.check(using: a) { _ in await Task.yield(); return APIAccessReport(apps: .allowed) }
    model.draft.vendorNumber = b.vendorNumber
    await Task.yield()
    precondition(model.state == .editing)
    model.check(using: a) { _ in throw URLError(.notConnectedToInternet) }
    for _ in 0..<1000 where model.state == .checking { await Task.yield() }
    precondition(model.state == .invalid)
    model.check(using: a) { key in precondition(key.id == b.id && !key.isValid); return APIAccessReport(apps: .allowed, sales: .denied) }
    for _ in 0..<1000 where model.state == .checking { await Task.yield() }
    precondition(model.state == .verified)
    precondition(!model.save(using: a, session: token) { _ in throw CredentialVault.Failure.unavailable })
    precondition(model.state == .saveFailed)
    precondition(!model.save(using: a, session: UUID()) { _ in fatalError("stale save") })

    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString,
                                                  objectTypes: [AppModel.self, SaleModel.self]))
    try db.write {
      for owner in [a.id, b.id, nil] {
        let app = AppModel()
        app.appId = "42"
        app.accountID = owner
        app.cacheID = AppModel.key(owner, app.appId)
        app.iconData = Data([1])
        app.versionSnapshot = Data([2])
        db.add(app)
        let sale = SaleModel()
        sale.connectKeyId = owner ?? ""
        sale.units = 7
        db.add(sale)
      }
    }
    func row(_ owner: String?) -> AppModel? {
      db.object(ofType: AppModel.self, forPrimaryKey: AppModel.key(owner, "42"))
    }
    try await AccountCache.icons.clearRows(in: db, account: a.id)
    precondition(row(a.id)?.iconData == nil && row(a.id)?.versionSnapshot == Data([2]))
    try await AccountCache.apps.clearRows(in: db, account: a.id)
    precondition(row(a.id) == nil && db.objects(SaleModel.self).count == 3)
    try await AccountCache.sales.clearRows(in: db, account: a.id)
    precondition(db.objects(SaleModel.self).count == 2)
    for owner in [b.id, nil] {
      precondition(row(owner)?.iconData == Data([1]) && row(owner)?.versionSnapshot == Data([2]))
      let id = owner ?? ""
      precondition(db.objects(SaleModel.self).where { $0.connectKeyId == id }.first?.units == 7)
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data([0]).write(to: root)
    defer { try? FileManager.default.removeItem(at: root) }
    do {
      try await AppIconCache.scoped(to: a.id, root: root).clearCache()
      fatalError("disk error swallowed")
    } catch {}
    print("Passed credential editing, failed save, stale session, scoped clears and disk errors")
  }

  static func main() async throws {
    var attempts = 0
    let restoredProbe = await APIAccessReport.initialProbe(delays: [0, 0]) {
      attempts += 1
      if attempts == 1 { throw URLError(.notConnectedToInternet) }
    }
    precondition(restoredProbe == .allowed && attempts == 2)
    let deniedProbe = await APIAccessReport.initialProbe(delays: [0, 0]) {
      attempts += 1
      throw APIProvider.Error.requestFailure(403, nil, nil)
    }
    precondition(deniedProbe == .denied && attempts == 3)
    let unavailableProbe = await APIAccessReport.initialProbe(delays: [0, 0]) {
      attempts += 1
      throw URLError(.notConnectedToInternet)
    }
    precondition(unavailableProbe == .offline && attempts == 6)
    for code in [URLError.Code.cancelled, .serverCertificateUntrusted, .badURL] {
      let result = await APIAccessReport.initialProbe(delays: [0, 0]) {
        attempts += 1
        throw URLError(code)
      }
      precondition(result == .failed)
    }
    precondition(attempts == 9)
    print("Passed initial network recovery, retry limit and denied access checks")
    try await checkAccounts()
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
    try await icons.clearCache()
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
    let warm = inbox()
    await warm.restoreForWidgets(names)
    precondition(reads == 1 && warm.items.first?.appID == "42")
    let filtered = inbox()
    await filtered.restoreForWidgets([("other", "Other")])
    precondition(filtered.items.isEmpty && reads == 1)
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
    await tooOld.restoreForWidgets(names)
    precondition(tooOld.items.isEmpty && reads == 4)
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
