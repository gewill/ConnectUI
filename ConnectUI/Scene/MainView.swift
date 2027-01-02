//
//  MainView.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import SwiftUI
import RealmSwift

struct MainView: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.scenePhase) private var phase
  #if os(macOS)
  @Environment(\.openWindow) private var openWindow
  #endif
  let realm: Realm
  @StateObject private var pathManager = PathManager()
  @EnvironmentObject var store: Store

  @AppStorage(WorkspaceAccent.preferenceKey) private var accent = WorkspaceAccent.indigo
  @AppStorage("workspace.appearance") private var appearance = 0

  var body: some View {
    NavigationStack(path: $pathManager.path) {
      NativeWorkspace(realm: realm, accountID: store.connectKeyModel.id, appearance: $appearance)
        .id(store.sessionID)
        .workspaceScale()
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(for: PathManager.Target.self) { target in
          destinationView(for: target).workspaceScale()
        }
    }
    .environmentObject(pathManager)
    // Each window owns its navigation. Commands follow the focused scene.
    .focusedSceneObject(pathManager)
    #if os(macOS)
    // Prefer an existing workspace for widget URLs instead of stacking a new window on every click.
    .onAppear { AlertCenter.shared.openWorkspace = { [openWindow] in openWindow(id: "workspace") } }
    .handlesExternalEvents(preferring: ["widget"], allowing: ["*"])
    #endif
    .background(AlertWindow(path: pathManager, active: phase == .active))
    .onOpenURL { url in
      guard let route = DashboardWriter.resolve(url) else { return }
      pathManager.path = []
      pathManager.widgetRequest = .init(route: route)
    }
    // The workspace's task may be suspended underneath the account settings.
    .task(id: store.sessionID) {
      guard !pathManager.path.isEmpty, store.demoTeam == nil else { return }
      await DashboardPublisher.restoreCached(realm: realm)
    }
    .onChange(of: store.sessionID) { _ in
      pathManager.requestedReview = nil
      pathManager.widgetRequest = nil
    }
    .task(id: phase) {
      if phase == .active { await AlertCenter.shared.foreground() }
    }
    .task(id: phase) {
      if phase == .active { await Purchases.shared.start() }
    }
    .task(id: phase) {
      guard store.demoTeam == nil, phase == .active else { return }
      // Keychain changes may arrive well after the foreground notification.
      while !Task.isCancelled {
        await store.refreshAccounts(silently: true)
        let linked = store.book.keys.contains { $0.cloudID != nil }
        do { try await Task.sleep(nanoseconds: linked ? 15_000_000_000 : 60_000_000_000) }
        catch { return }
      }
    }
    .preferredColorScheme(appearance == 0 ? nil : (appearance == 1 ? .light : .dark))
    .environment(\.workspaceAccent, accent)
    .environment(\.workspaceTint, accent.tint(in: colorScheme))
    .tint(accent.tint(in: colorScheme))
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  @ViewBuilder
  func destinationView(for target: PathManager.Target) -> some View {
    switch target {
    case .alerts:
      AlertSettings(realm: realm).id(store.sessionID)
    case .settingsView:
      SettingsView()
    case .connectKeyView:
      if store.demoTeam != nil { DemoAccounts() } else { AccountsView() }
    case .languageView:
      ChangeLanguageScene()
    case .cacheView:
      CacheView(realm: realm)
    case .licenses:
      OpenSourceScene()
    case let .openSource(model):
      OpenSourceDetailView(model: model)
    case let .app(appId), let .reviews(appId):
      let cached = realm.object(ofType: AppModel.self, forPrimaryKey: AppModel.key(store.connectKeyModel.id, appId))
      AppView(appId: appId, cachedApp: cached?.accountID == store.connectKeyModel.id ? cached : nil, showReviews: target == .reviews(appId))
        .id([store.sessionID.uuidString, appId])
    }
  }
}

extension View {
  @ViewBuilder func workspaceScale() -> some View {
    #if os(macOS)
    modifier(WorkspaceScaleModifier())
    #else
    self
    #endif
  }
}

#if os(macOS)
private struct WorkspaceScaleModifier: ViewModifier {
  @AppStorage(InterfaceScale.key) private var scale = InterfaceScale.normal

  func body(content: Content) -> some View {
    GeometryReader { proxy in
      // Lay out at the effective width so split views and controls reflow before scaling.
      content
        .frame(width: proxy.size.width / scale.factor, height: proxy.size.height / scale.factor)
        .scaleEffect(scale.factor, anchor: .topLeading)
    }
  }
}
#endif

#if DEBUG
#Preview {
  if let realm = RealmProvider.preview {
    MainView(realm: realm)
      .environmentObject(Store.shared)
  }
}
#endif

// Check the actual window at delivery time, including when activation follows
// the notification callback. Inactive scenes leave the pending route untouched.
#if os(macOS)
private typealias AlertHostView = NSView
private typealias AlertHostWindow = NSWindow
#else
private typealias AlertHostView = UIView
private typealias AlertHostWindow = UIWindow
#endif

private final class AlertWindowProbe: AlertHostView {
  weak var path: PathManager?
  var active = false

  func deliver() {
    guard active, let window, window.isKeyWindow, let path else { return }
    #if os(iOS)
    guard window.windowScene?.activationState == .foregroundActive else { return }
    #endif
    AlertCenter.shared.open(in: path)
  }

  @objc func becameKey() {
    Task { @MainActor [weak self] in self?.deliver() }
  }

  func attach() {
    NotificationCenter.default.removeObserver(self, name: AlertHostWindow.didBecomeKeyNotification, object: nil)
    guard let window else { return }
    #if os(macOS)
    AlertCenter.shared.workspaces.add(window)
    #endif
    NotificationCenter.default.addObserver(self, selector: #selector(becameKey),
                                           name: AlertHostWindow.didBecomeKeyNotification, object: window)
    becameKey()
  }
  #if os(macOS)
  override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attach() }
  #else
  override func didMoveToWindow() { super.didMoveToWindow(); attach() }
  #endif
}

@MainActor private struct AlertWindow {
  let path: PathManager
  let active: Bool
  @ObservedObject private var alerts = AlertCenter.shared

  @MainActor func update(_ view: AlertWindowProbe) {
    view.path = path
    view.active = active
    if active && alerts.route != nil { view.becameKey() }
  }
}

#if os(macOS)
extension AlertWindow: NSViewRepresentable {
  func makeNSView(context: Context) -> AlertWindowProbe { AlertWindowProbe() }
  func updateNSView(_ view: AlertWindowProbe, context: Context) { update(view) }
}
#else
extension AlertWindow: UIViewRepresentable {
  func makeUIView(context: Context) -> AlertWindowProbe { AlertWindowProbe() }
  func updateUIView(_ view: AlertWindowProbe, context: Context) { update(view) }
}
#endif
