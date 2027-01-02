import RealmSwift
import SwiftUI
import ConnectivityCore
import Combine

extension EnvironmentValues {
  @Entry var workspaceShowsPageTitle = false
  @Entry var workspaceShort = false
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

  var shortcut: KeyEquivalent {
    switch self {
    case .overview: return "1"
    case .apps: return "2"
    case .sales: return "3"
    case .reviews: return "4"
    }
  }
}

enum WorkspaceSurface {
  // In dark mode the plain iOS background is darker than the tinted page.
  static var card: AnyShapeStyle {
    #if os(iOS)
    AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground))
    #else
    AnyShapeStyle(BackgroundStyle())
    #endif
  }
}

extension View {
  func proCard() -> some View {
    padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(WorkspaceSurface.card, in: RoundedRectangle(cornerRadius: WorkspaceRadius.card))
      .overlay { RoundedRectangle(cornerRadius: WorkspaceRadius.card).strokeBorder(.primary.opacity(0.055)) }
  }

  // Shared fill for notices and secondary groups. Callers set their own padding.
  func noticeSurface() -> some View {
    background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: WorkspaceRadius.notice))
  }

  // Let the label supply the icon and size instead of a bezel and an arrow.
  func workspaceMenu() -> some View {
    #if os(macOS)
    // Borderless menus on the Mac ignore the label's frame, so only the symbol
    // takes clicks. Button menus keep the full 44 point area.
    menuStyle(.button).buttonStyle(WorkspacePress(.icon)).menuIndicator(.hidden)
    #else
    menuStyle(.borderlessButton).menuIndicator(.hidden)
    #endif
  }
}

@MainActor enum Haptic {
  static func selection() {
    #if os(iOS)
    UISelectionFeedbackGenerator().selectionChanged()
    #endif
  }

  static func success() {
    #if os(iOS)
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    #endif
  }
}

// Unknown paths fail closed for speculative traffic. User-initiated
// loads continue to read Realm and use the normal network error handling.
@MainActor final class SalesEnvironment: ObservableObject {
  static let shared = SalesEnvironment()
  @Published private(set) var online = false
  @Published private(set) var allowsPrefetch = false
  private var observation: PathObservation?
  private var path = NetworkSnapshot(status: .unknown)
  private var power: AnyCancellable?
  #if os(iOS)
  private var battery: AnyCancellable?
  #endif

  nonisolated static func permitsPrefetch(path: NetworkSnapshot, lowPower: Bool,
                                          unpluggedLevel: Float? = nil) -> Bool {
    if let level = unpluggedLevel, (0...0.2).contains(level) { return false }
    return path.allowsPrefetch && !lowPower
  }

  private init() {
    #if os(iOS)
    UIDevice.current.isBatteryMonitoringEnabled = true
    battery = NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)
      .merge(with: NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification))
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.update() }
    #endif
    observation = PathObservation(onChange: { [weak self] snapshot in
      DispatchQueue.main.async { [weak self] in
        self?.path = snapshot
        self?.update()
      }
    })
    power = NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.update() }
  }

  private func update() {
    if online != path.isAvailable { online = path.isAvailable }
    var unpluggedLevel: Float?
    #if os(iOS)
    if UIDevice.current.batteryState == .unplugged { unpluggedLevel = UIDevice.current.batteryLevel }
    #endif
    let allowed = Self.permitsPrefetch(path: path, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                       unpluggedLevel: unpluggedLevel)
    if allowed != allowsPrefetch { allowsPrefetch = allowed }
  }
}

// Own the models for the lifetime of the account. Only their consumers
// subscribe to changes, so a batch of icons cannot invalidate navigation.
@MainActor private final class WorkspaceModels: ObservableObject {
  let catalog: AppsListViewModel
  let sales: ReportViewModel
  let inbox = Store.shared.reviewInbox()
  let dashboard: DashboardPublisher

