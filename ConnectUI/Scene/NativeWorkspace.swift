import RealmSwift
import SwiftUI
import Network
import Combine

extension EnvironmentValues {
  @Entry var workspaceShowsPageTitle = false
}

enum WorkspacePage: CaseIterable {
  case overview, apps, sales, reviews

  var name: LocalizedStringKey {
    switch self {
    case .overview: return "Overview"
    case .apps: return "Apps"
    case .sales: return "Sales reports"
    case .reviews: return "Customer Reviews"
    }
  }

  var manualChapter: ManualChapter {
    switch self {
    case .overview: return .overview
    case .apps: return .apps
    case .sales: return .sales
    case .reviews: return .reviews
    }
  }

  var symbol: String {
    switch self {
    case .overview: return "rectangle.3.group"
    case .apps: return "square.grid.2x2"
    case .sales: return "chart.bar"
    case .reviews: return "text.bubble"
    }
  }
}

extension View {
  func proCard() -> some View {
    padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.background, in: RoundedRectangle(cornerRadius: 18))
      .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.055)) }
  }
}

// Unknown paths fail closed for speculative traffic. User-initiated
// loads continue to read Realm and use the normal network error handling.
@MainActor final class SalesEnvironment: ObservableObject {
  static let shared = SalesEnvironment()
  @Published private(set) var online = false
  @Published private(set) var allowsPrefetch = false
  private let monitor = NWPathMonitor()
  private var power: AnyCancellable?
  #if os(iOS)
  private var battery: AnyCancellable?
  #endif

  nonisolated static func permitsPrefetch(online: Bool, expensive: Bool, constrained: Bool,
                                          cellular: Bool, lowPower: Bool, unpluggedLevel: Float? = nil) -> Bool {
    if let level = unpluggedLevel, (0...0.2).contains(level) { return false }
    return online && !expensive && !constrained && !cellular && !lowPower
  }

  private init() {
    #if os(iOS)
    UIDevice.current.isBatteryMonitoringEnabled = true
    battery = NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)
      .merge(with: NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification))
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.update() }
    #endif
    monitor.pathUpdateHandler = { [weak self] _ in
      Task { @MainActor in self?.update() }
    }
    monitor.start(queue: DispatchQueue(label: "ConnectUI.sales.path", qos: .utility))
    power = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.update() }
  }

  private func update() {
    let path = monitor.currentPath
    if online != (path.status == .satisfied) { online = path.status == .satisfied }
    var unpluggedLevel: Float?
    #if os(iOS)
    if UIDevice.current.batteryState == .unplugged { unpluggedLevel = UIDevice.current.batteryLevel }
    #endif
    let allowed = Self.permitsPrefetch(online: path.status == .satisfied, expensive: path.isExpensive,
                                       constrained: path.isConstrained, cellular: path.usesInterfaceType(.cellular),
                                       lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                       unpluggedLevel: unpluggedLevel)
    if allowed != allowsPrefetch { allowsPrefetch = allowed }
  }

  deinit { monitor.cancel() }
}

// Own the models for the lifetime of the account. Only their consumers
// subscribe to changes, so a batch of icons cannot invalidate navigation.
@MainActor private final class WorkspaceModels: ObservableObject {
  let catalog: AppsListViewModel
  let sales: ReportViewModel
  let inbox = Store.shared.reviewInbox()

  init(realm: Realm, accountID: String) {
    catalog = AppsListViewModel(realm: realm, accountID: accountID)
    sales = ReportViewModel(realm: realm)
  }
}

struct NativeWorkspace: View {
  @Environment(\.workspaceTint) private var workspaceTint
  @StateObject private var models: WorkspaceModels
  private var sales: ReportViewModel { models.sales }
  private var catalog: AppsListViewModel { models.catalog }
  private var inbox: ReviewInbox { models.inbox }
  @Binding var appearance: Int
  @State private var units = false
  @State private var page = WorkspacePage.overview
  @EnvironmentObject private var path: PathManager
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(realm: Realm, accountID: String, appearance: Binding<Int>) {
    _models = StateObject(wrappedValue: WorkspaceModels(realm: realm, accountID: accountID))
    _appearance = appearance
  }

