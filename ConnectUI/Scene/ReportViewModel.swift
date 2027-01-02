import AppStoreConnect_Swift_SDK
import Foundation
import Gzip
import RealmSwift
import SwiftCSV
import SwiftUI

// A period owns a disjoint set of calendar days. Aggregate keys never match
// legacy yyyy-MM-dd rows, even when a week and month start on the same day.
struct SalesPeriod: Sendable {
  let key: String
  let days: [String]

  static func daily(_ date: String) -> Self { Self(key: date, days: [date]) }

  static func candidates(_ window: [String]) -> [SalesPeriod] {
    guard window.count >= 28 else { return [] }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyy-MM-dd"
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = formatter.timeZone
    let today = formatter.string(from: Date())
    // Both windows are contiguous. Only month starts require date parsing.
    guard let first = formatter.date(from: window[0]) else { return [] }
    let weekday = calendar.component(.weekday, from: first)
    var result: [SalesPeriod] = []
    for (i, day) in window.enumerated() {
      if day.hasSuffix("-01"), let date = formatter.date(from: day),
         let count = calendar.range(of: .day, in: .month, for: date)?.count,
         i + count <= window.count, window[i + count - 1] < today {
        result.append(Self(key: "M:" + day.prefix(7), days: Array(window[i..<(i + count)])))
      }
      if (weekday + i) % 7 == 2 && i + 7 <= window.count, window[i + 6] < today {
        result.append(Self(key: "W:" + window[i + 6], days: Array(window[i..<(i + 7)])))
      }
    }
    return result.sorted { $0.days.count > $1.days.count }
  }

  static func plan(_ window: [String], candidates: [SalesPeriod], cached: Set<String>) -> [SalesPeriod] {
    var free = Set(window)
    var periods: [SalesPeriod] = []
    // Reuse already downloaded periods first. Never hide cached daily rows
    // while waiting for a coarser report.
    for hit in [true, false] {
      for block in candidates where cached.contains(block.key) == hit {
        guard free.isSuperset(of: block.days),
              hit ? !cached.isSuperset(of: block.days) : cached.isDisjoint(with: block.days) else { continue }
        periods.append(block)
        free.subtract(block.days)
      }
    }
    return (periods + free.map(daily)).sorted { $0.days[0] < $1.days[0] }
  }

  func validate(_ rows: [SalesRow]) throws {
    guard days.count > 1 else { return }
    func usDate(_ day: String) -> String {
      let parts = day.split(separator: "-")
      return [parts[1], parts[2], parts[0]].joined(separator: "/")
    }
    let first = usDate(days[0]), last = usDate(days[days.count - 1])
    guard rows.allSatisfy({ $0.beginDate == first && $0.endDate == last }) else {
      throw ReportFailure.invalidReport
    }
  }
}

// Parse and validate numeric columns once, off the main actor. Keep only
// fields needed for persistence instead of retaining every CSV dictionary.
struct SalesRow: Sendable {
  let id, sku, title, productType, currency, beginDate, endDate: String
  let country, device, parent: String
  let units: Int
  let proceeds: Double

  init(_ fields: [String: String]) throws {
    guard let sku = fields["SKU"], !sku.isEmpty,
          let id = fields["Apple Identifier"], !id.isEmpty,
          let units = fields["Units"].flatMap(Int.init),
          let type = fields["Product Type Identifier"], !type.isEmpty,
          let proceeds = fields["Developer Proceeds"].flatMap(Double.init), proceeds.isFinite,
          let currency = fields["Currency of Proceeds"]
    else { throw ReportFailure.invalidReport }
    self.id = id
    self.sku = sku
    self.units = units
    self.proceeds = proceeds
    self.currency = currency
    productType = type
    title = fields["Title"] ?? ""
    beginDate = fields["Begin Date"] ?? ""
    endDate = fields["End Date"] ?? ""
    func optional(_ name: String) -> String {
      (fields[name] ?? "").trimmingCharacters(in: .whitespaces)
    }
    country = optional("Country Code").uppercased()
    device = optional("Device")
    parent = optional("Parent Identifier")
  }

  func model(account: String, key: String) -> SaleModel {
    let row = SaleModel()
    row.id = id
    row.sku = sku
    row.title = title
    row.productTypeIdentifier = productType
    row.units = units
    row.developerProceeds = proceeds
    row.currencyOfProceeds = currency
    row.beginDate = beginDate
    row.endDate = endDate
    row.countryCode = country
    row.device = device
    row.parentSKU = parent
    row.connectKeyId = account
    row.day = key
    return row
  }
}

struct SalesSource {
  let accountID: String
  let fetch: @MainActor (String) async throws -> Data

  static func current() -> SalesSource? {
    let key = store.connectKeyModel
    guard key.isValid, !key.vendorNumber.isEmpty else { return nil }
    return live(accountID: key.id, vendor: key.vendorNumber, api: provider)
  }

  static func live(accountID: String, vendor: String, api: APIProvider?) -> SalesSource {
    SalesSource(accountID: accountID) { key in
      let frequency: APIEndpoint.V1.SalesReports.GetParameters.FilterFrequency
      if key.hasPrefix("M:") { frequency = .monthly }
      else if key.hasPrefix("W:") { frequency = .weekly }
      else { frequency = .daily }
      let day = frequency == .daily ? key : String(key.dropFirst(2))
      guard let api else { throw ReportFailure.credentials }
      let request = APIEndpoint.v1.salesReports.get(parameters: .init(
        filterVendorNumber: [vendor],
        filterReportType: [.sales], filterReportSubType: [.summary],
        filterFrequency: [frequency], filterReportDate: [day]
      ))
      return try await api.request(request)
    }
  }
}

enum ReportFailure: Error, Equatable {
  case offline, network, credentials, forbidden, unavailable, invalidReport, storage, request(Int), other

  var stopsBatch: Bool { self == .credentials || self == .forbidden || self == .request(429) }

