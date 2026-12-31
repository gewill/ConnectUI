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
    sales = ReportViewModel(realm: realm)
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
  @State private var searchFocused = false
  @Namespace private var navigationSelection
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
          content
            .environment(\.workspaceShowsPageTitle, !wide && page != .apps)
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
    .onChange(of: hideWidgets) { _ in models.dashboard.refresh() }
    .onChange(of: widgetAccent) { _ in models.dashboard.refresh() }
    .onChange(of: phaseForWidgets) { phase in
      if phase == .background { models.dashboard.refresh() }
    }
    .task(id: path.widgetRequest) {
      guard let request = path.widgetRequest else { return }
      path.requestedReview = nil
      switch request.route {
      case .overview: page = .overview
      case .sales: page = .sales; units = false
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
      ManualButton(chapter: page.manualChapter).buttonStyle(WorkspacePress())
      Menu {
        Picker("Appearance", selection: $appearance) {
          Text("System").tag(0)
          Text("Light").tag(1)
          Text("Dark").tag(2)
        }
      } label: {
        Label("Appearance", systemImage: "circle.lefthalf.filled").labelStyle(.iconOnly)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .fixedSize()
      .frame(minWidth: 44, minHeight: 44)
      Button { path.path.append(PathManager.Target.settingsView) } label: {
        Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }.buttonStyle(WorkspacePress())
    }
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
        .fontWeight(page == item ? .semibold : .regular)
        .padding(.horizontal, wide ? 10 : 2)
        .padding(.vertical, compact ? 0 : 6)
        .frame(maxWidth: .infinity, minHeight: compact ? 44 : 46, alignment: wide ? .leading : .center)
        .foregroundStyle(page == item ? workspaceTint : Color.secondary)
        .background {
          if page == item {
            RoundedRectangle(cornerRadius: 12)
              .fill(workspaceTint.opacity(0.12))
              .matchedGeometryEffect(id: "page", in: navigationSelection)
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: page)
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkspacePress())
      .help(Text(item.name))
      .accessibilityLabel(Text(item.name))
      .accessibilityAddTraits(page == item ? .isSelected : [])
    }
  }

  @ViewBuilder private var content: some View {
    #if os(iOS)
    RetainedPages(selection: page) { destination($0) }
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
            .opacity(visible ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: visible)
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

// Scope feedback to the control. Never animate a transaction containing a
// catalog reload, chart update or a change of account.
struct WorkspacePress: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .opacity(configuration.isPressed ? 0.72 : 1)
      .scaleEffect(configuration.isPressed && !reduceMotion ? 0.986 : 1)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
  }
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
        #endif
      if !text.isEmpty {
        Button { text = "" } label: {
          Label("Clear search", systemImage: "xmark.circle.fill")
            .labelStyle(.iconOnly).foregroundStyle(.secondary)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(WorkspacePress())
      }
      #if os(iOS)
      if focus.wrappedValue {
        Button { focus.wrappedValue = false } label: {
          Label("Done", systemImage: "keyboard.chevron.compact.down").labelStyle(.iconOnly)
            .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
      #endif
    }
    .preference(key: SearchFocusKey.self, value: focus.wrappedValue)
    .padding(.leading, 12).padding(.trailing, text.isEmpty ? 12 : 0)
    .frame(minHeight: 44)
    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12).strokeBorder(focus.wrappedValue ? tint : .clear, lineWidth: 1.5)
        .allowsHitTesting(false)
    }
  }
}

struct WorkspaceRefresh: View {
  var loading: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      ZStack {
        if loading { ProgressView().controlSize(.small) }
        else { Image(systemName: "arrow.clockwise").foregroundStyle(.tint) }
      }
      .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(WorkspacePress()).accessibilityLabel("Refresh").disabled(loading)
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
