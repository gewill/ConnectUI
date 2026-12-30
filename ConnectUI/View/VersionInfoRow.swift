//
//  VersionInfoRow.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AlertToast
import AppStoreConnect_Swift_SDK
import SwiftUI

struct VersionInfoRow: View {
  @State private var showToast = false
  @State private var copyMessage = ""

  var platform: PlatformType
  var liveVersion: String?
  var upcomingVersion: String?
  var stateKey: String

  // MARK: - State Color

  private var stateColor: Color {
    switch stateKey {
    case "in_review":
      return .orange
    case "waiting_for_review":
      return .yellow
    case "pending_apple_release":
      return .blue
    case "preparing_for_submit":
      return .gray
    case "developer_rejected", "rejected":
      return .red
    case "removed_from_sale":
      return .secondary
    case "live":
      return .green
    default:
      return .gray
    }
  }

  // MARK: - Body

  var body: some View {
    HStack(spacing: 12) {
      // Platform Icon & Name
      HStack(spacing: 6) {
        Image(systemName: platform.icon)
          .font(.subheadline)
          .foregroundColor(.secondary)
        Text(platform.rawValue)
          .font(.headline)
      }

      Spacer()

      // Live Version
      versionRow(
        label: "liveVersion",
        value: liveVersion ?? "--",
        color: .green
      )

      // Upcoming Version
      if let upcoming = upcomingVersion, !upcoming.isEmpty {
        versionRow(
          label: "upcomingVersion",
          value: upcoming,
          color: stateColor
        )
      }

      // State Key
      versionRow(
        label: "stateKey",
        value: stateKey,
        color: stateColor
      )
    }
    .padding()
    .background(Color.secondary.opacity(0.1))
    .cornerRadius(8)
    .contentShape(Rectangle())
    .onTapGesture {
      copyToClipboard()
    }
    .toast(isPresenting: $showToast) {
      AlertToast(
        displayMode: .banner(.pop),
        type: .regular,
        title: copyMessage
      )
    }
  }

  // MARK: - Helper Views

  @ViewBuilder
  private func versionRow(label: String, value: String, color: Color) -> some View {
    HStack(spacing: 6) {
      // Color Indicator
      Circle()
        .fill(color)
        .frame(width: 8, height: 8)

      // Label
      Text("\(label):")
        .font(.subheadline)
        .foregroundColor(.secondary)
        .frame(width: 120, alignment: .leading)
        .lineLimit(1)

      // Value
      Text(value)
        .font(.subheadline)
        .fontWeight(.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
  }

  // MARK: - Actions

  private func copyToClipboard() {
    var textToCopy = ""
    if let live = liveVersion {
      textToCopy += "liveVersion: \(live)\n"
    }
    if let upcoming = upcomingVersion {
      textToCopy += "upcomingVersion: \(upcoming)\n"
    }
    textToCopy += "stateKey: \(stateKey)"

    setPaste(string: textToCopy)
    copyMessage = "Version Info Copied"
    showToast = true
  }
}

// MARK: - Preview

#Preview {
  VersionInfoRow(
    platform: .iOS,
    liveVersion: "1.0",
    upcomingVersion: "1.1",
    stateKey: "in_review"
  )
  .padding()
}
