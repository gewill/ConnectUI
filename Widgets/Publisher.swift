import Combine
import CryptoKit
import Foundation
import WidgetKit
import RealmSwift

// One writer for all windows. Queue account invalidations behind already submitted
// writes; a retired window can never enqueue another user's values after them.
@MainActor enum DashboardWriter {
  private static let queue = DispatchQueue(label: "ConnectUI.dashboard")
  private static let key = "widgets.scope"
  static var scope: UUID {
    if let value = UserDefaults.standard.string(forKey: key).flatMap(UUID.init(uuidString:)) { return value }
    let value = UUID()
    UserDefaults.standard.set(value.uuidString, forKey: key)
    return value
  }

  // Bind the local token across process launches, including a changed or unavailable vault.
  static func restore() {
    let account = store.connectKeyModel
    let owner = Data(SHA256.hash(data: Data(account.id.utf8)))
    let defaults = UserDefaults.standard
    if defaults.data(forKey: "widgets.owner") != owner || (!account.hasAccount && defaults.object(forKey: key) != nil) {
      reset()
    }
  }

  static func reset() {
    let owner = Data(SHA256.hash(data: Data(store.connectKeyModel.id.utf8)))
    UserDefaults.standard.set(owner, forKey: "widgets.owner")
    UserDefaults.standard.removeObject(forKey: key)
    // Atomically replace the old scope, even when settings still covers the
    // workspace. Never let the widget read the previous account as a fallback.
    var next: DashboardSnapshot?
    if store.connectKeyModel.hasAccount && !store.clearing {
      var placeholder = DashboardSnapshot(scope: scope)
      placeholder.pending = true
      placeholder.hidden = UserDefaults.standard.bool(forKey: DashboardSnapshot.hideKey)
      placeholder.language = AppLanguage.shared.selection.identifier
      placeholder.accent = UserDefaults.standard.string(forKey: WorkspaceAccent.preferenceKey) ?? "indigo"
      next = placeholder
    }
    queue.sync { commit(next) }
  }

  static func resolve(_ url: URL) -> DashboardSnapshot.Route? {
    guard store.connectKeyModel.hasAccount, !store.clearing,
          let value = DashboardFile.shared?.read(), value.scope == scope else { return nil }
    return value.route(url)
  }

  static func publish(_ value: DashboardSnapshot, session: UUID) {
    guard store.sessionID == session, !store.clearing, value.scope == scope else { return }
    queue.async { commit(value) }
  }

  static func flush() async {
    await withCheckedContinuation { done in queue.async { done.resume() } }
  }

  private nonisolated static func commit(_ value: DashboardSnapshot?) {
    #if DEBUG
    // CLI checks and preview hosts can resolve the real Mac App Group too.
    guard Bundle.main.bundleIdentifier == "org.gewill.ConnectUI" else { return }
    #endif
    guard let file = DashboardFile.shared else { return }
    if let value, value == file.read() { return }
    do { try file.write(value) }
    catch {
      try? file.write(nil)
      NSLog("ConnectUI: widget snapshot unavailable")
    }
    WidgetCenter.shared.reloadAllTimelines()
  }
}

@MainActor final class DashboardPublisher {
  static func restoreCached(realm: Realm) async {
    let account = store.connectKeyModel
    guard account.hasAccount, !store.clearing, !store.vaultUnavailable else { return }
    let session = store.sessionID
    let scope = DashboardWriter.scope
    let catalog = AppsListViewModel(realm: realm, accountID: account.id)
    let inbox = store.reviewInbox()
    await inbox.restoreForWidgets(catalog.inboxApps)
    guard !Task.isCancelled, session == store.sessionID, scope == DashboardWriter.scope,
          !store.clearing, DashboardFile.shared?.read()?.pending == true else { return }
    let sales = ReportViewModel(realm: realm, selectionAccount: account.id, refreshRates: false)
    sales.restoreSelectedPeriod(account: account.id)
    let publisher = DashboardPublisher(catalog: catalog, sales: sales, inbox: inbox)
    publisher.refresh(cacheOnly: true)
  }

  private let session = store.sessionID
  private let catalog: AppsListViewModel
  private let sales: ReportViewModel
  private let inbox: ReviewInbox
  private var updates: AnyCancellable?

