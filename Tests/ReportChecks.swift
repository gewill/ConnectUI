import ConnectivityCore
// Use run-catalog-checks.sh <DerivedData> reports with a macOS Debug build.
@testable import ConnectUI
import Foundation
import Gzip
import RealmSwift

@main @MainActor
struct ReportChecks {
  static func fixture(units: Int) throws -> Data {
    let header = "Apple Identifier\tSKU\tTitle\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tCurrency of Proceeds"
    return try Data("\(header)\n1\tDemo\tExample\t1\t\(units)\t2.50\tUSD\n".utf8).gzipped()
  }

  static func checkLocalAggregation() async throws {
    let size = CGSize(width: 300, height: 100)
    let scale = PeriodScale(count: 30, size: size, values: [3, -2])
    precondition(scale.bar(index: 0, span: 7, value: 3) == CGRect(x: 0, y: 0, width: 70, height: 60))
    precondition(scale.bar(index: 8, span: 1, value: -2) == CGRect(x: 80, y: 60, width: 10, height: 40))
    precondition(PeriodScale.index(at: 70, width: 300, count: 30) == 7)
    precondition(PeriodScale.index(at: 300, width: 300, count: 30) == 29)
    precondition(PeriodScale.index(at: 0, width: 0, count: 30) == nil)
    // The last day always has a label, and narrow charts keep dates apart.
    precondition(SalesAxis.ticks(count: 7, width: 316, label: 54) == [0, 2, 4, 6])
    precondition(SalesAxis.ticks(count: 7, width: 700, label: 54) == Array(0..<7))
    precondition(SalesAxis.ticks(count: 30, width: 316, label: 54) == [5, 11, 17, 23, 29])
    precondition(SalesAxis.ticks(count: 90, width: 316, label: 54).last == 89)
    precondition(SalesAxis.ticks(count: 1, width: 316, label: 54) == [0] && SalesAxis.ticks(count: 0, width: 316, label: 54).isEmpty)
    precondition(SalesAxis.ticks(count: 7, width: 0, label: 54) == [6])
    precondition(PeriodScale(count: 30, size: size, values: [0]).bar(index: 0, span: 30, value: 0).isEmpty)
    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString,
                                                   objectTypes: [SaleModel.self, CurrencyModel.self]))
    let currency = CurrencyModel()
    currency.code = "EUR"
    currency.rate = 2
    try db.write { db.add(currency) }
    let text = """
    Apple Identifier\tSKU\tTitle\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tCurrency of Proceeds\tBegin Date\tEnd Date
    1\talpha\t示例\t1\t3\t4.50\tEUR\t12/28/2025\t12/28/2025
    1\talpha\t示例\t1\t-1\t4.50\tEUR\t12/28/2025\t12/28/2025
    1\talpha\t示例\t7\t5\t0\tEUR\t12/28/2025\t12/28/2025
    2\taddon\tExtra\tIA1\t2\t0.75\tUSD\t12/28/2025\t12/28/2025
    """
    var data = try Data(text.utf8).gzipped()
    var calls = 0
    func model() -> ReportViewModel {
      let vm = ReportViewModel(realm: db, source: {
        SalesSource(accountID: "local") { _ in calls += 1; return data }
      }, refreshRates: false)
      vm.reportRange = .day1
      vm.requestDataIgnoreCaches = false
      return vm
    }
    let initial = model()
    initial.loadApps()
    await initial.task?.value
    let restored = model()
    restored.loadApps()
    precondition(restored.task == nil && calls == 1)
    for vm in [initial, restored] {
      precondition(vm.totalSaleModel?.revenue == 6 && vm.totalSaleModel?.units == 4)
      precondition(vm.totalSaleModel?.update == 5 && vm.appActivityBySKU == ["alpha": 7])
      precondition(vm.ranking.map(\.id) == ["alpha", "addon"])
      precondition(vm.unitsRanking.map(\.model.units) == [2, 2])
      precondition(vm.dailySaleModels.first?.title == "示例" && vm.dailySaleModels.last?.productType == .iap)
    }
    let picked = restored.slice(SalesFilter(keys: ["alpha"], title: "示例"))
    precondition(picked.total.revenue == 4.5 && picked.total.units == 2 && picked.trend.count == 1)
    precondition(restored.slice(SalesFilter(keys: ["gone"], title: "")).trend.first?.total.units == 0)
    precondition(restored.top(at: 0, units: false).map(\.id) == ["alpha", "addon"] && restored.top(at: 9, units: false).isEmpty)
    // The leaders and the rest must add up to the day.
    let leading = restored.leaders(at: 0, units: false, limit: 1)
    precondition(leading.rows.map(\.id) == ["alpha"] && leading.rest?.revenue == 1.5 && leading.rest?.units == 2)
    precondition(restored.leaders(at: 0, units: true).rest == nil && restored.leaders(at: 9, units: true).rest == nil)
    precondition(restored.entries.allSatisfy { $0.prior == nil && $0.change(units: true) == nil })
    precondition(restored.entries.sorted(by: .revenue, ascending: true, units: false).map(\.id) == ["addon", "alpha"])
    precondition(restored.entries.sorted(by: .updates, ascending: false, units: false).first?.id == "alpha")
    let rows = db.objects(SaleModel.self)
    precondition(rows.count == 4 && rows.filter("units == -1 AND beginDate == '12/28/2025'").count == 1)
    data = try Data(text.replacingOccurrences(of: "0.75", with: "NaN").utf8).gzipped()
    restored.requestDataIgnoreCaches = true
    restored.loadApps()
    await restored.task?.value
    precondition(restored.coverage.failures.values.first == .invalidReport && rows.count == 4)
    precondition(restored.totalSaleModel?.revenue == 6)
    let owner = rows.filter("reportSummary != nil").first!
    var damaged = owner.reportSummary!
    // Keep the compressed payload intact but break its checksum.
    damaged[damaged.count - 8] ^= 1
    try db.write { owner.reportSummary = damaged }
    let repaired = model()
    repaired.loadApps()
    precondition(repaired.task == nil && repaired.totalSaleModel?.revenue == 6)
    await repaired.repairTask?.value
    db.refresh()
    precondition(owner.reportSummary != nil && owner.reportSummary != damaged)
    try db.write { currency.rate = 1 }
    let repriced = model()
    repriced.loadApps()
    precondition(repriced.totalSaleModel?.revenue == 10.5 && repriced.task == nil)
    let addon = rows.filter("sku == 'addon'").first!
    precondition(addon.reportSummary == nil)
    try db.write { addon.units = 4 }
    let edited = model()
    edited.loadApps()
    precondition(edited.totalSaleModel?.revenue == 12 && edited.totalSaleModel?.units == 6)
    try db.write { db.delete(addon) }
    edited.loadApps()
    precondition(edited.totalSaleModel?.revenue == 9 && edited.totalSaleModel?.units == 2)
    precondition(calls == 2)
    try db.write { db.delete(rows) }
    edited.loadApps()
    await edited.task?.value
    precondition(calls == 3 && edited.totalSaleModel == nil && edited.coverage.partial)
    print("Damaged summary, rate changes, edited and deleted rows, and cache clearing passed")
    print("Refunds, updates, IAP, currency conversion, restored totals and nonfinite input passed")
  }

  static func checkEntryOrder() {
    func entry(_ id: String, _ revenue: Double, prior: Double?) -> SalesEntry {
      func model(_ value: Double) -> SaleReportModel {
        SaleReportModel(id: id, title: id, productType: .saleApp, showDateRange: "", update: 0, units: 1, revenue: value)
      }
      return SalesEntry(id: id, model: model(revenue), prior: prior.map(model))
    }
    let rows = [entry("new", 9, prior: nil), entry("up", 6, prior: 3), entry("down", 1, prior: 4), entry("zero", 5, prior: 0)]
    precondition(rows.sorted(by: .change, ascending: false, units: false).map(\.id) == ["up", "down", "new", "zero"])
    precondition(rows.sorted(by: .change, ascending: true, units: false).map(\.id) == ["down", "up", "new", "zero"])
    precondition(rows.sorted(by: .name, ascending: true, units: false).map(\.id) == ["down", "new", "up", "zero"])
    let shares = [120.0, -20, 0].map { entry("share", $0, prior: nil).model.share(of: 100, units: false) }
    precondition(shares == [1.2, -0.2, nil] && abs(shares.compactMap { $0 }.reduce(0, +) - 1) < 1e-9)
    precondition(entry("share", -20, prior: nil).model.share(of: -20, units: false) == nil)
    print("Product filter, daily leaders, sort order and missing comparisons passed")
  }

  static func checkDetails() async throws {
    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString,
                                                   objectTypes: [SaleModel.self, CurrencyModel.self]))
    let plain = """
    Apple Identifier\tSKU\tTitle\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tCurrency of Proceeds
    1\talpha\tAlpha\t1\t3\t2\tUSD
    1\talpha\tAlpha\t1\t-1\t2\tUSD
    2\taddon\tExtra\tIA1\t2\t1\tUSD
    3\tlost\tOrphan\tIA1\t1\t1\tUSD
    """
    let columns = ["Country Code\tDevice\tParent Identifier", "US\tiPhone\t ", "US\tiPhone\t ", "jp\tiPad\talpha", "\tDesktop\tmissing"]
    let detailed = zip(plain.split(separator: "\n"), columns).map { $0 + "\t" + $1 }.joined(separator: "\n")
    var data = try Data(plain.utf8).gzipped()
    var calls = 0
    let vm = ReportViewModel(realm: db, source: {
      SalesSource(accountID: "detail") { _ in calls += 1; return data }
    }, refreshRates: false)
    vm.reportRange = .day1
    vm.requestDataIgnoreCaches = false
    vm.loadApps()
    await vm.task?.value
    let before = vm.ranking.map(\.model)
    precondition(vm.undetailed.count == 1 && vm.entries(by: .country) { $0 }.isEmpty && vm.parents.isEmpty)
    precondition(vm.slice(SalesFilter(dimension: .country, keys: ["US"], title: "")).trend.isEmpty)
    // Reading an older cache must never start a download.
    vm.loadApps()
    precondition(vm.task == nil && calls == 1)
    // Rebuild a snapshot written by an earlier version, without touching its rows.
    let old = try JSONSerialization.data(withJSONObject: ["version": 1, "account": "detail", "rowCount": 4,
      "conversions": [:] as [String: Double], "timestamp": 0, "products": [:] as [String: String]] as [String: Any]).gzipped()
    let owner = db.objects(SaleModel.self).filter("reportSummary != nil").first!
    try db.write { owner.reportSummary = old }
    vm.loadApps()
    precondition(vm.task == nil && vm.ranking.map(\.model) == before && db.objects(SaleModel.self).count == 4)
    await vm.repairTask?.value
    db.refresh()
    precondition(owner.reportSummary != nil && owner.reportSummary != old)

    data = try Data(detailed.utf8).gzipped()
    vm.reloadDetails()
    await vm.task?.value
    precondition(calls == 2 && vm.undetailed.isEmpty && vm.ranking.map(\.model) == before)
    let countries = Dictionary(uniqueKeysWithValues: vm.entries(by: .country) { $0 }.map { ($0.id, $0.model) })
    precondition(countries.count == 3 && countries["US"]?.revenue == 4 && countries["US"]?.refunds == 1)
    precondition(countries["JP"]?.units == 2 && countries[""]?.units == 1)
    precondition(countries.values.reduce(0) { $0 + $1.revenue } == vm.totalSaleModel?.revenue)
    precondition(Set(vm.entries(by: .device) { $0 }.map(\.id)) == ["iPhone", "iPad", "Desktop"])
    precondition(vm.slice(SalesFilter(dimension: .device, keys: ["iPad"], title: "")).total.revenue == 2)
    let groups = vm.entries.grouped(parents: vm.parents)
    precondition(Set(groups.map(\.id)) == ["alpha", "lost"])
    let app = groups.first { $0.id == "alpha" }!
    precondition(app.model.revenue == 6 && app.model.units == 4 && app.keys == ["alpha", "addon"])
    precondition(app.children.map(\.key) == ["alpha", "addon"] && app.children[0].model.revenue == 4)
    precondition(vm.slice(SalesFilter(keys: app.keys, title: "")).total.revenue == 6)
    vm.reloadDetails()
    await vm.task?.value
    precondition(calls == 2)
    print("Countries, devices, refunds, purchase grouping, older snapshots and explicit reload passed")
  }

  // A throttled reload must stop, keep the cached rows and stay retryable.
  static func checkThrottledReload() async throws {
    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString,
                                                   objectTypes: [SaleModel.self, CurrencyModel.self]))
    let plain = try fixture(units: 2)
    let header = "Apple Identifier\tSKU\tTitle\tProduct Type Identifier\tUnits\tDeveloper Proceeds\tCurrency of Proceeds\tCountry Code\tDevice"
    let detailed = try Data("\(header)\n1\tDemo\tExample\t1\t2\t2.50\tUSD\tUS\tiPhone\n".utf8).gzipped()
    var calls = 0, throttled = false, data = plain
    let vm = ReportViewModel(realm: db, source: {
      SalesSource(accountID: "throttled") { _ in
        calls += 1
        if throttled { throw ReportFailure.request(429) }
        return data
      }
    }, refreshRates: false)
    vm.dailyDetail = true
    vm.reportRange = .day30
    vm.requestDataIgnoreCaches = false
    vm.loadApps()
    await vm.task?.value
    let before = vm.ranking.map(\.model)
    precondition(calls == 30 && vm.undetailed.count == 30)
    throttled = true
    calls = 0
    vm.reloadDetails()
    await vm.task?.value
    precondition(calls <= 4 && vm.coverage.failures.count == 30 && vm.coverage.missing.isEmpty)
    precondition(vm.coverage.failures.values.allSatisfy { $0 == .request(429) })
    precondition(vm.undetailed.count == 30 && vm.ranking.map(\.model) == before)
    throttled = false
    data = detailed
    calls = 0
    vm.reloadDetails()
    await vm.task?.value
    precondition(calls == 30 && vm.undetailed.isEmpty && vm.coverage.failures.isEmpty)
    precondition(vm.ranking.map(\.model) == before && vm.entries(by: .country) { $0 }.map(\.id) == ["US"])
    print("Throttled detail reload stopped early, kept the cache and completed on retry")
  }

  static func checkGroupedQueue() async throws {
    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString,
                                                   objectTypes: [SaleModel.self, CurrencyModel.self]))
    var keys: [String] = []
    var active = 0, peak = 0, fallbackPeak = 0
    var failure: ReportFailure? = .request(429)
    let daily = try fixture(units: 1)
    let model = ReportViewModel(realm: db, source: {
      SalesSource(accountID: "mixed") { key in
        active += 1
        defer { active -= 1 }
        keys.append(key)
        peak = max(peak, active)
        if key.hasPrefix("2026-10-") || key.hasPrefix("2026-11-") { fallbackPeak = max(fallbackPeak, active) }
        try await Task.sleep(nanoseconds: 3_000_000)
        if let failure { throw failure }
        if key.contains(":") { throw ReportFailure.unavailable }
        return daily
      }
    }, refreshRates: false)
    model.selectedDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 28))!
    model.requestDataIgnoreCaches = false
    model.reportRange = .day90
    for error in [ReportFailure.request(429), .credentials, .forbidden] {
      keys = []
      failure = error
      model.loadApps()
      await model.task?.value
      precondition(peak == 6 && keys.count == 6 && model.coverage.failures.count == 90)
      precondition(model.coverage.failures.values.allSatisfy { $0 == error })
    }
    failure = nil
    keys = []
    model.loadApps()
    await model.task?.value
    precondition(keys.count == Set(keys).count && Set(keys.filter { !$0.contains(":") }) == Set(model.selectedDays))
    precondition((1...4).contains(fallbackPeak) && model.coverage.available.count == 90 && model.totalSaleModel?.units == 90)
    keys = []
    model.loadApps()
    precondition(model.task == nil && keys.isEmpty)
    print("Grouped concurrency, throttle and credential stops, daily fallback and cache reuse passed")
  }

  static func checkPrefetchPolicy() {
    for flags in 0..<32 {
      let path = NetworkSnapshot(status: flags & 1 == 0 ? .available : .unavailable,
                                 interfaces: flags & 8 != 0 ? [.cellular] : [.wifi],
                                 isExpensive: flags & 2 != 0, isConstrained: flags & 4 != 0)
      let allowed = SalesEnvironment.permitsPrefetch(path: path, lowPower: flags & 16 != 0)
      precondition(allowed == (flags == 0))
    }
    for level: Float in [-1, 0, 0.19, 0.20, 0.21, 1] {
      let allowed = SalesEnvironment.permitsPrefetch(path: NetworkSnapshot(status: .available),
                                                     lowPower: false, unpluggedLevel: level)
      precondition(allowed == (level < 0 || level > 0.2))
    }
    print("Network and power policy combinations and battery thresholds passed")
  }

  static func checkPrefetch() async throws {
    let db = try await Realm(configuration: .init(inMemoryIdentifier: UUID().uuidString,
                                                   objectTypes: [SaleModel.self, CurrencyModel.self]))
    var requests: [String] = []
    var responses: [String: Data] = [:]
    var account = "warm"
    var throttle = false
    var waiting: [CheckedContinuation<Void, Never>] = []
    var hold = false
    let model = ReportViewModel(realm: db, source: {
      SalesSource(accountID: account) { key in
        requests.append(key)
        if hold {
          await withCheckedContinuation { waiting.append($0) }
        }
        try await Task.sleep(nanoseconds: 5_000_000)
        if throttle { throw ReportFailure.request(429) }
        guard let data = responses[key] else { throw ReportFailure.unavailable }
        return data
      }
    }, refreshRates: false)
    model.selectedDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 28))!
    model.reportRange = .day90
    model.requestDataIgnoreCaches = false
    let window = model.selectedDays
    let daily = try fixture(units: 1)
    for day in window { responses[day] = daily }
    func date(_ key: String) -> String {
      let parts = key.split(separator: "-")
      return [parts[1], parts[2], parts[0]].joined(separator: "/")
    }
    for block in SalesPeriod.candidates(window) {
      let text = """
      Apple Identifier	SKU	Title	Product Type Identifier	Units	Developer Proceeds	Currency of Proceeds	Begin Date	End Date
      1	Demo	Example	1	\(block.days.count)	2.50	USD	\(date(block.days.first!))	\(date(block.days.last!))
      """
      responses[block.key] = try Data(text.utf8).gzipped()
    }
    func select(_ range: ReportRange) async {
      model.reportRange = range
      model.loadApps()
      await model.task?.value
      precondition(model.coverage.affected.isEmpty && model.totalSaleModel?.units == model.selectedDays.count)
    }
    await select(.day7)
    await model.prefetch()
    precondition(requests.count == 21 && Set(requests).count == 21)
    precondition(model.reportRange == .day7 && model.totalSaleModel?.units == 7)
    requests = []
    let overview = model.rangeSelection
    let reports = model.rangeSelection
    overview.wrappedValue = .day30
    await model.task?.value
    precondition(reports.wrappedValue == .day30 && model.totalSaleModel?.units == 30)
    reports.wrappedValue = .day90
    await model.task?.value
    precondition(overview.wrappedValue == .day90 && model.totalSaleModel?.units == 90)
    await model.prefetch()
    precondition(requests.isEmpty)
    let removed = window[0]
    try db.write {
      db.delete(db.objects(SaleModel.self).where { $0.day == removed })
    }
    await select(.day7)
    await model.prefetch()
    precondition(requests == [removed])
    requests = []
    await select(.day90)
    precondition(requests.isEmpty)

    account = "handoff"
    await select(.day7)
    model.setPrefetchAllowed(false)
    await model.prefetch()
    precondition(requests.count == 7)
    model.setPrefetchAllowed(true)
    hold = true
    let warm = Task { await model.prefetch() }
    for _ in 0..<200 where requests.count < 10 { try await Task.sleep(nanoseconds: 500_000) }
    precondition(waiting.count == 3)
    model.reportRange = .day90
    model.loadApps()
    // All three speculative fetches are deliberately blocked. The
    // foreground must fill exactly three spare slots before any finish.
    for _ in 0..<200 where waiting.count < 6 { try await Task.sleep(nanoseconds: 500_000) }
    precondition(waiting.count == 6 && Set(requests).count == 13)
    hold = false
    for continuation in waiting { continuation.resume() }
    await model.task?.value
    await warm.value
    precondition(requests.count == 19 && Set(requests).count == requests.count)
    precondition(model.coverage.affected.isEmpty && model.totalSaleModel?.units == 90)
    requests = []
    account = "cleared"
    await select(.day7)
    model.requestDataIgnoreCaches = true
    await model.prefetch()
    model.requestDataIgnoreCaches = false
    model.dailyDetail = true
    await model.prefetch()
    precondition(requests.count == 7)
    model.dailyDetail = false
    let cancelled = Task { await model.prefetch() }
    for _ in 0..<200 where requests.count < 10 { try await Task.sleep(nanoseconds: 500_000) }
    model.setPrefetchAllowed(false)
    try db.write { db.delete(db.objects(SaleModel.self).where { $0.connectKeyId == "cleared" }) }
    await cancelled.value
    precondition(db.objects(SaleModel.self).where { $0.connectKeyId == "cleared" }.isEmpty)
    requests = []
    model.setPrefetchAllowed(true)
    account = "throttle"
    await select(.day7)
    throttle = true
    await model.prefetch()
    await model.prefetch()
    precondition(requests.count == 10 && model.coverage.affected.isEmpty && model.totalSaleModel?.units == 7)
    print("Prefetch reuse, exact gaps, account switch, foreground handoff and 429 cooldown passed")
  }

  private actor Feed {
    var calls = 0
    var data = Data()
    func set(_ data: Data) { self.data = data }
    func load() async throws -> Data {
      calls += 1
      try await Task.sleep(for: .milliseconds(15))
      if data.isEmpty { throw URLError(.notConnectedToInternet) }
      return data
    }
  }

  static func checkExchangeRates() async throws {
    let id = UUID().uuidString
    defer { UserDefaults.standard.removePersistentDomain(forName: id) }
    let db = try await Realm(configuration: .init(inMemoryIdentifier: id, objectTypes: [CurrencyModel.self]))
    let config = db.configuration
    let feed = Feed()
    func client() -> ExchangeRates { ExchangeRates(suite: id) { try await feed.load() } }
    let rates = client()
    let now = Date(timeIntervalSince1970: 1798743600)
    let next = now.addingTimeInterval(21600)
    func payload(_ value: Double, date: String = "Thu, 31 Dec 2026 18:57:19 GMT") throws -> Data {
      var rows = [String: [String: Any]]()
      for code in ["EUR", "GBP", "CNY", "JPY"] + (0..<100).map({ String(format: "X%02d", $0) }) {
        rows[code.lowercased()] = ["code": code, "rate": value, "date": date]
      }
      return try JSONSerialization.data(withJSONObject: rows)
    }
    func check(_ expected: Bool, _ time: Date, calls: Int, online: Bool = true) async {
      let result = await rates.update(config, online: online, now: time)
      let count = await feed.calls
      precondition(result == expected && count == calls)
      db.refresh()
    }
    // Existing database with no reliable success marker.
    let old = CurrencyModel()
    old.code = "EUR"
    old.rate = 3
    try db.write { db.add(old) }
    await check(false, now, calls: 0, online: false)
    await check(false, now, calls: 1)
    await feed.set(try payload(2))
    async let first = rates.update(config, online: true, now: now)
    async let second = rates.update(config, online: true, now: now)
    let results = await [first, second]
    precondition(results == [true, true])
    await check(true, now, calls: 2)
    let restored = await client().update(config, online: true, now: now)
    let afterRestart = await feed.calls
    precondition(restored && afterRestart == 2 && old.rate == 2)
    await check(false, next, calls: 2, online: false)
    await feed.set(Data("{}".utf8))
    await check(false, next, calls: 3)
    await feed.set(try payload(0))
    await check(false, next, calls: 4)
    await feed.set(try payload(1, date: "Wed, 30 Dec 2026 18:57:19 GMT"))
    await check(false, next, calls: 5)
    precondition(old.rate == 2)
    await feed.set(try payload(1))
    await check(true, next, calls: 6)
    precondition(old.rate == 1)
    try db.write { old.rate = 10 }
    await check(true, next, calls: 7)
    precondition(old.rate == 1)
    print("FX offline, retry, coalescing, restart, expiry, invalid responses, rollback and drift passed")
  }

  static func main() async throws {
    let utc = TimeZone(secondsFromGMT: 0)!
    let asia = TimeZone(identifier: "Asia/Shanghai")!
    let midnight = ISO8601DateFormatter().date(from: "2027-03-15T07:00:00Z")!
    precondition(ReportDay(now: midnight.addingTimeInterval(-1), zone: asia).stamp == 20270312)
    for zone in [utc, asia, TimeZone(identifier: "America/Los_Angeles")!] {
      let selection = ReportDay(now: midnight, zone: zone)
      var local = Calendar(identifier: .gregorian)
      local.timeZone = zone
      let traveling = ReportDay.localDate(ReportDay(now: midnight, zone: asia).end, from: asia, to: zone)
      precondition(traveling == selection.end)
      precondition(selection.stamp == 20270313 && local.component(.day, from: selection.end) == 13)
    }
    try await checkExchangeRates()
    checkPrefetchPolicy()
    checkEntryOrder()
    try await checkPrefetch()
    try await checkGroupedQueue()
    try await checkLocalAggregation()
    try await checkDetails()
    try await checkThrottledReload()
    let config = Realm.Configuration(inMemoryIdentifier: UUID().uuidString,
                                     objectTypes: [SaleModel.self, CurrencyModel.self])
    let db = try await Realm(configuration: config)
    let choice = ReportViewModel(realm: db, selectionAccount: "first", source: { nil }, refreshRates: false)
    choice.selectedDate = midnight
    choice.reportRange = .day30
    let restarted = ReportViewModel(realm: db, selectionAccount: "first", source: { nil }, refreshRates: false)
    precondition(restarted.selectedDate == midnight && restarted.reportRange == .day30)
    let other = ReportViewModel(realm: db, selectionAccount: "second", source: { nil }, refreshRates: false)
    precondition(other.reportRange == .day7 && other.selectedDate == ReportDay(now: .now).end)
    let tomorrow = Date().addingTimeInterval(86400)
    precondition(restarted.advanceReportingDay(now: tomorrow))
    precondition(restarted.selectedDate == ReportDay(now: tomorrow).end && restarted.reportRange == .day7)
    precondition(!restarted.advanceReportingDay(now: tomorrow))
    let first = try fixture(units: 3)
    let replacement = try fixture(units: 1)
    let day = "2026-12-28"
    var responses = [day: first]
    var requested: [String] = []
    var account = "fixture"
    var suspended: CheckedContinuation<Data, Never>?
    var pause = false
    let vm = ReportViewModel(realm: db, source: {
      SalesSource(accountID: account) { date in
        requested.append(date)
        if pause { return await withCheckedContinuation { suspended = $0 } }
        guard let data = responses[date] else { throw URLError(.notConnectedToInternet) }
        return data
      }
    }, refreshRates: false)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    vm.selectedDate = formatter.date(from: day)!
    vm.reportRange = .day1
    vm.requestDataIgnoreCaches = true
    func load(retry: Bool = false) async {
      requested = []
      vm.loadApps(retryAffected: retry)
      await vm.task?.value
      precondition(!vm.isLoadingPage)
    }

    await load()
    precondition(vm.totalSaleModel?.revenue == 7.5 && vm.dailySaleModels.count == 1)
    precondition(vm.appActivityBySKU == ["Demo": 3])
    let timestamp = vm.coverage.available[day]
    responses = [:]
    await load()
    precondition(vm.coverage.failures[day] == .offline && vm.coverage.available[day] == timestamp)
    precondition(vm.totalSaleModel?.units == 3 && vm.dailySaleModels.first?.units == 3)
    responses[day] = Data("bad gzip".utf8)
    await load(retry: true)
    precondition(vm.coverage.failures[day] == .invalidReport && vm.totalSaleModel?.units == 3)
    responses[day] = try Data("SKU\tUnits\n".utf8).gzipped()
    await load(retry: true)
    precondition(vm.coverage.failures[day] == .invalidReport && vm.totalSaleModel?.units == 3)
    print("Failed refresh, malformed and empty responses preserve cache")

    vm.reportRange = .day7
    vm.requestDataIgnoreCaches = false
    responses = [:]
    await load()
    precondition(requested.count == 6 && !requested.contains(day))
    precondition(vm.coverage.missing.count == 6 && vm.coverage.available.count == 1)
    precondition(vm.totalSaleModel?.units == 3 && vm.coverage.partial)
    let oldest = vm.selectedDays[0]
    responses[oldest] = replacement
    await load(retry: true)
    precondition(vm.coverage.missing.count == 5 && vm.totalSaleModel?.units == 4)
    precondition(vm.trend.map(\.index) == [0, 6] && vm.previous.isEmpty)
    precondition(vm.trend.first?.segment != vm.trend.last?.segment)
    let missing = vm.coverage.missing
    for date in missing { responses[date] = replacement }
    vm.requestDataIgnoreCaches = true
    await load(retry: true)
    precondition(requested.count == missing.count && Set(requested) == Set(missing))
    precondition(vm.coverage.affected.isEmpty && vm.totalSaleModel?.units == 9)
    await load()
    precondition(vm.coverage.failures == [day: .offline] && vm.totalSaleModel?.units == 9)
    responses[day] = replacement
    await load(retry: true)
    precondition(requested == [day] && vm.totalSaleModel?.units == 7)
    precondition(db.objects(SaleModel.self).count == 7)
    print("Partial week, selective retries, cached fallback and atomic replacement passed")

    account = "other"
    responses = [:]
    await load()
    precondition(vm.coverage.missing.count == 7 && vm.totalSaleModel == nil && vm.dailySaleModels.isEmpty)
    account = "fixture"
    vm.requestDataIgnoreCaches = false
    await load()
    precondition(requested.isEmpty && vm.totalSaleModel?.units == 7)

    vm.requestDataIgnoreCaches = true
    vm.reportRange = .day1
    pause = true
    vm.loadApps()
    for _ in 0..<100 where suspended == nil { await Task.yield() }
    precondition(suspended != nil)
    pause = false
    let cancelled = vm.task
    vm.selectedDate = formatter.date(from: "2026-12-29")!
    await load()
    suspended?.resume(returning: first)
    await cancelled?.value
    precondition(vm.totalSaleModel == nil && vm.coverage.missing == ["2026-12-29"])
    precondition(db.objects(SaleModel.self).filter("day == %@", day).first?.units == 1)
    precondition(vm.previous.first?.total.units == 1 && vm.trend.isEmpty)
    vm.reportRange = .day90
    precondition(vm.selectedDays.count == 90 && Set(vm.selectedDays).count == 90)
    vm.reportRange = .day30
    precondition(vm.selectedDays.count == 30 && Set(vm.selectedDays).count == 30)
    vm.reportRange = .thisMonth
    precondition(vm.selectedDays.first == "2026-12-01" && vm.selectedDays.count == 29)
    vm.reportRange = .day90
    var active = 0
    var peak = 0
    var count = 0
    var throttle = false
    let batch = ReportViewModel(realm: db, source: {
      SalesSource(accountID: "batch") { date in
        count += 1
        active += 1
        peak = max(active, peak)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: 2_000_000)
        if throttle { throw ReportFailure.request(429) }
        return first
      }
    }, refreshRates: false)
    batch.dailyDetail = true
    batch.reportRange = .day90
    batch.requestDataIgnoreCaches = false
    batch.loadApps()
    batch.loadApps()
    await batch.task?.value
    precondition(count == 90 && peak == 4 && batch.totalSaleModel?.units == 270)
    let snapshots = db.objects(SaleModel.self).filter("connectKeyId == 'batch' AND reportSummary != nil")
    precondition(snapshots.count == 90)
    let retainedKey = batch.selectedDays[20]
    let retained = snapshots.filter("day == %@", retainedKey).first!
    let originalID = retained.baseUuid
    let originalData = retained.reportSummary
    precondition(batch.trend.count == 90 && batch.coverage.missing.isEmpty)
    batch.loadApps()
    precondition(batch.task == nil && count == 90)
    let removed = batch.selectedDays[12]
    try db.write { db.delete(db.objects(SaleModel.self).filter("connectKeyId == %@ AND day == %@", "batch", removed)) }
    batch.loadApps()
    await batch.task?.value
    precondition(count == 91 && batch.totalSaleModel?.units == 270)
    precondition(snapshots.count == 90 && !retained.isInvalidated && retained.baseUuid == originalID)
    precondition(retained.reportSummary == originalData)
    print("Incremental repair replaced only the missing day, retaining adjacent summaries")
    throttle = true
    batch.requestDataIgnoreCaches = true
    batch.loadApps()
    await batch.task?.value
    precondition(count == 95 && batch.coverage.failures.count == 90 && batch.totalSaleModel?.units == 270)
    let monthly = Data("""
    Apple Identifier	SKU	Title	Product Type Identifier	Units	Developer Proceeds	Currency of Proceeds	Begin Date	End Date
    1	Demo	Example	1	90	2.50	USD	11/01/2025	11/30/2025
    """.utf8)
    var keys: [String] = []
    var rollupMissing = false
    let long = ReportViewModel(realm: db, source: {
      SalesSource(accountID: "long") { key in
        keys.append(key)
        if key.hasPrefix("M:") {
          if rollupMissing { throw ReportFailure.unavailable }
          return try monthly.gzipped()
        }
        return first
      }
    }, refreshRates: false)
    long.selectedDate = formatter.date(from: "2025-11-30")!
    long.reportRange = .day30
    long.requestDataIgnoreCaches = false
    long.loadApps()
    await long.task?.value
    precondition(keys == ["M:2025-11"] && long.coverage.available.count == 30 && long.trend.count == 1)
    precondition(long.totalSaleModel?.units == 90 && long.trend.first?.span == 30)
    long.loadApps()
    precondition(long.task == nil && keys.count == 1)
    long.dailyDetail = true
    long.loadApps()
    await long.task?.value
    precondition(keys.count == 31 && long.trend.count == 30 && long.totalSaleModel?.units == 90)
    long.dailyDetail = false
    long.loadApps()
    precondition(long.task == nil && long.totalSaleModel?.units == 90)
    for end in ["2025-09-30", "2025-06-30"] {
      rollupMissing = end == "2025-09-30"
      keys = []
      long.selectedDate = formatter.date(from: end)!
      long.loadApps()
      await long.task?.value
      precondition(keys.count == 31 && long.coverage.missing.isEmpty && long.totalSaleModel?.units == 90)
    }
    long.reportRange = .day90
    long.selectedDate = formatter.date(from: "2025-12-28")!
    let window = long.selectedDays
    let plan = SalesPeriod.plan(window, candidates: SalesPeriod.candidates(window), cached: [])
    precondition(plan.flatMap(\.days) == window && plan.filter { $0.key.hasPrefix("M:") }.count == 2)
    precondition(plan.contains { $0.key == "W:2025-12-07" && $0.days.first == "2025-12-01" })
    print("Monthly coverage, daily switch, missing and mismatched rollups, week endings and no overlap passed")
    var weekCalls = 0
    let week = ReportViewModel(realm: db, source: {
      SalesSource(accountID: "cold") { _ in
        weekCalls += 1
        try await Task.sleep(nanoseconds: 20_000_000)
        return first
      }
    }, refreshRates: false)
    week.reportRange = .day7
    week.requestDataIgnoreCaches = false
    week.loadApps()
    await week.prioritizeSummary()
    precondition(weekCalls == 7 && week.coverage.available.count == 7 && week.totalSaleModel?.units == 21)
    await week.task?.value
    week.loadApps()
    precondition(week.task == nil && weekCalls == 7)
    let slow = ReportViewModel(realm: db, source: {
      SalesSource(accountID: "delayed") { _ in
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return first
      }
    }, refreshRates: false)
    slow.reportRange = .day1
    slow.loadApps()
    let outstanding = slow.task
    await slow.prioritizeSummary()
    precondition(slow.isLoadingPage && slow.coverage.available.isEmpty)
    slow.cancelTask()
    await outstanding?.value
    precondition(!slow.isLoadingPage && slow.coverage.available.isEmpty)
    print("Cold week summary, timeout, cancellation and cached reentry passed")
    print("Bounded 90-day loading, request coalescing, invalidation and 429 backoff passed")
    print("Account isolation, empty range, cache hit and date change passed")
  }
}
