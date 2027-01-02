import AppStoreConnect_Swift_SDK
import Foundation
import RealmSwift

@MainActor final class AlertRefresh {
  let options: AlertOptions
  var history: AlertHistory
  var events = [(AlertEvent, String)]()
  var failed = false
  private let account = store.connectKeyModel.id
  private let session = store.sessionID
  private var stopped = false
  private var valid: Bool { !Task.isCancelled && session == store.sessionID && !store.clearing && !stopped }

  init(options: AlertOptions, history: AlertHistory) {
    self.options = options
    self.history = history
  }

  private func problem(_ error: Error, area: String) {
    let failure = ReportFailure.classify(error)
    if failure == .unavailable && area == "sales" { return }
    failed = true
    if failure == .credentials || failure == .request(429) || failure == .offline { stopped = true }
    guard options.kinds.contains(.access), failure == .credentials || failure == .forbidden else { return }
    let issue = failure == .credentials ? "auth" : area
    if history.denied.insert(issue).inserted {
      events.append((AlertEvent(kind: .access, item: UUID().uuidString), ""))
    }
  }

  private func success(_ area: String) {
    history.denied.remove(area)
    history.denied.remove("auth")
  }

  func run() async {
    guard valid, let api = provider, let db = try? RealmProvider.open() else { failed = true; return }
    let shouldUpdateWidgets = !options.kinds.isSubset(of: [.access])
    let apps = db.objects(AppModel.self).filter { $0.accountID == self.account && !$0.isArchived }
      .sorted { $0.appId < $1.appId }
    let selected = apps.filter { options.includes($0.appId) }
    let ids = selected.map(\.appId)
    let keys = Set(selected.flatMap { [$0.sku, $0.appId] }.filter { !$0.isEmpty })
    if options.kinds.contains(.status), !ids.isEmpty {
      await versions(api, ids: ids, db: db)
    } else if options.kinds.contains(.access) {
      do {
        _ = try await api.request(APIEndpoint.v1.apps.get(parameters: .init(limit: 1)))
        success("apps")
      } catch { problem(error, area: "apps") }
    }
    guard valid else { return }
    if !options.kinds.isDisjoint(with: [.daily, .refund, .weekly]), options.allApps || !keys.isEmpty {
      if let source = SalesSource.current() {
        _ = await ExchangeRates.shared.update(db.configuration, online: true)
        let dates = AlertHistory.dates(Date())
        if options.kinds.contains(.daily) || options.kinds.contains(.refund) {
          for day in dates.daily where valid {
            await report(day, weekly: false, keys: keys, source: source, db: db)
          }
          if !failed { history.initialized.formUnion(options.kinds.intersection([.daily, .refund])) }
        }
        if valid && options.kinds.contains(.weekly) {
          await report(dates.week, weekly: true, keys: keys, source: source, db: db)
          if !failed { history.initialized.insert(.weekly) }
        }
      } else { failed = true }
    }
    if valid && options.kinds.contains(.review) && !ids.isEmpty {
      let names = apps.filter { !$0.isInvalidated }.map { ($0.appId, $0.name) }
      // Rotate through large portfolios instead of issuing a burst for every app.
      for _ in 0..<min(4, ids.count) {
        guard valid else { return }
        let id = ids[history.cursor % ids.count]
        history.cursor = (history.cursor + 1) % ids.count
        do {
          let request = APIEndpoint.v1.apps.id(id).customerReviews.get(
            parameters: .init(sort: [.minuscreatedDate], limit: 50, include: [.response]))
          let page = try await api.request(request)
          guard valid else { return }
          let rows = try ReviewEntry.entries(in: page)
          success("reviews")
          for row in rows where row.date >= options.since && row.rating <= options.maximumStars {
            events.append((AlertEvent(kind: .review, app: id, item: row.id),
                           (names.first { $0.0 == id }?.1 ?? "") + " · \(row.rating) ★"))
          }
          // A foreground request owns its cache write, never notification discovery.
          let inbox = store.reviewInbox()
          if !inbox.loading {
            await inbox.mergeAlerts(rows, hasMore: page.links.next != nil, id: id, apps: names)
          }
        } catch { problem(error, area: "reviews") }
      }
    }
    if valid && shouldUpdateWidgets {
      db.refresh()
      let sales = ReportViewModel(realm: db, selectionAccount: account, refreshRates: false)
      sales.restoreSelectedPeriod(account: account)
      let catalog = AppsListViewModel(realm: db, accountID: account)
      let publisher = DashboardPublisher(catalog: catalog, sales: sales, inbox: store.reviewInbox())
      publisher.refresh(preservingUnloaded: true)
      await DashboardWriter.flush()
    }
  }