  var body: some View {
    GeometryReader { proxy in
      let wide = proxy.size.width >= (type >= .xxLarge ? 960 : 760)
      HStack(spacing: 0) {
        if wide {
          VStack(alignment: .leading, spacing: 10) {
            brand
              .padding(.horizontal, 6)
              .padding(.vertical, 10)
            navigation(wide: true)
            Spacer()
            tools
          }
          .padding(12)
          .frame(width: type >= .xxLarge ? 232 : (proxy.size.width > 1050 ? 196 : 182))
          Divider()
        }
        VStack(spacing: 0) {
          if !wide {
            HStack {
              if page == .apps {
                brand
              } else {
                Text(page.name).font(.title2.bold())
              }
              Spacer()
              tools
            }.padding(.horizontal, 16)
          }
          content
            .environment(\.workspaceShowsPageTitle, !wide && page != .apps)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          if !wide {
            Divider()
            HStack(spacing: 2) { navigation(wide: false) }.padding(5)
          }
        }
      }
    }
    .background(workspaceTint.opacity(0.046))
    .task {
      sales.loadApps()
      await catalog.loadApps(using: provider.map(AppCatalog.live), prioritizeSummary: sales.prioritizeSummary)
    }
    .onChange(of: page) { selected in
      if selected == .overview || selected == .apps {
        Task { await catalog.loadApps(using: provider.map(AppCatalog.live)) }
      }
    }
    .onReceive(SalesEnvironment.shared.$allowsPrefetch) { sales.setPrefetchAllowed($0) }
    .background {
      if page == .overview {
        OverviewPrefetch(catalog: catalog, inbox: inbox, sales: sales)
      }
    }
    .background(DirectoryRecovery(catalog: catalog, sales: sales))
    .background(InboxLoader(catalog: catalog, sales: sales, inbox: inbox, page: page))
    .onReceive(NotificationCenter.default.publisher(for: Store.clearingSales)) { note in
      guard note.object as? String == catalog.accountID else { return }
      sales.clearMemory()
    }
    .onReceive(NotificationCenter.default.publisher(for: AppIconCache.cleared)) { note in
      guard note.object as? String == catalog.accountID else { return }
      catalog.resetIcons()
    }
    .onDisappear { sales.stopPrefetch(); sales.cancelTask() }
  }

  private var brand: some View {
    HStack(spacing: 9) {
      CurrentMarbleIcon().frame(width: 32, height: 32)
      Text(verbatim: "ConnectUI").font(.headline)
    }
  }

  private var tools: some View {
    HStack(spacing: 2) {
      ManualButton(chapter: page.manualChapter).buttonStyle(.plain)
      Menu {
        Picker("Appearance", selection: $appearance) {
          Text("System").tag(0)
          Text("Light").tag(1)
          Text("Dark").tag(2)
        }
      } label: {
        Label("Appearance", systemImage: "circle.lefthalf.filled").labelStyle(.iconOnly)
      }
      .fixedSize()
      .frame(minWidth: 44, minHeight: 44)
      Button { path.path.append(PathManager.Target.settingsView) } label: {
        Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
          .frame(width: 44, height: 44)
      }.buttonStyle(.plain)
    }
  }