  static func classify(_ error: Error) -> Self {
    if let failure = error as? Self { return failure }
    if let apiError = error as? APIProvider.Error {
      switch apiError {
      case .requestExecutorError(let underlying): return classify(underlying)
      case .requestFailure(let code, _, _):
        switch code {
        case 401: return .credentials
        case 403: return .forbidden
        case 404: return .unavailable
        default: return .request(code)
        }
      default: return .other
      }
    }
    if let urlError = error as? URLError {
      return urlError.code == .notConnectedToInternet ? .offline : .network
    }
    return .other
  }
}

struct ReportCoverage {
  var days: [String] = []
  var available: [String: Date] = [:]
  var failures: [String: ReportFailure] = [:]

  var missing: [String] { days.filter { available[$0] == nil } }
  var affected: [String] { days.filter { available[$0] == nil || failures[$0] != nil } }
  var partial: Bool { available.count < days.count }
}

// Limits the chart to one row of the list. The title keeps the label
// readable after a date change leaves the row without sales.
struct SalesFilter: Equatable {
  var dimension = SalesDimension.product
  // The selected row. Its keys can grow when a new range adds purchases.
  var id = ""
  let keys: Set<String>
  let title: String
}

enum SalesDimension: CaseIterable {
  case product, country, device
}

enum SalesSort: CaseIterable {
  case revenue, units, updates, change, name
}

struct SalesEntry: Identifiable {
  let id: String
  let model: SaleReportModel
  // Nil unless both windows are complete.
  var prior: SaleReportModel?
  // An app row totals itself and its purchases. The first child repeats
  // the app alone, so the children always add up to the parent.
  var children: [SalesEntry] = []
  var sku: String?

  var key: String { sku ?? id }
  var keys: Set<String> { children.isEmpty ? [key] : Set(children.map(\.key)) }

  func change(units: Bool) -> Double? {
    guard let prior else { return nil }
    let before = prior.amount(units: units)
    return before > 0 ? (model.amount(units: units) - before) / before : nil
  }
}

extension SaleReportModel {
  // Refunds count against the total. A row with a negative net amount has a
  // negative share, so the shares of all rows add up to the whole.
  func share(of whole: Double, units: Bool) -> Double? {
    let value = amount(units: units)
    return value != 0 && whole > 0 ? value / whole : nil
  }

  mutating func add(_ other: SaleReportModel) {
    units += other.units
    update += other.update
    revenue += other.revenue
    if let count = other.refunds { refunds = (refunds ?? 0) + count }
  }

  func amount(units: Bool) -> Double { units ? Double(self.units) : revenue }

  func display(units: Bool, locale: Locale) -> String {
    units ? self.units.formatted(.number.locale(locale)) : revenue.formatted(.currency(code: "USD").locale(locale))
  }
}

extension Array where Element == SalesEntry {
  // Purchases whose app has no row of its own stay at the top level.
  func grouped(parents: [String: String]) -> [SalesEntry] {
    let apps = Set(filter { $0.model.productType != .iap }.map(\.key))
    var purchases: [String: [SalesEntry]] = [:]
    for row in self where row.model.productType == .iap {
      if let parent = parents[row.key], apps.contains(parent) { purchases[parent, default: []].append(row) }
    }
    let nested = Set(purchases.values.joined().map(\.key))
    return compactMap { row in
      if nested.contains(row.key) { return nil }
      guard let extras = purchases[row.key] else { return row }
      let own = SalesEntry(id: "own:" + row.key, model: row.model, prior: row.prior, sku: row.key)
      var model = row.model
      for extra in extras { model.add(extra.model) }
      var prior = row.prior
      for extra in extras {
        guard let value = extra.prior else { continue }
        if prior == nil {
          prior = SaleReportModel(id: row.model.id, title: row.model.title, productType: row.model.productType,
                                  showDateRange: value.showDateRange, update: 0, units: 0, revenue: 0)
        }
        prior?.add(value)
      }
      return SalesEntry(id: row.id, model: model, prior: prior, children: [own] + extras)
    }
  }

  // Rows without a comparison stay last in both directions.
  func sorted(by sort: SalesSort, ascending: Bool, units: Bool) -> [SalesEntry] {
    func ordered<V: Comparable>(_ a: V, _ b: V) -> Bool? { a == b ? nil : (a < b) == ascending }
    return self.sorted { a, b in
      let result: Bool?
      switch sort {
      case .revenue: result = ordered(a.model.revenue, b.model.revenue)
      case .units: result = ordered(a.model.units, b.model.units)
      case .updates: result = ordered(a.model.update, b.model.update)
      case .change:
        switch (a.change(units: units), b.change(units: units)) {
        case let (x?, y?): result = ordered(x, y)
        case (_?, nil): result = true
        case (nil, _?): result = false
        case (nil, nil): result = nil
        }
      case .name:
        let order = a.model.title.localizedStandardCompare(b.model.title)
        result = order == .orderedSame ? nil : (order == .orderedAscending) == ascending
      }
      if let result { return result }
      if a.model.revenue != b.model.revenue { return a.model.revenue > b.model.revenue }
      return a.id < b.id
    }
  }
}

// Use the same Pacific reporting day everywhere. DatePicker consumes a local
// calendar date, so reconstruct noon instead of shifting by 48 hours across DST.
struct ReportDay {
  let stamp: Int
  let end: Date

  static func localDate(_ date: Date, from source: TimeZone, to target: TimeZone) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = source
    var parts = calendar.dateComponents([.year, .month, .day], from: date)
    parts.hour = 12
    calendar.timeZone = target
    return calendar.date(from: parts) ?? date
  }

  init(now: Date, zone: TimeZone = .current) {
    var pacific = Calendar(identifier: .gregorian)
    pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let cutoff = pacific.date(byAdding: .day, value: -2, to: now)!
    let parts = pacific.dateComponents([.year, .month, .day], from: cutoff)
    stamp = parts.year! * 10000 + parts.month! * 100 + parts.day!
    end = Self.localDate(cutoff, from: pacific.timeZone, to: zone)
  }
}

@MainActor final class ReportViewModel: ObservableObject {
  private(set) var totalSaleModel: SaleReportModel?
  struct ProductRow: Identifiable {
    let id: String // SKU is the aggregation key, including for historical imports.
    let model: SaleReportModel
  }

