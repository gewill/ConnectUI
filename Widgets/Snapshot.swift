import Foundation

enum DashboardKind: String, CaseIterable {
  case sales, overview, status, reviews
  var kind: String { "org.gewill.ConnectUI." + rawValue }
  var title: String {
    switch self {
    case .sales: return "Sales reports"
    case .overview: return "Overview"
    case .status: return "Review status"
    case .reviews: return "Latest reviews"
    }
  }
}

// The only data contract shared with WidgetKit. No Realm objects or credentials.
struct DashboardSnapshot: Codable, Equatable {
  struct Sales: Codable, Equatable {
    let amount: Double
    let units: Int
    let range: String
    let partial: Bool
    let points: [Double]
    let updated: Date
    // Optional for snapshots written before comparison and refund support.
    var change: Double?
    var refunds: Int?

    static func comparison(amount: Double, prior: Double) -> Double? {
      guard prior > 0 else { return nil }
      let delta = (amount - prior) / prior
      return delta.isFinite ? delta : nil
    }

    // Keep the entire selected interval. A monthly report contributes its
    // daily average to each covered day, without overweighting short periods.
    static func trend(_ periods: [(amount: Double, days: Int)]) -> [Double] {
      let days = periods.flatMap { period in
        Array(repeating: period.amount / Double(max(1, period.days)), count: max(0, period.days))
      }
      let count = min(30, days.count)
      return (0..<count).map { i in
        let bucket = days[(i * days.count / count)..<((i + 1) * days.count / count)]
        return bucket.reduce(0, +) / Double(bucket.count)
      }
    }
  }

  struct Version: Codable, Equatable {
    let app: String
    let name: String
    let platform: String
    let number: String
    let state: String
    var priority: Int {
      switch state {
      case "rejected", "metadata_rejected", "invalid_binary": return 0
      case "pending_developer_release", "pending_contract", "waiting_for_export_compliance": return 1
      case "in_review", "waiting_for_review": return 2
      case "live": return 4
      default: return 3
      }
    }
  }

  struct Review: Codable, Equatable {
    let app: String
    let id: String
    let name: String
    let title: String
    let stars: Int
    let date: Date
  }

  static let hideKey = "widgets.hideData"
  let scope: UUID
  var accent = "indigo"
  var language = "en"
  var hidden = false
  var sample: Bool?
  var pending: Bool?

  func isPending(_ kind: DashboardKind) -> Bool {
    guard !hidden, pending == true else { return false }
    switch kind {
    case .overview, .sales: return sales == nil || sales?.partial == true
    case .reviews: return reviews.isEmpty
    case .status: return versions.isEmpty
    }
  }
  var sales: Sales?
  var versions: [Version] = []
  var reviews: [Review] = []
  var appCount: Int?
  var versionDate: Date?
  var reviewDate: Date?

  var safeForDisplay: Self {
    guard hidden else { return self }
    return Self(scope: scope, accent: accent, language: language, hidden: true, sample: sample)
  }

  func url(_ kind: DashboardKind, row: String? = nil) -> URL {
    var url = URL(string: "connectui://widget")!.appendingPathComponent(scope.uuidString)
      .appendingPathComponent(kind.rawValue)
    if let row { url.appendPathComponent(row) }
    return url
  }

  enum Route: Equatable {
    case overview, sales, apps, app(String), reviews, review(String, String)
  }

  func route(_ url: URL) -> Route? {
    let parts = url.pathComponents
    guard url.scheme == "connectui", url.host == "widget", (3...4).contains(parts.count),
          parts[1] == scope.uuidString, let kind = DashboardKind(rawValue: parts[2]) else { return nil }
    if hidden { return .overview }
    // A timeline can outlive a refresh. Never resolve an old row by position alone.
    if parts.count == 4 {
      if kind == .status, versions.contains(where: { $0.app == parts[3] }) { return .app(parts[3]) }
      if kind == .reviews, let row = reviews.first(where: { $0.id == parts[3] }) {
        return .review(row.app, row.id)
      }
    }
    switch kind {
    case .overview: return .overview
    case .sales: return .sales
    case .status: return .apps
    case .reviews: return .reviews
    }
  }
}

struct DashboardFile {
  static var shared: Self? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.org.gewill.ConnectUI")
      .map { Self(url: $0.appendingPathComponent("dashboard-v1.json")) }
  }

  let url: URL

  func read() -> DashboardSnapshot? {
    guard let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(DashboardSnapshot.self, from: data).safeForDisplay
  }

  func write(_ snapshot: DashboardSnapshot?) throws {
    guard let snapshot else {
      if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
      return
    }
    let data = try JSONEncoder().encode(snapshot.safeForDisplay)
    #if os(iOS)
    try data.write(to: url, options: [.atomic, .completeFileProtection])
    #else
    try data.write(to: url, options: .atomic)
    #endif
    var file = url
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try file.setResourceValues(values)
  }
}
