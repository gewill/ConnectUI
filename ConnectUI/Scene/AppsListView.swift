//
//  AppsListView.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AppStoreConnect_Swift_SDK
import RealmSwift
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct AppsListView: View {
  @StateObject private var viewModel: AppsListViewModel

  init(realm: Realm, accountID: String) {
    _viewModel = StateObject(wrappedValue: AppsListViewModel(realm: realm, accountID: accountID))
  }

  @EnvironmentObject var pathManager: PathManager
  @State private var isPortrait = true
  @State private var isPhone = false
  @State private var refreshID = 0

  var body: some View {
    Group {
      if viewModel.appModels.isEmpty {
        emptyStateView
      } else {
        scrollViewContent
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .safeAreaInset(edge: .top) {
      if let error = viewModel.loadError {
        RetryNotice(message: error, retry: loadApps)
      }
    }
    .searchable(text: $viewModel.searchText, prompt: "Search apps")
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          loadApps()
        } label: {
          Image(systemName: "arrow.clockwise")
            .rotationEffect(.degrees(viewModel.isLoading ? 360 : 0))
            .animation(viewModel.isLoading ? .linear(duration: 1).repeatForever(autoreverses: false) : .default, value: viewModel.isLoading)
        }
        .disabled(viewModel.isLoading)
      }
    }
    .overlay {
      if viewModel.isLoading {
        ProgressView()
          .background(.ultraThickMaterial)
          .cornerRadius(16)
      }
    }
    .task(id: refreshID) {
      await refresh()
    }
  }

  private func loadApps() {
    refreshID += 1
  }

  private func refresh() async {
    await viewModel.loadApps(using: provider.map(AppCatalog.live))
  }

  // MARK: - Views

  private var emptyStateView: some View {
    VStack(spacing: 16) {
      Image(systemName: "app.badge")
        .font(.system(size: 48))
        .foregroundColor(.accentColor)

      Text("No Apps Found")
        .font(.headline)
    }
  }

  private var scrollViewContent: some View {
    ScrollView {
      if isPhone && isPortrait {
        // Single column, full width for iPhone portrait only
        LazyVStack(spacing: 14) {
          ForEach(viewModel.filteredApps) { app in
            appCard(for: app)
          }
        }
        .padding()
      } else {
        // Multi-column grid for iPad or landscape
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 320, maximum: 400), spacing: 14)],
          spacing: 14
        ) {
          ForEach(viewModel.filteredApps) { app in
            appCard(for: app)
          }
        }
        .padding()
      }
    }
    .refreshable {
      await refresh()
    }
    .onAppear {
      updateOrientation()
    }
#if !os(macOS)
    .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
      updateOrientation()
    }
#endif
  }

  private func updateOrientation() {
#if !os(macOS)
    let orientation = UIDevice.current.orientation
    if orientation.isPortrait || orientation.isLandscape {
      isPortrait = orientation.isPortrait
    }
    isPhone = UIDevice.current.userInterfaceIdiom == .phone
#endif
  }

  private func appCard(for app: AppModel) -> some View {
    Button {
      pathManager.path.append(PathManager.Target.app(app.appId))
    } label: {
      HStack(spacing: 12) {
        // App Icon
        Group {
          if let icon = viewModel.appIcons[app.appId] {
#if os(macOS)
            Image(nsImage: icon)
              .resizable()
              .aspectRatio(contentMode: .fill)
#else
            Image(uiImage: icon)
              .resizable()
              .aspectRatio(contentMode: .fill)
#endif
          } else {
            // Placeholder with gradient
            Rectangle()
              .fill(
                LinearGradient(
                  colors: [
                    Color.blue.opacity(0.7),
                    Color.purple.opacity(0.7)
                  ],
                  startPoint: .topLeading,
                  endPoint: .bottomTrailing
                )
              )
          }
        }
        .frame(width: 100, height: 100)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.1), radius: 6, x: 0, y: 3)

        // App Info
        VStack(alignment: .leading, spacing: 6) {
          Text(app.name)
            .font(.system(size: 16, weight: .semibold))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)

          Text(app.sku)
            .font(.system(size: 12))
            .foregroundColor(.secondary)
            .lineLimit(1)

          // Platform Versions with VersionInfoRow
          VStack(alignment: .leading, spacing: 8) {
            ForEach(PlatformType.allCases, id: \.self) { platform in
              if let versionInfo = viewModel.versionDetails[app.appId]?[platform] {
                VersionInfoRow(
                  platform: platform,
                  liveVersion: versionInfo.liveVersion,
                  upcomingVersion: versionInfo.upcomingVersion,
                  stateKey: versionInfo.stateKey
                )
                .allowsHitTesting(false)
              }
            }
          }
        }
      }
      .padding(14)
      .background(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .fill(.background)
          .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
          .strokeBorder(
            LinearGradient(
              colors: [Color.gray.opacity(0.1), Color.gray.opacity(0.05)],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            ),
            lineWidth: 1
          )
      )
    }
    .buttonStyle(.plain)
  }
}

struct RetryNotice: View {
  let message: LocalizedStringKey
  let retry: () -> Void

  var body: some View {
    HStack {
      Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer()
      Button("Retry", action: retry).fixedSize()
    }
    .padding()
    .background(.regularMaterial)
  }
}

#if DEBUG
#Preview {
  if let realm = RealmProvider.preview {
    AppsListView(realm: realm, accountID: "preview")
      .environmentObject(Store.shared)
      .environmentObject(PathManager())
  }
}
#endif
