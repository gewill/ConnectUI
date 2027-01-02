// Offline checks for the read-only review feed. No ASC account or network required.
@testable import ConnectUI
import AppStoreConnect_Swift_SDK
import Foundation

@main @MainActor
struct ReviewChecks {
  static func checkColdStart() async {
    let apps = (0..<30).map { (String($0), "Demo") }
    var calls: [String] = []
    let now = Date()
    let inbox = ReviewInbox { id in
      ReviewFeed { _ in
        calls.append(id)
        try await Task.sleep(nanoseconds: id == "29" ? 1_000_000 : 8_000_000)
        let entry = CustomerReview(type: .customerReviews, id: id, attributes: .init(
          rating: 4, createdDate: id == "4" ? now : now.addingTimeInterval(-100)))
        return CustomerReviewsResponse(data: ["29", "4"].contains(id) ? [entry] : [], links: .init(this: id))
      }
    }
    var publications: [[String]] = []
    let observation = inbox.$items.sink { publications.append($0.map(\.appID)) }
    await inbox.load(apps, activity: Dictionary(uniqueKeysWithValues: apps.map { ($0.0, Int($0.0)!) }))
    observation.cancel()
    precondition(Set(calls.prefix(8)) == Set(["0","1","2","3","26","27","28","29"]))
    precondition(calls.count == 30 && Set(calls).count == 30)
    precondition(publications.contains(["29"]) && publications.last == ["4","29"])
    print("Cold priority, ordinary discovery slots and first-ever review promotion passed")
  }

