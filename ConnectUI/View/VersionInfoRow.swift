import SwiftUI
#if os(iOS)
import UIKit
#endif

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
    StatusCapsule(tint: tint) {
      if let upcoming = info.upcomingVersion {
        Text(verbatim: upcoming).monospacedDigit().fontWeight(.semibold)
      }
      Text(LocalizedStringKey(info.stateKey))
    }
  }
}

struct VersionInfoRow: View {
  let platform: PlatformType
  let info: AppVersionInfo
  @State private var copied = false
  @State private var restore: Task<Void, Never>?
  @Environment(\.locale) private var locale
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button(action: copyToClipboard) {
      HStack(spacing: 12) {
        PlatformStatus(platform: platform, info: info)
        copyIcon
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkspacePress())
    .help("Copy version information")
  }

  private var copyIcon: some View {
    Image(systemName: copied ? "checkmark" : "doc.on.doc")
      .font(.callout)
      .foregroundStyle(copied ? Color.green : Color.secondary)
      .modifier(SymbolSwap())
      .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: copied)
      .frame(width: 22)
  }

  private func copyToClipboard() {
    let bundle = Bundle.main.path(forResource: locale.identifier, ofType: "lproj")
      .flatMap(Bundle.init(path:)) ?? .main
    let state = bundle.localizedString(forKey: info.stateKey, value: nil, table: nil)
    setPaste(string: [platform.rawValue, info.liveVersion, info.upcomingVersion, state]
      .compactMap { $0 }.joined(separator: " · "))
    copied = true
    Haptic.success()
    #if os(iOS)
    UIAccessibility.post(notification: .announcement,
                         argument: bundle.localizedString(forKey: "Version info copied", value: nil, table: nil))
    #endif
    restore?.cancel()
    restore = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 1_600_000_000)
      if !Task.isCancelled { copied = false }
    }
  }
}

private struct SymbolSwap: ViewModifier {
  @ViewBuilder func body(content: Content) -> some View {
    if #available(iOS 17, macOS 14, *) {
      content.contentTransition(.symbolEffect(.replace))
    } else {
      content.contentTransition(.opacity)
    }
  }
}
