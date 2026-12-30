//
//  VersionInfoRow.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AlertToast
import SwiftUI

struct VersionInfoRow: View {
  @State private var showToast = false
  @Environment(\.locale) private var locale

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
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label(platform.rawValue, systemImage: platform.icon).font(.subheadline.bold())
        Spacer(minLength: 4)
        if let liveVersion {
          Text(verbatim: liveVersion).monospacedDigit()
        }
      }
      HStack(spacing: 6) {
        Circle().fill(stateColor).frame(width: 8, height: 8)
        if let upcomingVersion { Text(verbatim: upcomingVersion) }
        Text(LocalizedStringKey(stateKey))
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .padding(10)
    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    .contentShape(Rectangle())
    .onTapGesture { copyToClipboard() }
    .toast(isPresenting: $showToast) {
      AlertToast(displayMode: .banner(.pop), type: .regular, title: String(localized: "Version info copied", locale: locale))
    }
  }

  // MARK: - Actions

  private func copyToClipboard() {
    let bundle = Bundle.main.path(forResource: locale.identifier, ofType: "lproj")
      .flatMap(Bundle.init(path:)) ?? .main
    let state = bundle.localizedString(forKey: stateKey, value: nil, table: nil)
    setPaste(string: [platform.rawValue, liveVersion, upcomingVersion, state]
      .compactMap { $0 }.joined(separator: " · "))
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
