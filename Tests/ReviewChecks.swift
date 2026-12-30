// Offline checks for the read-only review feed. No ASC account or network required.
@testable import ConnectUI
import AppStoreConnect_Swift_SDK
import Foundation

@main @MainActor
struct ReviewChecks {
  static func main() async throws {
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
    precondition(peak == 4 && calls.count == 9 && inbox.items.count == 2)
    await inbox.load(apps)
    precondition(calls.count == 9)
    instant.addTimeInterval(601)
    failure = 500
    await inbox.load(apps)
    precondition(calls.count == 18 && inbox.items.count == 2 && inbox.failure != nil)
    failure = nil
    await inbox.load(apps)
    precondition(calls.count == 19 && calls.last == "0" && inbox.failure == nil)
    failure = 403
    await inbox.load(apps, force: true)
    precondition(inbox.items.isEmpty && inbox.failure != nil && !inbox.loading)
    calls = []
    failure = 429
    await inbox.load(apps)
    precondition(calls.count == 4 && inbox.failure != nil)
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
