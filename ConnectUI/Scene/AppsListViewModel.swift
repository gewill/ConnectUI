//
//  AppsListViewModel.swift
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

// MARK: - Apps List ViewModel

@MainActor final class AppsListViewModel: ObservableObject {
  @Published var searchText: String = ""
  @Published var appIcons: [String: PlatformImage] = [:]
  @Published var latestVersions: [String: [PlatformType: String]] = [:]
  @Published var versionDetails: [String: [PlatformType: (
    liveVersion: String?,
    upcomingVersion: String?,
    stateKey: String
  )]] = [:]
  @Published var isLoading: Bool = false
  @Published var lastUpdated: Date?

  let store = Store.shared
  let realm: Realm
  var appModels: Results<AppModel>!

  private let iconCache = AppIconCache.shared

  var filteredApps: Results<AppModel> {
    if searchText.isEmpty {
      return appModels
    }
    return appModels.filter("name CONTAINS[cd] %@ OR bundleID CONTAINS[cd] %@ OR sku CONTAINS[cd] %@", searchText, searchText, searchText)
  }

  // MARK: - life cycle

  init(realm: Realm) {
    self.realm = realm
    appModels = realm.objects(AppModel.self).filter("isArchived == false")
    loadCachedIcons()
    invalidateOldCache()
  }

  // MARK: - methods

  func loadApps() async throws {
    guard let provider = provider else { return }

    isLoading = true

    let request = APIEndpoint
      .v1
      .apps
      .get(parameters: .init(
        sort: [.bundleID],
        fieldsApps: [.appInfos, .name, .bundleID, .sku],
        limit: nil
      ))

    let apps = try await provider.request(request).data
    saveApps(apps: apps)

    // Load icons and versions for each app
    await withTaskGroup(of: Void.self) { group in
      for app in apps {
        group.addTask {
          await self.loadAppIcon(app: app)
        }
        group.addTask {
          await self.loadLatestBuild(appId: app.id, provider: provider)
        }
      }
    }

    isLoading = false
    lastUpdated = Date()
  }

  private func loadCachedIcons() {
    let cachedApps = realm.objects(AppModel.self).filter("isArchived == false")
    var icons: [String: PlatformImage] = [:]
    var versions: [String: [PlatformType: String]] = [:]
    var details: [String: [PlatformType: (
      liveVersion: String?,
      upcomingVersion: String?,
      stateKey: String
    )]] = [:]

    for cached in cachedApps {
      if let iconData = cached.iconData,
         let image = PlatformImage(data: iconData) {
        icons[cached.appId] = image
      }
      var platformVersions: [PlatformType: String] = [:]
      var platformDetails: [PlatformType: (
        liveVersion: String?,
        upcomingVersion: String?,
        stateKey: String
      )] = [:]

      if !cached.iosVersion.isEmpty {
        platformVersions[.iOS] = cached.iosVersion
        platformDetails[.iOS] = (liveVersion: cached.iosVersion, upcomingVersion: nil, stateKey: "live")
      }
      if !cached.macVersion.isEmpty {
        platformVersions[.mac] = cached.macVersion
        platformDetails[.mac] = (liveVersion: cached.macVersion, upcomingVersion: nil, stateKey: "live")
      }
      if !cached.tvVersion.isEmpty {
        platformVersions[.appleTV] = cached.tvVersion
        platformDetails[.appleTV] = (liveVersion: cached.tvVersion, upcomingVersion: nil, stateKey: "live")
      }
      if !platformVersions.isEmpty {
        versions[cached.appId] = platformVersions
      }
      if !platformDetails.isEmpty {
        details[cached.appId] = platformDetails
      }
    }

    Task.detached { @MainActor in
      self.appIcons = icons
      self.latestVersions = versions
      self.versionDetails = details
    }
  }

