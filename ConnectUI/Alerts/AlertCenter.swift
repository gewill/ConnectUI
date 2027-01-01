import SwiftUI
import UserNotifications
#if os(iOS)
import BackgroundTasks
#else
import ServiceManagement
#endif

@MainActor final class AlertCenter: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
  static let shared = AlertCenter()
  private let center = UNUserNotificationCenter.current()
  private let defaults = UserDefaults.standard
  private let taskID = "org.gewill.ConnectUI.refresh"
  @Published private(set) var route: AlertEvent?
  @Published private(set) var options = AlertOptions()
  @Published var denied = false
  @Published var failed = false
  @Published var running = false
  @Published var lastCheck: Date?
  private var job: Task<Bool, Never>?
  private var scope = ""
  private var revision = UUID()
  #if os(macOS)
  let workspaces = NSHashTable<NSWindow>.weakObjects()
  var openWorkspace: (() -> Void)?

  private var scheduler: NSBackgroundActivityScheduler?
  private let agent = SMAppService.agent(plistName: "org.gewill.ConnectUI.refresh.plist")
  @Published var registered = false

  func setAgent(_ active: Bool) {
    do {
      if active { try agent.register() } else { try agent.unregister() }
      registered = agent.status == .enabled || agent.status == .requiresApproval
      if active && agent.status != .enabled { SMAppService.openSystemSettingsLoginItems() }
    } catch { failed = true }
  }

  func runAgent() async -> Bool {
    DashboardWriter.restore()
    scope = key(store.connectKeyModel.id)
    options = read("options") ?? AlertOptions()
    lastCheck = (read("history") as AlertHistory?)?.checked
    guard options.enabled else { return true }
    return await check()
  }
  #endif

  private func key(_ account: String) -> String { "alerts." + AlertOptions.digest(account) }

  func start() {
    center.delegate = self
    #if os(iOS)
    BGTaskScheduler.shared.register(forTaskWithIdentifier: taskID, using: nil) { task in
      let work = Task { @MainActor in
        self.schedule()
        #if DEBUG
        if ReportProbe.enabled { NSLog("AlertProbe background started") }
        #endif
        let result = await self.check()
        #if DEBUG
        if ReportProbe.enabled { NSLog("AlertProbe background finished=%d", result && !Task.isCancelled ? 1 : 0) }
        #endif
        task.setTaskCompleted(success: result && !Task.isCancelled)
      }
      task.expirationHandler = {
        work.cancel()
        Task { @MainActor in self.job?.cancel() }
      }
    }
    #endif
    restore()
    #if DEBUG
    if ReportProbe.enabled {
      Task {
        let receipts = await center.deliveredNotifications()
        let bodies = Set(AlertKind.allCases.map { localized($0.rawValue) })
        let masked = receipts.filter { bodies.contains($0.request.content.body) }.count
        NSLog("AlertProbe delivered=%d masked=%d", receipts.count, masked)
        #if os(iOS)
        try? await Task.sleep(for: .seconds(2))
        let pending = await BGTaskScheduler.shared.pendingTaskRequests()
        NSLog("AlertProbe scheduled=%d", pending.filter { $0.identifier == taskID }.count)
        #endif
      }
    }
    #endif
  }

  // Switch notification namespaces without deleting the inactive team's options or history.
  func changeWorkspace() {
    cancel()
    denied = false
    failed = false
    restore()
  }

  private func restore() {
    scope = key(store.connectKeyModel.id)
    options = read("options") ?? AlertOptions()
    lastCheck = (read("history") as AlertHistory?)?.checked
    schedule()
  }

  func accountChanged(from old: AccountBook, to next: AccountBook) {
    cancel()
    for item in old.keys where !next.keys.contains(where: { $0.id == item.id }) {
      for suffix in ["options", "history", "routes"] { defaults.removeObject(forKey: key(item.id) + suffix) }
    }
    restore()
  }

  private func cancel() {
    revision = UUID()
    job?.cancel()
    job = nil
    running = false
    route = nil
    clearNotifications()
  }

  private func clearNotifications() {
    let ids = Array(((read("routes") as [String: AlertEvent]?) ?? [:]).keys)
    center.removePendingNotificationRequests(withIdentifiers: ids)
    center.removeDeliveredNotifications(withIdentifiers: ids)
    defaults.removeObject(forKey: scope + "routes")
  }

  private func read<T: Decodable>(_ name: String) -> T? {
    defaults.data(forKey: scope + name).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
  }

  private func save<T: Encodable>(_ value: T, as name: String) {
    defaults.set(try? JSONEncoder().encode(value), forKey: scope + name)
  }

  func configure(_ next: AlertOptions) async {
    let token = revision
    failed = false
    if next.enabled && !options.enabled {
      do {
        let allowed = try await center.requestAuthorization(options: [.alert, .sound])
        guard token == revision else { return }
        denied = !allowed
        guard allowed else { return }
      } catch { failed = true; return }
    }
    guard token == revision else { return }
    let reset = options.allApps != next.allApps || options.apps != next.apps
    var history: AlertHistory = read("history") ?? AlertHistory()
    var updated = next
    if reset || !options.kinds.contains(.review) && next.kinds.contains(.review) { updated.since = Date() }
    history.initialized.formIntersection(next.kinds)
    if reset { history.initialized.removeAll() }
    if reset || !next.kinds.contains(.status) { history.versions.removeAll() }
    if !next.kinds.contains(.access) { history.denied.removeAll() }
    if options.enabled && !next.enabled { history = AlertHistory(); updated = AlertOptions() }
    history.checked = nil
    cancel()
    options = updated
    lastCheck = nil
    save(updated, as: "options")
    save(history, as: "history")
    schedule()
    if updated.enabled && store.demoTeam == nil {
      let owner = revision
      Task {
        try? await Task.sleep(for: .seconds(3))
        if owner == revision { await check() }
      }
    }
  }

  #if os(iOS)
  @Published private(set) var backgroundUnavailable = false
  #endif

  func foreground() async {
    #if os(iOS)
    let blocked = UIApplication.shared.backgroundRefreshStatus != .available
    if backgroundUnavailable != blocked { schedule() }
    #endif
    guard options.enabled else { return }
    // Give the visible workspace first use of the network and coalesce across windows.
    do { try await Task.sleep(for: .seconds(5)) } catch { return }
    await check()
  }

  func schedule() {
    if store.demoTeam != nil {
      #if os(iOS)
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
      #else
      scheduler?.invalidate()
      scheduler = nil
      #endif
      return
    }
    #if os(iOS)
    backgroundUnavailable = UIApplication.shared.backgroundRefreshStatus != .available
    guard options.enabled && !backgroundUnavailable else {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
      return
    }
    // Resubmission replaces the previous request; avoid cancelling the new one asynchronously.
    let request = BGAppRefreshTaskRequest(identifier: taskID)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 3600)
    do { try BGTaskScheduler.shared.submit(request) } catch {
      failed = true
      #if DEBUG
      if ReportProbe.enabled { NSLog("AlertProbe schedule failed=%d", (error as NSError).code) }
      #endif
    }
    #else
    registered = agent.status == .enabled || agent.status == .requiresApproval
    if registered && !options.enabled && !store.vaultUnavailable { setAgent(false) }
    scheduler?.invalidate()
    scheduler = nil
    guard options.enabled else { return }
    let activity = NSBackgroundActivityScheduler(identifier: taskID)
    activity.interval = 3600
    activity.repeats = true
    activity.schedule { completion in
      Task { @MainActor in
        _ = await self.check()
        completion(.finished)
      }
    }
    scheduler = activity
    #endif
  }

  @discardableResult func check(manual: Bool = false) async -> Bool {
    guard store.demoTeam == nil, options.enabled, !store.clearing, store.connectKeyModel.hasAccount,
          scope == key(store.connectKeyModel.id), !Task.isCancelled else { return false }
    if let job { return await job.value }
    if !manual, let lastCheck, Date().timeIntervalSince(lastCheck) < 3300 { return true }
    let token = revision
    running = true
    failed = false
    let work = Task { () -> Bool in
      let settings = await center.notificationSettings()
      guard revision == token, !Task.isCancelled else { return false }
      denied = ![.authorized, .provisional].contains(settings.authorizationStatus)
      guard !denied else { return false }
      let worker = AlertRefresh(options: options, history: read("history") ?? AlertHistory())
      await worker.run()
      guard token == revision, !Task.isCancelled, !store.clearing else { return false }
      for (event, text) in worker.events {
        guard token == revision, !Task.isCancelled else { return false }
        if worker.history.accept(event, options: options, now: Date()) {
          if !(await send(event, detail: text)) { worker.history.delivered[event.identity] = nil }
          guard token == revision else { return false }
          save(worker.history, as: "history")
        }
      }
      failed = failed || worker.failed
      if !failed { worker.history.checked = Date() }
      lastCheck = worker.history.checked
      save(worker.history, as: "history")
      return !failed
    }
    job = work
    let result = await work.value
    if revision == token { running = false; job = nil }
    return result
  }

  private func localized(_ value: String) -> String {
    let id = AppLanguage.shared.selection.identifier
    let bundle = Bundle.main.path(forResource: id, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    return bundle.localizedString(forKey: value, value: value, table: nil)
  }

  @discardableResult func send(_ event: AlertEvent, detail: String) async -> Bool {
    guard options.kinds.contains(event.kind), event.app.isEmpty || options.includes(event.app) else { return false }
    let token = revision
    let id = AlertOptions.digest(scope + event.identity)
    let content = UNMutableNotificationContent()
    content.title = store.demoTeam == nil ? "ConnectUI" : "ConnectUI · " + localized("Demo mode")
    content.body = options.hide || defaults.bool(forKey: DashboardSnapshot.hideKey) || detail.isEmpty
      ? localized(event.kind.rawValue) : localized(event.kind.rawValue) + " · " + detail
    content.sound = .default
    var routes: [String: AlertEvent] = read("routes") ?? [:]
    if routes.count >= 100, let first = routes.keys.first {
      routes[first] = nil
      center.removeDeliveredNotifications(withIdentifiers: [first])
    }
    routes[id] = event
    save(routes, as: "routes")
    do {
      try await center.add(.init(identifier: id, content: content, trigger: nil))
      if token != revision {
        center.removeDeliveredNotifications(withIdentifiers: [id])
        center.removePendingNotificationRequests(withIdentifiers: [id])
        return false
      }
      return true
    } catch { failed = true; return false }
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
      withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
    completionHandler([.banner, .list, .sound])
  }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
      withCompletionHandler completionHandler: @escaping () -> Void) {
    let id = response.notification.request.identifier
    Task { @MainActor in
      defer { completionHandler() }
      guard let routes: [String: AlertEvent] = self.read("routes"), let event = routes[id],
            self.options.kinds.contains(event.kind) else { return }
      self.route = event
      #if os(macOS)
      // The process can outlive its last window. On cold launch SwiftUI
      // creates the first workspace and the pending route stays queued.
      let windows = self.workspaces.allObjects
      if !windows.contains(where: { $0.isVisible }) {
        if let minimized = windows.first(where: { $0.isMiniaturized }) {
          minimized.deminiaturize(nil)
          minimized.makeKeyAndOrderFront(nil)
        } else {
          self.openWorkspace?()
        }
      }
      #endif
    }
  }

  func open(in path: PathManager) {
    guard let event = route, scope == key(store.connectKeyModel.id) else { return }
    route = nil
    path.path = []
    switch event.kind {
    case .access: path.path = [.settingsView, .connectKeyView]
    case .status: path.widgetRequest = .init(route: .app(event.app))
    case .review: path.widgetRequest = .init(route: .review(event.app, event.item))
    default: path.widgetRequest = .init(route: .sales, alert: event)
    }
  }
}
