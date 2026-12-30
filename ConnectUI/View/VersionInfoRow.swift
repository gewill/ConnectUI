import AlertToast
import SwiftUI

struct PlatformStatus: View {
  @Environment(\.workspaceTint) private var workspaceTint
  let platform: PlatformType
  let info: AppVersionInfo

  private var tint: Color {
    switch info.stateKey {
    case "live": return .green
    case "developer_rejected", "rejected", "invalid_binary", "metadata_rejected": return .red
    case "waiting_for_review", "in_review": return .orange
    case "preparing_for_submit": return .secondary
    default: return workspaceTint
    }
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        platformLabel.fixedSize()
        Spacer(minLength: 2)
        status.fixedSize()
      }
      VStack(alignment: .leading, spacing: 6) {
        platformLabel
        status
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var platformLabel: some View {
    HStack(spacing: 7) {
      Image(systemName: platform.icon).foregroundStyle(.secondary).frame(width: 18)
      Text(verbatim: platform.rawValue).fontWeight(.medium)
      if let live = info.liveVersion {
        Text(verbatim: live).monospacedDigit().foregroundStyle(.secondary)
      }
    }
    .font(.subheadline)
  }

  private var status: some View {
    HStack(spacing: 5) {
      Circle().fill(tint).frame(width: 7, height: 7)
      if let upcoming = info.upcomingVersion {
        Text(verbatim: upcoming).monospacedDigit().fontWeight(.semibold)
      }
      Text(LocalizedStringKey(info.stateKey))
    }
    .font(.caption)
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(tint.opacity(0.12), in: Capsule())
  }
}

struct VersionInfoRow: View {
  let platform: PlatformType
  let info: AppVersionInfo
  @State private var showToast = false
  @Environment(\.locale) private var locale

  var body: some View {
    Button(action: copyToClipboard) {
      HStack(spacing: 12) {
        PlatformStatus(platform: platform, info: info)
        Image(systemName: "doc.on.doc").font(.callout).foregroundStyle(.secondary)
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Copy version information")
    .toast(isPresenting: $showToast) {
      AlertToast(displayMode: .banner(.pop), type: .regular, title: String(localized: "Version info copied", locale: locale))
    }
  }

  private func copyToClipboard() {
    let bundle = Bundle.main.path(forResource: locale.identifier, ofType: "lproj")
      .flatMap(Bundle.init(path:)) ?? .main
    let state = bundle.localizedString(forKey: info.stateKey, value: nil, table: nil)
    setPaste(string: [platform.rawValue, info.liveVersion, info.upcomingVersion, state]
      .compactMap { $0 }.joined(separator: " · "))
    showToast = true
  }
}