  private(set) var ranking: [ProductRow] = []
  private(set) var unitsRanking: [ProductRow] = []
  var dailySaleModels: [SaleReportModel] { ranking.map(\.model) }
  @Published private(set) var coverage = ReportCoverage()
  @Published private(set) var isLoadingPage = false

  @AppStorage(UserDefaultsKeys.selectedDate.rawValue) var selectedDate: Date = Date.now.addingTimeInterval(Date.oneDayInSeconds * -2)
  @AppStorage(UserDefaultsKeys.reportRange.rawValue) var reportRange: ReportRange = .day7
  @AppStorage(UserDefaultsKeys.requestDataIgnoreCaches.rawValue) var requestDataIgnoreCaches: Bool = false

  // Either picker can change the range. Load once at the point of intent,
  // even when the other picker is still mounted.
  var rangeSelection: Binding<ReportRange> {
    Binding(get: { self.reportRange }, set: { range in
      guard range != self.reportRange else { return }
      self.reportRange = range
      self.loadApps()
    })
  }

  @Published var dailyDetail = false
  private var loadedDailyDetail = false
  private var periods: [SalesPeriod] = []
  var grouped: Bool { periods.contains { $0.days.count > 1 } }

  private(set) var trend: [SalesPoint] = []
  private(set) var previous: [SalesPoint] = []
  var selectedDays: [String] { days(previousPeriod: false) }