  init(realm: Realm, accountID: String) {
    catalog = AppsListViewModel(realm: realm, accountID: accountID)
    sales = ReportViewModel(realm: realm, selectionAccount: accountID)
    dashboard = DashboardPublisher(catalog: catalog, sales: sales, inbox: inbox)
  }
}

#if os(iOS)
// The system controls float over custom headers in windowed iPad scenes.
// Measure the owning window, independent of keyboard and navigation insets.
@available(iOS 26, *)
private struct WindowObserver: UIViewRepresentable {
  @Binding var windowed: Bool

  final class Probe: UIView {
    var report: ((Bool) -> Void)?
    private var previous: Bool?

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let window, let scene = window.windowScene else { return }
      let size = window.bounds.size
      let screen = scene.screen.bounds.size
      let value = size.width < screen.width || size.height < screen.height
      guard previous != value else { return }
      previous = value
      DispatchQueue.main.async { [weak self] in self?.report?(value) }
    }
  }

  func makeUIView(context: Context) -> Probe {
    let probe = Probe()
    probe.isUserInteractionEnabled = false
    return probe
  }

  func updateUIView(_ view: Probe, context: Context) {
    view.report = { windowed = $0 }
  }
}
#endif

struct NativeWorkspace: View {
  @Environment(\.scenePhase) private var phaseForWidgets
  @AppStorage(DashboardSnapshot.hideKey) private var hideWidgets = false
  @AppStorage(WorkspaceAccent.preferenceKey) private var widgetAccent = WorkspaceAccent.indigo
  @State private var windowed = false
  @Environment(\.workspaceTint) private var workspaceTint
  @StateObject private var models: WorkspaceModels
  private var sales: ReportViewModel { models.sales }
  private var catalog: AppsListViewModel { models.catalog }
  private var inbox: ReviewInbox { models.inbox }
  @Binding var appearance: Int
  @State private var units = false
  @State private var salesResetID = UUID()
  @State private var chartExpanded = false
  @State private var chartDismissing = false
  @State private var searchFocused = false
  @Namespace private var navigationSelection
  @State private var page = WorkspacePage.overview
  @EnvironmentObject private var path: PathManager
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  #if DEBUG
  // Only the capture host opts in. Interactive demo sessions always show their exit control.
  private var hideDemoBanner = false

  init(capturing page: WorkspacePage, realm: Realm, showDemoBanner: Bool) {
    self.init(realm: realm, accountID: Store.shared.connectKeyModel.id, appearance: .constant(0))
    _page = State(initialValue: page)
    hideDemoBanner = !showDemoBanner
  }
  #endif

  private var bannerTeam: Int? {
    #if DEBUG
    if hideDemoBanner { return nil }
    #endif
    return Store.shared.demoTeam
  }

  init(realm: Realm, accountID: String, appearance: Binding<Int>) {
    _models = StateObject(wrappedValue: WorkspaceModels(realm: realm, accountID: accountID))
    _appearance = appearance
  }

