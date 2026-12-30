import AppStoreConnect_Swift_SDK
import Foundation
import Gzip
import RealmSwift
import SwiftCSV
import SwiftUI
import SwiftyJSON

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
    guard key.isValid else { return nil }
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
  case offline, network, credentials, unavailable, invalidReport, storage, request(Int), other

  static func classify(_ error: Error) -> Self {
    if let failure = error as? Self { return failure }
    if let apiError = error as? APIProvider.Error {
      switch apiError {
      case .requestExecutorError(let underlying): return classify(underlying)
      case .requestFailure(let code, _, _):
        switch code {
        case 401, 403: return .credentials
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

@MainActor final class ReportViewModel: ObservableObject {
  @Published var totalSaleModel: SaleReportModel?
  @Published var dailySaleModels: [SaleReportModel] = []
  @Published private(set) var coverage = ReportCoverage()
  @Published private(set) var isLoadingPage = false

  @AppStorage(UserDefaultsKeys.selectedDate.rawValue) var selectedDate: Date = Date.now.addingTimeInterval(Date.oneDayInSeconds * -2)
  @AppStorage(UserDefaultsKeys.reportRange.rawValue) var reportRange: ReportRange = .day7
  @AppStorage(UserDefaultsKeys.requestDataIgnoreCaches.rawValue) var requestDataIgnoreCaches: Bool = false
  @AppStorage(UserDefaultsKeys.lastCheckRatesDate.rawValue) var lastCheckRatesDate: TimeInterval = Date().yesterday.unixTimestamp

  @Published var dailyDetail = false
  private var loadedDailyDetail = false
  private var periods: [SalesPeriod] = []
  var grouped: Bool { periods.contains { $0.days.count > 1 } }

  private(set) var trend: [SalesPoint] = []
  private(set) var previous: [SalesPoint] = []
  var selectedDays: [String] { days(previousPeriod: false) }

  private func days(previousPeriod: Bool) -> [String] {
    let calendar = Calendar(identifier: .gregorian)
    let end = selectedDate
    let count: Int
    switch reportRange {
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
    var version = 1
    var account: String
    var rowCount = 0
    var conversions: [String: Double] = [:]
    var timestamp: Date
    var products: [String: SaleReportModel] = [:]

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
  private var reusable: [String: Day] = [:]
  private var knownKeys: Set<String> = []
  private var cacheValid = false
  private var databaseToken: NotificationToken?
  private let currencyModels: Results<CurrencyModel>
  private let source: () -> SalesSource?
  private var accountID: String?
  private(set) var task: Task<Void, Never>?
  private var token: NotificationToken?

  init(realm: Realm, source: @escaping () -> SalesSource? = SalesSource.current, refreshRates: Bool = true) {
    self.realm = realm
    self.source = source
    currencyModels = realm.objects(CurrencyModel.self)
    if refreshRates { getRates() }
    databaseToken = realm.observe { [weak self] _, _ in self?.cacheValid = false }
    token = currencyModels.observe { [weak self] change in
      guard let self, case .update = change, let accountID else { return }
      cacheValid = false
      restore(coverage.days, account: accountID, failures: coverage.failures)
    }
  }

  deinit {
    databaseToken?.invalidate()
    token?.invalidate()
  }

  func loadApps(retryAffected: Bool = false) {
    let window = selectedDays
    guard let source = source() else {
      cancelTask()
      periods = []
      accountID = nil
      invalidateSummaries()
      summaries = [:]
      previous = []
      publish(ReportCoverage())
      return
    }

    let same = window == coverage.days && accountID == source.accountID && loadedDailyDetail == dailyDetail
    loadedDailyDetail = dailyDetail
    if same && isLoadingPage { return }
    cancelTask()
    let retry = same && retryAffected
    let failures = retry ? coverage.failures : [:]
    if accountID != source.accountID { invalidateSummaries() }
    accountID = source.accountID
    if !same || !cacheValid {
      restore(window, account: source.accountID, failures: failures)
    }
    let affected = Set(coverage.affected)
    let pending = periods.filter { (requestDataIgnoreCaches && !retry) || !affected.isDisjoint(with: $0.days) }
      .sorted { $0.days.count == $1.days.count ? $0.days[0] > $1.days[0] : $0.days.count > $1.days.count }
    guard !pending.isEmpty else { return }
    isLoadingPage = true
    task = Task {
      defer {
        if !Task.isCancelled {
          isLoadingPage = false
        }
      }
      await download(pending, using: source)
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

  private func download(_ days: [SalesPeriod], using source: SalesSource) async {
    await withTaskGroup(of: Batch.self) { group in
      var queue = Array(days.reversed())
      var active = 0
      var batch: [Batch] = []
      var stopped: ReportFailure?
      func enqueue(_ day: SalesPeriod) {
        active += 1
        group.addTask {
          do {
            try Task.checkCancellation()
            let data = try await source.fetch(day.key)
            try Task.checkCancellation()
            let rows = try Self.parseReport(data)
            try day.validate(rows)
            return (day, .success(rows))
          } catch {
            return (day, .failure(.classify(error)))
          }
        }
      }
      // Only an empty seven-day overview needs the whole week in the first wave.
      let limit = coverage.days.count == 7 && coverage.available.isEmpty ? 7 : 4
      for _ in 0..<min(days.count, limit) {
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
          queue.append(contentsOf: fallback)
        } else {
          batch.append(result)
        }
        if case .failure(let failure) = result.rows,
           failure == .credentials || failure == .request(429) {
          stopped = failure
        }
        active -= 1
        while stopped == nil, active < limit, let day = queue.popLast() { enqueue(day) }
        if batch.count >= 4 || coverage.available.isEmpty || result.period.days.count > 1 {
          commit(batch, account: source.accountID)
          batch.removeAll(keepingCapacity: true)
        }
      }
      guard !Task.isCancelled, self.source()?.accountID == source.accountID else { return }
      if let stopped {
        while let day = queue.popLast() { batch.append((day, .failure(stopped))) }
      }
      if !batch.isEmpty { commit(batch, account: source.accountID) }
    }
  }

  // Only validated days enter the transaction. Publish after a successful commit.
  private func commit(_ batch: [Batch], account: String) {
    var state = coverage
    var valid: [String: [SaleModel]] = [:]
    for result in batch {
      switch result.rows {
      case .failure(let error):
        for day in result.period.days { state.failures[day] = error }
      case .success(let rows):
        valid[result.period.key] = rows.map { $0.model(account: account, key: result.period.key) }
      }
    }
    if !valid.isEmpty {
      rates.removeAll(keepingCapacity: true)
      var replacements: [String: Day] = [:]
      for (key, rows) in valid {
        let day = summarize(rows, date: key, account: account)
        rows.first?.reportSummary = day.snapshot()
        replacements[key] = day
      }
      let replaced = valid.keys.map { reportRows($0, account: account) }
      do {
        // These exact days are replaced in summaries below. External writes still invalidate it.
        try realm.write(withoutNotifying: [databaseToken].compactMap { $0 }) {
          for matches in replaced { realm.delete(matches) }
          for rows in valid.values { realm.add(rows) }
        }
        for (day, summary) in replacements {
          summaries[day] = summary
          reusable[day] = summary
          knownKeys.insert(day)
          for date in periods.first(where: { $0.key == day })?.days ?? [] { state.failures[date] = nil }
        }
      } catch {
        for period in periods where valid[period.key] != nil {
          for day in period.days { state.failures[day] = .storage }
        }
      }
    }
    publish(state)
  }

  private func invalidateSummaries() {
    cacheValid = false
    knownKeys.removeAll()
    reusable.removeAll()
    rates.removeAll()
  }

  private func restore(_ window: [String], account: String, failures: [String: ReportFailure] = [:]) {
    rates.removeAll(keepingCapacity: true)
    if !cacheValid {
      reusable.removeAll()
      let rows = realm.objects(SaleModel.self).where { $0.connectKeyId == account }
      knownKeys = Set(rows.distinct(by: ["day"]).map(\.day))
    }
    func plan(_ days: [String]) -> [SalesPeriod] {
      let candidates = loadedDailyDetail ? [] : SalesPeriod.candidates(days)
      return SalesPeriod.plan(days, candidates: candidates, cached: knownKeys)
    }
    let prior = plan(days(previousPeriod: true))
    if !isLoadingPage { periods = plan(window) }
    let retained = Set((periods + prior).map(\.key))
    reusable = reusable.filter { retained.contains($0.key) }
    var repairs: [(SaleModel, Data)] = []
    previous = []
    if prior.allSatisfy({ knownKeys.contains($0.key) }) {
      let values = summariesFor(prior, account: account, repairs: &repairs)
      if values.count == prior.count { previous = points(values, periods: prior) }
    }
    summaries = summariesFor(periods, account: account, repairs: &repairs)
    if !repairs.isEmpty && !realm.isInWriteTransaction && !realm.configuration.readOnly {
      // Old or damaged snapshots are optional. A failed repair must never
      // invalidate the raw report or force a download.
      try? realm.write(withoutNotifying: [databaseToken].compactMap { $0 }) {
        for (row, data) in repairs where !row.isInvalidated { row.reportSummary = data }
      }
    }
    publish(ReportCoverage(days: window, failures: failures))
    cacheValid = true
  }

  func cancelTask() {
    task?.cancel()
    task = nil
    isLoadingPage = false
  }

  // Never replace a cached day with an empty or malformed response.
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
                            repairs: inout [(SaleModel, Data)]) -> [String: Day] {
    var result: [String: Day] = [:]
    for period in plan where knownKeys.contains(period.key) {
      let key = period.key
      if let hit = reusable[key] {
        result[key] = hit
        continue
      }
      let rows = reportRows(key, account: account)
      guard let first = rows.first else { continue }
      let day: Day
      // Realm can move rows when another report is deleted.
      let owner = first.reportSummary == nil ? (rows.filter("reportSummary != nil").first ?? first) : first
      if let data = owner.reportSummary, let saved = Day.restore(data),
         saved.version == 1, saved.account == account, saved.rowCount == rows.count, !saved.products.isEmpty,
         saved.products.values.allSatisfy({ $0.showDateRange == key }),
         saved.conversions.allSatisfy({ rateForPass($0.key) == $0.value }) {
        day = saved
      } else {
        day = summarize(rows, date: key, account: account)
        if let data = day.snapshot() { repairs.append((owner, data)) }
      }
      reusable[key] = day
      result[key] = day
    }
    return result
  }

  private func summarize<S: Sequence>(_ rows: S, date: String, account: String) -> Day where S.Element == SaleModel {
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
      accumulate(row, into: &day.products[sku]!, conversions: &day.conversions)
    }
    return day
  }

  private func publish(_ state: ReportCoverage) {
    var updated = state
    updated.available = [:]
    for period in periods {
      for day in period.days { updated.available[day] = summaries[period.key]?.timestamp }
    }
    coverage = updated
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
    dailySaleModels = products.values.sorted {
      $0.revenue == $1.revenue ? $0.title < $1.title : $0.revenue > $1.revenue
    }
    totalSaleModel = products.isEmpty ? nil : total(dailySaleModels, range: range)
  }

  private func add(_ model: SaleReportModel, to result: inout SaleReportModel) {
    result.units += model.units
    result.update += model.update
    result.revenue += model.revenue
  }

  private func total<S: Sequence>(_ values: S, range: String) -> SaleReportModel where S.Element == SaleReportModel {
    var result = SaleReportModel(id: range, title: "Total", productType: .total, showDateRange: range,
                                 update: 0, units: 0, revenue: 0)
    for value in values { add(value, to: &result) }
    return result
  }

  private func accumulate(_ row: SaleModel, into total: inout SaleReportModel, conversions: inout [String: Double]) {
    switch row.productType {
    case .saleApp, .saleBundle, .iap:
      total.units += row.units
      let code = row.currencyOfProceeds
      let rate = rateForPass(code)
      conversions[code] = rate
      total.revenue += row.developerProceeds * Double(row.units) / rate
    case .update: total.update += row.units
    default: break
    }
  }

  private func points(_ grouped: [String: Day], periods: [SalesPeriod]) -> [SalesPoint] {
    var segment = 0
    var index = 0
    return periods.compactMap { period in
      defer { index += period.days.count }
      guard let summary = grouped[period.key] else {
        segment += 1
        return nil
      }
      let label = period.days.count == 1 ? period.key : period.days[0] + " – " + period.days[period.days.count - 1]
      return SalesPoint(index: index, segment: segment, total: total(summary.products.values, range: label), span: period.days.count)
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
  
  func getRates() {
    if currencyModels.isEmpty || Date().yesterday.unixTimestamp >= lastCheckRatesDate {
      Task {
        do {
          let currencies = try await Network().loadCurrencies()
          self.updateCurrencies(currencies: currencies)
          lastCheckRatesDate = Date().unixTimestamp
        } catch {
          print("Request failed with error: \(error)")
          self.loadRatesJSON()
        }
      }
    }
  }
  
  func updateCurrencies(currencies: [CurrencyModel]) {
    if currencies.isEmpty {
      loadRatesJSON()
    } else {
      saveCurrencies(currencies: currencies)
    }
  }
  
  func loadRatesJSON() {
    guard currencyModels.count == 0 else { return }

    if let url = Bundle.main.url(forResource: "currency", withExtension: "json"),
       let data = try? Data(contentsOf: url)
    {
      let dic = JSON(data).dictionaryValue
      let result = dic.values.map { json in
        CurrencyModel(json: json)
      }
      saveCurrencies(currencies: result)
    }
  }

  func saveCurrencies(currencies: [CurrencyModel]) {
    realm.writeAsync {
      self.realm.add(currencies, update: .all)
    }
  }
}