  static func checkDiscovery() async throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    var instant = start
    let apps = [("recent", "A"), ("quiet", "B"), ("empty", "C")]
    var calls: [String] = []
    var newReviews = false
    var pause = false
    func makeInbox() -> ReviewInbox {
      ReviewInbox(now: { instant }) { id in
        ReviewFeed { _ in
          calls.append(id)
          if pause { try await Task.sleep(nanoseconds: 20_000_000) }
          var entries: [CustomerReview] = []
          if id != "empty" {
            let age: TimeInterval = id == "recent" ? 90 * 86400 : 91 * 86400
            entries.append(.init(type: .customerReviews, id: id, attributes: .init(
              rating: 4, createdDate: start.addingTimeInterval(-age))))
          }
          if newReviews {
            entries.insert(.init(type: .customerReviews, id: id + "-new", attributes: .init(
              rating: 5, createdDate: start.addingTimeInterval(60))), at: 0)
          }
          return CustomerReviewsResponse(data: entries, links: .init(this: id))
        }
      }
    }
    let overview = makeInbox()
    let page = makeInbox()
    let manual = makeInbox()
    for box in [overview, page, manual] { await box.load(apps) }
    newReviews = true
    instant = start.addingTimeInterval(60)
    calls = []
    await manual.load(apps, force: true)
    precondition(calls.count == 3 && manual.items.count == 5)
    calls = []
    instant = start.addingTimeInterval(599)
    await overview.load(apps)
    precondition(calls.isEmpty && overview.items.count == 2)
    var updates = 0
    let observer = overview.$items.dropFirst().sink { _ in updates += 1 }
    await overview.load(apps)
    precondition(updates == 0)
    var renamed = apps
    renamed[0].1 = "Renamed"
    await overview.load(renamed)
    precondition(overview.items.first { $0.appID == "recent" }?.name == "Renamed" && calls.isEmpty)
    observer.cancel()
    instant = start.addingTimeInterval(600)
    await overview.load(apps)
    precondition(calls == ["recent"] && overview.items.count == 3)
    precondition(overview.updateRange() == start...instant && overview.updateRange(for: "empty") == start...start)
    calls = []
    pause = true
    let partial = Task { await page.load(apps) }
    for _ in 0..<100 where calls.isEmpty { try await Task.sleep(nanoseconds: 100_000) }
    precondition(!calls.isEmpty)
    await page.load(apps, reviewing: true)
    await partial.value
    pause = false
    precondition(calls.count == 3 && page.items.count == 5 && page.updateRange() == instant...instant)
    calls = []
    instant = start.addingTimeInterval(1200)
    await overview.load(apps)
    precondition(Set(calls) == ["recent", "quiet"] && overview.items.count == 4)
    calls = []
    instant = start.addingTimeInterval(1800)
    await overview.load(apps)
    precondition(calls.count == 3 && overview.items.count == 5)
    calls = []
    instant = start.addingTimeInterval(2400)
    await overview.load(apps)
    precondition(calls.count == 3)
    overview.invalidate()
    precondition(overview.updateRange() == nil)
    print("Discovery at 10/20/30 min, immediate manual refresh, concurrent page entry and promotion passed")
  }

  static func main() async throws {
    let alertInbox = ReviewInbox { _ in fatalError("No network during alert merge") }
    let timestamp = Date()
    let history = (0...120).map { n in
      ReviewEntry(id: String(n), rating: 4, title: "", body: "", author: "", territory: "",
                  date: timestamp.addingTimeInterval(Double(n)), reply: nil)
    }
    let names = [("demo", "Demo")]
    await alertInbox.mergeAlerts(Array(history.prefix(120)), hasMore: false, id: "demo", apps: names)
    await alertInbox.mergeAlerts(Array(history.suffix(50)), hasMore: true, id: "demo", apps: names)
    precondition(alertInbox.items.count == 121 && Set(alertInbox.items.map(\.id)).count == 121)
    await alertInbox.mergeAlerts(Array(history.suffix(50)), hasMore: false, id: "demo", apps: names)
    precondition(alertInbox.items.count == 50)
    UserDefaults.standard.setVolatileDomain([UserDefaultsKeys.requestDataIgnoreCaches.rawValue: false],
                                            forName: UserDefaults.argumentDomain)
    await checkColdStart()
    try await checkDiscovery()
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = CustomerReview(type: .customerReviews, id: "first", attributes: .init(
      rating: 5, title: "Searchable", body: "Body", reviewerNickname: "Example",
      createdDate: now, territory: .usa
    ), relationships: .init(response: .init(data: .init(type: .customerReviewResponses, id: "published"))))
    let second = CustomerReview(type: .customerReviews, id: "second", attributes: .init(
      rating: 1, title: "Older", createdDate: now.addingTimeInterval(-10 * 86400), territory: .chn
    ), relationships: .init(response: .init(data: .init(type: .customerReviewResponses, id: "pending"))))
    let replies: [CustomerReviewsResponse.IncludedItem] = [
      .customerReviewResponseV1(.init(type: .customerReviewResponses, id: "pending",
                                    attributes: .init(responseBody: "Not public", state: .pendingPublish))),
      .customerReviewResponseV1(.init(type: .customerReviewResponses, id: "published",
                                    attributes: .init(responseBody: "Thank you", state: .published)))
    ]
    var offline = false
    let feed = ReviewFeed { previous in
      if offline { throw URLError(.notConnectedToInternet) }
      return CustomerReviewsResponse(data: previous == nil ? [first] : [first, second], included: replies,
                                     links: .init(this: "page", next: previous == nil ? "next" : nil))
    }
    await feed.load()
    precondition(feed.hasMore && feed.entries.first?.reply == "Thank you")
    offline = true
    await feed.load(next: true)
    precondition(feed.failure != nil && !feed.loading && feed.entries.count == 1 && feed.retryNext)
    offline = false
    await feed.load(next: feed.retryNext)
    precondition(feed.entries.count == 2 && feed.entries.last?.reply == nil && !feed.hasMore)
    precondition(feed.failure == nil)
    let rows = feed.entries
    precondition(ReviewFilter(search: "THANK").apply(to: rows).map(\.id) == ["first"])
    precondition(ReviewFilter(search: "not public").apply(to: rows).isEmpty)
    precondition(ReviewFilter(rating: 1, territory: "CHN", replies: .unanswered).apply(to: rows).map(\.id) == ["second"])
    precondition(ReviewFilter(replies: .published).apply(to: rows).count == 1)
    precondition(ReviewFilter(days: 7).apply(to: rows, now: now).map(\.id) == ["first"])
    precondition(ReviewFilter(order: .oldest).apply(to: rows).first?.id == "second")
    precondition(ReviewFilter(order: .highest).apply(to: rows).first?.id == "first")
    precondition(ReviewFilter(order: .lowest).apply(to: rows).first?.id == "second")
    offline = true
    await feed.load()
    precondition(feed.failure != nil && !feed.retryNext && feed.entries == rows)
    let empty = ReviewFeed { _ in CustomerReviewsResponse(data: [], links: .init(this: "empty")) }
    await empty.load()
    precondition(empty.loaded && empty.entries.isEmpty && empty.failure == nil)
    let denied = ReviewFeed { previous in
      if previous != nil { throw APIProvider.Error.requestFailure(403, nil, nil) }
      return CustomerReviewsResponse(data: [first], links: .init(this: "first", next: "next"))
    }
    await denied.load()
    precondition(denied.entries.count == 1)
    await denied.load(next: true)
    precondition(!denied.hasMore && !denied.retryNext)
    precondition(!denied.loaded && denied.failure != nil && denied.entries.isEmpty && !denied.loading)
    var clock = now
    var attempts = 0
    var fault: Error?
    var delay = false
    let detailInbox = ReviewInbox(now: { clock }) { _ in
      ReviewFeed { _ in
        attempts += 1
        if delay { try await Task.sleep(nanoseconds: 40_000_000) }
        if let error = fault {
          fault = nil
          throw error
        }
        return CustomerReviewsResponse(data: [first], included: replies, links: .init(this: "detail"))
      }
    }
    await detailInbox.load([("a", "A")])
    let detail = detailInbox.detail(for: "a")
    await detail.loadIfNeeded()
    precondition(attempts == 1 && detail.entries == [rows[0]])
    clock.addTimeInterval(299)
    let reopened = detailInbox.detail(for: "a")
    await reopened.loadIfNeeded()
    precondition(reopened === detail && attempts == 1)
    clock.addTimeInterval(1)
    fault = APIProvider.Error.requestExecutorError(URLError(.timedOut))
    await reopened.loadIfNeeded()
    precondition(attempts == 3 && detail.failure == nil && detail.entries == [rows[0]])
    fault = URLError(.notConnectedToInternet)
    await detail.load()
    precondition(attempts == 4 && detail.failure != nil && detail.entries == [rows[0]])
    await detail.loadIfNeeded()
    precondition(attempts == 5 && detail.failure == nil)
    clock.addTimeInterval(-1)
    await detail.loadIfNeeded()
    precondition(attempts == 6)
    fault = APIProvider.Error.requestFailure(429, nil, nil)
    await detail.load()
    await detail.loadIfNeeded()
    precondition(attempts == 7 && detail.throttled && detail.loaded)
    clock.addTimeInterval(61)
    await detail.loadIfNeeded()
    precondition(attempts == 8 && !detail.throttled)
    let other = detailInbox.detail(for: "b")
    precondition(!other.loaded && other !== detail)
    await other.loadIfNeeded()
    fault = APIProvider.Error.requestFailure(403, nil, nil)
    await detail.load()
    precondition(attempts == 10 && detail.restricted && !other.loaded && detailInbox.items.isEmpty)
    delay = true
    let inFlight = Task { await detail.loadIfNeeded() }
    while !detail.loading { await Task.yield() }
    await reopened.loadIfNeeded()
    detailInbox.invalidate()
    await inFlight.value
    precondition(attempts == 11 && !detail.loaded && detail.entries.isEmpty && !detail.loading)
    delay = false
    await detail.loadIfNeeded()
    clock.addTimeInterval(86400)
    fault = URLError(.notConnectedToInternet)
    await detail.loadIfNeeded()
    precondition(!detail.loaded && detail.entries.isEmpty)
    // Never mistake a partial inbox snapshot for a complete detail page.
    var pages = 0
    let pagedInbox = ReviewInbox(now: { clock }) { _ in
      ReviewFeed { cursor in
        pages += 1
        return CustomerReviewsResponse(data: cursor == nil ? [first] : [second], included: replies,
          links: .init(this: "page", next: cursor == nil ? "next" : nil))
      }
    }
    await pagedInbox.load([("p", "Paged")])
    let paged = pagedInbox.detail(for: "p")
    precondition(!paged.loaded)
    await paged.loadIfNeeded()
    await paged.load(next: true)
    await paged.loadIfNeeded()
    precondition(pages == 3 && paged.entries == rows && !paged.retryNext)
    await pagedInbox.load([("p", "Paged")], force: true)
    precondition(pages == 4 && paged.hasMore && paged.entries.count == 1)
    await paged.load(next: true)
    precondition(pages == 5 && paged.entries == rows)
    let bypassKey = UserDefaultsKeys.requestDataIgnoreCaches.rawValue
    UserDefaults.standard.setVolatileDomain([bypassKey: true], forName: UserDefaults.argumentDomain)
    await paged.loadIfNeeded()
    precondition(pages == 6 && paged.hasMore)
    UserDefaults.standard.setVolatileDomain([bypassKey: false], forName: UserDefaults.argumentDomain)

    // A slow inbox request must not roll back a newer foreground result.
    var racingRequests = 0
    var suspended: CheckedContinuation<Void, Never>?
    var starts = 0
    let switching = ReviewInbox(now: { clock }) { _ in
      ReviewFeed { _ in
        starts += 1
        if starts == 1 { await withCheckedContinuation { suspended = $0 } }
        try Task.checkCancellation()
        return CustomerReviewsResponse(data: [first], links: .init(this: "switch"))
      }
    }
    let departing = Task { await switching.load([("a", "A")]) }
    while suspended == nil { await Task.yield() }
    let arriving = Task { await switching.load([("a", "A")]) }
    await Task.yield()
    departing.cancel()
    suspended?.resume()
    await departing.value
    await arriving.value
    precondition(starts == 2 && switching.items.count == 1 && !switching.loading)
    print("Cancelled inbox handoff on account navigation passed")
    let concurrentInbox = ReviewInbox(now: { clock }) { _ in
      ReviewFeed { _ in
        racingRequests += 1
        let slow = racingRequests == 1
        if slow { try await Task.sleep(nanoseconds: 80_000_000) }
        return CustomerReviewsResponse(data: [slow ? first : second], links: .init(this: "race"))
      }
    }
    let background = Task { await concurrentInbox.load([("a", "A")]) }
    while racingRequests == 0 { await Task.yield() }
    let foreground = concurrentInbox.detail(for: "a")
    await foreground.loadIfNeeded()
    await background.value
    precondition(foreground.entries.first?.id == second.id && concurrentInbox.items.first?.review.id == second.id)
    print("Partial snapshots, cursor transfer, cache bypass and late inbox responses passed")
    print("Detail reuse, TTL, retry, offline fallback, rollback, 429, 403 and in-flight invalidation passed")
    var instant = now
    var calls: [String] = []
    var running = 0
    var peak = 0
    var failure: Int?
    let apps = (0..<9).map { (String($0), "Demo") }
    let inbox = ReviewInbox(now: { instant }) { id in
      ReviewFeed { _ in
        calls.append(id)
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        try await Task.sleep(nanoseconds: 5_000_000)
        if let failure, id == "0" || failure == 429 { throw APIProvider.Error.requestFailure(failure, nil, nil) }
        return CustomerReviewsResponse(data: id == "0" ? [first, second] : [], links: .init(this: id))
      }
    }
    async let one: Void = inbox.load(apps)
    async let two: Void = inbox.load(apps)
    _ = await (one, two)
    precondition(peak == 8 && calls.count == 9 && inbox.items.count == 2)
    await inbox.load(apps)
    precondition(calls.count == 9)
    instant.addTimeInterval(601)
    failure = 500
    await inbox.load(apps)
    precondition(calls.count == 10 && calls.last == "0" && inbox.items.count == 2 && inbox.failure != nil)
    failure = nil
    await inbox.load(apps)
    precondition(calls.count == 11 && calls.last == "0" && inbox.failure == nil)
    failure = 403
    await inbox.load(apps, force: true)
    precondition(inbox.items.isEmpty && inbox.failure != nil && !inbox.loading)
    calls = []
    failure = 429
    await inbox.load(apps)
    precondition(calls.count == 8 && inbox.failure != nil)
    failure = nil
    await inbox.load(apps)
    precondition(inbox.items.count == 2)
    await inbox.load(Array(apps.dropFirst()))
    precondition(inbox.items.isEmpty)
    let session = Store.shared.reviewInbox()
    precondition(session === Store.shared.reviewInbox())
    Store.shared.updateAPIProvider()
    precondition(session !== Store.shared.reviewInbox())
    print("Inbox concurrency, deduplication, expiry, retry, 403 purge, 429 backoff and session isolation passed")
    print("Review paging, duplicate IDs, published replies, filters, sorting, offline retry, empty and 403 checks passed")
  }
}
