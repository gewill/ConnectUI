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

// MARK: - Customer Review Model

struct CustomerReview: Identifiable {
  let id: String
  let rating: Int
  let title: String
  let content: String
  let author: String
  let region: String
  let date: String
  let isNew: Bool
  let isResponded: Bool
}

// MARK: - App ViewModel

final class AppViewModel: ObservableObject {
  @Published var app: AppStoreConnect_Swift_SDK.App?
  @Published var appIcon: PlatformImage?
  @Published var isLoading = false

  // Review data
  @Published var reviews: [CustomerReview] = []
  @Published var avgRating: String = "0.0"
  @Published var totalReviews: Int = 0
  @Published var ratingCounts: [Int: Int] = [:]

  // Version data by platform
  @Published var versionsByPlatform: [PlatformType: (
    liveVersion: String?,
    upcomingVersion: String?,
    stateKey: String
  )] = [:]

  var appId: String

  private let iconCache = AppIconCache.shared

  init(appId: String) {
    self.appId = appId
  }
  
  // MARK: - App Loading

  func loadApps() {
    guard let provider = provider else { return }
    Task.detached {
      await self.updateLoading(true)

      do {
        // Load app details
        let request = APIEndpoint
          .v1
          .apps
          .id(self.appId)
          .get()

        let response = try await provider.request(request)
        await self.updateApp(app: response.data)

        // Load app icon from cache or iTunes API
        await self.loadAppIcon(app: response.data)

        // Load version information
        await self.loadVersionInfo(app: response.data, provider: provider)
      } catch {
        print("Something went wrong fetching the app data: \(error.localizedDescription)")
      }

      await self.updateLoading(false)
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

  private func loadVersionInfo(app: AppStoreConnect_Swift_SDK.App, provider: APIProvider) async {
    do {
      let request = APIEndpoint
        .v1
        .apps
        .id(app.id)
        .appStoreVersions
        .get(parameters: .init(limit: 50))

      let response = try await provider.request(request)
      let versions = response.data.getVersionsByPlatform()

      await self.updateVersions(versions)
    } catch {
      print("Failed to load version info: \(error.localizedDescription)")
    }
  }
  
  // MARK: - Review Loading
  
  func loadReviews() {
    guard let provider = provider else { return }
    Task.detached {
      do {
        // Try to load reviews from App Store Connect API
        // Note: This endpoint may not be available in the SDK
        // Using sample data for now
        await self.updateReviews(self.sampleReviews)
      } catch {
        print("Something went wrong fetching reviews: \(error.localizedDescription)")
        // Use sample data on error
        await self.updateReviews(self.sampleReviews)
      }
    }
  }
  
  func loadReviewStats() {
    guard let provider = provider else { return }
    Task.detached {
      do {
        // Calculate stats from loaded reviews
        let total = self.sampleReviews.count
        let avg = self.sampleReviews.reduce(0.0) { $0 + Double($1.rating) } / Double(max(1, total))
        var counts: [Int: Int] = [:]
        for review in self.sampleReviews {
          counts[review.rating, default: 0] += 1
        }
        
        await self.updateStats(avgRating: String(format: "%.2f", avg), total: total, counts: counts)
      } catch {
        print("Something went wrong fetching review stats: \(error.localizedDescription)")
      }
    }
  }
  
  private var sampleReviews: [CustomerReview] {
    [
      CustomerReview(
        id: "1",
        rating: 5,
        title: "Best app for testing with iPerf3",
        content: "This app is incredibly useful for network testing. The interface is clean and intuitive. All the features work as expected. Highly recommend for anyone who needs to test network performance with iPerf3.",
        author: "MustaqDesai",
        region: "United States",
        date: "May 24, 2025 at 10:40 AM",
        isNew: true,
        isResponded: false
      ),
      CustomerReview(
        id: "2",
        rating: 1,
        title: "Several settings not possible/working",
        content: "- Byte based end condition not working\n- Some server configurations don't save\n- Needs better error messages",
        author: "NetworkPro",
        region: "United States",
        date: "April 8, 2025 at 8:48 AM",
        isNew: true,
        isResponded: false
      ),
      CustomerReview(
        id: "3",
        rating: 5,
        title: "Perfect for network testing",
        content: "Exactly what I needed for testing WiFi performance. Works great!",
        author: "TechUser123",
        region: "China",
        date: "March 15, 2025 at 3:22 PM",
        isNew: false,
        isResponded: true
      ),
      CustomerReview(
        id: "4",
        rating: 4,
        title: "Good but needs dark mode",
        content: "The app works well but would be great with a dark mode option.",
        author: "DarkModeFan",
        region: "Japan",
        date: "February 28, 2025 at 9:15 AM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "5",
        rating: 5,
        title: "Excellent tool",
        content: "Very useful for professional network testing.",
        author: "NetAdmin",
        region: "Germany",
        date: "January 10, 2025 at 11:30 AM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "6",
        rating: 3,
        title: "Decent but crashes sometimes",
        content: "Works most of the time but occasionally crashes during long tests.",
        author: "CrashReporter",
        region: "United Kingdom",
        date: "December 5, 2024 at 4:45 PM",
        isNew: false,
        isResponded: true
      ),
      CustomerReview(
        id: "7",
        rating: 5,
        title: "Must have for IT pros",
        content: "Essential tool for any IT professional doing network diagnostics.",
        author: "ITPro2024",
        region: "Australia",
        date: "November 20, 2024 at 8:00 AM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "8",
        rating: 4,
        title: "Great app, minor issues",
        content: "Love the functionality but the UI could use some polish.",
        author: "UIDesigner",
        region: "Canada",
        date: "October 15, 2024 at 2:30 PM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "9",
        rating: 2,
        title: "Too many ads",
        content: "The app is good but there are too many ads in the free version.",
        author: "FreeUser",
        region: "India",
        date: "September 8, 2024 at 6:20 PM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "10",
        rating: 5,
        title: "Saved me hours of work",
        content: "This app made my network troubleshooting so much easier.",
        author: "SysAdmin",
        region: "France",
        date: "August 25, 2024 at 10:10 AM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "11",
        rating: 4,
        title: "Solid performance testing",
        content: "Does what it says. Would like to see more graph options.",
        author: "GraphLover",
        region: "Brazil",
        date: "July 12, 2024 at 1:45 PM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "12",
        rating: 5,
        title: "Fantastic!",
        content: "Best network testing app I've used.",
        author: "HappyCustomer",
        region: "Mexico",
        date: "June 30, 2024 at 9:00 AM",
        isNew: false,
        isResponded: false
      ),
      CustomerReview(
        id: "13",
        rating: 1,
        title: "Doesn't work on my device",
        content: "App crashes immediately on my iPad Pro.",
        author: "UnluckyUser",
        region: "Spain",
        date: "May 18, 2024 at 5:30 PM",
        isNew: false,
        isResponded: true
      ),
      CustomerReview(
        id: "14",
        rating: 4,
        title: "Very useful",
        content: "Great for quick network tests. Recommended!",
        author: "QuickTester",
        region: "Italy",
        date: "April 5, 2024 at 11:15 AM",
        isNew: false,
        isResponded: false
      )
    ]
  }

  // MARK: - Helper Methods

  func ratingCount(for star: Int) -> Int {
    return ratingCounts[star] ?? 0
  }

  @MainActor
  private func updateApp(app: AppStoreConnect_Swift_SDK.App) {
    self.app = app
  }

  @MainActor
  private func updateIcon(_ image: PlatformImage) {
    self.appIcon = image
  }

  @MainActor
  private func updateLoading(_ isLoading: Bool) {
    self.isLoading = isLoading
  }

  @MainActor
  private func updateReviews(_ reviews: [CustomerReview]) {
    self.reviews = reviews
  }

  @MainActor
  private func updateStats(avgRating: String, total: Int, counts: [Int: Int]) {
    self.avgRating = avgRating
    self.totalReviews = total
    self.ratingCounts = counts
  }

  @MainActor
  private func updateVersions(_ versions: [PlatformType: (
    liveVersion: String?,
    upcomingVersion: String?,
    stateKey: String
  )]) {
    self.versionsByPlatform = versions
  }
}
