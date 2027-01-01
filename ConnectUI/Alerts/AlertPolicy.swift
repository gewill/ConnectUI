import Foundation
import CryptoKit

enum AlertKind: String, Codable, CaseIterable {
  case daily = "Daily sales report"
  case status = "Review status"
  case review = "New customer reviews"
  case refund = "Refunds"
  case weekly = "Weekly sales summary"
  case access = "API access issues"
}

struct AlertOptions: Codable, Equatable {
  var kinds = Set<AlertKind>()
  var allApps = true
  var apps = Set<String>()
  var hide = true
  var maximumStars = 5
  var since = Date()
  var enabled: Bool { !kinds.isEmpty }
  func includes(_ id: String) -> Bool { allApps || apps.contains(id) }

  static func digest(_ value: String) -> String {
    SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
  }
}

struct AlertEvent: Codable, Equatable {
  let kind: AlertKind
  var app = ""
  var item = ""
  var date = ""
  var identity: String { AlertOptions.digest([kind.rawValue, app, item, date].joined(separator: "|")) }
}

struct AlertHistory: Codable {
  var delivered = [String: Date]()
  var versions = [String: String]()
  var initialized = Set<AlertKind>()
  var denied = Set<String>()
  var versionCursor: Int {
    get { nextVersion ?? 0 }
    set { nextVersion = newValue }
  }
  private var nextVersion: Int?
  var cursor = 0
  var checked: Date?

  // The same version can enter review again after rejection. Deduplicate polls
  // by the last observed state, and deliveries by the individual transition.
  mutating func transition(app: String, platform: String, state: String) -> AlertEvent? {
    guard changed(app + "/" + platform, value: state) else { return nil }
    return AlertEvent(kind: .status, app: app, item: platform + "/" + state + "/" + UUID().uuidString)
  }

  mutating func changed(_ key: String, value: String) -> Bool {
    let old = versions.updateValue(value, forKey: key)
    return old != nil && old != value
  }

  mutating func accept(_ event: AlertEvent, options: AlertOptions, now: Date) -> Bool {
    guard options.kinds.contains(event.kind), event.app.isEmpty || options.includes(event.app),
          delivered[event.identity] == nil else { return false }
    delivered = delivered.filter { now.timeIntervalSince($0.value) < 60 * 86400 }
    delivered[event.identity] = now
    return true
  }

  static func dates(_ now: Date) -> (daily: [String], week: String) {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = calendar.timeZone
    format.dateFormat = "yyyy-MM-dd"
    func back(_ days: Int) -> String { format.string(from: calendar.date(byAdding: .day, value: -days, to: now)!) }
    let weekday = calendar.component(.weekday, from: now)
    return ([back(2), back(1)], back(weekday == 1 ? 7 : weekday - 1))
  }
}
