import AppStoreConnect_Swift_SDK
import SwiftUI

struct AppView: View {
  private enum Section { case versions, reviews }
  @StateObject private var viewModel: AppViewModel
  @StateObject private var reviews: ReviewFeed
  @State private var section: Section = .versions
  @State private var reviewFilter = ReviewFilter()
  @FocusState private var searchingReviews: Bool
  @EnvironmentObject private var path: PathManager
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  private let embedded: Bool
  private let active: Bool

  init(appId: String, cachedApp: AppModel? = nil, embedded: Bool = false, active: Bool = true, showReviews: Bool = false) {
    _section = State(initialValue: showReviews ? .reviews : .versions)
    self.embedded = embedded
    self.active = active
    _viewModel = StateObject(wrappedValue: AppViewModel(appId: appId, cachedApp: cachedApp))
    _reviews = StateObject(wrappedValue: Store.shared.reviewInbox().detail(for: appId))
  }

  #if os(iOS)
  @Environment(\.verticalSizeClass) private var verticalSize
  #endif

  private var name: String {
    viewModel.app?.attributes?.name ?? viewModel.cachedName ?? viewModel.appId
  }

  var body: some View {
    GeometryReader { proxy in
      #if os(iOS)
      let collapseHeader = section == .reviews && searchingReviews && proxy.size.height < 390
      #else
      let collapseHeader = false
      #endif
      let showIdentity = proxy.size.height > 460 && proxy.size.width >= 340
      VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: showIdentity ? 18 : 8) {
          if showIdentity {
            HStack(spacing: 14) {
              AppArtwork(name: name, image: viewModel.appIcon, size: embedded ? 64 : 54)
              VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name).font(.title2.bold()).lineLimit(2)
                identifiers
              }
              .textSelection(.enabled)
            }
          } else {
            Text(verbatim: name).font(.headline).lineLimit(1)
          }
          HStack {
            WorkspacePicker("App details", selection: $section) {
              Text("Versions").tag(Section.versions)
              Text("Customer Reviews").tag(Section.reviews)
            }
            ManualButton(chapter: section == .reviews ? .reviews : .apps)
              .buttonStyle(WorkspacePress(.icon)).foregroundStyle(.tint)
          }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, showIdentity ? 16 : 6)
        .frame(height: collapseHeader ? 0 : nil, alignment: .top)
        .clipped()
        .accessibilityHidden(collapseHeader)
        .allowsHitTesting(!collapseHeader)
        Divider()
        ZStack {
          switch section {
          case .versions:
            ScrollView {
              versionContent(showIdentifiers: !showIdentity)
                .frame(maxWidth: 720)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
          case .reviews:
            CustomerReviewsView(feed: reviews, filter: $reviewFilter, searchFocus: $searchingReviews, compactSearch: collapseHeader)
          }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: section)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .onChange(of: active) { if !$0 { searchingReviews = false } }
    .onChange(of: path.refreshRequest) { _ in
      guard !embedded else { return }
      switch section {
      case .versions: viewModel.loadApps()
      case .reviews: Task { await reviews.load() }
      }
    }
    .onChange(of: path.searchRequest) { _ in
      guard !embedded else { return }
      section = .reviews
      // The field has to exist before it can take focus.
      DispatchQueue.main.async { searchingReviews = true }
    }
    .navigationTitle(embedded ? Text("") : Text("App details"))
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(!embedded && searchingReviews && verticalSize == .compact ? .hidden : .automatic, for: .navigationBar)
    #endif
    .task {
      // Avoid starting a request for every intermediate search match.
      if embedded { try? await Task.sleep(nanoseconds: 250_000_000) }
      guard !Task.isCancelled else { return }
      viewModel.load()
    }
  }

  private var identifiers: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(verbatim: viewModel.app?.attributes?.bundleID ?? viewModel.cachedBundleID ?? "")
        .font(.subheadline).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Text("App ID · \(viewModel.appId)").font(.caption).foregroundStyle(.secondary)
    }
    .textSelection(.enabled)
  }

  private func versionContent(showIdentifiers: Bool) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      if showIdentifiers { identifiers }
      if let error = viewModel.loadError, !embedded || Store.shared.connectKeyModel.hasAccount {
        RetryNotice(message: error, retry: viewModel.loadApps)
      }
      HStack {
        Text("Version Information").font(.headline)
        Spacer()
        WorkspaceRefresh(loading: viewModel.isLoading, action: viewModel.loadApps)
      }
      let platforms = PlatformType.allCases.filter { viewModel.versionsByPlatform[$0] != nil }
      if !platforms.isEmpty {
        VStack(spacing: 0) {
          ForEach(platforms, id: \.self) { platform in
            if let info = viewModel.versionsByPlatform[platform] {
              if platform != platforms.first { Divider() }
              VersionInfoRow(platform: platform, info: info).padding(.vertical, 6)
            }
          }
        }
        .padding(.horizontal, 14)
        .noticeSurface()
      } else if !viewModel.isLoading && viewModel.loadError == nil {
        Text("No version information available.").foregroundStyle(.secondary)
      }
      if Store.shared.demoTeam == nil, let url = viewModel.versionsByPlatform.storeURL(appID: viewModel.appId) {
        Link(destination: url) {
          Label("View on App Store", systemImage: "arrow.up.right.square")
        }
        .buttonStyle(.bordered)
      }
    }
  }
}