  private func loadAppIcon(app: AppStoreConnect_Swift_SDK.App) async {
    let bundleID = app.attributes?.bundleID ?? ""
    let appId = app.id

    // Check cache first
    if let cachedIcon = iconCache.getIcon(for: bundleID) {
      self.updateIcon(appId: appId, image: cachedIcon)
      if let pngData = cachedIcon.pngData {
        updateIconInRealm(id: appId, iconData: pngData)
      }
      return
    }

    // Fetch icon from iTunes API with timeout handling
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
          self.updateIcon(appId: appId, image: image)
          updateIconInRealm(id: appId, iconData: iconData)
        }
      }
    } catch {
      print("Failed to load icon from iTunes API for \(bundleID): \(error.localizedDescription)")
    }
  }

  private func loadLatestBuild(appId: String, provider: APIProvider) async {
    do {
      let request = APIEndpoint
        .v1
        .apps
        .id(appId)
        .appStoreVersions
        .get(parameters: .init(
          limit: 50
        ))

      let response = try await provider.request(request)
      var platformVersions: [PlatformType: String] = [:]
      var platformDetails: [PlatformType: (
        liveVersion: String?,
        upcomingVersion: String?,
        stateKey: String
      )] = [:]

      // Get version details using extension method on array
      platformDetails = response.data.getVersionsByPlatform()

      for version in response.data {
        if let platform = version.attributes?.platform,
           let versionString = version.attributes?.versionString {
          switch platform.rawValue {
          case "IOS":
            platformVersions[.iOS] = versionString
          case "MAC_OS":
            platformVersions[.mac] = versionString
          case "TV_OS":
            platformVersions[.appleTV] = versionString
          default:
            break
          }
        }
      }

      if !platformVersions.isEmpty {
        self.updateVersion(appId: appId, versions: platformVersions)
        updateVersionInRealm(id: appId, versions: platformVersions)
      }

      if !platformDetails.isEmpty {
        self.updateVersionDetails(appId: appId, details: platformDetails)
      }
    } catch {
      // Silently fail - version is optional
    }
  }

  @MainActor
  private func saveApps(apps: [AppStoreConnect_Swift_SDK.App]) {
    let models = apps.map { app in
      let model = AppModel(app: app)
      model.iconData = appIcons[app.id]?.pngData
      if let versions = latestVersions[app.id] {
        if let iosVersion = versions[.iOS] {
          model.iosVersion = iosVersion
        }
        if let macVersion = versions[.mac] {
          model.macVersion = macVersion
        }
        if let tvVersion = versions[.appleTV] {
          model.tvVersion = tvVersion
        }
      }
      return model
    }
    realm.writeAsync {
      self.realm.add(models, update: .modified)
    }
  }

  @MainActor
  private func updateIcon(appId: String, image: PlatformImage) {
    self.appIcons[appId] = image
    if let pngData = image.pngData {
      updateIconInRealm(id: appId, iconData: pngData)
    }
  }

  @MainActor
  private func updateVersion(appId: String, versions: [PlatformType: String]) {
    self.latestVersions[appId] = versions
    updateVersionInRealm(id: appId, versions: versions)
  }

  @MainActor
  private func updateVersionDetails(appId: String, details: [PlatformType: (
    liveVersion: String?,
    upcomingVersion: String?,
    stateKey: String
  )]) {
    self.versionDetails[appId] = details
  }

  private func updateIconInRealm(id: String, iconData: Data) {
    realm.writeAsync {
      if let cachedApp = self.realm.objects(AppModel.self).filter("appId == %@", id).first {
        cachedApp.iconData = iconData
        cachedApp.timestamp = Date()
      }
    }
  }

  private func updateVersionInRealm(id: String, versions: [PlatformType: String]) {
    realm.writeAsync {
      if let cachedApp = self.realm.objects(AppModel.self).filter("appId == %@", id).first {
        if let iosVersion = versions[.iOS] {
          cachedApp.iosVersion = iosVersion
        }
        if let macVersion = versions[.mac] {
          cachedApp.macVersion = macVersion
        }
        if let tvVersion = versions[.appleTV] {
          cachedApp.tvVersion = tvVersion
        }
        cachedApp.timestamp = Date()
      }
    }
  }

  private func invalidateOldCache(olderThan days: Int = 7) {
    let cutoffDate = Date().addingTimeInterval(-Double(days * 24 * 60 * 60))
    realm.writeAsync {
      let oldApps = self.realm.objects(AppModel.self).filter("timestamp < %@", cutoffDate)
      self.realm.delete(oldApps)
    }
  }
}
