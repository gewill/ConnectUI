import SwiftUI

struct CustomerReviewsView: View {
  @Environment(\.locale) private var locale
  @ObservedObject var feed: ReviewFeed
  @Binding var filter: ReviewFilter
  let searchFocus: FocusState<Bool>.Binding
  let compactSearch: Bool

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        controls
        if let failure = feed.failure {
          RetryNotice(message: failure) { Task { await feed.load(next: feed.retryNext) } }
            .disabled(feed.loading || feed.throttled)
          if let timestamp = feed.refreshed, !feed.retryNext {
            Text("Refresh failed. Showing cached data from \(timestamp.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))).")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        if !feed.entries.isEmpty {
          ReviewResults(entries: filter.apply(to: feed.entries), loaded: feed.entries.count)
          if feed.hasMore && !feed.loading && feed.failure == nil {
            Button { Task { await feed.load(next: true) } } label: {
              Text("Load more reviews").frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
            }
          }
        } else if feed.loaded && feed.failure == nil && !feed.loading {
          Label("No customer reviews yet.", systemImage: "text.bubble")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 40)
        }
        if feed.loading && feed.retryNext {
          ProgressView().frame(maxWidth: .infinity)
        }
      }
      .frame(maxWidth: 720)
      .padding([.horizontal, .bottom])
      .padding(.top, compactSearch ? 4 : 16)
      .frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .task { await feed.loadIfNeeded() }
    .refreshable { await feed.load() }
  }

  private var territories: [String] {
    var values = Set(feed.entries.map(\.territory))
    values.insert(filter.territory)
    values.remove("")
    return values.sorted()
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: compactSearch ? 4 : 10) {
      HStack(spacing: 2) {
        WorkspaceSearch(title: "Search loaded reviews", text: $filter.search, focus: searchFocus)
        Menu {
          Picker("Sort by", selection: $filter.order) {
            Text("Newest first").tag(ReviewFilter.Order.newest)
            Text("Oldest first").tag(ReviewFilter.Order.oldest)
            Text("Highest rating").tag(ReviewFilter.Order.highest)
            Text("Lowest rating").tag(ReviewFilter.Order.lowest)
          }
          Picker("Rating", selection: $filter.rating) {
            Text("All ratings").tag(0)
            ForEach((1...5).reversed(), id: \.self) { stars in
              Text(verbatim: String(repeating: "★", count: stars)).tag(stars)
            }
          }
          Picker("Territory", selection: $filter.territory) {
            Text("All territories").tag("")
            ForEach(territories, id: \.self) {
              Text(verbatim: $0).tag($0)
            }
          }
          Picker("Date range", selection: $filter.days) {
            Text("All time").tag(0)
            Text("Last 7 days").tag(7)
            Text("Last 30 days").tag(30)
            Text("Last 90 days").tag(90)
          }
          Divider()
          Button("Reset filters") { filter = ReviewFilter() }
        } label: {
          Label("Filter and sort", systemImage: "line.3.horizontal.decrease.circle")
            .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .fixedSize()
        WorkspaceRefresh(loading: feed.loading && !feed.retryNext) { Task { await feed.load() } }
          .disabled(feed.loading || feed.throttled)
      }
      if !compactSearch { ReplyPicker(selection: $filter.replies) }
      if !compactSearch && filter != ReviewFilter() {
        Button { filter = ReviewFilter() } label: {
          Text("Reset filters").font(.callout).frame(minHeight: 44).contentShape(Rectangle())
        }
      }
    }
  }
}

struct ReviewResults: View {
  let entries: [ReviewEntry]
  let loaded: Int

  var body: some View {
    let counts = Dictionary(grouping: entries, by: \.rating).mapValues(\.count)
    VStack(alignment: .leading, spacing: 12) {
      Text("Matching reviews: \(entries.count) of \(loaded) loaded")
        .font(.headline)
      if entries.isEmpty {
        Text("No matching reviews.").foregroundStyle(.secondary)
      } else {
        HStack(spacing: 20) {
          VStack(spacing: 4) {
            let average = Double(entries.reduce(0) { $0 + $1.rating }) / Double(entries.count)
            Text(average, format: .number.precision(.fractionLength(1)))
              .font(.largeTitle.bold()).monospacedDigit()
            Image(systemName: "star.fill").foregroundStyle(.orange)
          }
          VStack(spacing: 3) {
            ForEach((1...5).reversed(), id: \.self) { stars in
              let count = counts[stars, default: 0]
              HStack {
                Text(verbatim: "\(stars)★")
                GeometryReader { proxy in
                  Capsule().fill(.secondary.opacity(0.16))
                    .overlay(alignment: .leading) {
                      Capsule().fill(.orange)
                        .frame(width: proxy.size.width * CGFloat(count) / CGFloat(entries.count))
                    }
                }
                .frame(height: 6)
                Text(count, format: .number).monospacedDigit()
              }
              .font(.caption)
            }
          }
        }
        Text("Ratings reflect matching written reviews only.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding()
    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
    ForEach(entries) { review in
      ReviewCard(review: review)
      Divider()
    }
  }
}

struct ReviewCard: View {
  @Environment(\.workspaceTint) private var workspaceTint
  let review: ReviewEntry

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(verbatim: String(repeating: "★", count: review.rating))
          .foregroundStyle(.orange)
        Spacer()
        Text(review.date, style: .date).foregroundStyle(.secondary)
      }
      if !review.title.isEmpty { Text(verbatim: review.title).font(.headline) }
      Text(verbatim: review.body)
      Text(verbatim: [review.author, review.territory].filter { !$0.isEmpty }.joined(separator: " · "))
        .font(.caption).foregroundStyle(.secondary)
      if let reply = review.reply {
        VStack(alignment: .leading, spacing: 6) {
          Label("Developer response", systemImage: "arrowshape.turn.up.left")
            .font(.subheadline.weight(.semibold))
          Text(verbatim: reply)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(workspaceTint.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
      }
    }
    .textSelection(.enabled)
  }
}

struct ReplyPicker: View {
  @Binding var selection: ReviewFilter.Replies
  var body: some View {
    WorkspacePicker("Reply status", selection: $selection) {
      Text("All").tag(ReviewFilter.Replies.all)
      Text("Replied").tag(ReviewFilter.Replies.published)
      Text("Unreplied").tag(ReviewFilter.Replies.unanswered)
    }
  }
}