  private func navigation(wide: Bool) -> some View {
    ForEach(WorkspacePage.allCases, id: \.self) { item in
      Button {
        page = item
      } label: {
        let layout = wide ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 3))
        layout {
          Image(systemName: item.symbol).font(.body)
          Text(item.name).font(wide ? .body : .caption2).multilineTextAlignment(.center)
        }
        .padding(.horizontal, wide ? 10 : 2)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: wide ? .leading : .center)
        .foregroundStyle(page == item ? workspaceTint : Color.secondary)
        .background(workspaceTint.opacity(page == item ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 12))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: page == item)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(page == item ? .isSelected : [])
    }
  }

  @ViewBuilder private var content: some View {
    #if os(iOS)
    if UIDevice.current.userInterfaceIdiom == .phone {
      PhonePages(selection: page) { destination($0) }
    } else {
      destination(page)
    }
    #else
    destination(page)
    #endif
  }

  @ViewBuilder private func destination(_ target: WorkspacePage) -> some View {
    switch target {
    case .overview: OverviewView(catalog: catalog, sales: sales, inbox: inbox, page: $page, units: $units)
    case .apps: AppsListView(viewModel: catalog, active: page == .apps)
    case .sales: ReportView(viewModel: sales, units: $units)
    case .reviews: InboxView(catalog: catalog, inbox: inbox, active: page == .reviews)
    }
  }
}

#if os(iOS)
// Keep visited tabs in their original slots. The account session owns the
// workspace, so changing credentials also drops all retained view state.
private struct PhonePages<Content: View>: View {
  let selection: WorkspacePage
  let content: (WorkspacePage) -> Content
  @State private var visited: Set<WorkspacePage> = [.overview]

  var body: some View {
    ZStack {
      ForEach(WorkspacePage.allCases, id: \.self) { item in
        let visible = item == selection
        if visible || visited.contains(item) {
          content(item)
            .opacity(visible ? 1 : 0)
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
        }
      }
    }
    .onChange(of: selection) { visited.insert($0) }
    .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
      visited = [selection]
    }
  }
}
#endif

private struct DirectoryRecovery: View {
  @Environment(\.scenePhase) private var phase
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject private var network = SalesEnvironment.shared
  let sales: ReportViewModel

  var body: some View {
    let ticket = phase == .active && network.online ? catalog.recoveryID : nil
    Color.clear.task(id: ticket) {
      guard let ticket, let provider else { return }
      await catalog.recoverDirectory(ticket, using: .live(provider), prioritizeSummary: sales.prioritizeSummary)
    }
  }
}

private struct OverviewPrefetch: View {
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject var inbox: ReviewInbox
  @ObservedObject var sales: ReportViewModel
  @Environment(\.scenePhase) private var phase

  private var readyToPrefetch: Bool {
    phase == .active && sales.prefetchAllowed && catalog.lastUpdated != nil && !catalog.isLoading &&
      catalog.loadError == nil && !inbox.loading && inbox.failure == nil &&
      !sales.isLoadingPage && !sales.coverage.days.isEmpty && sales.coverage.affected.isEmpty
  }

  var body: some View {
    Color.clear
      .task(id: readyToPrefetch, priority: .utility) {
        guard readyToPrefetch else { return }
        do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
        await sales.prefetch()
      }
      .onChange(of: phase) { if $0 != .active { sales.stopPrefetch() } }
  }
}

private struct InboxLoader: View {
  @Environment(\.scenePhase) private var phase
  @ObservedObject var catalog: AppsListViewModel
  let sales: ReportViewModel
  let inbox: ReviewInbox
  let page: WorkspacePage

  var body: some View {
    let apps = catalog.waitingForSummary ? [] : catalog.inboxApps
    Color.clear
      .task(id: apps.map { $0.0 }) {
        guard !catalog.waitingForSummary else { return }
        let activity = sales.appActivityBySKU
        var scores: [String: Int] = [:]
        for app in catalog.appModels {
          scores[app.appId] = activity[app.sku]
        }
        await inbox.load(apps, reviewing: page == .reviews, activity: scores)
      }
      .onChange(of: page) { selected in
        if selected == .reviews || selected == .overview {
          Task { await inbox.load(catalog.inboxApps, reviewing: selected == .reviews) }
        }
      }
      .onChange(of: phase) { state in
        guard state == .active, !catalog.waitingForSummary, page == .overview || page == .reviews else { return }
        Task { await inbox.load(catalog.inboxApps, reviewing: page == .reviews) }
      }
  }
}
