// Run with Tests/run-catalog-checks.sh <macOS Debug DerivedData> demo
@testable import ConnectUI
import Foundation
import RealmSwift
import AppKit
import AppStoreConnect_Swift_SDK

private final class Transport: RequestExecutor {
  var calls = 0
  func execute(_ request: URLRequest, completion: @escaping (Result<Response<Data>, Error>) -> Void) {
    calls += 1
    completion(.failure(URLError(.notConnectedToInternet)))
  }
  func download(_ request: URLRequest, completion: @escaping (Result<Response<URL>, Error>) -> Void) {
    calls += 1
    completion(.failure(URLError(.notConnectedToInternet)))
  }
}


@main @MainActor
struct DemoChecks {
  static func main() async throws {
    _ = NSApplication.shared
    let transport = Transport()
    let previous = SessionExecutor(base: transport)
    let icons = AppIconCache(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) {
      _ in fatalError("retired icon pipeline invoked network")
    }
    let request = URLRequest(url: URL(string: "https://example.invalid")!)
    func exercise(_ executor: SessionExecutor) {
      executor.execute(request) { _ in }
      executor.download(request) { _ in }
    }
    UserDefaults.standard.set(0, forKey: DemoWorkspace.preference)
    exercise(previous)
    WorkspaceSession.rotate()
    exercise(SessionExecutor(base: transport))
    UserDefaults.standard.removeObject(forKey: DemoWorkspace.preference)
    WorkspaceSession.rotate()
    exercise(previous)
    await icons.load([IconRequest(id: "1", bundle: "example")]) { _ in fatalError("retired icon delivered") }
    precondition(transport.calls == 0)
    exercise(SessionExecutor(base: transport))
    precondition(transport.calls == 2)
    let first = DemoWorkspace.book(0)
    let second = DemoWorkspace.book(1)
    precondition(first.current.id != second.current.id)
    precondition(first.keys.allSatisfy {
      $0.truePrivateKey.isEmpty && $0.cloudID == nil && OverviewCache($0) == nil && makeProvider($0) == nil
    })
    let north = try DemoWorkspace.open(0)
    let coral = try DemoWorkspace.open(1)
    let again = try DemoWorkspace.open(0)
    precondition(north.demoScope != coral.demoScope && again.demoScope == north.demoScope)
    precondition(north.objects(AppModel.self).count == 8 && coral.objects(AppModel.self).count == 4)
    precondition(north.objects(AppModel.self).allSatisfy { $0.accountID == first.current.id })
    precondition(coral.objects(AppModel.self).allSatisfy { $0.accountID == second.current.id })
    let firstIDs = Set(north.objects(AppModel.self).map(\.appId))
    precondition(firstIDs.isDisjoint(with: coral.objects(AppModel.self).map(\.appId)))
    for (db, account) in [(north,first.current.id),(coral,second.current.id)] {
      let rows = db.objects(SaleModel.self)
      precondition(rows.allSatisfy { $0.connectKeyId == account })
      precondition(Set(rows.map(\.day)).count >= 180)
      precondition(rows.contains { $0.units < 0 } && rows.contains { !$0.parentSKU.isEmpty })
      let reports = ReportViewModel(realm: db, source: { fatalError("sample invoked live provider") })
      reports.reportRange = .day90
      reports.restoreSelectedPeriod(account: account)
      precondition(reports.comparable && reports.coverage.affected.isEmpty)
      precondition(reports.previous.count == 90 && reports.trend.count == 90)
      let days = Set(reports.selectedDays)
      let total = rows.filter { days.contains($0.day) }.reduce(0.0) { $0 + Double($1.units) * $1.developerProceeds }
      precondition(abs((reports.totalSaleModel?.revenue ?? 0) - total) < 0.001)
      await reports.prefetch()
      await reports.maintainRates(online: true)
    }
    print("Passed demo isolation, 90-day totals, prior periods and offline refresh checks")
  }
}