  var body: some View {
    GeometryReader { proxy in
      // Use the effective window, including keyboard and Mac zoom, not the display.
      let short = proxy.size.height < 460
      let wide = proxy.size.width >= (type >= .xxLarge ? 1060 : 880)
      let compactBar = !wide && short && proxy.size.width >= 380
      #if os(iOS)
      let editing = proxy.size.height < 270 && searchFocused
      #else
      let editing = false
      #endif
      HStack(spacing: 0) {
        if wide {
          VStack(spacing: 8) {
            ScrollView {
              VStack(alignment: .leading, spacing: 10) {
                brand
                  .padding(.horizontal, 6)
                  .padding(.vertical, 10)
                navigation(wide: true)
              }
            }
            tools
          }
          .padding(12)
          .frame(width: type >= .xxLarge ? 232 : (proxy.size.width > 1050 ? 196 : 182))
          Divider()
        }
        VStack(spacing: 0) {
          if compactBar && !editing {
            HStack(spacing: 4) {
              navigation(wide: false, compact: true, iconsOnly: proxy.size.width < 630 || type >= .xxLarge)
              Divider().frame(height: 24)
              tools
            }.padding(.horizontal, 8)
            Divider()
          } else if !wide && !editing {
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
          if let team = bannerTeam, !editing {
            HStack {
              Menu {
                ForEach(DemoWorkspace.teams.indices, id: \.self) { index in
                  Button(DemoWorkspace.teams[index]) { Store.shared.switchDemo(to: index) }
                }
              } label: {
                Label { Text("Demo mode") + Text(verbatim: " · " + DemoWorkspace.teams[team]) }
                  icon: { Image(systemName: "person.2") }
              }.workspaceMenu()
              Spacer()
              DemoButton().buttonStyle(.borderless)
            }.font(.subheadline).padding(.horizontal, 16).background(workspaceTint.opacity(0.09))
          }
          if Store.shared.demoTeam != nil && Store.shared.vaultUnavailable {
            Text("Demo unavailable").font(.callout).foregroundStyle(.secondary)
          }
          content
            // Independent of the current page. A retained page would otherwise
            // drop its own title while it fades in. Apps never reads this.
            .environment(\.workspaceShowsPageTitle, !wide)
            .environment(\.workspaceShort, short)
            .onPreferenceChange(SearchFocusKey.self) { searchFocused = $0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          if !wide && !compactBar && !editing {
            Divider()
            HStack(spacing: 2) { navigation(wide: false) }.padding(5)
          }
        }
      }
    }
    #if os(iOS)
    .padding(.top, windowed ? 48 : 0)
    .background {
      if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .pad {
        WindowObserver(windowed: $windowed)
      }
    }
    #endif
    .background(workspaceTint.opacity(0.046))
    .task {
      sales.loadApps()
      await catalog.loadApps(using: provider.map(AppCatalog.live), prioritizeSummary: sales.prioritizeSummary)
    }
    .onAppear { if path.page != page { path.page = page } }
    .onChange(of: hideWidgets) { _ in models.dashboard.refresh() }
    .onChange(of: widgetAccent) { _ in models.dashboard.refresh() }
    .onChange(of: phaseForWidgets) { phase in
      if phase == .background { models.dashboard.refresh() }
      if phase == .active, sales.advanceReportingDay() { sales.loadApps() }
    }
    .task(id: path.widgetRequest) { openWidget() }
    .onChange(of: page) { selected in
      path.page = selected
      Haptic.selection()
      if selected == .overview || selected == .apps {
        Task { await catalog.loadApps(using: provider.map(AppCatalog.live)) }
      }
    }
    .onChange(of: path.requestedPage) { requested in
      guard let requested else { return }
      page = requested
      path.requestedPage = nil
    }
    .onChange(of: path.refreshRequest) { _ in
      if path.path.isEmpty { refreshPage() }
    }
    .onReceive(SalesEnvironment.shared.$allowsPrefetch) { sales.setPrefetchAllowed($0) }
    .background {
      if page == .overview {
        OverviewPrefetch(catalog: catalog, inbox: inbox, sales: sales)
      }
    }
    .background(DirectoryRecovery(catalog: catalog, sales: sales))
    .background(InboxLoader(catalog: catalog, sales: sales, inbox: inbox, page: page))
    .onReceive(NotificationCenter.default.publisher(for: .alertSales)) { note in
      if note.object as? String == store.connectKeyModel.id { sales.restoreAlertCache() }
    }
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

  private func openWidget() {
    guard let request = path.widgetRequest, !chartDismissing else { return }
    if chartExpanded {
      // Keep the latest request until the presenter can show another sheet.
      chartDismissing = true
      chartExpanded = false
      return
    }
    path.requestedReview = nil
    switch request.route {
    case .overview: page = .overview
    case .sales:
      // Reset the retained filter, ranking and cursor, keeping the loaded period.
      if let event = request.alert {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        if let date = formatter.date(from: event.date) {
          sales.selectedDate = date
          sales.reportRange = event.kind == .weekly ? .day7 : .day1
          sales.loadApps()
        }
      }
      salesResetID = request.id
      units = false
      page = .sales
    case .apps: page = .apps
    case .app(let id):
      page = .apps
      catalog.selectedAppID = id
      path.path.append(PathManager.Target.app(id))
    case .reviews: page = .reviews
    case let .review(app, id):
      path.requestedReview = app + "/" + id
      page = .reviews
    }
    path.widgetRequest = nil
  }

  private func refreshPage() {
    switch page {
    case .overview:
      sales.loadApps()
      Task {
        await catalog.loadApps(using: provider.map(AppCatalog.live), force: true)
        await inbox.load(catalog.inboxApps, force: true)
      }
    case .apps:
      Task { await catalog.loadApps(using: provider.map(AppCatalog.live), force: true) }
    case .sales:
      sales.loadApps()
    case .reviews:
      Task { await inbox.load(catalog.inboxApps, force: true) }
    }
  }

  private var brand: some View {
    HStack(spacing: 9) {
      CurrentMarbleIcon().frame(width: 32, height: 32)
      Text(verbatim: "ConnectUI").font(.headline)
    }
  }

  private var tools: some View {
    HStack(spacing: 2) {
      ManualButton(chapter: page.manualChapter).buttonStyle(WorkspacePress(.icon))
      Menu {
        Picker("Appearance", selection: $appearance) {
          Text("System").tag(0)
          Text("Light").tag(1)
          Text("Dark").tag(2)
        }
      } label: {
        Label("Appearance", systemImage: "circle.lefthalf.filled").labelStyle(.iconOnly)
          .foregroundStyle(.tint)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .workspaceMenu()
      .fixedSize()
      .frame(minWidth: 44, minHeight: 44)
      Button { path.openSettings() } label: {
        Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(WorkspacePress(.icon))
    }
    .foregroundStyle(.tint)
  }

  private func navigation(wide: Bool, compact: Bool = false, iconsOnly: Bool = false) -> some View {
    ForEach(WorkspacePage.allCases, id: \.self) { item in
      Button {
        guard item != page else { return }
        page = item
      } label: {
        Group {
          if iconsOnly {
            Image(systemName: item.symbol)
          } else if compact {
            ViewThatFits(in: .horizontal) {
              Label(item.name, systemImage: item.symbol).font(.subheadline).fixedSize()
              Image(systemName: item.symbol)
            }
          } else {
            let layout = wide ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout(spacing: 3))
            layout {
              Image(systemName: item.symbol).font(.body)
              Text(item.name).font(wide ? .body : .caption2).multilineTextAlignment(.center)
            }
          }
        }
        .symbolVariant(page == item ? .fill : .none)
        .fontWeight(page == item ? .semibold : .regular)
        .padding(.horizontal, wide ? 10 : 2)
        .padding(.vertical, compact ? 0 : 6)
        .frame(maxWidth: .infinity, minHeight: compact ? 44 : 46, alignment: wide ? .leading : .center)
        .foregroundStyle(page == item ? workspaceTint : Color.secondary)
        .background {
          if page == item {
            let highlight = RoundedRectangle(cornerRadius: WorkspaceRadius.control)
              .fill(workspaceTint.opacity(0.12))
            // A nil animation alone still lets the matched highlight slide.
            if reduceMotion {
              highlight.transition(.identity)
            } else {
              highlight.matchedGeometryEffect(id: "page", in: navigationSelection)
            }
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: page)
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkspacePress(.navigation))
      .help(Text(item.name))
      .accessibilityLabel(Text(item.name))
      .accessibilityAddTraits(page == item ? .isSelected : [])
    }
  }

  @ViewBuilder private var content: some View {
    #if os(iOS)
    RetainedPages(selection: page) { destination($0) }
    #else
    destination(page).modifier(PageFade()).id(page)
    #endif
  }

  @ViewBuilder private func destination(_ target: WorkspacePage) -> some View {
    switch target {
    case .overview: OverviewView(catalog: catalog, sales: sales, inbox: inbox, page: $page, units: $units)
    case .apps: AppsListView(viewModel: catalog, active: page == .apps)
    case .sales:
      ReportView(viewModel: sales, catalog: catalog, units: $units, expanded: $chartExpanded) {
        chartDismissing = false
        openWidget()
      }
      .id(salesResetID)
    case .reviews: InboxView(catalog: catalog, inbox: inbox, active: page == .reviews)
    }
  }
}

// Fade a newly inserted page once. Changes inside the page stay unanimated.
private struct PageFade: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shown = false

  func body(content: Content) -> some View {
    content
      .opacity(shown || reduceMotion ? 1 : 0)
      .onAppear {
        guard !shown else { return }
        if reduceMotion { shown = true }
        else { withAnimation(.easeOut(duration: 0.16)) { shown = true } }
      }
  }
}

#if os(iOS)
// Keep visited tabs in their original slots. The account session owns the
// workspace, so changing credentials also drops all retained view state.
private struct RetainedPages<Content: View>: View {
  let selection: WorkspacePage
  let content: (WorkspacePage) -> Content
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var visited: Set<WorkspacePage> = [.overview]

  var body: some View {
    ZStack {
      ForEach(WorkspacePage.allCases, id: \.self) { item in
        let visible = item == selection
        if visible || visited.contains(item) {
          content(item)
            .modifier(PageFade())
            .opacity(visible ? 1 : 0)
            // Hide the old page at once so two pages never overlap.
            .animation(visible && !reduceMotion ? .easeOut(duration: 0.16) : nil, value: visible)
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

  private struct Input: Equatable {
    let available: Bool
    let ticket: UUID?
  }

  var body: some View {
    let input = Input(available: phase == .active && network.online, ticket: catalog.recoveryID)
    Color.clear
      .task(id: input.available) { await sales.maintainRates(online: input.available) }
      .onAppear { catalog.updateRecovery(available: input.available, sales: sales) }
      .onChange(of: input) { catalog.updateRecovery(available: $0.available, sales: sales) }
      .onDisappear { catalog.updateRecovery(available: false, sales: sales) }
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

  private struct LoadID: Equatable {
    let inbox: ObjectIdentifier
    let apps: [String]
  }

  var body: some View {
    let apps = catalog.waitingForSummary ? [] : catalog.inboxApps
    Color.clear
      .task(id: LoadID(inbox: ObjectIdentifier(inbox), apps: apps.map { $0.0 })) {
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

// Scope feedback to the control. Never animate a transaction containing a
// catalog reload, chart update or a change of account.
struct WorkspacePress: ButtonStyle {
  // Small targets need a deeper scale to read as pressed. Icons and
  // navigation have no fill of their own, so they show one on hover.
  enum Level {
    case card, navigation, control, icon

    var scale: CGFloat {
      switch self {
      case .card: return 0.986
      case .navigation: return 0.97
      case .control: return 0.94
      case .icon: return 0.9
      }
    }

    var fills: Bool { self == .icon || self == .navigation }
  }

  private let level: Level

  init(_ level: Level = .card) { self.level = level }

  func makeBody(configuration: Configuration) -> some View {
    PressBody(configuration: configuration, level: level)
  }

  private struct PressBody: View {
    let configuration: ButtonStyleConfiguration
    let level: Level
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    private var fill: Double {
      guard level.fills, enabled else { return 0 }
      return configuration.isPressed ? 0.12 : (hovering ? 0.07 : 0)
    }

    private var motion: Animation? {
      if reduceMotion { return nil }
      return configuration.isPressed ? .easeOut(duration: 0.08) : .spring(response: 0.3, dampingFraction: 0.65)
    }

    var body: some View {
      configuration.label
        .opacity(configuration.isPressed ? 0.72 : 1)
        .background {
          // Follow the label color, which is white on the sales card.
          RoundedRectangle(cornerRadius: WorkspaceRadius.control)
            .fill(HierarchicalShapeStyle.primary.opacity(fill))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
        }
        .scaleEffect(configuration.isPressed && !reduceMotion ? level.scale : 1)
        .animation(motion, value: configuration.isPressed)
        .onHover { hovering = $0 }
    }
  }
}

extension AnyTransition {
  static var controlSwap: AnyTransition { .opacity.combined(with: .scale(scale: 0.7)) }
}

private struct SearchFocusKey: PreferenceKey {
  static var defaultValue: Bool { false }
  static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct WorkspaceSearch: View {
  let title: LocalizedStringKey
  @Binding var text: String
  let focus: FocusState<Bool>.Binding
  @Environment(\.workspaceTint) private var tint
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  // A trailing button already includes its own margin.
  private var trailing: CGFloat {
    #if os(iOS)
    text.isEmpty && !focus.wrappedValue ? 12 : 0
    #else
    text.isEmpty ? 12 : 0
    #endif
  }

  private var motion: Animation? { reduceMotion ? nil : .easeOut(duration: 0.15) }

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField(title, text: $text)
        .textFieldStyle(.plain)
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .focused(focus)
        .submitLabel(.done)
        .onSubmit { focus.wrappedValue = false }
        #if os(iOS)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        #else
        .onExitCommand {
          if text.isEmpty { focus.wrappedValue = false } else { text = "" }
        }
        #endif
      if !text.isEmpty {
        Button { text = "" } label: {
          Label("Clear search", systemImage: "xmark.circle.fill")
            .labelStyle(.iconOnly).foregroundStyle(.secondary)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(WorkspacePress(.icon))
        .transition(.controlSwap)
      }
      #if os(iOS)
      if focus.wrappedValue {
        Button { focus.wrappedValue = false } label: {
          Label("Done", systemImage: "keyboard.chevron.compact.down").labelStyle(.iconOnly)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(WorkspacePress(.icon))
        .transition(.controlSwap)
      }
      #endif
    }
    .preference(key: SearchFocusKey.self, value: focus.wrappedValue)
    .padding(.leading, 12).padding(.trailing, trailing)
    .frame(minHeight: 44)
    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: WorkspaceRadius.control))
    .overlay {
      RoundedRectangle(cornerRadius: WorkspaceRadius.control)
        .strokeBorder(focus.wrappedValue ? tint : .clear, lineWidth: 1.5)
        .allowsHitTesting(false)
    }
    .animation(motion, value: text.isEmpty)
    .animation(motion, value: focus.wrappedValue)
  }
}

struct WorkspaceRefresh: View {
  var loading: Bool
  var title: LocalizedStringKey = "Refresh"
  let action: () -> Void
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: action) {
      ZStack {
        if loading {
          ProgressView().controlSize(.small).transition(.controlSwap)
        } else {
          Image(systemName: "arrow.clockwise").foregroundStyle(.tint)
            .opacity(enabled ? 1 : 0.4)
            .transition(.controlSwap)
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: loading)
      .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(WorkspacePress(.icon))
    .accessibilityLabel(Text(title)).help(Text(title))
    .disabled(loading)
  }
}

// Use the control's ideal width to decide when its localized segments fit.
struct WorkspacePicker<Selection: Hashable, Options: View>: View {
  @Environment(\.dynamicTypeSize) private var type
  private let title: LocalizedStringKey
  @Binding private var selection: Selection
  private let options: Options

  init(_ title: LocalizedStringKey, selection: Binding<Selection>, @ViewBuilder options: () -> Options) {
    self.title = title
    _selection = selection
    self.options = options()
  }

  var body: some View {
    let picker = Picker(title, selection: $selection) { options }.labelsHidden()
    ViewThatFits(in: .horizontal) {
      if type < .xxLarge {
        picker.pickerStyle(.segmented)
      }
      HStack {
        Text(title).accessibilityHidden(true)
        Spacer(minLength: 8)
        picker.pickerStyle(.menu)
      }.frame(minHeight: 44)
    }
  }
}
