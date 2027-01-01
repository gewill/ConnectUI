//
//  AppViewModel.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AppStoreConnect_Swift_SDK
import Foundation
import RealmSwift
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
  private let accountID: String
  private let sessionID: UUID

  private var iconTask: Task<Void, Never>?

  @MainActor
  init(appId: String, cachedApp: AppModel? = nil) {
    self.appId = appId
    self.cachedApp = cachedApp
    cachedName = cachedApp?.name
    cachedBundleID = cachedApp?.bundleID
    if let data = cachedApp?.iconData { appIcon = PlatformImage(data: data) }
    accountID = store.connectKeyModel.id
    sessionID = store.sessionID
    versionsByPlatform = cachedApp?.cachedVersions ?? [:]
  }

  @MainActor func loadApps() { load(force: true) }

  @MainActor func load(force: Bool = false) {
    guard store.demoTeam == nil, !isLoading, store.sessionID == sessionID else { return }
    if let cachedBundleID { loadAppIcon(bundle: cachedBundleID, force: force) }
    guard let provider else {
      loadError = "Connect your API key to see your apps"
      return
    }
    let cache = store.catalogFreshness
    if !force, !UserDefaults.standard.bool(forKey: UserDefaultsKeys.requestDataIgnoreCaches.rawValue),
       let cachedApp, cache.detailIsFresh(cachedApp, account: accountID, at: Date()),
       let versions = cachedApp.cachedVersions {
      if versionsByPlatform != versions { versionsByPlatform = versions }
      loadError = nil
      return
    }
    let revision = cache.revision
    let prior = cache.versionDates[appId]
    isLoading = true
    loadError = nil
    Task {
      defer { isLoading = false }
      do {
        let (detail, versions) = try await cache.detail(appId) { [appId] in
          let response = try await provider.request(APIEndpoint.v1.apps.id(appId).get())
          try Task.checkCancellation()
          return (response.data, try await provider.versions(for: appId))
        }
        guard store.sessionID == sessionID, cache.revision == revision, detail.id == appId else { return }
        if let cachedApp {
          guard !cachedApp.isInvalidated, !cachedApp.isArchived, cachedApp.accountID == accountID else { return }
          guard cache.versionDates[appId] == prior else {
            if let latest = cachedApp.cachedVersions { versionsByPlatform = latest }
            return
          }
          let name = detail.attributes?.name ?? cachedApp.name
          let bundle = detail.attributes?.bundleID ?? cachedApp.bundleID
          if let db = cachedApp.realm, cachedApp.cachedVersions != versions ||
            cachedApp.name != name || cachedApp.bundleID != bundle {
            try db.write {
              cachedApp.name = name
              cachedApp.bundleID = bundle
              try cachedApp.applyVersions(versions)
            }
          }
          cache.versionDates[appId] = Date()
        }
        app = detail
        if let bundle = detail.attributes?.bundleID, bundle != cachedBundleID {
          loadAppIcon(bundle: bundle)
        }
        if versionsByPlatform != versions { versionsByPlatform = versions }
        await cache.save()
      } catch {
        guard store.sessionID == sessionID, cache.revision == revision else { return }
        loadError = "Could not refresh app details."
      }
    }
  }

  @MainActor
  private func loadAppIcon(bundle: String, force: Bool = false) {
    iconTask?.cancel()
    let request = IconRequest(id: appId, bundle: bundle)
    let source = BuildIconSource.current(account: accountID, versions: force ? [:] : [appId: versionsByPlatform])
    let icons = store.publicIcons
    iconTask = Task(priority: .utility) { [weak self] in
      await icons.load([request], builds: source, force: force) { [weak self] batch in
        guard let self, sessionID == store.sessionID, let data = batch[request], !Task.isCancelled else { return }
        appIcon = data.isEmpty ? nil : PlatformImage(data: data)
      }
    }
  }
}
