import SwiftUI

struct InboxItem: Identifiable {
  let appID: String
  let name: String
  let review: ReviewEntry
  var id: String { appID + "/" + review.id }
}

// The full per-app feed stays in memory. Restore only fresh, authenticated inbox snapshots.
@MainActor final class ReviewInbox: ObservableObject {
  private struct Snapshot: Codable {
    let entries: [ReviewEntry]
    let refreshed: Date
  }

  @Published private(set) var items: [InboxItem] = []
  @Published private(set) var loading = false
  @Published private(set) var failure: LocalizedStringKey?
  private var cache: [String: Snapshot] = [:]
  private var activeIDs: Set<String> = []
  private var generation = UUID()
  private let makeFeed: @MainActor (String) -> ReviewFeed
  private let now: () -> Date

  private let disk: OverviewCache?
  private var restored = false

  init(disk: OverviewCache? = nil, now: @escaping () -> Date = Date.init, makeFeed: @escaping @MainActor (String) -> ReviewFeed) {
    self.disk = disk
    self.now = now
    self.makeFeed = makeFeed
  }

  func invalidate() {
    generation = UUID()
    restored = true
    disk?.remove(.inbox)
    cache.removeAll()
    items = []
    loading = false
  }

  func load(_ apps: [(String, String)], force: Bool = false) async {
    guard !Task.isCancelled else { return }
    let ids = Set(apps.map { $0.0 })
    guard !loading || ids != activeIDs else { return }
    activeIDs = ids
    let token = UUID()
    generation = token
    let bypass = force || UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue)
    if !restored, !apps.isEmpty, !bypass, let disk {
      loading = true
      let stored = await disk.read(.inbox, as: [String: Snapshot].self) ?? [:]
      guard generation == token else { return }
      loading = false
      guard !Task.isCancelled else { return }
      let instant = now()
      cache = stored.filter { (0..<600).contains(instant.timeIntervalSince($0.value.refreshed)) }
      if cache.count != stored.count { disk.remove(.inbox) }
    }
    if !apps.isEmpty { restored = true }
    let removed = !Set(cache.keys).isSubset(of: ids)
    cache = cache.filter { ids.contains($0.key) }
    if removed || bypass { disk?.remove(.inbox) }
    if bypass {
      cache = cache.mapValues { Snapshot(entries: $0.entries, refreshed: .distantPast) }
    }
    let instant = now()
    let pending = apps.filter { id, _ in
      guard let snapshot = cache[id] else { return true }
      return !(0..<600).contains(instant.timeIntervalSince(snapshot.refreshed))
    }
    publish(apps)
    failure = nil
    loading = !pending.isEmpty
    guard loading else {
      if removed && !cache.isEmpty { await disk?.write(cache, to: .inbox) }
      return
    }
    defer { if token == generation { loading = false } }

    let factory = makeFeed
    await withTaskGroup(of: (String, ReviewFeed).self) { group in
      var queue = pending.makeIterator()
      func enqueue(_ id: String) {
        group.addTask { @MainActor in
          let feed = factory(id)
          await feed.load()
          return (id, feed)
        }
      }
      for _ in 0..<min(8, pending.count) {
        if let (id, _) = queue.next() { enqueue(id) }
      }
      var changed = 0
      var throttled = false
      while let (id, feed) = await group.next() {
        guard token == generation, !Task.isCancelled else { group.cancelAll(); return }
        if let error = feed.failure {
          failure = error
          if feed.restricted {
            invalidate()
            group.cancelAll()
            return
          }
          throttled = throttled || feed.throttled
          // Keep the last good result visible but retry it on the next load.
          if let old = cache[id] { cache[id] = Snapshot(entries: old.entries, refreshed: .distantPast) }
        } else if feed.loaded {
          cache[id] = Snapshot(entries: feed.entries, refreshed: now())
          changed += 1
          if changed >= 4 || (items.isEmpty && !feed.entries.isEmpty) {
            publish(apps)
            changed = 0
          }
        }
        if !throttled, let (next, _) = queue.next() { enqueue(next) }
      }
      if token == generation && changed > 0 { publish(apps) }
    }
    guard generation == token, !Task.isCancelled else { return }
    let completed = now()
    let fresh = cache.filter { (0..<600).contains(completed.timeIntervalSince($0.value.refreshed)) }
    await disk?.write(fresh, to: .inbox)
  }

  private func publish(_ apps: [(String, String)]) {
    var result: [InboxItem] = []
    for (id, name) in apps {
      guard let snapshot = cache[id] else { continue }
      for entry in snapshot.entries {
        result.append(InboxItem(appID: id, name: name, review: entry))
      }
    }
    items = result.sorted { lhs, rhs in
      if lhs.review.date == rhs.review.date { return lhs.id < rhs.id }
      return lhs.review.date > rhs.review.date
    }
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
        Text("Up to 200 latest reviews per app. Open an app for full history.")
          .font(.caption).foregroundStyle(.secondary)
        if inbox.loading { ProgressView() }
        if let error = inbox.failure {
          RetryNotice(message: error) { Task { await inbox.load(catalog.inboxApps) } }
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
    .onChange(of: inbox.items.isEmpty) { if $0 { detail = nil } }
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
