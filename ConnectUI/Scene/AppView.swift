//
//  AppView.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AppStoreConnect_Swift_SDK
import SwiftUI

struct AppView: View {
  @StateObject private var viewModel: AppViewModel
  @State private var selectedPlatform: PlatformType = .iOS
  @State private var selectedMenuItem: MenuItem = .customerReviews
  @State private var searchText = ""
  @State private var showHideResponded = false
  @Environment(\.openURL) private var openURL

  enum MenuItem: String, CaseIterable {
    case versionInfo = "Version Information"
    case customerReviews = "Customer Reviews"

    var badge: Int? {
      switch self {
      case .customerReviews: return 11
      default: return nil
      }
    }
  }
  
  init(appId: String) {
    _viewModel = StateObject(wrappedValue: AppViewModel(appId: appId))
  }
  
  var body: some View {
#if os(macOS)
    HSplitView {
      // Sidebar
      sidebarView
        .frame(minWidth: 250, maxWidth: 280)

      // Main Content
      mainContentView
        .frame(minWidth: 500)

      // Stats Panel
      statsPanelView
        .frame(minWidth: 280, maxWidth: 320)
    }
    .navigationTitle(viewModel.app?.attributes?.name ?? "App Details")
    .onAppear {
      viewModel.loadApps()
      viewModel.loadReviews()
      viewModel.loadReviewStats()
    }
#else
    VStack {
      // App Header
      appHeaderSection
        .padding()

      Divider()

      // Main Content
      mainContentView

      Divider()

      // Stats Panel
      statsPanelView
    }
    .navigationTitle(viewModel.app?.attributes?.name ?? "App Details")
    .onAppear {
      viewModel.loadApps()
      viewModel.loadReviews()
      viewModel.loadReviewStats()
    }
#endif
  }
  
  // MARK: - Sidebar
  
  private var sidebarView: some View {
    VStack(spacing: 0) {
      // App Header
      appHeaderSection
      
      Divider()
      
      // Platform List
      platformListSection
      
      Divider()
      
      // Navigation Menu
      navigationMenuSection
      
      Spacer()
      
      // Footer
      footerSection
    }
    .padding()
    .background(platformBackgroundColor)
  }

