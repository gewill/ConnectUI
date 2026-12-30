import SwiftUI

struct InboxItem: Identifiable {
  let appID: String
  let name: String
  let review: ReviewEntry
  var id: String { appID + "/" + review.id }
}

// Review bodies stay in this account's workspace and never enter Realm.
@MainActor final class ReviewInbox: ObservableObject {
  @Published private(set) var items: [InboxItem] = []
  @Published private(set) var loading = false
  @Published private(set) var failure: LocalizedStringKey?
  private var loadedIDs: [String]?
  private var generation = UUID()

  func load(_ apps: [(String, String)], force: Bool = false) async {
    let ids = apps.map { $0.0 }
    guard force || ids != loadedIDs else { return }
    let token = UUID()
    generation = token
    loadedIDs = nil
    loading = true
    failure = nil
    items = []
    defer { if token == generation { loading = false } }
    let api = provider
    guard api != nil else { failure = "Check your App Store Connect API key."; return }
    for (id, name) in apps {
      guard token == generation, !Task.isCancelled else { return }
      let feed = ReviewFeed(appID: id, api: api, limit: 10)
      await feed.load()
      guard token == generation, !Task.isCancelled else { return }
      if let error = feed.failure {
        failure = error
        if feed.restricted { items = []; return }
        continue
      }
      items += feed.entries.map { InboxItem(appID: id, name: name, review: $0) }
      items.sort { $0.review.date > $1.review.date }
    }
    loadedIDs = ids
  }
}

struct InboxView: View {
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject var inbox: ReviewInbox
  @State private var appID = ""
  @State private var filter = ReviewFilter()
  @State private var detail: InboxItem?
  @EnvironmentObject private var path: PathManager

  private var matches: [InboxItem] {
    let candidates = inbox.items.filter { appID.isEmpty || $0.appID == appID }
    let ids = Set(filter.apply(to: candidates.map(\.review)).map(\.id))
    return candidates.filter { ids.contains($0.review.id) }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        #if os(macOS)
        Text("Customer Reviews").font(.title.bold())
        #endif
        HStack {
          Picker("Apps", selection: $appID) {
            Text("All apps").tag("")
            ForEach(catalog.appModels, id: \.appId) { app in
              Text(verbatim: app.name).tag(app.appId)
            }
          }.labelsHidden().pickerStyle(.menu)
          Spacer()
          Button { Task { await inbox.load(catalog.inboxApps, force: true) } } label: {
            Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
          }.disabled(inbox.loading)
        }
        TextField("Search loaded reviews", text: $filter.search).textFieldStyle(.roundedBorder)
        Picker("Reply status", selection: $filter.replies) {
          Text("All").tag(ReviewFilter.Replies.all)
          Text("Replied").tag(ReviewFilter.Replies.published)
          Text("Unreplied").tag(ReviewFilter.Replies.unanswered)
        }.pickerStyle(.segmented).labelsHidden()
        Text("Up to 10 latest reviews per app. Open an app for full history.")
          .font(.caption).foregroundStyle(.secondary)
        if inbox.loading { ProgressView() }
        if let error = inbox.failure {
          RetryNotice(message: error) { Task { await inbox.load(catalog.inboxApps, force: true) } }
        }
        let matches = self.matches
        if matches.isEmpty && !inbox.loading && inbox.failure == nil {
          Text("No matching reviews").foregroundStyle(.secondary)
        }
        ForEach(matches) { item in
          Button { detail = item } label: {
            InboxRow(item: item, image: catalog.appIcons[item.appID]).proCard()
          }.buttonStyle(.plain)
        }
      }.padding(16).frame(maxWidth: 820).frame(maxWidth: .infinity)
    }
    .sheet(item: $detail) { item in
      VStack {
        HStack {
          Text(verbatim: item.name).font(.headline)
          Spacer()
          Button("Done") { detail = nil }
        }
        ScrollView { ReviewCard(review: item.review).padding(.vertical) }
        Button("App details") {
          detail = nil
          path.path.append(PathManager.Target.app(item.appID))
        }.buttonStyle(.borderedProminent)
      }.padding(22)
      #if os(macOS)
      .frame(width: 460, height: 420)
      #endif
    }
  }
}

extension AppsListViewModel {
  var inboxApps: [(String, String)] { appModels.map { ($0.appId, $0.name) } }
}

struct InboxRow: View {
  let item: InboxItem
  let image: PlatformImage?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        AppArtwork(name: item.name, image: image, size: 28)
        Text(verbatim: item.name).font(.subheadline.bold())
        Spacer()
        Text(item.review.date, style: .date).font(.caption).foregroundStyle(.secondary)
      }
      HStack {
        Text(verbatim: String(repeating: "★", count: item.review.rating)).foregroundStyle(.orange)
        Spacer()
        Text(item.review.reply == nil ? "Unreplied" : "Replied")
          .font(.caption).foregroundStyle(item.review.reply == nil ? Color.orange : Color.secondary)
      }
      Text(verbatim: item.review.title).font(.headline)
      Text(verbatim: item.review.body).lineLimit(2).foregroundStyle(.secondary)
    }.contentShape(Rectangle())
  }
}
