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

  private var iconTask: Task<Void, Never>?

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
    if let cachedBundleID { loadAppIcon(bundle: cachedBundleID) }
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
        if let bundle = response.data.attributes?.bundleID, bundle != cachedBundleID {
          loadAppIcon(bundle: bundle)
        }
        let versions = try await provider.versions(for: appId)
        versionsByPlatform = versions
        if let cachedApp, !cachedApp.isInvalidated, cachedApp.accountID == accountID {
          try cachedApp.saveVersions(versions)
        }
      } catch {
        loadError = "Could not refresh app details."
      }
    }
  }

  @MainActor
  private func loadAppIcon(bundle: String) {
    iconTask?.cancel()
    let request = IconRequest(id: appId, bundle: bundle)
    iconTask = Task(priority: .utility) { [weak self] in
      await AppIconCache.shared.load([request]) { [weak self] batch in
        guard let data = batch[request], !Task.isCancelled else { return }
        self?.appIcon = PlatformImage(data: data)
      }
    }
  }
}
