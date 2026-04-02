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
  @ObservedObject var viewModel = AppsListViewModel()
  @EnvironmentObject var store: Store
  @EnvironmentObject var pathManager: PathManager
  @State private var isPortrait = false
  @State private var isPhone = false

  var body: some View {
    Group {
      if viewModel.appModels.isEmpty {
        emptyStateView
      } else {
        scrollViewContent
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
    .onAppear {
      if viewModel.appModels.isEmpty {
        loadApps()
      }
    }
  }

  private func loadApps() {
    Task {
      try? await viewModel.loadApps()
    }
  }

  // MARK: - Views

  private var emptyStateView: some View {
    VStack(spacing: 16) {
      Image(systemName: "app.badge")
        .font(.system(size: 48))
        .foregroundColor(.accentColor)

      Text("No Apps Found")
        .font(.headline)

      Text("Connect your API key to see your apps")
        .font(.subheadline)
        .foregroundColor(.secondary)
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
      Task {
        try? await viewModel.loadApps()
      }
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
    isPortrait = orientation.isPortrait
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

          // Platform Versions
          HStack(spacing: 6) {
            if let iosVersion = viewModel.latestVersions[app.appId]?[.iOS] {
              VersionBadge(platform: .iOS, version: iosVersion)
            }
            if let macVersion = viewModel.latestVersions[app.appId]?[.mac] {
              VersionBadge(platform: .mac, version: macVersion)
            }
            if let tvVersion = viewModel.latestVersions[app.appId]?[.appleTV] {
              VersionBadge(platform: .appleTV, version: tvVersion)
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

  private func VersionBadge(platform: PlatformType, version: String) -> some View {
    HStack(spacing: 2) {
      Image(systemName: platformIcon(for: platform))
        .font(.system(size: 9, weight: .medium))
      Text(version)
        .font(.system(size: 9, weight: .medium))
    }
    .foregroundColor(.secondary)
    .padding(.horizontal, 5)
    .padding(.vertical, 2)
    .background(
      Capsule()
        .fill(platformColor(for: platform).opacity(0.15))
    )
  }

  private func platformIcon(for platform: PlatformType) -> String {
    switch platform {
    case .iOS: return "iphone"
    case .mac: return "desktopcomputer"
    case .appleTV: return "appletv"
    }
  }

  private func platformColor(for platform: PlatformType) -> Color {
    switch platform {
    case .iOS: return .blue
    case .mac: return .purple
    case .appleTV: return .pink
    }
  }
}

struct ContentView_Previews: PreviewProvider {
  static var previews: some View {
    AppsListView()
  }
}
