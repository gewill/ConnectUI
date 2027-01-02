import SwiftUI

struct InboxItem: Identifiable {
  let appID: String
  let name: String
  let review: ReviewEntry
  var id: String { appID + "/" + review.id }
}

// The full per-app feed stays in memory. Use authenticated snapshots for up to a day while refreshing.
@MainActor final class ReviewInbox: ObservableObject {
  private struct Snapshot: Codable {
    let entries: [ReviewEntry]
    let refreshed: Date
    var retry: Bool?
    var complete: Bool?

    // Classify at the last successful check so crossing the 90-day boundary
    // cannot postpone an already-due request.
    var overviewInterval: TimeInterval {
      guard let newest = entries.lazy.map(\.date).max() else { return 30 * 60 }
      return refreshed.timeIntervalSince(newest) <= 90 * 86400 ? 10 * 60 : 20 * 60
    }

    func needsRefresh(at date: Date, reviewing: Bool) -> Bool {
      let interval = reviewing ? 10 * 60 : overviewInterval
      return retry == true || !(0..<interval).contains(date.timeIntervalSince(refreshed))
    }

    func canDisplay(at date: Date) -> Bool {
      (0..<86400).contains(date.timeIntervalSince(refreshed))
    }
  }

  @Published private(set) var items: [InboxItem] = []
  @Published private(set) var showingCachedReviews = false
  @Published private(set) var loading = false
  @Published private(set) var failure: LocalizedStringKey?
  private var cache: [String: Snapshot] = [:]
  private var details: [String: ReviewFeed] = [:]
  private var publishedApps: [(String, String)] = []
  private var activeIDs: Set<String> = []
  private var lastLoadCancelled = false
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

  // Each inbox belongs to one credential session. Only complete snapshots
  // can seed a detail page: the inbox does not persist pagination cursors.
  func detail(for id: String) -> ReviewFeed {
    if let feed = details[id] { return feed }
    let feed = makeFeed(id)
    feed.now = now
    feed.retryTransientErrors = true
    feed.onDenied = { [weak self] in self?.invalidate() }
    feed.onRefresh = { [weak self] entries, more, date in
      guard let self else { return }
      self.cache[id] = Snapshot(entries: entries, refreshed: date, complete: !more)
      if self.publishedApps.contains(where: { $0.0 == id }) { self.publish(self.publishedApps) }
    }
    if let snapshot = cache[id], snapshot.complete == true, snapshot.retry != true,
       snapshot.canDisplay(at: now()) {
      feed.adopt(snapshot.entries, at: snapshot.refreshed)
    }
    details[id] = feed
    return feed
  }

