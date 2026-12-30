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
  private var saleModels: Results<SaleModel>?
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
    token = currencyModels.observe { [weak self] _ in
      guard let self else { return }
      if let accountID { loadPrevious(accountID) }
      calSum()
    }
  }

  func loadApps(retryAffected: Bool = false) {
    cancelTask()
    let days = selectedDays
    previous = []
    guard let source = source() else {
      accountID = nil
      saleModels = nil
      coverage = ReportCoverage()
      calSum()
      return
    }

    let retry = retryAffected && days == coverage.days && accountID == source.accountID
    let failures = retry ? coverage.failures : [:]
    accountID = source.accountID
    loadPrevious(source.accountID)
    saleModels = realm.objects(SaleModel.self).where {
      $0.day.in(days) && $0.connectKeyId == source.accountID
    }
    coverage = ReportCoverage(days: days, failures: failures)
    calSum()

    let pending = requestDataIgnoreCaches && !retry ? days : coverage.affected
    guard !pending.isEmpty else { return }
    isLoadingPage = true
    task = Task {
      defer {
        if !Task.isCancelled { isLoadingPage = false }
      }
      for day in pending.reversed() {
        guard !Task.isCancelled else { return }
        do {
          let data = try await source.fetch(day)
          try Task.checkCancellation()
          guard self.source()?.accountID == source.accountID else { return }
          let rows = try Self.parseReport(data, day: day, account: source.accountID)
          try replaceDay(day, account: source.accountID, with: rows)
          coverage.failures[day] = nil
          calSum()
        } catch {
          guard !Task.isCancelled else { return }
          coverage.failures[day] = ReportFailure.classify(error)
        }
      }
    }
  }

  private func loadPrevious(_ accountID: String) {
    // Compare only complete cached windows. Never fetch a second period implicitly.
    rates.removeAll(keepingCapacity: true)
    let prior = self.days(previousPeriod: true)
    let cached = realm.objects(SaleModel.self).where {
      $0.day.in(prior) && $0.connectKeyId == accountID
    }
    previous = []
    if Set(cached.map(\.day)).count == prior.count {
      previous = points(Array(cached), days: prior)
    }
  }

  func cancelTask() {
    task?.cancel()
    task = nil
    isLoadingPage = false
  }

  // Never replace a cached day with an empty or malformed response.
  private static func parseReport(_ data: Data, day: String, account: String) throws -> [SaleModel] {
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
      let model = SaleModel(dic: fields)
      model.connectKeyId = account
      model.day = day
      return model
    }
  }

  private func replaceDay(_ day: String, account: String, with models: [SaleModel]) throws {
    let previous = realm.objects(SaleModel.self).where { $0.day == day && $0.connectKeyId == account }
    do {
      try realm.write {
        realm.delete(previous)
        realm.add(models)
      }
    } catch {
      throw ReportFailure.storage
    }
  }

  private func calSum() {
    rates.removeAll(keepingCapacity: true)
    let rows = saleModels.map { Array($0) } ?? []
    trend = points(rows, days: coverage.days)
    coverage.available = Dictionary(rows.map { ($0.day, $0.baseCreateAt) }, uniquingKeysWith: max)
    guard !rows.isEmpty else {
      totalSaleModel = nil
      dailySaleModels = []
      return
    }
    updateApps(models: rows)
  }

  @MainActor
  private func updateApps(models: [SaleModel]) {
    // SKU分组
    let dic = Dictionary(grouping: models) { model in
      model.sku
    }
    let showDateRange = coverage.days.count == 1
      ? coverage.days[0]
      : [coverage.days.first, coverage.days.last].compactMap { $0 }.joined(separator: " – ")

    dailySaleModels = dic.keys
      .compactMap { sku -> SaleReportModel? in
        if let models = dic[sku],
           let first = models.first
        {
          let reportModel = SaleReportModel(id: first.id, title: first.title, productType: first.productType == .iap ? .iap : .saleApp, showDateRange: showDateRange, update: 0, units: 0, revenue: 0)
          let total = models.reduce(into: reportModel) { partialResult, model in
            accumulate(model, into: &partialResult)
          }
          return total
        }
        return nil
      }
      .sorted(by: { $0.title < $1.title })
      .sorted(by: { $0.revenue > $1.revenue })
    var total = SaleReportModel(id: "Total", title: "Total", productType: .total, showDateRange: showDateRange, update: 0, units: 0, revenue: 0)
    dailySaleModels.forEach { model in
      total.units += model.units
      total.update += model.update
      total.revenue += model.revenue
    }
    totalSaleModel = total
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

  private func points(_ rows: [SaleModel], days: [String]) -> [SalesPoint] {
    let grouped = Dictionary(grouping: rows, by: \.day)
    var segment = 0
    return days.enumerated().compactMap { index, day in
      guard let values = grouped[day] else {
        segment += 1
        return nil
      }
      var total = SaleReportModel(id: day, title: "", productType: .total, showDateRange: day,
                                  update: 0, units: 0, revenue: 0)
      for row in values { accumulate(row, into: &total) }
      return SalesPoint(index: index, segment: segment, total: total)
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
    lastCheckRatesDate = Date().yesterday.unixTimestamp
    if Date().yesterday.unixTimestamp >= lastCheckRatesDate {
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
    } onComplete: { _ in
      self.calSum()
    }
  }
}