  private func versions(_ api: APIProvider, ids: [String], db: Realm) async {
    let catalog = AppCatalog.live(api)
    do {
      var updates: [String: PlatformVersions] = [:]
      let limit = 50
      let offset = history.versionCursor % ids.count
      let batchIDs = (0..<min(limit, ids.count)).map { ids[(offset + $0) % ids.count] }
      guard let result = try await catalog.batch?(batchIDs) else { return }
      success("apps")
      for id in batchIDs {
        guard valid else { return }
        let values: PlatformVersions
        if let batch = result.versions[id] { values = batch }
        else { values = try await catalog.versions(id) }
        guard valid, let app = db.object(ofType: AppModel.self, forPrimaryKey: AppModel.key(account, id)) else { return }
        for (platform, info) in values {
          guard let number = info.upcomingVersion ?? info.liveVersion else { continue }
          let state = number + "/" + info.stateKey
          if let event = history.transition(app: id, platform: platform.rawValue, state: state) {
            events.append((event,
                           app.name + " · " + platform.rawValue + " " + number))
          }
        }
        if app.cachedVersions != values { updates[id] = values }
      }
      guard valid else { return }
      if !updates.isEmpty {
        try await VersionWriter.shared.commit(updates, account: account, config: db.configuration)
      }
      guard valid else { return }
      history.versionCursor = (offset + batchIDs.count) % ids.count
      for id in batchIDs { store.catalogFreshness.versionDates[id] = Date() }

    } catch { problem(error, area: "apps") }
  }

  private actor VersionWriter {
    static let shared = VersionWriter()
    func commit(_ updates: [String: PlatformVersions], account: String,
                                           config: Realm.Configuration) throws {
      let db = try Realm(configuration: config)
      try db.write {
        for (id, values) in updates {
          try Task.checkCancellation()
          try db.object(ofType: AppModel.self, forPrimaryKey: AppModel.key(account, id))?.applyVersions(values)
        }
      }
    }
  }

  private func report(_ date: String, weekly: Bool, keys: Set<String>, source: SalesSource, db: Realm) async {
    let key = weekly ? "W:" + date : date
    do {
      let account = self.account
      let rows = db.objects(SaleModel.self).where { $0.connectKeyId == account && $0.day == key }
      if rows.isEmpty {
        let bytes = try await source.fetch(key)
        guard valid else { return }
        try await ReportViewModel.cacheAlertReport(bytes, key: key, account: account, configuration: db.configuration)
        guard valid else { return }
        db.refresh()
        success("sales")
        NotificationCenter.default.post(name: .alertSales, object: account)
      }
      guard !rows.isEmpty else { return }
      var total = 0.0, refunds = 0, matches = 0
      for row in rows {
        guard options.allApps || keys.contains(row.id) || keys.contains(row.sku) || keys.contains(row.parentSKU) else { continue }
        switch row.productType {
        case .saleApp, .saleBundle, .iap: break
        default: continue
        }
        let rate = db.object(ofType: CurrencyModel.self, forPrimaryKey: row.currencyOfProceeds)?.rate ?? 1
        guard rate.isFinite, rate > 0 else { continue }
        matches += 1
        total += row.developerProceeds * Double(row.units) / rate
        refunds += max(0, -row.units)
      }
      guard options.allApps || matches > 0 else { return }
      let kind: AlertKind = weekly ? .weekly : .daily
      if !history.initialized.contains(kind) {
        history.delivered[AlertEvent(kind: kind, date: date).identity] = Date()
      }
      if !weekly && !history.initialized.contains(.refund) {
        history.delivered[AlertEvent(kind: .refund, date: date).identity] = Date()
      }
      if history.initialized.contains(kind) {
        events.append((AlertEvent(kind: kind, date: date), date + " · " + total.formatted(.currency(code: "USD"))))
      }
      if !weekly, refunds > 0, history.initialized.contains(.refund) {
        events.append((AlertEvent(kind: .refund, date: date), date + " · \(refunds)"))
      }
    } catch { problem(error, area: "sales") }
  }
}

extension Notification.Name {
  static let alertSales = Notification.Name("ConnectUI.alertSales")
}
