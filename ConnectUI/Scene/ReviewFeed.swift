import AppStoreConnect_Swift_SDK
import Foundation
import SwiftUI

struct ReviewEntry: Identifiable, Equatable, Codable {
  let id: String
  let rating: Int
  let title: String
  let body: String
  let author: String
  let territory: String
  let date: Date
  let reply: String?

  static func entries(in page: CustomerReviewsResponse) throws -> [ReviewEntry] {
    var replies: [String: String] = [:]
    for item in page.included ?? [] {
      guard case let .customerReviewResponseV1(response) = item,
            response.attributes?.state == .published else { continue }
      replies[response.id] = response.attributes?.responseBody
    }
    return try page.data.map { review in
      guard let values = review.attributes, let rating = values.rating, (1...5).contains(rating),
            let date = values.createdDate else { throw URLError(.cannotParseResponse) }
      return ReviewEntry(id: review.id, rating: rating, title: values.title ?? "",
                         body: values.body ?? "", author: values.reviewerNickname ?? "",
                         territory: values.territory?.rawValue ?? "", date: date,
                         reply: review.relationships?.response?.data.flatMap { replies[$0.id] })
    }
  }
}

struct ReviewFilter: Equatable {
  enum Order { case newest, oldest, highest, lowest }
  enum Replies { case all, published, unanswered }

  var search = ""
  var rating = 0
  var territory = ""
  var replies = Replies.all
  var days = 0
  var order = Order.newest

  // Search has its own clear button, so it does not count as a filter.
  var refined: Bool {
    var other = self
    other.search = ""
    return other != ReviewFilter()
  }

  func apply(to entries: [ReviewEntry], now: Date = Date()) -> [ReviewEntry] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    let since = Calendar.current.date(byAdding: .day, value: 1 - days, to: Calendar.current.startOfDay(for: now))
    return entries.filter { review in
      if rating != 0 && rating != review.rating { return false }
      if !territory.isEmpty && territory != review.territory { return false }
      if days > 0, let since, review.date < since { return false }
      if replies == .published && review.reply == nil { return false }
      if replies == .unanswered && review.reply != nil { return false }
      return query.isEmpty || [review.title, review.body, review.author, review.reply ?? ""]
        .contains { $0.localizedCaseInsensitiveContains(query) }
    }.sorted { a, b in
      if a.rating != b.rating {
        if order == .highest { return a.rating > b.rating }
        if order == .lowest { return a.rating < b.rating }
      }
      if a.date == b.date { return a.id < b.id }
      return order == .oldest ? a.date < b.date : a.date > b.date
    }
  }
}

// One feed per app and account. Keep review text in memory only.
@MainActor final class ReviewFeed: ObservableObject {
  typealias Fetch = (CustomerReviewsResponse?) async throws -> CustomerReviewsResponse
  @Published private(set) var entries: [ReviewEntry] = []
  @Published private(set) var loading = false
  @Published private(set) var failure: LocalizedStringKey?
  @Published private(set) var loaded = false
  @Published private(set) var hasMore = false
  private(set) var refreshed: Date?
  private var revision = UUID()
  private var blockedUntil: Date?
  var now: () -> Date = Date.init
  var onRefresh: (([ReviewEntry], Bool, Date) -> Void)?
  var retryTransientErrors = false
  private(set) var restricted = false
  @Published private(set) var throttled = false
  var onDenied: (() -> Void)?
  private var sampleID: String?
  convenience init(sample: String) {
    self.init { _ in throw CancellationError() }
    sampleID = sample
  }
  private let fetch: Fetch
  private var cursor: CustomerReviewsResponse?
  private(set) var retryNext = false

  init(fetch: @escaping Fetch) {
    self.fetch = fetch
  }

  convenience init(appID: String, api: APIProvider?, limit: Int = 50, onDenied: (() -> Void)? = nil) {
    let request = APIEndpoint.v1.apps.id(appID).customerReviews.get(
      parameters: .init(sort: [.minuscreatedDate], limit: limit, include: [.response]))
    self.init { previous in
      guard let api else { throw URLError(.userAuthenticationRequired) }
      if let previous {
        guard let page = try await api.request(request, pageAfter: previous) else {
          throw URLError(.badServerResponse)
        }
        return page
      }
      return try await api.request(request)
    }
    self.onDenied = onDenied
  }

