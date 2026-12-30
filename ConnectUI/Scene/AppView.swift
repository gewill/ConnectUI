import AppStoreConnect_Swift_SDK
import SwiftUI

struct AppView: View {
  private enum Section { case versions, reviews }
  @StateObject private var viewModel: AppViewModel
  @StateObject private var reviews: ReviewFeed
  @State private var section: Section = .versions
  @State private var reviewFilter = ReviewFilter()
  @FocusState private var searchingReviews: Bool
  #if os(iOS)
  @Environment(\.verticalSizeClass) private var verticalSize
  #endif
  private var collapseHeader: Bool {
    #if os(iOS)
    section == .reviews && verticalSize == .compact && searchingReviews
    #else
    false
    #endif
  }
  private let embedded: Bool

  init(appId: String, cachedApp: AppModel? = nil, embedded: Bool = false, showReviews: Bool = false) {
    _section = State(initialValue: showReviews ? .reviews : .versions)
    self.embedded = embedded
    _viewModel = StateObject(wrappedValue: AppViewModel(appId: appId, cachedApp: cachedApp))
    _reviews = StateObject(wrappedValue: Store.shared.reviewInbox().detail(for: appId))
  }

  private var name: String {
    viewModel.app?.attributes?.name ?? viewModel.cachedName ?? viewModel.appId
  }

  var body: some View {
    GeometryReader { proxy in
      VStack(spacing: 0) {
        VStack(alignment: .leading, spacing: proxy.size.height > 420 ? 18 : 8) {
          if proxy.size.height > 420 {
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
            Picker("App details", selection: $section) {
              Text("Versions").tag(Section.versions)
              Text("Customer Reviews").tag(Section.reviews)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            ManualButton(chapter: section == .reviews ? .reviews : .apps)
          }
        }
        .frame(maxWidth: 720, alignment: .leading)
        .padding(16)
        .frame(height: collapseHeader ? 0 : nil, alignment: .top)
        .clipped()
        .accessibilityHidden(collapseHeader)
        .allowsHitTesting(!collapseHeader)
        Divider()
        switch section {
        case .versions:
          ScrollView {
            versionContent(showIdentifiers: proxy.size.height <= 420)
              .frame(maxWidth: 720)
              .padding(16)
              .frame(maxWidth: .infinity)
          }
        case .reviews:
          CustomerReviewsView(feed: reviews, filter: $reviewFilter, searchFocus: $searchingReviews, compactSearch: collapseHeader)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .navigationTitle(embedded ? Text("") : Text("App details"))
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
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
      if let error = viewModel.loadError {
        RetryNotice(message: error, retry: viewModel.loadApps)
      }
      HStack {
        Text("Version Information").font(.headline)
        Spacer()
        if viewModel.isLoading {
          ProgressView().controlSize(.small)
        } else {
          Button(action: viewModel.loadApps) {
            Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
              .frame(minWidth: 32, minHeight: 32)
          }
          .buttonStyle(.plain)
        }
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
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16))
      } else if !viewModel.isLoading && viewModel.loadError == nil {
        Text("No version information available.").foregroundStyle(.secondary)
      }
      if let url = viewModel.versionsByPlatform.storeURL(appID: viewModel.appId) {
        Link(destination: url) {
          Label("View on App Store", systemImage: "arrow.up.right.square")
        }
        .buttonStyle(.bordered)
      }
    }
  }
}
