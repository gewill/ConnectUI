import Foundation
import RealmSwift
import SwiftyJSON

struct Network {
  var session = URLSession.shared

  func loadCurrencies(from url: URL = URL(string: "https://www.floatrates.com/daily/usd.json")!) async throws -> Data {
    #if DEBUG
    guard ReportProbe.allow("fx") else { throw URLError(.notConnectedToInternet) }
    #endif
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    let (data, response) = try await session.data(for: request)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
    return data
  }
}

// All accounts use the same public USD feed. Never pass managed objects across an await.
actor ExchangeRates {
  static let shared = ExchangeRates()
  private let defaults: UserDefaults
  private let fetch: @Sendable () async throws -> Data
  private var pending: Task<Bool, Never>?
  private let stamp = "rates.validated.v1"
  private let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return formatter
  }()

  init(suite: String? = nil, fetch: @escaping @Sendable () async throws -> Data = { try await Network().loadCurrencies() }) {
    defaults = suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    self.fetch = fetch
  }

  // Align checks to UTC boundaries instead of each device's last launch time.
  nonisolated static func slot(_ date: Date) -> Int {
    Int(date.timeIntervalSince1970 / 21600)
  }

  func update(_ configuration: Realm.Configuration, online: Bool, now: Date = Date()) async -> Bool {
    // An offline seed must not absorb the first online event.
    guard online else { return (try? current(configuration, now: now)) ?? false }
    if let pending { return await pending.value }
    let task = Task { await refresh(configuration, now: now) }
    pending = task
    let success = await task.value
    pending = nil
    return success
  }

  private func signature(_ rows: Results<CurrencyModel>, at date: Date) -> String {
    let values = rows.map { "\($0.code):\($0.date):\($0.rate.bitPattern)" }.sorted()
    return String(Self.slot(date)) + "|" + values.joined(separator: "|")
  }

  private func current(_ configuration: Realm.Configuration, now: Date) throws -> Bool {
    let db = try Realm(configuration: configuration)
    let rows = db.objects(CurrencyModel.self)
    if rows.isEmpty {
      let fallback = CurrencyModelTool.getCurrencyModel()
      if !fallback.isEmpty {
        try db.write { if rows.isEmpty { db.add(fallback) } }
      }
      return false
    }
    return defaults.string(forKey: stamp) == signature(rows, at: now)
  }

  private func refresh(_ configuration: Realm.Configuration, now: Date) async -> Bool {
    do {
      if try current(configuration, now: now) { return true }
      let data = try await fetch()
      try save(data, configuration: configuration, now: now)
      return true
    } catch {
      return false
    }
  }

  private func save(_ data: Data, configuration: Realm.Configuration, now: Date) throws {
    let json = try JSON(data: data).dictionaryValue
    // Reject error pages, truncated feeds, mismatched keys and invalid divisors.
    guard json.count >= 100, ["eur", "cny", "jpy", "gbp"].allSatisfy({ json[$0] != nil }) else {
      throw URLError(.cannotParseResponse)
    }
    var incoming = [CurrencyModel]()
    var dates = [String: Date]()
    for (key, value) in json {
      let row = CurrencyModel(json: value)
      guard row.code.count == 3, row.code.lowercased() == key, row.code == key.uppercased(),
            row.rate.isFinite, row.rate > 0, row.code != "USD" || row.rate == 1,
            let issued = formatter.date(from: row.date), issued <= now.addingTimeInterval(3600) else {
        throw URLError(.cannotParseResponse)
      }
      dates[row.code] = issued
      incoming.append(row)
    }
    guard let latest = dates.values.max(), now.timeIntervalSince(latest) < 7 * 86400 else {
      throw URLError(.badServerResponse)
    }
    let db = try Realm(configuration: configuration)
    let rows = db.objects(CurrencyModel.self)
    try db.write {
      // Retired currencies can still occur in older reports. Keep their last rate.
      for old in rows {
        guard let prior = formatter.date(from: old.date) else { continue }
        if let next = dates[old.code] {
          if next < prior { throw URLError(.badServerResponse) }
        } else if latest.timeIntervalSince(prior) < 7 * 86400 {
          throw URLError(.badServerResponse)
        }
      }
      db.add(incoming, update: .modified)
    }
    defaults.set(signature(rows, at: now), forKey: stamp)
  }
}