  private func days(previousPeriod: Bool, range: ReportRange? = nil) -> [String] {
    let calendar = Calendar(identifier: .gregorian)
    let end = selectedDate
    let count: Int
    switch range ?? reportRange {
    case .day1: count = 1
    case .day7: count = 7
    case .day30: count = 30
    case .day90: count = 90
    case .thisMonth: count = calendar.component(.day, from: end)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.dateFormat = "yyyy-MM-dd"
    return ((1 - count)...0).compactMap { offset in
      calendar.date(byAdding: .day, value: offset - (previousPeriod ? count : 0), to: end).map(formatter.string(from:))
    }
  }

  let realm: Realm
  private struct Day: Codable {
    // Version 2 adds countries, devices and parents. Older snapshots fail to
    // decode and are rebuilt from the original rows.
    static let current = 2
    var version = Day.current
    var account: String
    var rowCount = 0
    var conversions: [String: Double] = [:]
    var timestamp: Date
    var products: [String: SaleReportModel] = [:]
    // False when no row names a country, as in reports cached before schema 5.
    var detailed = false
    var countries: [String: SaleReportModel] = [:]
    var devices: [String: SaleReportModel] = [:]
    var parents: [String: String] = [:]

    func values(_ dimension: SalesDimension) -> [String: SaleReportModel]? {
      switch dimension {
      case .product: return products
      case .country: return detailed ? countries : nil
      case .device: return detailed ? devices : nil
      }
    }

    // Gzip also checks the payload CRC on read. A damaged summary must
    // fall back to the original rows even if the JSON still parses.
    func snapshot() -> Data? {
      try? JSONEncoder().encode(self).gzipped()
    }

    static func restore(_ data: Data) -> Day? {
      try? JSONDecoder().decode(Day.self, from: data.gunzipped())
    }
  }

  private var summaries: [String: Day] = [:]
  // Kept only while the previous window is complete, like `previous`.
  private var prior: (periods: [SalesPeriod], summaries: [String: Day]) = ([], [:])

  // Only use the summary already available when the inbox starts.
  var appActivityBySKU: [String: Int] {
    var activity: [String: Int] = [:]
    for day in summaries.values {
      for (sku, model) in day.products where model.productType == .saleApp {
        activity[sku, default: 0] += model.units + model.update
      }
    }
    return activity
  }

  // Bound reuse to the selected and comparison windows. The key inventory
  // is valid only until another Realm writer changes the database.
  private struct Snapshot {
    let data: Data
    let day: Day
  }
  private var reusable: [String: Snapshot] = [:]
  private var knownKeys: Set<String> = []
  private var cacheValid = false
  private var databaseToken: NotificationToken?
  private let refreshRates: Bool
  private let currencyModels: Results<CurrencyModel>
  private let source: () -> SalesSource?
  private var accountID: String?
  private(set) var task: Task<Void, Never>?
  private var token: NotificationToken?

  private var selectionScope: String?
  private var reportingDay: Int?
  private var reportingZone: String?

  // Preserve explicit choices for this reporting day, including process restarts.
  // Old global filters must not silently pin another account to a historical date.
  @discardableResult func advanceReportingDay(now: Date = .now) -> Bool {
    guard let scope = selectionScope else { return false }
    let day = ReportDay(now: now)
    let zone = TimeZone.current
    guard reportingDay != day.stamp || reportingZone != zone.identifier else { return false }
    reportingDay = day.stamp
    reportingZone = zone.identifier
    let defaults = UserDefaults.standard
    let savedZone = defaults.string(forKey: scope + ".zone").flatMap(TimeZone.init(identifier:))
    if defaults.integer(forKey: scope + ".stamp") != day.stamp || savedZone == nil {
      selectedDate = day.end
      reportRange = .day7
      defaults.set(day.stamp, forKey: scope + ".stamp")
    } else if let savedZone, savedZone.identifier != zone.identifier {
      selectedDate = ReportDay.localDate(selectedDate, from: savedZone, to: zone)
    }
    defaults.set(zone.identifier, forKey: scope + ".zone")
    return true
  }

  init(realm: Realm, selectionAccount: String? = nil, source: @escaping () -> SalesSource? = SalesSource.current, refreshRates: Bool = true) {
    self.realm = realm
    if let scope = realm.demoScope {
      _selectedDate = AppStorage(wrappedValue: Date.now.addingTimeInterval(-172800), scope + ".date")
      _reportRange = AppStorage(wrappedValue: .day7, scope + ".range")
      self.source = { nil }
    } else { self.source = source }
    currencyModels = realm.objects(CurrencyModel.self)
    self.refreshRates = refreshRates && realm.demoScope == nil
    if realm.demoScope == nil, let selectionAccount {
      let scope = "sales.selection." + AlertOptions.digest(selectionAccount)
      selectionScope = scope
      _selectedDate = AppStorage(wrappedValue: ReportDay(now: .now).end, scope + ".date")
      _reportRange = AppStorage(wrappedValue: .day7, scope + ".range")
      advanceReportingDay()
    }
    databaseToken = realm.observe { [weak self] _, _ in self?.cacheValid = false }
    token = currencyModels.observe { [weak self] change in
      guard let self, case .update = change, let accountID else { return }
      cacheValid = false
      restore(coverage.days, account: accountID, failures: coverage.failures)
    }
  }

  deinit {
    for request in speculative.values { request.cancel() }
    prefetchWave?.cancel()
    databaseToken?.invalidate()
    token?.invalidate()
  }

  // `refreshing` downloads the given cached periods again.
  func loadApps(retryAffected: Bool = false, refreshing: Set<String> = []) {
    if realm.demoScope != nil {
      restoreSelectedPeriod(account: store.connectKeyModel.id)
      return
    }
    let window = selectedDays
    guard let source = source() else {
      stopPrefetch()
      cancelTask()
      periods = []
      accountID = nil
      invalidateSummaries()
      summaries = [:]
      previous = []
      prior = ([], [:])
      publish(ReportCoverage())
      return
    }

    let same = window == coverage.days && accountID == source.accountID && loadedDailyDetail == dailyDetail
    loadedDailyDetail = dailyDetail
    if same && isLoadingPage { return }
    cancelTask()
    let retry = same && retryAffected
    let failures = retry ? coverage.failures : [:]
    if accountID != source.accountID || requestDataIgnoreCaches { stopPrefetch() }
    if accountID != source.accountID { invalidateSummaries() }
    accountID = source.accountID
    if !same || !cacheValid {
      restore(window, account: source.accountID, failures: failures)
    }
    func missingReports() -> [SalesPeriod] {
      let affected = Set(coverage.affected)
      return periods.filter { (requestDataIgnoreCaches && !retry) || refreshing.contains($0.key) || !affected.isDisjoint(with: $0.days) }
        .sorted { $0.days.count == $1.days.count ? $0.days[0] > $1.days[0] : $0.days.count > $1.days.count }
    }
    let pending = missingReports()
    guard !pending.isEmpty else { return }
    // Transfer network work synchronously, before the background task can
    // commit. Only a transaction already underway needs a Realm refresh.
    let inherited = takePrefetchRequests()
    let wave = prefetchWave
    isLoadingPage = true
    task = Task(priority: .userInitiated) {
      defer {
        if !Task.isCancelled {
          isLoadingPage = false
        }
      }
      if let wave {
        // The writer has already taken ownership of the completed batch.
        let failure = await wave.value
        guard !Task.isCancelled, self.source()?.accountID == source.accountID else { return }
        realm.refresh()
        cacheValid = false
        restore(window, account: source.accountID, failures: failures, replan: true)
        if let failure, failure.stopsBatch {
          var state = coverage
          for day in state.missing { state.failures[day] = failure }
          publish(state)
          return
        }
        await download(missingReports(), using: source)
      } else {
        await download(pending, using: source, inherited: inherited)
      }
    }
  }

  // Give a cold overview its first summary before starting per-app requests.
  // A missing day, slow connection or a longer range must not block the inbox.
  func prioritizeSummary() async {
    guard isLoadingPage, coverage.partial else { return }
    let target = min(7, coverage.days.count)
    await withTaskGroup(of: Void.self) { group in
      group.addTask { @MainActor in
        for await (state, loading) in self.$coverage.combineLatest(self.$isLoadingPage).values {
          if !loading || Set(state.available.keys).union(state.failures.keys).count >= target {
            return
          }
        }
      }
      group.addTask { try? await Task.sleep(nanoseconds: 1_500_000_000) }
      await group.next()
      group.cancelAll()
    }
  }

  private typealias Batch = (period: SalesPeriod, rows: Result<[SalesRow], ReportFailure>)

  private typealias PendingFetch = Task<Batch, Never>
  private var speculative: [String: PendingFetch] = [:]
  @Published private(set) var prefetchAllowed = true

  func setPrefetchAllowed(_ allowed: Bool) {
    guard prefetchAllowed != allowed else { return }
    prefetchAllowed = allowed
    if !allowed { stopPrefetch() }
  }

  private func takePrefetchRequests() -> [String: PendingFetch] {
    guard !speculative.isEmpty else { return [:] }
    let requests = speculative
    speculative = [:]
    prefetchGeneration = UUID()
    prefetchWave?.cancel()
    prefetchWave = nil
    return requests
  }

  private var prefetchWave: Task<ReportFailure?, Never>?
  private var prefetchGeneration = UUID()
  private var retryAfter = Date.distantPast

  func stopPrefetch() {
    for request in speculative.values { request.cancel() }
    speculative.removeAll()
    prefetchGeneration = UUID()
    prefetchWave?.cancel()
    prefetchWave = nil
  }

  // Plan the wider range first. Treat its rollups as available when
  // planning the shorter range so that the two windows share reports.
  static func prefetchPlan(_ window: [String], cached: Set<String>) -> [SalesPeriod] {
    func plan(_ days: [String], _ keys: Set<String>) -> [SalesPeriod] {
      SalesPeriod.plan(days, candidates: SalesPeriod.candidates(days), cached: keys)
    }
    let long = plan(window, cached)
    let short = plan(Array(window.suffix(30)), cached.union(long.map(\.key)))
    var seen = cached
    // Save a crossing month before its boundary days. Otherwise a
    // foreground handoff could fragment that month into daily requests.
    let shortDays = Set(window.suffix(30))
    let crossing = long.filter { !shortDays.isDisjoint(with: $0.days) && !shortDays.isSuperset(of: $0.days) }
    // Start shared rollups ahead of boundary days. A quick jump to
    // either range can promote the same weekly downloads.
    let longKeys = Set(long.map(\.key))
    let shared = short.filter { $0.days.count > 1 && longKeys.contains($0.key) }
    return (crossing + shared + short + long).filter { seen.insert($0.key).inserted }
  }

  func prefetch() async {
    guard prefetchAllowed, !Task.isCancelled, !isLoadingPage, !requestDataIgnoreCaches, !dailyDetail,
          !coverage.days.isEmpty, coverage.affected.isEmpty, prefetchWave == nil,
          Date() >= retryAfter, let source = source(), accountID == source.accountID else { return }
    let generation = UUID()
    prefetchGeneration = generation
    let end = selectedDate
    let account = source.accountID
    let rows = realm.objects(SaleModel.self).where { $0.connectKeyId == account }
    let cached = Set(rows.distinct(by: ["day"]).map(\.day))
    let plan = Self.prefetchPlan(days(previousPeriod: false, range: .day90), cached: cached)
    // Avoid a speculative storm if a sparse cache prevents rollups.
    guard plan.count <= 24 else { return }
    for i in stride(from: 0, to: plan.count, by: 3) {
      guard prefetchAllowed, !Task.isCancelled, !isLoadingPage, generation == prefetchGeneration,
            self.source()?.accountID == account, selectedDate == end,
            !requestDataIgnoreCaches, !dailyDetail else { return }
      let slice = plan[i..<min(i + 3, plan.count)]
      let requests = Dictionary(uniqueKeysWithValues: slice.map { day in
        (day.key, Task(priority: .utility) { await Self.fetch(day, using: source) })
      })
      speculative = requests
      let wave = Task(priority: .utility) { () -> ReportFailure? in
        var reports: [String: [SalesRow]] = [:]
        var failure: ReportFailure?
        for request in requests.values {
          let result = await request.value
          guard !Task.isCancelled, generation == prefetchGeneration else { return nil }
          switch result.rows {
          case .success(let rows): reports[result.period.key] = rows
          case .failure(let error):
            if failure == nil || error.stopsBatch { failure = error }
          }
        }
        speculative.removeAll()
        guard self.source()?.accountID == account else { return nil }
        if !reports.isEmpty {
          do {
            _ = try await Writer.shared.replace(reports, account: account, configuration: realm.configuration)
            realm.refresh()
            cacheValid = false
          } catch { return .storage }
        }
        return failure
      }
      prefetchWave = wave
      let failure = await wave.value
      guard generation == prefetchGeneration else { return }
      prefetchWave = nil
      if failure != nil {
        // Speculation must not fan out into daily retries or surface an
        // error on the unrelated, already complete overview.
        retryAfter = Date().addingTimeInterval(600)
        return
      }
    }
  }

  private nonisolated static func fetch(_ day: SalesPeriod, using source: SalesSource) async -> Batch {
    do {
      try Task.checkCancellation()
      let data = try await source.fetch(day.key)
      try Task.checkCancellation()
      let rows = try parseReport(data)
      try day.validate(rows)
      return (day, .success(rows))
    } catch {
      return (day, .failure(.classify(error)))
    }
  }

  private func download(_ days: [SalesPeriod], using source: SalesSource,
                        inherited: [String: PendingFetch] = [:]) async {
    await withTaskGroup(of: Batch.self) { group in
      var queue = Array(days.reversed().filter { inherited[$0.key] == nil })
      var active = 0
      var batch: [Batch] = []
      var stopped: ReportFailure?
      func enqueue(_ day: SalesPeriod) {
        active += 1
        group.addTask(priority: .userInitiated) { await Self.fetch(day, using: source) }
      }
      // Start the largest periods first. With a cached week the common
      // 90-day plan has 12 gaps, so six slots can cover it in two waves.
      // A missing rollup can fan out into a month of daily requests; drain
      // back to the daily limit before scheduling those replacements.
      let coldWeek = coverage.days.count == 7 && coverage.available.isEmpty
      let groupedLoad = days.count > 4 && days.contains { $0.days.count > 1 }
      var limit = coldWeek ? 7 : (groupedLoad ? 6 : 4)
      // Awaiting a shared task escalates its Swift priority. Count it in
      // the foreground limit, and fill spare slots without a batch barrier.
      let needed = Set(days.map(\.key))
      for (key, request) in inherited {
        guard needed.contains(key) else { request.cancel(); continue }
        active += 1
        group.addTask(priority: .userInitiated) {
          await withTaskCancellationHandler {
            await request.value
          } onCancel: { request.cancel() }
        }
      }
      while active < limit, !queue.isEmpty {
        if let day = queue.popLast() { enqueue(day) }
      }
      while let result = await group.next() {
        guard !Task.isCancelled, self.source()?.accountID == source.accountID else {
          group.cancelAll()
          return
        }
        if case .failure(let error) = result.rows, result.period.days.count > 1,
           error == .unavailable || error == .invalidReport,
           summaries[result.period.key] == nil,
           let index = periods.firstIndex(where: { $0.key == result.period.key }) {
          // ASC sometimes publishes the daily files before the roll-up.
          let fallback = result.period.days.map(SalesPeriod.daily)
          periods.replaceSubrange(index...index, with: fallback)
          limit = 4
          // popLast consumes the remaining rollups before the daily fallback.
          queue.insert(contentsOf: fallback, at: 0)
        } else {
          batch.append(result)
        }
        if case .failure(let failure) = result.rows,
           failure.stopsBatch {
          stopped = failure
        }
        active -= 1
        while stopped == nil, active < limit, let day = queue.popLast() { enqueue(day) }
        // Keep progress independent of network concurrency. A slow fifth
        // or sixth response must not delay the first visible update.
        if !batch.isEmpty && (batch.count >= 4 || coverage.available.isEmpty) {
          await commit(batch, account: source.accountID)
          batch.removeAll(keepingCapacity: true)
        }
      }
      guard !Task.isCancelled, self.source()?.accountID == source.accountID else { return }
      if let stopped {
        while let day = queue.popLast() { batch.append((day, .failure(stopped))) }
      }
      if !batch.isEmpty { await commit(batch, account: source.accountID) }
    }
  }

  // Open a thread-confined Realm per synchronous actor call. Never suspend
  // with live Realm objects, or transfer managed rows to the view model.
  private actor Writer {
    static let shared = Writer()

    func replace(_ reports: [String: [SalesRow]], account: String,
                 configuration: Realm.Configuration) throws -> [String: Snapshot] {
      try Task.checkCancellation()
      let db = try Realm(configuration: configuration)
      var models: [String: [SaleModel]] = [:]
      for (key, rows) in reports {
        models[key] = rows.map { $0.model(account: account, key: key) }
      }
      var snapshots: [String: Snapshot] = [:]
      try db.write {
        for (key, rows) in models {
          try Task.checkCancellation()
          let day = summarize(rows, date: key, account: account) {
            db.object(ofType: CurrencyModel.self, forPrimaryKey: $0)?.rate ?? 1
          }
          if let data = day.snapshot() {
            snapshots[key] = Snapshot(data: data, day: day)
            rows.first?.reportSummary = data
          }
          db.delete(db.objects(SaleModel.self).where { $0.day == key && $0.connectKeyId == account })
          db.add(rows)
        }
        try Task.checkCancellation()
      }
      return snapshots
    }

    func repair(_ keys: [String], account: String, configuration: Realm.Configuration) throws {
      let db = try Realm(configuration: configuration)
      try db.write {
        // Re-read under the lock. A refresh, edit or deletion may have
        // overtaken this repair since the main actor displayed the fallback.
        for key in keys {
          try Task.checkCancellation()
          let rows = db.objects(SaleModel.self).where { $0.day == key && $0.connectKeyId == account }
          guard let first = rows.first else { continue }
          let owner = rows.filter("reportSummary != nil").first ?? first
          owner.reportSummary = summarize(rows, date: key, account: account) {
            db.object(ofType: CurrencyModel.self, forPrimaryKey: $0)?.rate ?? 1
          }.snapshot()
        }
      }
    }
  }

  private(set) var repairTask: Task<Void, Never>?

  private func commit(_ batch: [Batch], account: String) async {
    var reports: [String: [SalesRow]] = [:]
    var failures: [String: ReportFailure] = [:]
    for result in batch {
      switch result.rows {
      case .failure(let error):
        for day in result.period.days { failures[day] = error }
      case .success(let rows): reports[result.period.key] = rows
      }
    }
    var snapshots: [String: Snapshot] = [:]
    if !reports.isEmpty {
      do {
        snapshots = try await Writer.shared.replace(reports, account: account, configuration: realm.configuration)
      } catch {
        for result in batch where reports[result.period.key] != nil {
          for day in result.period.days { failures[day] = .storage }
        }
        reports.removeAll()
      }
    }
    guard !Task.isCancelled, source()?.accountID == account, accountID == account else { return }
    var state = coverage
    if !reports.isEmpty {
      realm.refresh()
      cacheValid = false
      rates.removeAll(keepingCapacity: true)
      let changed = periods.filter { reports[$0.key] != nil }
      for period in changed {
        reusable[period.key] = snapshots[period.key]
        knownKeys.insert(period.key)
        for day in period.days { state.failures[day] = nil }
      }
      var repairs: [String] = []
      let committed = summariesFor(changed, account: account, repairs: &repairs)
      for period in changed { summaries[period.key] = committed[period.key] }
    }
    state.failures.merge(failures) { _, new in new }
    publish(state)
  }

  private func invalidateSummaries() {
    cacheValid = false
    knownKeys.removeAll()
    reusable.removeAll()
    rates.removeAll()
  }

  private func restore(_ window: [String], account: String, failures: [String: ReportFailure] = [:], replan: Bool = false) {
    rates.removeAll(keepingCapacity: true)
    if !cacheValid {
      let rows = realm.objects(SaleModel.self).where { $0.connectKeyId == account }
      knownKeys = Set(rows.distinct(by: ["day"]).map(\.day))
    }
    func plan(_ days: [String]) -> [SalesPeriod] {
      let candidates = loadedDailyDetail ? [] : SalesPeriod.candidates(days)
      return SalesPeriod.plan(days, candidates: candidates, cached: knownKeys)
    }
    let earlier = plan(days(previousPeriod: true))
    if replan || !isLoadingPage { periods = plan(window) }
    let hasPrior = earlier.allSatisfy { knownKeys.contains($0.key) }
    let retained = Set((periods + (hasPrior ? earlier : [])).map(\.key))
    reusable = reusable.filter { retained.contains($0.key) }
    var repairs: [String] = []
    previous = []
    prior = ([], [:])
    if hasPrior {
      let values = summariesFor(earlier, account: account, repairs: &repairs)
      if values.count == earlier.count {
        previous = points(values, periods: earlier)
        prior = (earlier, values)
      }
    }
    summaries = summariesFor(periods, account: account, repairs: &repairs)
    if !repairs.isEmpty && !realm.isInWriteTransaction && !realm.configuration.readOnly {
      let configuration = realm.configuration
      repairTask = Task {
        try? await Writer.shared.repair(repairs, account: account, configuration: configuration)
      }
    }
    publish(ReportCoverage(days: window, failures: failures))
    cacheValid = true
  }

  func clearMemory() {
    stopPrefetch()
    cancelTask()
    periods = []
    accountID = nil
    invalidateSummaries()
    summaries = [:]
    previous = []
    prior = ([], [:])
    publish(ReportCoverage())
  }

  func cancelTask() {
    task?.cancel()
    task = nil
    isLoadingPage = false
  }

  // Never replace a cached day with an empty or malformed response.
  // A background notification check never starts a report download for the widget.
  func restoreSelectedPeriod(account: String) {
    accountID = account
    loadedDailyDetail = dailyDetail
    restore(selectedDays, account: account, replan: true)
  }

  func restoreAlertCache() {
    guard let accountID, !isLoadingPage, !coverage.days.isEmpty else { return }
    realm.refresh()
    cacheValid = false
    restore(coverage.days, account: accountID, failures: coverage.failures, replan: true)
  }

  nonisolated static func cacheAlertReport(_ bytes: Data, key: String, account: String,
                                          configuration: Realm.Configuration) async throws {
    let rows = try parseReport(bytes)
    let date = key.hasPrefix("W:") ? String(key.dropFirst(2)) : key
    let parts = date.split(separator: "-")
    guard parts.count == 3 else { throw ReportFailure.invalidReport }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(secondsFromGMT: 0)
    format.dateFormat = "yyyy-MM-dd"
    guard let last = format.date(from: date) else { throw ReportFailure.invalidReport }
    format.dateFormat = "MM/dd/yyyy"
    let end = format.string(from: last)
    let start = format.string(from: last.addingTimeInterval(key.hasPrefix("W:") ? -6 * 86400 : 0))
    guard rows.allSatisfy({ $0.endDate == end && $0.beginDate == start }) else {
      throw ReportFailure.invalidReport
    }
    try Task.checkCancellation()
    _ = try await Writer.shared.replace([key: rows], account: account, configuration: configuration)
  }

  private nonisolated static func parseReport(_ data: Data) throws -> [SalesRow] {
    guard let raw = try? data.gunzipped(), let text = String(data: raw, encoding: .utf8),
          let csv = try? CSV<Named>(string: text, delimiter: .tab, loadColumns: false), !csv.rows.isEmpty
    else { throw ReportFailure.invalidReport }

    return try csv.rows.map(SalesRow.init)
  }

  private func reportRows(_ key: String, account: String) -> Results<SaleModel> {
    realm.objects(SaleModel.self).where { $0.day == key && $0.connectKeyId == account }
  }

  private func summariesFor(_ plan: [SalesPeriod], account: String,
                            repairs: inout [String]) -> [String: Day] {
    var result: [String: Day] = [:]
    for period in plan where knownKeys.contains(period.key) {
      let key = period.key
      if cacheValid, let hit = reusable[key],
         hit.day.conversions.allSatisfy({ rateForPass($0.key) == $0.value }) {
        result[key] = hit.day
        continue
      }
      let rows = reportRows(key, account: account)
      guard let first = rows.first else { continue }
      let day: Day
      // Realm can move rows when another report is deleted.
      let owner = first.reportSummary == nil ? (rows.filter("reportSummary != nil").first ?? first) : first
      // A background commit invalidates the inventory, not every decoded
      // summary. Only reuse the exact bytes still present in this Realm.
      let hit = reusable[key]
      if let data = owner.reportSummary,
         let saved = hit?.data == data ? hit?.day : Day.restore(data),
         saved.version == Day.current, saved.account == account, saved.rowCount == rows.count, !saved.products.isEmpty,
         saved.products.values.allSatisfy({ $0.showDateRange == key }),
         saved.conversions.allSatisfy({ rateForPass($0.key) == $0.value }) {
        day = saved
        reusable[key] = Snapshot(data: data, day: day)
      } else {
        reusable[key] = nil
        day = Self.summarize(rows, date: key, account: account, rate: rateForPass)
        repairs.append(key)
      }
      result[key] = day
    }
    return result
  }

  private nonisolated static func summarize<S: Sequence>(_ rows: S, date: String, account: String, rate: (String) -> Double) -> Day where S.Element == SaleModel {
    var day = Day(account: account, timestamp: .distantPast)
    for row in rows {
      day.rowCount += 1
      let sku = row.sku
      day.timestamp = max(day.timestamp, row.baseCreateAt)
      if day.products[sku] == nil {
        day.products[sku] = SaleReportModel(
          id: row.id, title: row.title, productType: row.productType == .iap ? .iap : .saleApp,
          showDateRange: date, update: 0, units: 0, revenue: 0)
      }
      accumulate(row, into: &day.products[sku]!, conversions: &day.conversions, lookup: rate)
      if !row.countryCode.isEmpty { day.detailed = true }
      if !row.parentSKU.isEmpty, row.productType == .iap { day.parents[sku] = row.parentSKU }
      let country = row.countryCode, device = row.device
      var place = day.countries[country] ?? blank(country, date: date)
      accumulate(row, into: &place, conversions: &day.conversions, lookup: rate)
      day.countries[country] = place
      var hardware = day.devices[device] ?? blank(device, date: date)
      accumulate(row, into: &hardware, conversions: &day.conversions, lookup: rate)
      day.devices[device] = hardware
    }
    if !day.detailed {
      day.countries = [:]
      day.devices = [:]
    }
    return day
  }

  private nonisolated static func blank(_ key: String, date: String) -> SaleReportModel {
    SaleReportModel(id: key, title: key, productType: .total, showDateRange: date, update: 0, units: 0, revenue: 0)
  }

  private func publish(_ state: ReportCoverage) {
    var updated = state
    updated.available = [:]
    for period in periods {
      for day in period.days { updated.available[day] = summaries[period.key]?.timestamp }
    }
    trend = points(summaries, periods: periods)
    let range = state.days.count == 1 ? state.days[0] :
      [state.days.first, state.days.last].compactMap { $0 }.joined(separator: " – ")
    var products: [String: SaleReportModel] = [:]
    for period in periods.reversed() {
      guard let day = summaries[period.key] else { continue }
      for (sku, model) in day.products {
        if products[sku] == nil {
          products[sku] = SaleReportModel(id: model.id, title: model.title, productType: model.productType,
                                         showDateRange: range, update: 0, units: 0, revenue: 0)
        }
        add(model, to: &products[sku]!)
      }
    }
    ranking = products.map { ProductRow(id: $0.key, model: $0.value) }.sorted {
      if $0.model.revenue != $1.model.revenue { return $0.model.revenue > $1.model.revenue }
      if $0.model.title != $1.model.title { return $0.model.title < $1.model.title }
      return $0.id < $1.id
    }
    unitsRanking = ranking.sorted { $0.model.units > $1.model.units }
    totalSaleModel = products.isEmpty ? nil : total(dailySaleModels, range: range)
    coverage = updated
  }

  private func add(_ model: SaleReportModel, to result: inout SaleReportModel) {
    result.add(model)
  }

  private func total<S: Sequence>(_ values: S, range: String) -> SaleReportModel where S.Element == SaleReportModel {
    var result = SaleReportModel(id: range, title: "Total", productType: .total, showDateRange: range,
                                 update: 0, units: 0, revenue: 0)
    for value in values { add(value, to: &result) }
    return result
  }

  private nonisolated static func accumulate(_ row: SaleModel, into total: inout SaleReportModel, conversions: inout [String: Double], lookup: (String) -> Double) {
    switch row.productType {
    case .saleApp, .saleBundle, .iap:
      total.units += row.units
      if row.units < 0 { total.refunds = (total.refunds ?? 0) - row.units }
      let code = row.currencyOfProceeds
      let rate = conversions[code] ?? lookup(code)
      conversions[code] = rate
      total.revenue += row.developerProceeds * Double(row.units) / rate
    case .update: total.update += row.units
    default: break
    }
  }

  private func points(_ grouped: [String: Day], periods: [SalesPeriod], filter: SalesFilter? = nil) -> [SalesPoint] {
    var segment = 0
    var index = 0
    return periods.compactMap { period in
      defer { index += period.days.count }
      guard let summary = grouped[period.key], let all = summary.values(filter?.dimension ?? .product) else {
        segment += 1
        return nil
      }
      let label = period.days.count == 1 ? period.key : period.days[0] + " – " + period.days[period.days.count - 1]
      // A report without the selected product is a real zero, not a gap.
      let values = filter.map { filter in all.filter { filter.keys.contains($0.key) } } ?? all
      return SalesPoint(index: index, segment: segment, total: total(values.values, range: label), span: period.days.count)
    }
  }

  // Cache lookups only during one aggregation pass.
  private var rates: [String: Double] = [:]

  private func rateForPass(_ code: String) -> Double {
    if let value = rates[code] { return value }
    let value = getRate(code)
    rates[code] = value
    return value
  }

  func getRate(_ code: String) -> Double {
    let currency = realm.object(ofType: CurrencyModel.self, forPrimaryKey: code)
    return currency?.rate ?? 1
  }
  
  func maintainRates(online: Bool) async {
    guard refreshRates else { return }
    var retry = 60
    while !Task.isCancelled {
      let success = await ExchangeRates.shared.update(realm.configuration, online: online)
      guard online, !Task.isCancelled else { return }
      let next = TimeInterval(ExchangeRates.slot(Date()) + 1) * 21600
      let wait = success ? max(1, next - Date().timeIntervalSince1970) : Double(retry)
      retry = success ? 60 : min(retry * 2, 1800)
      do { try await Task.sleep(for: .seconds(wait)) } catch { return }
    }
  }
}

// Read-only queries over the loaded summaries. None of them requests data.
extension ReportViewModel {
  var comparable: Bool {
    !coverage.partial && coverage.failures.isEmpty && !previous.isEmpty
  }