  // Restore only authorized, unexpired rows. A foreground load supersedes this read.
  func restoreForWidgets(_ apps: [(String, String)]) async {
    guard !apps.isEmpty, !restored, !loading, let disk,
          !UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue) else { return }
    let token = generation
    let stored = await disk.read(.inbox, as: [String: Snapshot].self) ?? [:]
    guard generation == token, !restored, !loading, !Task.isCancelled else { return }
    let ids = Set(apps.map { $0.0 })
    let instant = now()
    cache = stored.filter { ids.contains($0.key) && $0.value.canDisplay(at: instant) }
    restored = true
    showingCachedReviews = cache.values.contains { $0.needsRefresh(at: instant, reviewing: false) }
    publish(apps)
  }

  func mergeAlerts(_ entries: [ReviewEntry], hasMore: Bool, id: String, apps: [(String, String)]) async {
    let token = generation
    if !restored, let disk {
      let stored = await disk.read(.inbox, as: [String: Snapshot].self) ?? [:]
      guard generation == token, !Task.isCancelled else { return }
      cache.merge(stored) { current, saved in current.refreshed >= saved.refreshed ? current : saved }
      restored = true
    }
    guard !loading, generation == token, !Task.isCancelled else { return }
    // A paginated alert cannot certify or refresh the unseen tail.
    var seen = Set<String>()
    var merged = entries.filter { seen.insert($0.id).inserted }
    if hasMore, let previous = cache[id], previous.canDisplay(at: now()) {
      merged += previous.entries.filter { seen.insert($0.id).inserted }
    }
    cache[id] = Snapshot(entries: merged, refreshed: now(), retry: hasMore, complete: !hasMore)
    publish(apps)
    await disk?.write(cache, to: .inbox)
  }

  func relocalizeSamples() {
    guard store.demoTeam != nil, !publishedApps.isEmpty else { return }
    let apps = publishedApps
    invalidate()
    Task { await load(apps, force: true) }
  }

  func invalidate() {
    for feed in details.values { feed.reset() }
    generation = UUID()
    restored = true
    disk?.remove(.inbox)
    cache.removeAll()
    publishedApps = []
    items = []
    showingCachedReviews = false
    loading = false
  }

  // A partial refresh must not imply that every app was just checked.
  func updateRange(for appID: String = "") -> ClosedRange<Date>? {
    if !appID.isEmpty {
      guard let date = cache[appID]?.refreshed else { return nil }
      return date...date
    }
    let dates = cache.values.map(\.refreshed)
    guard let first = dates.min(), let last = dates.max() else { return nil }
    return first...last
  }

  func load(_ apps: [(String, String)], force: Bool = false, reviewing: Bool = false,
            activity: [String: Int] = [:]) async {
    guard !Task.isCancelled else { return }
    let ids = Set(apps.map { $0.0 })
    if loading && ids == activeIDs {
      // Navigation can cancel the first reader while the replacement view
      // is already waiting. Only take over a cancelled load in the same session.
      let current = generation
      for await busy in $loading.values where !busy { break }
      guard !Task.isCancelled, current == generation, failure == nil,
            reviewing || force || lastLoadCancelled else { return }
    }
    // Fresh data is already sorted and visible. Check names as well as IDs
    // so a catalog rename still updates the review rows.
    if !loading, !force, failure == nil, !showingCachedReviews, restored,
       !UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue),
       apps.elementsEqual(publishedApps, by: ==) {
      let date = now()
      if apps.allSatisfy({ cache[$0.0]?.needsRefresh(at: date, reviewing: reviewing) == false }) {
        return
      }
    }
    activeIDs = ids
    let token = UUID()
    generation = token
    defer {
      if token == generation {
        lastLoadCancelled = Task.isCancelled
        loading = false
      }
    }
    let bypass = force || UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue)
    if !restored, !apps.isEmpty, !bypass, let disk {
      loading = true
      let stored = await disk.read(.inbox, as: [String: Snapshot].self) ?? [:]
      guard generation == token else { return }
      guard !Task.isCancelled else { return }
      cache.merge(stored) { current, saved in current.refreshed >= saved.refreshed ? current : saved }
    }
    if !apps.isEmpty { restored = true }
    let instant = now()
    // Expired snapshots may guide scheduling, but never supply visible rows
    // or suppress requests. Keep only dates until the queue is built.
    let latest = cache.compactMapValues { $0.entries.map(\.date).max() }
    func priority(_ id: String) -> (Bool, Int, Date) {
      let date = latest[id] ?? .distantPast
      return (instant.timeIntervalSince(date) <= 90 * 86400, max(0, activity[id] ?? 0), date)
    }
    for id in Array(details.keys) where !ids.contains(id) {
      details.removeValue(forKey: id)?.reset()
    }
    let previousCount = cache.count
    cache = cache.filter { ids.contains($0.key) && $0.value.canDisplay(at: instant) }
    let removed = cache.count != previousCount
    if removed || bypass { disk?.remove(.inbox) }
    if bypass {
      for id in cache.keys { cache[id]?.retry = true }
    }
    let due = apps.filter { id, _ in
      guard let snapshot = cache[id] else { return true }
      return snapshot.needsRefresh(at: instant, reviewing: reviewing)
    }
    // Reserve half the first eight slots for ordinary discovery. Keep the
    // remaining queue stable so a first-ever review cannot be starved.
    let promoted = due.sorted {
      let lhs = priority($0.0), rhs = priority($1.0)
      if lhs.0 != rhs.0 { return lhs.0 }
      return (lhs.1, lhs.2) > (rhs.1, rhs.2)
    }.prefix(4)
    let promotedIDs = Set(promoted.map { $0.0 })
    let pending = promoted + due.filter { !promotedIDs.contains($0.0) }
    showingCachedReviews = pending.contains { cache[$0.0] != nil }
    publish(apps)
    failure = nil
    loading = !pending.isEmpty
    guard loading else {
      if removed && !cache.isEmpty { await disk?.write(cache, to: .inbox) }
      return
    }

    let factory = makeFeed
    await withTaskGroup(of: (String, ReviewFeed).self) { group in
      var queue = pending.makeIterator()
      // A foreground refresh can finish while an earlier inbox request is in flight.
      let previousDates = cache.mapValues(\.refreshed)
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
        if !feed.restricted, previousDates[id] != cache[id]?.refreshed {
          if !throttled, let (next, _) = queue.next() { enqueue(next) }
          continue
        }
        if let error = feed.failure {
          failure = error
          if feed.restricted {
            invalidate()
            group.cancelAll()
            return
          }
          throttled = throttled || feed.throttled
          // Keep the last good result visible but retry it on the next load.
          cache[id]?.retry = true
        } else if feed.loaded {
          let timestamp = now()
          cache[id] = Snapshot(entries: feed.entries, refreshed: timestamp, complete: !feed.hasMore)
          details[id]?.adopt(feed.entries, at: timestamp, page: feed)
          changed += 1
          // Surface a new top-three review without waiting for unrelated apps.
          let cutoff = items.count < 3 ? Date.distantPast : items[2].review.date
          let affectsPreview = feed.entries.contains { $0.date >= cutoff }
          if changed >= 4 || affectsPreview {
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
    showingCachedReviews = cache.values.contains { $0.needsRefresh(at: completed, reviewing: reviewing) }
    let retained = cache.filter { $0.value.canDisplay(at: completed) }
    await disk?.write(retained, to: .inbox)
  }

  private func publish(_ apps: [(String, String)]) {
    publishedApps = apps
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

struct ReviewUpdateTime: View {
  @ObservedObject var inbox: ReviewInbox
  var appID = ""
  @Environment(\.locale) private var locale

  var body: some View {
    if let range = inbox.updateRange(for: appID) {
      let style = Date.FormatStyle.dateTime.month().day().hour().minute().locale(locale)
      let first = range.lowerBound.formatted(style)
      let last = range.upperBound.formatted(style)
      Group {
        if first == last {
          Text("Updated \(first)")
        } else {
          Text("App updates: \(first) – \(last)")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct InboxView: View {
  @Environment(\.workspaceShowsPageTitle) private var showsPageTitle
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject var inbox: ReviewInbox
  var active = true
  @State private var appID = ""
  @State private var filter = ReviewFilter()
  @State private var detail: InboxItem?
  @Environment(\.dynamicTypeSize) private var type
  @State private var pendingApp: String?
  @FocusState private var searching: Bool
  @Environment(\.workspaceShort) private var short
  @EnvironmentObject private var path: PathManager

  private var compactSearch: Bool {
    #if os(iOS)
    short && searching
    #else
    false
    #endif
  }

  private func openRequestedReview(_ items: [InboxItem]? = nil) {
    guard active, let id = path.requestedReview,
          let item = (items ?? inbox.items).first(where: { $0.id == id }) else { return }
    searching = false
    detail = item
    path.requestedReview = nil
  }

  private var matches: [InboxItem] {
    let candidates = appID.isEmpty ? inbox.items : inbox.items.filter { $0.appID == appID }
    if filter == ReviewFilter() { return candidates }
    let ids = Set(filter.apply(to: candidates.map(\.review)).map(\.id))
    return candidates.filter { ids.contains($0.review.id) }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if !showsPageTitle { Text("Customer Reviews").font(.title.bold()) }
        if !compactSearch {
          HStack {
            Picker("Apps", selection: $appID) {
              Text("All apps").tag("")
              ForEach(catalog.appModels, id: \.appId) { app in
                Text(verbatim: app.name).tag(app.appId)
              }
            }.labelsHidden().pickerStyle(.menu)
            Spacer()
            WorkspaceRefresh(loading: inbox.loading, title: "Refresh all") {
              Task { await inbox.load(catalog.inboxApps, force: true) }
            }.disabled(catalog.appModels.isEmpty)
          }
          ReviewUpdateTime(inbox: inbox, appID: appID)
        }
        if active {
          WorkspaceSearch(title: "Search loaded reviews", text: $filter.search, focus: $searching)
        }
        if !compactSearch {
          ReplyPicker(selection: $filter.replies)
          Text("Up to 200 latest reviews per app. Open an app for full history.")
            .font(.caption).foregroundStyle(.secondary)
          if inbox.showingCachedReviews { Text("Cached reviews").font(.caption).foregroundStyle(.secondary) }
        }
        if let error = inbox.failure {
          RetryNotice(message: error) { Task { await inbox.load(catalog.inboxApps, reviewing: true) } }
        }
        let matches = self.matches
        if inbox.items.isEmpty && (inbox.loading || catalog.waitingForSummary) {
          ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        } else if matches.isEmpty && (inbox.failure == nil || !inbox.items.isEmpty) {
          VStack(spacing: 12) {
            Text("No matching reviews").foregroundStyle(.secondary)
            if filter.refined || !appID.isEmpty {
              Button("Reset filters") { filter = ReviewFilter(); appID = "" }.buttonStyle(.bordered)
            } else if !filter.search.isEmpty {
              Button("Clear search") { filter.search = "" }.buttonStyle(.bordered)
            }
          }
          .frame(maxWidth: .infinity).padding(.vertical, 40)
        }
        ForEach(matches) { item in
          Button { searching = false; detail = item } label: {
            InboxRow(item: item, image: catalog.appIcons[item.appID]).proCard()
          }.buttonStyle(WorkspacePress())
        }
      }.padding(16).frame(maxWidth: 820).frame(maxWidth: .infinity)
    }
    .onAppear { openRequestedReview() }
    .onChange(of: path.requestedReview) { _ in openRequestedReview() }
    .onChange(of: active) { visible in
      if visible { openRequestedReview() } else { path.requestedReview = nil; detail = nil }
    }
    .onReceive(inbox.$items) { items in openRequestedReview(items) }
    .onChange(of: inbox.items.isEmpty) { if $0 { detail = nil } }
    .scrollDismissesKeyboard(.interactively)
    .onChange(of: active) { if !$0 { searching = false } }
    .onChange(of: path.searchRequest) { _ in
      if active && path.path.isEmpty { searching = true }
    }
    .sheet(item: $detail, onDismiss: {
      guard let id = pendingApp else { return }
      pendingApp = nil
      if active { path.path.append(PathManager.Target.app(id)) }
    }) { item in
      VStack {
        HStack {
          Text(verbatim: item.name).font(.headline)
          Spacer()
          Button { detail = nil } label: {
            Text("Done").fixedSize().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
          }
        }
        ScrollView { ReviewCard(review: item.review).padding(.vertical) }
        Button {
          pendingApp = item.appID
          detail = nil
        } label: {
          Text("App details").frame(maxWidth: .infinity, minHeight: 32)
        }.buttonStyle(.borderedProminent)
      }.padding(22)
      #if os(iOS)
      .presentationDetents(type >= .xxLarge ? [.large] : [.medium, .large])
      .presentationDragIndicator(.visible)
      #endif
      #if os(macOS)
      .workspaceScale()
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
        RatingStars(rating: item.review.rating)
        Spacer()
        StatusCapsule(tint: item.review.reply == nil ? .orange : .secondary) {
          Text(item.review.reply == nil ? "Unreplied" : "Replied")
        }
      }
      Text(verbatim: item.review.title).font(.headline)
      Text(verbatim: item.review.body).lineLimit(2).foregroundStyle(.secondary)
    }.contentShape(Rectangle())
  }
}