  func reset() {
    revision = UUID()
    refreshed = nil
    blockedUntil = nil
    loading = false
    failure = nil
    restricted = false
    throttled = false
    entries = []
    cursor = nil
    loaded = false
    hasMore = false
    retryNext = false
  }

  private func clearRestrictedContent() {
    reset()
    onDenied?()
    restricted = true
  }

  func adopt(_ rows: [ReviewEntry], at date: Date, page: ReviewFeed? = nil) {
    guard !loading, refreshed.map({ $0 <= date }) ?? true else { return }
    reset()
    entries = rows
    refreshed = date
    cursor = page?.cursor
    hasMore = cursor != nil
    loaded = true
  }

  func loadIfNeeded() async {
    guard !loading, !Task.isCancelled else { return }
    if let refreshed {
      let age = now().timeIntervalSince(refreshed)
      if !(0..<86400).contains(age) { reset() }
      else if age < 300, failure == nil,
              !UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue) { return }
    }
    // The session owns the request. A tab switch must not cancel a load
    // that the next view is already observing.
    let token = revision
    await Task {
      guard token == revision else { return }
      await load(next: retryNext)
    }.value
  }

  private static func transient(_ error: Error) -> Bool {
    switch error {
    case APIProvider.Error.requestExecutorError(let underlying):
      return transient(underlying)
    case APIProvider.Error.requestFailure(let code, _, _):
      return [408, 500, 502, 503, 504].contains(code)
    case let url as URLError:
      return [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed].contains(url.code)
    default: return false
    }
  }

  func load(next: Bool = false) async {
    if let sampleID {
      let date = now()
      adopt(DemoWorkspace.reviews(sampleID), at: date)
      onRefresh?(entries, false, date)
      return
    }
    guard !loading, !Task.isCancelled, !next || hasMore else { return }
    if let blockedUntil, now() < blockedUntil { return }
    let token = revision
    blockedUntil = nil
    restricted = false
    throttled = false
    loading = true
    retryNext = next
    failure = nil
    defer { if token == revision { loading = false } }
    do {
      let previous = next ? cursor : nil
      let page: CustomerReviewsResponse
      do {
        page = try await fetch(previous)
      } catch {
        guard token == revision, retryTransientErrors, Self.transient(error) else { throw error }
        try await Task.sleep(nanoseconds: 600_000_000)
        guard token == revision else { return }
        page = try await fetch(previous)
      }
      guard token == revision else { return }
      try Task.checkCancellation()
      let batch = try ReviewEntry.entries(in: page)
      var seen = next ? Set(entries.map(\.id)) : []
      let unique = batch.filter { seen.insert($0.id).inserted }
      entries = next ? entries + unique : unique
      hasMore = page.links.next != nil
      cursor = hasMore ? page : nil
      loaded = true
      retryNext = false
      if !next {
        let date = now()
        refreshed = date
        onRefresh?(entries, hasMore, date)
      }
    } catch {
      guard token == revision, !Task.isCancelled else { return }
      switch error {
      case APIProvider.Error.requestFailure(403, _, _):
        clearRestrictedContent()
        failure = "This API key cannot read customer reviews."
      case APIProvider.Error.requestFailure(401, _, _), URLError.userAuthenticationRequired:
        clearRestrictedContent()
        failure = "Check your App Store Connect API key."
      case APIProvider.Error.requestFailure(429, _, _):
        throttled = true
        blockedUntil = now().addingTimeInterval(60)
        failure = "Too many requests. Try again in a minute."
        if retryTransientErrors {
          Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard let self, self.revision == token, self.blockedUntil.map({ self.now() >= $0 }) == true else { return }
            self.throttled = false
            self.failure = "Could not load reviews. Check your connection and retry."
          }
        }
      default:
        failure = "Could not load reviews. Check your connection and retry."
      }
    }
  }
}