  var entries: [SalesEntry] {
    let earlier = comparable ? merged(prior.summaries, periods: prior.periods, by: .product) : [:]
    return ranking.map { SalesEntry(id: $0.id, model: $0.model, prior: earlier[$0.id]) }
  }

  func entries(by dimension: SalesDimension, title: (String) -> String) -> [SalesEntry] {
    guard dimension != .product else { return entries }
    let complete = comparable && undetailed.isEmpty && prior.summaries.values.allSatisfy(\.detailed)
    let earlier = complete ? merged(prior.summaries, periods: prior.periods, by: dimension) : [:]
    return merged(summaries, periods: periods, by: dimension).map { key, value in
      var model = SaleReportModel(id: key, title: title(key), productType: .total, showDateRange: value.showDateRange,
                                  update: 0, units: 0, revenue: 0)
      model.add(value)
      return SalesEntry(id: key, model: model, prior: earlier[key])
    }
  }

  // Purchase SKU to app SKU.
  var parents: [String: String] {
    periods.reduce(into: [:]) { result, period in
      result.merge(summaries[period.key]?.parents ?? [:]) { _, new in new }
    }
  }

  // Cached days without country and device columns.
  var undetailed: [String] {
    periods.filter { summaries[$0.key]?.detailed == false }.flatMap(\.days)
  }