  private var appHeaderSection: some View {
    HStack(spacing: 12) {
      // App Icon
      Group {
        if let icon = viewModel.appIcon {
#if os(macOS)
          Image(nsImage: icon)
            .resizable()
            .aspectRatio(contentMode: .fit)
#else
          Image(uiImage: icon)
            .resizable()
            .aspectRatio(contentMode: .fit)
#endif
        } else {
          Rectangle()
            .fill(
              LinearGradient(
                colors: [Color.blue.opacity(0.6), Color.purple.opacity(0.6)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
              )
            )
            .overlay(
              Text((viewModel.app?.attributes?.name ?? "?").prefix(1).uppercased())
                .font(.title2)
                .fontWeight(.bold)
                .foregroundColor(.white)
            )
        }
      }
      .frame(width: 44, height: 44)
      .cornerRadius(10)
      .shadow(radius: 2)

      VStack(alignment: .leading, spacing: 2) {
        Text(viewModel.app?.attributes?.name ?? "Unknown")
          .font(.headline)
          .lineLimit(1)
        Text(viewModel.appId)
          .font(.caption)
          .foregroundColor(.secondary)
      }
    }
    .padding(.vertical, 8)
  }

  private var platformListSection: some View {
    VStack(alignment: .leading, spacing: 4) {
      ForEach(PlatformType.allCases, id: \.self) { platform in
        Button {
          selectedPlatform = platform
        } label: {
          HStack {
            Image(systemName: platform.icon)
              .frame(width: 20)
              .foregroundColor(.secondary)
            Text(platform.rawValue)
              .font(.subheadline)
            Spacer()
            Text("1.\(platform == .appleTV ? 5 : 6)")
              .font(.caption)
              .foregroundColor(.secondary)
            Circle()
              .fill(Color.green)
              .frame(width: 8, height: 8)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 6)
          .background(
            selectedPlatform == platform ? Color.blue.opacity(0.1) : Color.clear
          )
          .cornerRadius(6)
        }
        .buttonStyle(.plain)
        .foregroundColor(selectedPlatform == platform ? .blue : .primary)
      }
    }
  }

  private var navigationMenuSection: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(MenuItem.allCases, id: \.self) { item in
          Button {
            selectedMenuItem = item
          } label: {
            HStack {
              Text(item.rawValue)
                .font(.subheadline)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
              Spacer()
              if let badge = item.badge {
                Text("\(badge)")
                  .font(.caption2)
                  .fontWeight(.semibold)
                  .foregroundColor(.white)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Color.blue)
                  .cornerRadius(4)
              }
              if selectedMenuItem == item {
                Image(systemName: "chevron.right")
                  .font(.caption)
                  .foregroundColor(.secondary)
              }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .background(
              selectedMenuItem == item ? Color.blue.opacity(0.1) : Color.clear
            )
            .cornerRadius(6)
          }
          .buttonStyle(.plain)
          .foregroundColor(selectedMenuItem == item ? .blue : .primary)
        }
      }
    }
  }

  private var footerSection: some View {
    VStack(spacing: 8) {
      Button {
        // New version action
      } label: {
        Label("+ New Version", systemImage: "plus")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)

      HStack(spacing: 12) {
        Button {
          // Settings action
        } label: {
          Image(systemName: "gearshape")
            .foregroundColor(.secondary)
        }

        Button {
          // Help action
        } label: {
          Image(systemName: "questionmark.circle")
            .foregroundColor(.secondary)
        }

        Spacer()
      }
      .buttonStyle(.plain)
    }
    .padding(.top, 8)
  }
  
  // MARK: - Main Content
  
  private var mainContentView: some View {
    VStack(spacing: 0) {
      // Top Bar
      topBarSection

      Divider()

      // Content
      switch selectedMenuItem {
      case .customerReviews:
        customerReviewsContent
      case .versionInfo:
        versionInfoContent
      }
    }
  }
  
  private var topBarSection: some View {
    HStack(spacing: 12) {
      // Filter Buttons
      Menu {
        Button { } label: { Text("Date (Newest)") }
        Button { } label: { Text("Date (Oldest)") }
        Button { } label: { Text("Rating") }
      } label: {
        Label("SORT BY: Date (Ne...)", systemImage: "arrow.up.arrow.down")
          .font(.caption)
      }
      
      Menu {
        Button { } label: { Text("All Ratings") }
        Button { } label: { Text("5 Stars") }
        Button { } label: { Text("4 Stars") }
        Button { } label: { Text("3 Stars") }
        Button { } label: { Text("2 Stars") }
        Button { } label: { Text("1 Star") }
      } label: {
        Label("RATING: All Ratings", systemImage: "star")
          .font(.caption)
      }
      
      Menu {
        Button { } label: { Text("All Territories") }
        Button { } label: { Text("United States") }
        Button { } label: { Text("China") }
      } label: {
        Label("TERRITORY: All Territ...", systemImage: "globe")
          .font(.caption)
      }
      
      Menu {
        Button { } label: { Text("All Time") }
        Button { } label: { Text("Last 30 Days") }
        Button { } label: { Text("Last 7 Days") }
      } label: {
        Label("DATE: All Time", systemImage: "calendar")
          .font(.caption)
      }
      
      Spacer()
      
      // Toggle
      Toggle("HIDE RESPONDED", isOn: $showHideResponded)
        .toggleStyle(.switch)
        .labelsHidden()
      
      Divider()
        .frame(height: 20)
      
      // Action Icons
      HStack(spacing: 12) {
        Button { } label: { Image(systemName: "bookmark") }
        Button { } label: { Image(systemName: "link") }
        Button {
          viewModel.loadReviews()
        } label: { Image(systemName: "arrow.clockwise") }
        Button { } label: { Image(systemName: "doc.on.doc") }
      }
      .buttonStyle(.plain)
      .foregroundColor(.secondary)
    }
    .padding()
  }
  
  @ViewBuilder
  private var customerReviewsContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        // Review List
        ForEach(viewModel.reviews) { review in
          reviewCard(review: review)
        }
      }
      .padding()
    }
  }
  
  private var versionInfoContent: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        // App Icon and Name
        HStack(spacing: 16) {
          Group {
            if let icon = viewModel.appIcon {
#if os(macOS)
              Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
#else
              Image(uiImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
#endif
            } else {
              Rectangle()
                .fill(
                  LinearGradient(
                    colors: [Color.blue.opacity(0.6), Color.purple.opacity(0.6)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                  )
                )
                .overlay(
                  Text((viewModel.app?.attributes?.name ?? "?").prefix(1).uppercased())
                    .font(.title)
                    .fontWeight(.bold)
                    .foregroundColor(.white)
                )
            }
          }
          .frame(width: 72, height: 72)
          .cornerRadius(16)
          .shadow(radius: 3)

          VStack(alignment: .leading, spacing: 4) {
            Text(viewModel.app?.attributes?.name ?? "Unknown")
              .font(.title2)
              .fontWeight(.semibold)
            Text(viewModel.appId)
              .font(.subheadline)
              .foregroundColor(.secondary)
          }
        }
        .padding()
        .background(platformBackgroundColor)
        .cornerRadius(12)

        // Version Information
        VStack(alignment: .leading, spacing: 16) {
          Text("Version Information")
            .font(.headline)

          // Version rows by platform
          VStack(alignment: .leading, spacing: 12) {
            ForEach(PlatformType.allCases, id: \.self) { platform in
              if let versionInfo = viewModel.versionsByPlatform[platform] {
                VersionInfoRow(
                  platform: platform,
                  liveVersion: versionInfo.liveVersion,
                  upcomingVersion: versionInfo.upcomingVersion,
                  stateKey: versionInfo.stateKey
                )
              }
            }
          }

          Group {
            versionInfoRow(label: "Bundle ID", value: viewModel.app?.attributes?.bundleID ?? "N/A")
          }
        }
        .padding()
        .background(controlBackgroundColor)
        .cornerRadius(12)

        // App Store Link
        VStack(alignment: .leading, spacing: 8) {
          Text("App Store")
            .font(.headline)

          Button {
            openAppStoreLink()
          } label: {
            HStack {
              Image(systemName: "arrow.up.right.square")
              Text("View on App Store")
            }
            .frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
        }
        .padding()
        .background(controlBackgroundColor)
        .cornerRadius(12)
      }
      .padding()
    }
  }

  private func versionInfoRow(label: String, value: String) -> some View {
    HStack {
      Text(label)
        .font(.subheadline)
        .foregroundColor(.secondary)
        .frame(width: 100, alignment: .leading)
      Spacer()
      Text(value)
        .font(.subheadline)
        .fontWeight(.medium)
    }
  }

  private func openAppStoreLink() {
    guard let bundleID = viewModel.app?.attributes?.bundleID,
          let url = URL(string: "https://apps.apple.com/app/\(bundleID)") else {
      return
    }
#if os(macOS)
    NSWorkspace.shared.open(url)
#else
    openURL(url)
#endif
  }

  private var platformBackgroundColor: Color {
#if os(macOS)
    Color(NSColor.windowBackgroundColor)
#else
    Color(UIColor.systemBackground)
#endif
  }

  private var controlBackgroundColor: Color {
#if os(macOS)
    Color(NSColor.controlBackgroundColor)
#else
    Color(UIColor.secondarySystemBackground)
#endif
  }

  // MARK: - Helper Components

  private struct StatCard: View {
    let title: String
    let value: String

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
          .font(.caption)
          .foregroundColor(.secondary)

        Text(value)
          .font(.headline)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding()
#if os(macOS)
      .background(Color(NSColor.controlBackgroundColor))
#else
      .background(Color(UIColor.secondarySystemBackground))
#endif
      .cornerRadius(8)
    }
  }

  private func reviewCard(review: CustomerReview) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      // Stars and Date
      HStack {
        HStack(spacing: 2) {
          ForEach(1...5, id: \.self) { star in
            Image(systemName: star <= review.rating ? "star.fill" : "star")
              .foregroundColor(star <= review.rating ? .blue : .gray)
              .font(.caption)
          }
        }
        
        Spacer()
        
        Text(review.date)
          .font(.caption)
          .foregroundColor(.secondary)
        
        if review.isNew {
          Text("NEW")
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundColor(.white)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.green)
            .cornerRadius(3)
        }
      }
      
      // Title
      Text(review.title)
        .font(.headline)
      
      // Content
      Text(review.content)
        .font(.body)
        .foregroundColor(.secondary)
        .lineLimit(5)
      
      // Author and Actions
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(review.author)
            .font(.subheadline)
            .fontWeight(.medium)
          Text(review.region)
            .font(.caption)
            .foregroundColor(.secondary)
        }
        
        Spacer()
        
        HStack(spacing: 12) {
          Button { } label: { Image(systemName: "square.and.arrow.up") }
          Button { } label: { Image(systemName: "reply") }
          Button { } label: { Image(systemName: "ellipsis") }
        }
        .buttonStyle(.plain)
        .foregroundColor(.secondary)
      }
    }
    .padding()
    .background(controlBackgroundColor)
    .cornerRadius(Constant.cornerRadius)
  }

  // MARK: - Stats Panel
  
  private var statsPanelView: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        // Search Bar
        searchBarSection

        Divider()

        // Avg Review
        avgReviewSection

        Divider()

        // In Short
        inShortSection

        Divider()

        // Total Reviews
        totalReviewsSection

        // Note
        noteSection
      }
      .padding()
    }
    .background(platformBackgroundColor)
  }
  
  private var searchBarSection: some View {
    HStack {
      Image(systemName: "magnifyingglass")
        .foregroundColor(.secondary)
      TextField("Search Reviews...", text: $searchText)
        .textFieldStyle(.plain)
    }
    .padding(8)
    .background(controlBackgroundColor)
    .cornerRadius(6)
  }
  
  private var avgReviewSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("AVG. REVIEW")
        .font(.caption)
        .foregroundColor(.secondary)
      
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(viewModel.avgRating)
          .font(.system(size: 48, weight: .bold))
        
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 4) {
            Image(systemName: "laurel.leading")
              .foregroundColor(.yellow)
            Image(systemName: "laurel.trailing")
              .foregroundColor(.yellow)
          }
        }
      }
      
      // Bar Chart
      VStack(spacing: 4) {
        let stars = [5, 4, 3, 2, 1]
        ForEach(stars, id: \.self) { star in
          HStack(spacing: 8) {
            Text("\(star)")
              .font(.caption)
              .foregroundColor(.secondary)
              .frame(width: 12)
            
            Image(systemName: "star.fill")
              .font(.caption)
              .foregroundColor(.secondary)
            
            GeometryReader { geo in
              HStack {
                Rectangle()
                  .fill(Color.blue)
                  .frame(width: geo.size.width * CGFloat(viewModel.ratingCount(for: star)) / max(1, CGFloat(viewModel.totalReviews)))
                Rectangle()
                  .fill(Color.clear)
              }
            }
            .frame(height: 6)
            .cornerRadius(3)
            
            Text("(\(viewModel.ratingCount(for: star)))")
              .font(.caption)
              .foregroundColor(.secondary)
              .frame(width: 30)
          }
        }
      }
    }
  }
  
  private var inShortSection: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("IN SHORT:")
        .font(.caption)
        .foregroundColor(.secondary)
      
      HStack(spacing: 8) {
        Text("PRO")
          .font(.caption)
          .fontWeight(.semibold)
          .foregroundColor(.white)
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(Color.blue)
          .cornerRadius(4)
        
        // App icon placeholder
        Rectangle()
          .fill(
            LinearGradient(
              colors: [Color.blue.opacity(0.6), Color.purple.opacity(0.6)],
              startPoint: .topLeading,
              endPoint: .bottomTrailing
            )
          )
          .frame(width: 24, height: 24)
          .cornerRadius(4)
      }
    }
  }
  
  private var totalReviewsSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("TOTAL REVIEWS")
        .font(.caption)
        .foregroundColor(.secondary)
      
      Text("\(viewModel.totalReviews)")
        .font(.system(size: 36, weight: .bold))
    }
  }
  
  private var noteSection: some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: "info.circle")
        .font(.caption)
        .foregroundColor(.secondary)
        .frame(width: 16)
      
      Text("Please note that this is based solely on reviews that are presented and does not consider ratings.")
        .font(.caption2)
        .foregroundColor(.secondary)
    }
  }
}

#Preview {
  AppView(appId: "6444657542")
}
