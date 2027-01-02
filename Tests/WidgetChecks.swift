// swiftc -parse-as-library Widgets/Snapshot.swift Tests/WidgetChecks.swift -o /tmp/widget-checks
import Foundation

@main enum WidgetChecks {
  static func main() throws {
    let comparison = DashboardSnapshot.Sales.comparison
    precondition(comparison(125, 100) == 0.25 && comparison(-50, 100) == -1.5)
    precondition(comparison(0, 0) == nil && comparison(10, -1) == nil)
    precondition(comparison(.infinity, 1) == nil)
    let trend = DashboardSnapshot.Sales.trend
    precondition(trend([]).isEmpty && trend([(10, 2), (-1, 1)]) == [5, 5, -1])
    let quarter = trend([(30, 30), (60, 30), (90, 30)])
    precondition(quarter.count == 30 && quarter.first == 1 && quarter.last == 3)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let file = DashboardFile(url: url)
    precondition(file.read() == nil)
    var a = DashboardSnapshot(scope: UUID(), accent: "forest", language: "zh-Hans")
    let date = Date(timeIntervalSinceReferenceDate: 12345)
    a.pending = true
    precondition(DashboardKind.allCases.allSatisfy { a.isPending($0) })
    a.sales = .init(amount: 0, units: 0, range: "week", partial: true, points: [], updated: date)
    precondition(a.isPending(.sales) && a.isPending(.overview))
    a.pending = nil
    precondition(!a.isPending(.sales))
    a.pending = true
    a.appCount = 1
    a.versions = [.init(app: "20", name: "Private", platform: "Mac", number: "2", state: "rejected")]
    a.reviews = [.init(app: "20", id: "9", name: "Private", title: "Private", stars: 4, date: date)]
    a.sales = .init(amount: -42, units: 2, range: "yesterday", partial: false, points: [1, -43], updated: date)
    precondition(DashboardKind.allCases.allSatisfy { !a.isPending($0) })
    a.pending = nil
    try file.write(a)
    precondition(file.read() == a)
    // Older snapshots lack both keys.
    let legacy = try JSONEncoder().encode(a)
    let decoded = try JSONDecoder().decode(DashboardSnapshot.self, from: legacy)
    precondition(decoded.sales != nil && decoded.sales?.change == nil && decoded.sales?.refunds == nil)
    a.sales?.refunds = 3
    a.sales?.change = -1.42
    try file.write(a)
    precondition(file.read() == a)
    let route = a.url(.reviews, row: "9")
    precondition(a.route(route) == .review("20", "9"))
    precondition(a.route(a.url(.status, row: "20")) == .app("20"))
    precondition(a.route(a.url(.sales)) == .sales && a.route(a.url(.overview)) == .overview)
    precondition(a.route(a.url(.reviews, row: "stale")) == .reviews)
    precondition(a.route(URL(string: "connectui://widget/foo")!) == nil)
    precondition(a.versions[0].priority < DashboardSnapshot.Version(
      app: "1", name: "A", platform: "iOS", number: "1", state: "live").priority)
    a.hidden = true
    a.sample = true
    try file.write(a)
    let payload = try String(contentsOf: url, encoding: .utf8)
    precondition(!payload.contains("Private") && !payload.contains("yesterday"))
    let masked = file.read()!
    precondition(masked.hidden && masked.sample == true && masked.appCount == nil && masked.sales == nil && masked.versions.isEmpty
                 && masked.reviews.isEmpty && masked.route(route) == .overview && masked.language == "zh-Hans")
    let b = DashboardSnapshot(scope: UUID())
    try file.write(b)
    precondition(file.read() == b && b.route(route) == nil)
    try Data("broken".utf8).write(to: url)
    precondition(file.read() == nil)
    try file.write(nil)
    try file.write(nil)
    precondition(!FileManager.default.fileExists(atPath: url.path))
    print("Widget snapshot, isolation, redaction, routes, corruption and removal passed")
  }
}
