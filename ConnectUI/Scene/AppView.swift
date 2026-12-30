import AppStoreConnect_Swift_SDK
import SwiftUI

struct AppView: View {
  private enum Section { case versions, reviews }
  @StateObject private var viewModel: AppViewModel
  @StateObject private var reviews: ReviewFeed
  @State private var section: Section = .versions

  init(appId: String, cachedApp: AppModel? = nil) {
    _viewModel = StateObject(wrappedValue: AppViewModel(appId: appId, cachedApp: cachedApp))
    _reviews = StateObject(wrappedValue: ReviewFeed(appID: appId, api: provider))
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("App details", selection: $section) {
        Text("Versions").tag(Section.versions)
        Text("Customer Reviews").tag(Section.reviews)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .frame(maxWidth: 480)
      .padding()
      Divider()
      switch section {
      case .versions:
        ScrollView {
          versionContent
            .frame(maxWidth: 680)
            .padding()
            .frame(maxWidth: .infinity)
        }
      case .reviews:
        CustomerReviewsView(feed: reviews)
      }
    }
    .navigationTitle(viewModel.app?.attributes?.name ?? viewModel.cachedName ?? viewModel.appId)
    .onAppear { viewModel.loadApps() }
  }

  private var versionContent: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 14) {
        Group {
          if let icon = viewModel.appIcon {
            #if os(macOS)
            Image(nsImage: icon).resizable()
            #else
            Image(uiImage: icon).resizable()
            #endif
          } else {
            Image(systemName: "app.dashed").font(.largeTitle).foregroundStyle(.secondary)
          }
        }
        .frame(width: 60, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        VStack(alignment: .leading, spacing: 4) {
          Text(viewModel.app?.attributes?.name ?? viewModel.cachedName ?? viewModel.appId)
            .font(.title2.bold())
          Text(viewModel.app?.attributes?.bundleID ?? viewModel.cachedBundleID ?? "")
            .foregroundStyle(.secondary)
          Text("App ID · \(viewModel.appId)").font(.caption)
        }
        .textSelection(.enabled)
      }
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
          }
        }
      }
      ForEach(PlatformType.allCases, id: \.self) { platform in
        if let info = viewModel.versionsByPlatform[platform] {
          VersionInfoRow(platform: platform, liveVersion: info.liveVersion,
                         upcomingVersion: info.upcomingVersion, stateKey: info.stateKey)
        }
      }
      if viewModel.versionsByPlatform.isEmpty && !viewModel.isLoading && viewModel.loadError == nil {
        Text("No version information available.").foregroundStyle(.secondary)
      }
      if viewModel.versionsByPlatform.values.contains(where: { $0.liveVersion != nil }),
         let url = URL(string: "https://apps.apple.com/app/id\(viewModel.appId)") {
        Link(destination: url) {
          Label("View on App Store", systemImage: "arrow.up.right.square")
        }
      }
    }
  }
}