  // Only on request. Restoring a cached range never downloads it again.
  func reloadDetails() {
    let keys = periods.filter { summaries[$0.key]?.detailed == false }.map(\.key)
    guard !keys.isEmpty else { return }
    loadApps(refreshing: Set(keys))
  }

  func slice(_ filter: SalesFilter) -> (trend: [SalesPoint], previous: [SalesPoint], total: SaleReportModel) {
    let trend = points(summaries, periods: periods, filter: filter)
    // Never compare a complete window with one missing country or device data.
    var earlier = points(prior.summaries, periods: prior.periods, filter: filter)
    if filter.dimension != .product, !undetailed.isEmpty || earlier.count != prior.periods.count { earlier = [] }
    return (trend, earlier,
            total(trend.map(\.total), range: totalSaleModel?.showDateRange ?? ""))
  }

  // Rank the products of the report covering one day of the window.
  func top(at index: Int?, units: Bool, limit: Int = 5) -> [SalesEntry] {
    leaders(at: index, units: units, limit: limit).rows
  }

  // `rest` totals every product left out, including refunds, so that the
  // rows and the rest always add up to the amount in the chart.
  func leaders(at index: Int?, units: Bool, limit: Int = 5) -> (rows: [SalesEntry], rest: SaleReportModel?) {
    var values = entries
    if let index {
      guard coverage.days.indices.contains(index),
            let period = periods.first(where: { $0.days.contains(coverage.days[index]) }),
            let day = summaries[period.key] else { return ([], nil) }
      values = day.products.map { SalesEntry(id: $0.key, model: $0.value) }
    }
    let sorted = values.sorted(by: units ? .units : .revenue, ascending: false, units: units)
    let rows = Array(sorted.filter { $0.model.amount(units: units) > 0 }.prefix(limit))
    let shown = Set(rows.map(\.id))
    let others = sorted.filter { !shown.contains($0.id) && $0.model.amount(units: units) != 0 }
    return (rows, others.isEmpty ? nil : total(others.map(\.model), range: ""))
  }

  private func merged(_ grouped: [String: Day], periods: [SalesPeriod],
                      by dimension: SalesDimension) -> [String: SaleReportModel] {
    var result: [String: SaleReportModel] = [:]
    for period in periods {
      for (key, model) in grouped[period.key]?.values(dimension) ?? [:] {
        if result[key] == nil { result[key] = model } else { add(model, to: &result[key]!) }
      }
    }
    return result
  }
}
