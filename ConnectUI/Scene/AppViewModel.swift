//
//  AppViewModel.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AppStoreConnect_Swift_SDK
import Foundation
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - App ViewModel

final class AppViewModel: ObservableObject {
  @Published var app: AppStoreConnect_Swift_SDK.App?
  @Published var appIcon: PlatformImage?
  @Published var isLoading = false

  // Version data by platform
  @Published var versionsByPlatform: PlatformVersions = [:]

  @Published var loadError: LocalizedStringKey?
  let appId: String
  let cachedName: String?
  let cachedBundleID: String?
  private let cachedApp: AppModel?
  private let accountID: String?

  private lazy var iconCache = AppIconCache.shared

  @MainActor
  init(appId: String, cachedApp: AppModel? = nil) {
    self.appId = appId
    self.cachedApp = cachedApp
    cachedName = cachedApp?.name
    cachedBundleID = cachedApp?.bundleID
    if let data = cachedApp?.iconData { appIcon = PlatformImage(data: data) }
    self.accountID = cachedApp?.accountID
    versionsByPlatform = cachedApp?.cachedVersions ?? [:]
  }

  @MainActor
  func loadApps() {
    guard !isLoading else { return }
    guard let provider else {
      loadError = "Connect your API key to see your apps"
      return
    }
    isLoading = true
    loadError = nil
    Task {
      defer { isLoading = false }
      do {
        let response = try await provider.request(APIEndpoint.v1.apps.id(appId).get())
        app = response.data
        async let icon: Void = loadAppIcon(app: response.data)
        let versions = try await provider.versions(for: appId)
        versionsByPlatform = versions
        if let cachedApp, !cachedApp.isInvalidated, cachedApp.accountID == accountID {
          try cachedApp.saveVersions(versions)
        }
        await icon
      } catch {
        loadError = "Could not refresh app details."
      }
    }
  }

  private func loadAppIcon(app: AppStoreConnect_Swift_SDK.App) async {
    let bundleID = app.attributes?.bundleID ?? ""

    if let cachedIcon = iconCache.getIcon(for: bundleID) {
      await self.updateIcon(cachedIcon)
      return
    }

    do {
      let itunesURL = "https://itunes.apple.com/lookup?bundleId=\(bundleID)&limit=1"
      guard let url = URL(string: itunesURL) else { return }

      // Configure session with timeout
      let sessionConfig = URLSessionConfiguration.default
      sessionConfig.timeoutIntervalForRequest = 10
      sessionConfig.timeoutIntervalForResource = 30
      let session = URLSession(configuration: sessionConfig)

      let (data, _) = try await session.data(from: url)

      struct iTunesResponse: Codable {
        let results: [iTunesResult]
      }

      struct iTunesResult: Codable {
        let artworkUrl512: String?
      }

      if let response = try? JSONDecoder().decode(iTunesResponse.self, from: data),
         let artworkURL = response.results.first?.artworkUrl512,
         let iconURL = URL(string: artworkURL) {

        // Download icon with timeout handling
        let iconSessionConfig = URLSessionConfiguration.default
        iconSessionConfig.timeoutIntervalForRequest = 10
        iconSessionConfig.timeoutIntervalForResource = 30
        let iconSession = URLSession(configuration: iconSessionConfig)

        let (iconData, _) = try await iconSession.data(from: iconURL)
        if let image = PlatformImage(data: iconData) {
          iconCache.saveIcon(image, for: bundleID)
          await self.updateIcon(image)
        }
      }
    } catch {
      print("Failed to load icon: \(error.localizedDescription)")
    }
  }

  @MainActor
  private func updateIcon(_ image: PlatformImage) {
    self.appIcon = image
  }
}
