// Offline smoke checks against the macOS Debug build. No credentials required.
@testable import ConnectUI
import AppStoreConnect_Swift_SDK
import Foundation
import RealmSwift

@main
struct CatalogChecks {
  static func version(_ number: String, _ state: AppStoreVersionState, _ platform: Platform = .ios) -> AppStoreVersion {
    .init(type: .appStoreVersions, id: number, attributes: .init(
      platform: platform, versionString: number, appStoreState: state))
  }

  // Exercise the shipping v1.1 schema on disk without opening the app database.
  static func checkMigration() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("fixture.realm")
    let config = RealmProvider.configuration(at: url)
    precondition(!config.deleteRealmIfMigrationNeeded)
    try autoreleasepool {
      let old = try Realm(configuration: .init(fileURL: url, schemaVersion: 1,
                                              objectTypes: [SaleModel.self, CurrencyModel.self]))
      let sale = SaleModel()
      sale.units = -1
      sale.connectKeyId = "fixture"
      let currency = CurrencyModel()
      currency.code = "EUR"
      currency.rate = 0.938
      try old.write {
        old.add(sale)
        old.add(currency)
      }
    }
    for _ in 1...2 {
      try autoreleasepool {
        let upgraded = try Realm(configuration: config)
        let rows = upgraded.objects(SaleModel.self)
        precondition(rows.count == 1 && rows.first?.units == -1 && rows.first?.connectKeyId == "fixture")
        precondition(upgraded.object(ofType: CurrencyModel.self, forPrimaryKey: "EUR")?.rate == 0.938)
        precondition(upgraded.objects(AppModel.self).isEmpty)
      }
    }
    var future = config
    future.schemaVersion += 1
    try autoreleasepool { _ = try Realm(configuration: future) }
    do {
      _ = try Realm(configuration: config)
      preconditionFailure("Unexpected downgrade")
    } catch {
      let preserved = try Realm(configuration: future)
      precondition(preserved.objects(SaleModel.self).first?.units == -1)
    }
    let invalid = directory.appendingPathComponent("invalid.realm")
    let bytes = Data(repeating: 99, count: 512)
    try bytes.write(to: invalid)
    do {
      _ = try Realm(configuration: RealmProvider.configuration(at: invalid))
      preconditionFailure("Invalid file replaced")
    } catch {
      let after = try Data(contentsOf: invalid)
      precondition(after == bytes)
    }
    print("Realm migration checks passed")
  }

  @MainActor
  static func checkDirectoryRecovery() async throws {
    let resumed = AppsListViewModel.recoveryDelays(resumed: true)
    let transient = AppsListViewModel.recoveryDelays(resumed: false)
    precondition(resumed == [0, 1_500_000_000, 4_000_000_000])
    precondition(transient == [500_000_000, 1_500_000_000, 4_000_000_000])
    let realm = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString, objectTypes: [AppModel.self]))
    let vm = AppsListViewModel(realm: realm, accountID: "permission", freshness: CatalogFreshness())
    let app = CatalogApp(type: .apps, id: "100", attributes: .init(name: "Demo"))
    var calls = 0
    var error: Error? = APIProvider.Error.requestExecutorError(URLError(.notConnectedToInternet))
    let source = AppCatalog(apps: {
      calls += 1
      if let error { throw error }
      return [app]
    }, versions: { _ in [:] })
    await vm.loadApps(using: source)
    guard let ticket = vm.recoveryID else { preconditionFailure("Missing network recovery") }
    await vm.recoverDirectory(ticket, using: source, delays: [0, 0, 0])
    precondition(calls == 4 && vm.loadError != nil && !vm.isLoading)
    error = nil
    var summary = 0
    await vm.recoverDirectory(ticket, using: source, delays: [0, 0]) { summary += 1 }
    precondition(calls == 5 && summary == 1 && vm.recoveryID == nil && vm.loadError == nil)
    precondition(vm.appModels.count == 1 && vm.lastUpdated != nil)
    await vm.recoverDirectory(ticket, using: source, delays: [0])
    precondition(calls == 5)
    error = URLError(.notConnectedToInternet)
    await vm.loadApps(using: source, force: true)
    guard let warm = vm.recoveryID else { preconditionFailure("Missing cached directory retry") }
    precondition(vm.appModels.count == 1 && vm.loadError != nil)
    error = nil
    await vm.recoverDirectory(warm, using: source, delays: resumed)
    precondition(calls == 7 && vm.recoveryID == nil && vm.appModels.count == 1 && vm.loadError == nil)

    let empty = AppsListViewModel(realm: realm, accountID: "other", freshness: CatalogFreshness())
    for code in [401, 403, 429] {
      error = APIProvider.Error.requestFailure(code, nil, nil)
      await empty.loadApps(using: source)
      precondition(empty.recoveryID == nil && empty.loadError != nil)
    }
    error = URLError(.dataNotAllowed)
    await empty.loadApps(using: source)
    guard let denied = empty.recoveryID else { preconditionFailure("Missing data permission retry") }
    let pending = Task { await empty.recoverDirectory(denied, using: source, delays: [5_000_000]) }
    error = nil
    let beforeRetry = calls
    await empty.loadApps(using: source)
    await pending.value
    precondition(calls == beforeRetry + 1 && empty.recoveryID == nil && empty.appModels.count == 1)
    print("Cold connectivity recovery, bounded retries, stale ticket, manual retry, cached offline and auth checks passed")
  }

  @MainActor
  static func checkVersionReuse() async throws {
    let rows = (1...50).map { version(String($0), .readyForSale) }
    let snapshot = rows.getVersionsByPlatform()
    precondition(rows.agrees(with: snapshot))
    precondition(![version("51", .inReview)].agrees(with: snapshot))
    precondition(![version("50", .removedFromSale)].agrees(with: snapshot))
    precondition(![version("51", .rejected)].agrees(with: [version("51", .inReview)].getVersionsByPlatform()))
    let realm = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString, objectTypes: [AppModel.self]))
    let account = UUID().uuidString
    let app = CatalogApp(type: .apps, id: "42", attributes: .init(name: "Demo"))
    let origin = Date()
    var clock = origin
    let cache = CatalogFreshness()
    let vm = AppsListViewModel(realm: realm, accountID: account, freshness: cache, now: { clock })
    var reads = 0
    var offline = false
    var page = rows
    let source = AppCatalog(apps: { [app] }, versions: { _ in
      reads += 1
      return snapshot
    }, batch: { _ in
      if offline { throw URLError(.notConnectedToInternet) }
      return CatalogBatch(apps: [app], truncated: ["42": page])
    })
    await vm.loadApps(using: source)
    precondition(reads == 1)
    offline = true
    await vm.loadApps(using: source, force: true)
    guard let ticket = vm.recoveryID else { preconditionFailure("Missing reconnect") }
    offline = false
    clock = origin.addingTimeInterval(599)
    await vm.recoverDirectory(ticket, using: source, delays: [0])
    precondition(reads == 1 && cache.versionDates["42"] == origin && vm.recoveryID == nil)
    clock = origin.addingTimeInterval(600)
    await vm.loadApps(using: source)
    precondition(reads == 2)
    cache.directoryDate = nil
    page = [version("51", .inReview)]
    await vm.loadApps(using: source)
    precondition(reads == 3)
    page = rows
    await vm.loadApps(using: source, force: true)
    precondition(reads == 4)
    try realm.write { vm.appModels.first?.versionSnapshot = Data([0]) }
    await vm.loadApps(using: source)
    precondition(reads == 5 && vm.appModels.first?.cachedVersions == snapshot)
    cache.reset()
    await vm.loadApps(using: source)
    precondition(reads == 6)
  }

  @MainActor
  static func main() async throws {
    try checkMigration()
    // Keep the cache scenarios independent of preferences left by other test executables.
    UserDefaults.standard.setVolatileDomain([UserDefaultsKeys.requestDataIgnoreCaches.rawValue: false],
                                            forName: UserDefaults.argumentDomain)
    try await checkDirectoryRecovery()
    try await checkVersionReuse()
    let input = [
      version("1.9", .readyForSale), version("1.10", .readyForSale),
      version("1.11", .prepareForSubmission), version("2.0", .replacedWithNewVersion),
      version("1.8", .rejected), version("3.0", .removedFromSale),
      version("4.0", .inReview, .macOs), version("2.1", .readyForSale, .tvOs),
    ]
    let included = Dictionary(uniqueKeysWithValues: input.map { ($0.id, $0) })
    let one = PagingInformation.Paging(total: 1, limit: 50)
    precondition(CatalogBatch.complete(["1.9"], paging: one, included: included))
    precondition(!CatalogBatch.complete(["absent"], paging: one, included: included))
    precondition(!CatalogBatch.complete(["1.9"], paging: .init(total: 2, limit: 50), included: included))
    precondition(!CatalogBatch.complete(["1.9"], paging: .init(total: 1, limit: 50, nextCursor: "next"), included: included))
    let capped = (0..<50).map { version(String($0), .readyForSale) }
    precondition(!CatalogBatch.complete(capped.map(\.id), paging: .init(total: 50, limit: 50),
                                        included: Dictionary(uniqueKeysWithValues: capped.map { ($0.id, $0) })))
    let expected = input.getVersionsByPlatform()
    precondition(expected.storeURL(appID: "1672859290")?.absoluteString == "https://apps.apple.com/app/id1672859290")
    for id in ["", "0", "org.gewill.ConnectUI", "123?foo", "-1"] {
      precondition(expected.storeURL(appID: id) == nil)
    }
    precondition([version("1.0", .inReview)].getVersionsByPlatform().storeURL(appID: "123") == nil)
    precondition(expected == Array(input.reversed()).getVersionsByPlatform())
    precondition(expected[.iOS] == .init(liveVersion: "1.10", upcomingVersion: "1.11", stateKey: "preparing_for_submit", liveID: "1.10", upcomingID: "1.11"))
    precondition(expected[.mac] == .init(liveVersion: nil, upcomingVersion: "4.0", stateKey: "in_review", upcomingID: "4.0"))
    precondition(expected[.appleTV]?.liveVersion == "2.1")
    precondition([version("1.0", .replacedWithNewVersion)].getVersionsByPlatform().isEmpty)

    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString, objectTypes: [AppModel.self]))
    let vm = AppsListViewModel(realm: db, accountID: "first")
    // No bundle ID, so icon loading never issues a network request.
    let app = CatalogApp(type: .apps, id: "42", attributes: .init(name: "Fixture"))
    var catalog = AppCatalog(apps: { [app] }, versions: { _ in expected })
    await vm.loadApps(using: catalog)
    precondition(vm.appModels.count == 1 && vm.versionDetails["42"] == expected)
    precondition(vm.appModels.first?.iosVersion == "1.10")
    let restored = AppsListViewModel(realm: db, accountID: "first")
    precondition(restored.versionDetails["42"] == expected)
    let detail = AppViewModel(appId: "42", cachedApp: restored.appModels.first)
    precondition(detail.versionsByPlatform == expected)
    let other = AppsListViewModel(realm: db, accountID: "second")
    precondition(other.appModels.isEmpty && other.versionDetails.isEmpty)

    catalog.versions = { _ in throw URLError(.timedOut) }
    await restored.loadApps(using: catalog, force: true)
    precondition(!restored.isLoading && restored.loadError != nil && restored.lastUpdated == nil)
    precondition(restored.versionDetails["42"] == expected)
    let offline = AppCatalog(apps: { throw URLError(.notConnectedToInternet) }, versions: { _ in [:] })
    await restored.loadApps(using: offline, force: true)
    precondition(!restored.isLoading && restored.loadError != nil && restored.appModels.count == 1)
    precondition(restored.versionDetails["42"] == expected)
    await restored.loadApps(using: nil)
    precondition(!restored.isLoading && restored.loadError != nil)
    let cancelled = Task { @MainActor in
      await restored.loadApps(using: AppCatalog(apps: {
        withUnsafeCurrentTask { $0?.cancel() }
        return []
      }, versions: { _ in [:] }))
    }
    await cancelled.value
    precondition(!restored.isLoading && restored.appModels.count == 1)
    precondition(restored.versionDetails["42"] == expected)
    catalog.versions = { _ in [:] }
    await restored.loadApps(using: catalog, force: true)
    precondition(restored.loadError == nil && !restored.isLoading && restored.lastUpdated != nil)
    precondition(restored.appModels.first?.iosVersion == "" && restored.versionDetails["42"] == [:])
    catalog.apps = { [] }
    await restored.loadApps(using: catalog, force: true)
    precondition(restored.appModels.isEmpty && restored.versionDetails.isEmpty)
    let cache = CatalogFreshness()
    var clock = Date()
    func reopen() -> AppsListViewModel {
      AppsListViewModel(realm: db, accountID: "first", freshness: cache, now: { clock })
    }
    let second = CatalogApp(type: .apps, id: "43", attributes: .init(name: "Second"))
    var calls = 0
    var requests: [String] = []
    var fail = false
    let counted = AppCatalog(apps: { calls += 1; return [app, second] }, versions: { id in
      requests.append(id)
      if fail && id == "43" { throw URLError(.timedOut) }
      return id == "42" ? expected : [:]
    })
    let startup = reopen()
    var directoryPublished = false
    await startup.loadApps(using: counted) {
      precondition(startup.waitingForSummary && startup.appModels.count == 2)
      precondition(requests.isEmpty)
      directoryPublished = true
    }
    precondition(directoryPublished && !startup.waitingForSummary)
    clock.addTimeInterval(599)
    let warm = reopen()
    await warm.loadApps(using: counted)
    precondition(calls == 1 && requests.count == 2 && warm.versionDetails["43"] == [:])
    precondition(warm.lastUpdated == clock.addingTimeInterval(-599))
    var transitions = 0
    let observer = warm.$isLoading.dropFirst().sink { _ in transitions += 1 }
    await warm.loadApps(using: counted)
    observer.cancel()
    precondition(transitions == 0 && calls == 1 && requests.count == 2)
    // Use an unmanaged detail so the directory fixture never starts icon requests.
    let cachedDetail = AppModel(app: app)
    cachedDetail.accountID = "first"
    cachedDetail.bundleID = "test.fixture"
    try cachedDetail.applyVersions(expected)
    precondition(cache.detailIsFresh(cachedDetail, account: "first", at: clock))
    precondition(!cache.detailIsFresh(cachedDetail, account: "other", at: clock))
    precondition(!cache.detailIsFresh(cachedDetail, account: "first", at: clock.addingTimeInterval(-600)))
    cachedDetail.isArchived = true
    precondition(!cache.detailIsFresh(cachedDetail, account: "first", at: clock))
    cachedDetail.isArchived = false
    cachedDetail.versionSnapshot = Data([0])
    precondition(!cache.detailIsFresh(cachedDetail, account: "first", at: clock))
    try cachedDetail.applyVersions([:])
    precondition(cache.detailIsFresh(cachedDetail, account: "first", at: clock))
    var fetches = 0
    let fetch: @MainActor () async throws -> CatalogFreshness.Detail = {
      fetches += 1
      try await Task.sleep(nanoseconds: 10_000_000)
      return (app, expected)
    }
    async let left = cache.detail("42", fetch: fetch)
    async let right = cache.detail("42", fetch: fetch)
    _ = try await (left, right)
    precondition(fetches == 1)
    clock.addTimeInterval(1)
    precondition(!cache.detailIsFresh(cachedDetail, account: "first", at: clock))
    print("Detail TTL, clock rollback, account isolation and coalescing passed")
    await warm.loadApps(using: counted)
    precondition(calls == 2 && requests.count == 4)
    fail = true
    await warm.loadApps(using: counted, force: true)
    precondition(calls == 3 && requests.count == 6 && warm.loadError != nil)
    fail = false
    await reopen().loadApps(using: counted)
    precondition(calls == 3 && requests.count == 7 && requests.last == "43")
    try db.write { warm.appModels.first?.versionSnapshot = Data([0]) }
    await reopen().loadApps(using: counted)
    precondition(calls == 3 && requests.count == 8)
    try db.write { db.delete(warm.appModels) }
    await reopen().loadApps(using: counted)
    precondition(calls == 4 && requests.count == 10)
    var batches = 0
    var fallback: [String] = []
    let mixed = AppCatalog(apps: { fatalError("Expected directory with relationships") }, versions: { id in
      fallback.append(id)
      return [:]
    }, batch: { ids in
      precondition(ids == nil)
      batches += 1
      return CatalogBatch(apps: [app, second], versions: ["42": expected])
    })
    let mixedVM = reopen()
    await mixedVM.loadApps(using: mixed, force: true)
    await mixedVM.loadApps(using: mixed)
    precondition(batches == 1 && fallback == ["43"] && mixedVM.versionDetails["42"] == expected)
    var limited = mixed
    limited.batch = { _ in throw ReportFailure.request(429) }
    await mixedVM.loadApps(using: limited, force: true)
    precondition(fallback == ["43"] && mixedVM.loadError != nil && mixedVM.versionDetails["42"] == expected)
    print("Batch cap, incomplete results, targeted fallback and rate limiting passed")
    let replacement = AppsListViewModel(realm: db, accountID: "first", freshness: CatalogFreshness())
    await replacement.loadApps(using: counted)
    precondition(calls == 5 && requests.count == 12)
    let empty = AppsListViewModel(realm: db, accountID: "empty", freshness: cache)
    let emptySource = AppCatalog(apps: { calls += 1; return [] }, versions: { _ in fatalError() })
    await empty.loadApps(using: emptySource)
    await empty.loadApps(using: emptySource)
    precondition(calls == 6 && empty.appModels.isEmpty)
    UserDefaults.standard.setVolatileDomain([UserDefaultsKeys.requestDataIgnoreCaches.rawValue: true],
                                            forName: UserDefaults.argumentDomain)
    await empty.loadApps(using: emptySource)
    precondition(calls == 7)
    print("Catalog checks passed")
  }
}