  init(catalog: AppsListViewModel, sales: ReportViewModel, inbox: ReviewInbox) {
    self.catalog = catalog
    self.sales = sales
    self.inbox = inbox
    let events = [
      catalog.$isLoading.map { _ in () }.eraseToAnyPublisher(),
      sales.$isLoadingPage.map { _ in () }.eraseToAnyPublisher(),
      inbox.$loading.map { _ in () }.eraseToAnyPublisher(),
      catalog.$versionDetails.map { _ in () }.eraseToAnyPublisher(),
      catalog.$lastUpdated.map { _ in () }.eraseToAnyPublisher(),
      sales.$coverage.map { _ in () }.eraseToAnyPublisher(),
      inbox.$items.map { _ in () }.eraseToAnyPublisher(),
      store.$clearing.map { _ in () }.eraseToAnyPublisher(),
      AppLanguage.shared.$selection.map { _ in () }.eraseToAnyPublisher()
    ]
    updates = Publishers.MergeMany(events)
      .debounce(for: .milliseconds(350), scheduler: RunLoop.main)
      .sink { [weak self] in self?.refresh() }
  }

  func refresh(preservingUnloaded: Bool = false, cacheOnly: Bool = false) {
    guard session == store.sessionID, !store.clearing,
          store.connectKeyModel.hasAccount, catalog.accountID == store.connectKeyModel.id else { return }
    let defaults = UserDefaults.standard
    var value = DashboardSnapshot(scope: DashboardWriter.scope)
    value.accent = defaults.string(forKey: WorkspaceAccent.preferenceKey) ?? "indigo"
    value.language = AppLanguage.shared.selection.identifier
    if store.demoTeam != nil { value.sample = true }
    value.hidden = defaults.bool(forKey: DashboardSnapshot.hideKey)
    if !value.hidden {
      if let total = sales.totalSaleModel, sales.coverage.days == sales.selectedDays, let date = sales.coverage.available.values.max() {
        let prior = sales.previous.reduce(0.0) { $0 + $1.total.revenue }
        let change = sales.comparable ? DashboardSnapshot.Sales.comparison(amount: total.revenue, prior: prior) : nil
        value.sales = .init(amount: total.revenue, units: total.units, range: total.showDateRange,
                            partial: !sales.coverage.affected.isEmpty,
                            points: DashboardSnapshot.Sales.trend(sales.trend.map { ($0.total.revenue, $0.span) }),
                            updated: date, change: change, refunds: total.refunds)
      }
      if !catalog.appModels.isEmpty || catalog.lastUpdated != nil { value.appCount = catalog.appModels.count }
      var versions: [DashboardSnapshot.Version] = []
      for app in catalog.appModels {
        for (platform, info) in catalog.versionDetails[app.appId] ?? [:] {
          guard let number = info.upcomingVersion ?? info.liveVersion else { continue }
          versions.append(.init(app: app.appId, name: app.name, platform: platform.rawValue,
                                number: number, state: info.stateKey))
        }
      }
      value.versions = Array(versions.sorted {
        ($0.priority, $0.name, $0.platform, $0.app) < ($1.priority, $1.name, $1.platform, $1.app)
      }.prefix(5))
      value.versionDate = value.versions.compactMap { store.catalogFreshness.versionDates[$0.app] }.min()
      value.reviewDate = inbox.updateRange()?.lowerBound
      value.reviews = inbox.items.prefix(3).map {
        .init(app: $0.appID, id: $0.review.id, name: $0.name, title: String($0.review.title.prefix(90)),
              stars: $0.review.rating, date: $0.review.date)
      }
    }
    if !value.hidden && (cacheOnly || catalog.isLoading || sales.isLoadingPage || inbox.loading ||
        (!preservingUnloaded && !catalog.appModels.isEmpty && value.reviewDate == nil && inbox.failure == nil) ||
        (sales.coverage.days.isEmpty && catalog.lastUpdated == nil && !preservingUnloaded)) {
      value.pending = true
    }
    // A background launch has no window and may only have loaded one source.
    if preservingUnloaded, !value.hidden, let old = DashboardFile.shared?.read(),
       old.scope == value.scope, !old.hidden {
      if inbox.updateRange() == nil { value.reviewDate = old.reviewDate; value.reviews = old.reviews }
      if value.versions.isEmpty && catalog.lastUpdated == nil {
        value.versions = old.versions
        value.appCount = old.appCount
        value.versionDate = old.versionDate
      }
    }
    DashboardWriter.publish(value, session: session)
  }
}
