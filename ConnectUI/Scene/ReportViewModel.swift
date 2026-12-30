import AppStoreConnect_Swift_SDK
import Foundation
import Gzip
import RealmSwift
import SwiftCSV
import SwiftUI
import SwiftyJSON

struct SalesSource {
  let accountID: String
  let fetch: @MainActor (String) async throws -> Data

  static func current() -> SalesSource? {
    let key = store.connectKeyModel
    guard key.isValid else { return nil }
    let api = provider
    let vendor = key.vendorNumber
    return SalesSource(accountID: key.id) { day in
      guard let api else { throw ReportFailure.credentials }
      let request = APIEndpoint.v1.salesReports.get(parameters: .init(
        filterVendorNumber: [vendor],
        filterReportType: [.sales], filterReportSubType: [.summary],
        filterFrequency: [.daily], filterReportDate: [day]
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
  private struct Day {
    var timestamp: Date
    var products: [String: SaleReportModel] = [:]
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
      restore(coverage.days, account: accountID)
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
      accountID = nil
      summaries = [:]
      previous = []
      publish(ReportCoverage())
      return
    }

    let same = window == coverage.days && accountID == source.accountID
    if same && isLoadingPage { return }
    cancelTask()
    let retry = same && retryAffected
    let failures = retry ? coverage.failures : [:]
    accountID = source.accountID
    if !same || !cacheValid {
      restore(window, account: source.accountID, failures: failures)
    }
    let pending = requestDataIgnoreCaches && !retry ? window : coverage.affected
    guard !pending.isEmpty else { return }
    isLoadingPage = true
    task = Task {
      defer {
        if !Task.isCancelled {
          isLoadingPage = false
        }
      }
      await download(Array(pending.reversed()), using: source)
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

  private typealias Batch = (day: String, rows: Result<[[String: String]], ReportFailure>)

  private func download(_ days: [String], using source: SalesSource) async {
    await withTaskGroup(of: Batch.self) { group in
      var queue = days.makeIterator()
      var batch: [Batch] = []
      var stopped: ReportFailure?
      func enqueue(_ day: String) {
        group.addTask {
          do {
            try Task.checkCancellation()
            let data = try await source.fetch(day)
            try Task.checkCancellation()
            return (day, .success(try Self.parseReport(data)))
          } catch {
            return (day, .failure(.classify(error)))
          }
        }
      }
      // Only an empty seven-day overview needs the whole week in the first wave.
      let limit = coverage.days.count == 7 && coverage.available.isEmpty ? 7 : 4
      for _ in 0..<min(days.count, limit) {
        if let day = queue.next() { enqueue(day) }
      }
      while let result = await group.next() {
        guard !Task.isCancelled, self.source()?.accountID == source.accountID else {
          group.cancelAll()
          return
        }
        batch.append(result)
        if case .failure(let failure) = result.rows,
           failure == .credentials || failure == .request(429) {
          stopped = failure
        }
        if stopped == nil, let day = queue.next() { enqueue(day) }
        if batch.count == 4 || coverage.available.isEmpty {
          commit(batch, account: source.accountID)
          batch.removeAll(keepingCapacity: true)
        }
      }
      guard !Task.isCancelled, self.source()?.accountID == source.accountID else { return }
      if let stopped {
        while let day = queue.next() { batch.append((day, .failure(stopped))) }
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
      case .failure(let error): state.failures[result.day] = error
      case .success(let rows):
        valid[result.day] = rows.map { fields in
          let row = SaleModel(dic: fields)
          row.connectKeyId = account
          row.day = result.day
          return row
        }
      }
    }
    if !valid.isEmpty {
      let dates = Array(valid.keys)
      let replaced = realm.objects(SaleModel.self).where {
        $0.connectKeyId == account && $0.day.in(dates)
      }
      do {
        // These exact days are replaced in summaries below. External writes still invalidate it.
        try realm.write(withoutNotifying: [databaseToken].compactMap { $0 }) {
          realm.delete(replaced)
          for rows in valid.values { realm.add(rows) }
        }
        for (day, rows) in valid {
          summaries[day] = summarize(rows)[day]
          state.failures[day] = nil
        }
      } catch {
        for day in dates { state.failures[day] = .storage }
      }
    }
    publish(state)
  }

  private func restore(_ window: [String], account: String, failures: [String: ReportFailure] = [:]) {
    rates.removeAll(keepingCapacity: true)
    let prior = days(previousPeriod: true)
    let cached = realm.objects(SaleModel.self).where {
      $0.day.in(prior) && $0.connectKeyId == account
    }
    previous = []
    if Set(cached.map(\.day)).count == prior.count {
      previous = points(summarize(cached), days: prior)
    }
    let current = realm.objects(SaleModel.self).where {
      $0.day.in(window) && $0.connectKeyId == account
    }
    summaries = summarize(current)
    publish(ReportCoverage(days: window, failures: failures))
    cacheValid = true
  }

  func cancelTask() {
    task?.cancel()
    task = nil
    isLoadingPage = false
  }

  // Never replace a cached day with an empty or malformed response.
  private nonisolated static func parseReport(_ data: Data) throws -> [[String: String]] {
    guard let raw = try? data.gunzipped(), let text = String(data: raw, encoding: .utf8),
          let csv = try? CSV<Named>(string: text, delimiter: .tab), !csv.rows.isEmpty
    else { throw ReportFailure.invalidReport }

    return try csv.rows.map { fields in
      guard let sku = fields["SKU"], !sku.isEmpty,
            let id = fields["Apple Identifier"], !id.isEmpty,
            let units = fields["Units"], Int(units) != nil,
            let type = fields["Product Type Identifier"], !type.isEmpty,
            let proceeds = fields["Developer Proceeds"], Double(proceeds)?.isFinite == true,
            fields["Currency of Proceeds"] != nil
      else { throw ReportFailure.invalidReport }
      return fields
    }
  }

  private func summarize<S: Sequence>(_ rows: S) -> [String: Day] where S.Element == SaleModel {
    var days: [String: Day] = [:]
    for row in rows {
      let date = row.day
      let sku = row.sku
      if days[date] == nil { days[date] = Day(timestamp: row.baseCreateAt) }
      days[date]!.timestamp = max(days[date]!.timestamp, row.baseCreateAt)
      if days[date]!.products[sku] == nil {
        days[date]!.products[sku] = SaleReportModel(
          id: row.id, title: row.title, productType: row.productType == .iap ? .iap : .saleApp,
          showDateRange: date, update: 0, units: 0, revenue: 0)
      }
      accumulate(row, into: &days[date]!.products[sku]!)
    }
    return days
  }

  private func publish(_ state: ReportCoverage) {
    var updated = state
    updated.available = summaries.mapValues(\.timestamp)
    coverage = updated
    trend = points(summaries, days: state.days)
    let range = state.days.count == 1 ? state.days[0] :
      [state.days.first, state.days.last].compactMap { $0 }.joined(separator: " – ")
    var products: [String: SaleReportModel] = [:]
    for date in state.days.reversed() {
      guard let day = summaries[date] else { continue }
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

  private func accumulate(_ row: SaleModel, into total: inout SaleReportModel) {
    switch row.productType {
    case .saleApp, .saleBundle, .iap:
      total.units += row.units
      total.revenue += row.developerProceeds * Double(row.units) / rateForPass(row.currencyOfProceeds)
    case .update: total.update += row.units
    default: break
    }
  }

  private func points(_ grouped: [String: Day], days: [String]) -> [SalesPoint] {
    var segment = 0
    return days.enumerated().compactMap { index, day in
      guard let summary = grouped[day] else {
        segment += 1
        return nil
      }
      return SalesPoint(index: index, segment: segment, total: total(summary.products.values, range: day))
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
