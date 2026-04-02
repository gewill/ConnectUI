//
//  AppsListView.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AppStoreConnect_Swift_SDK
import SwiftUI

struct AppsListView: View {
  @ObservedObject var viewModel = AppsListViewModel()
  @State private var isPortrait = true

  var body: some View {
    NavigationView {
      ScrollView {
        LazyVGrid(
          columns: columns,
          spacing: 14
        ) {
          ForEach(viewModel.apps) { app in
            appCard(for: app)
          }
        }
        .padding()
      }
      .refreshable {
        viewModel.loadApps()
      }
      .navigationTitle("List of Apps")
    }
    .onAppear {
      if viewModel.apps.isEmpty {
        viewModel.loadApps()
      }
      updateOrientation()
    }
    .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
      updateOrientation()
    }
  }

  private func updateOrientation() {
    let orientation = UIDevice.current.orientation
    if orientation.isPortrait {
      isPortrait = true
    } else if orientation.isLandscape {
      isPortrait = false
    }
  }

  private var columns: [GridItem] {
#if os(iOS)
    // iPhone portrait: single column, maximize width
    if UIDevice.current.userInterfaceIdiom == .phone && isPortrait {
      return [GridItem(.flexible(), spacing: 14)]
    }
#endif
    return [GridItem(.adaptive(minimum: 280, maximum: 350), spacing: 14)]
  }

  private func appCard(for app: AppStoreConnect_Swift_SDK.App) -> some View {
    Button {
      // Navigate to app detail
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        Text(app.attributes?.name ?? "Unknown")
          .font(.headline)
          .lineLimit(2)
          .frame(maxWidth: .infinity, alignment: .leading)

        Text(app.attributes?.sku ?? "Unknown SKU")
          .font(.subheadline)
          .foregroundColor(.secondary)
          .lineLimit(1)

        Text(app.attributes?.bundleID ?? "")
          .font(.caption)
          .foregroundColor(.secondary)
      }
      .padding()
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        RoundedRectangle(cornerRadius: 12)
          .fill(.background)
          .shadow(color: .black.opacity(0.05), radius: 8, x: 0, y: 3)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 12)
          .strokeBorder(Color.gray.opacity(0.1), lineWidth: 1)
      )
    }
    .buttonStyle(.plain)
  }
}

struct ContentView_Previews: PreviewProvider {
  static var previews: some View {
    AppsListView()
  }
}
