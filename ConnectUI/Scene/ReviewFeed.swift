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
  @Published var filter = ReviewFilter()
  private(set) var restricted = false
  private(set) var throttled = false
  private var onDenied: (() -> Void)?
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

  private func clearRestrictedContent() {
    onDenied?()
    restricted = true
    entries = []
    cursor = nil
    loaded = false
    hasMore = false
    retryNext = false
    filter = ReviewFilter()
  }

  func load(next: Bool = false) async {
    guard !loading, !Task.isCancelled, !next || hasMore else { return }
    restricted = false
    throttled = false
    loading = true
    retryNext = next
    failure = nil
    defer { loading = false }
    do {
      let page = try await fetch(next ? cursor : nil)
      try Task.checkCancellation()
      let batch = try ReviewEntry.entries(in: page)
      var seen = next ? Set(entries.map(\.id)) : []
      let unique = batch.filter { seen.insert($0.id).inserted }
      entries = next ? entries + unique : unique
      hasMore = page.links.next != nil
      cursor = hasMore ? page : nil
      loaded = true
    } catch {
      guard !Task.isCancelled else { return }
      switch error {
      case APIProvider.Error.requestFailure(403, _, _):
        clearRestrictedContent()
        failure = "This API key cannot read customer reviews."
      case APIProvider.Error.requestFailure(401, _, _), URLError.userAuthenticationRequired:
        clearRestrictedContent()
        failure = "Check your App Store Connect API key."
      case APIProvider.Error.requestFailure(429, _, _):
        throttled = true
        failure = "Could not load reviews. Check your connection and retry."
      default:
        failure = "Could not load reviews. Check your connection and retry."
      }
    }
  }
}
