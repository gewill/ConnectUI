import CoreGraphics
import Foundation
import SwiftUI

enum LocaleConstants: String, CaseIterable, Identifiable {
  case system
  case en
  case zh_Hans = "zh-Hans"

  static let zhLanguageCode = "zh"

  var identifier: String {
    switch self {
    case .system: return Locale.current.language.languageCode?.identifier == LocaleConstants.zhLanguageCode ? LocaleConstants.zh_Hans.rawValue : LocaleConstants.en.rawValue
    case .en: return self.rawValue
    case .zh_Hans: return self.rawValue
    }
  }

  var title: LocalizedStringKey {
    switch self {
    case .system: return "Follow system"
    case .en: return "English"
    case .zh_Hans: return "简体中文"
    }
  }

  var id: LocaleConstants { self }
}

enum Theme: String, CaseIterable, Identifiable {
  case system, light, dark

  var colorScheme: ColorScheme? {
    switch self {
    case .system:
      return nil
    case .light:
      return .light
    case .dark:
      return .dark
    }
  }

  var title: LocalizedStringKey {
    switch self {
    case .system: return "Follow system"
    case .light: return "Light"
    case .dark: return "Dark"
    }
  }

  var id: Theme { self }
}

enum Constant {
#if os(macOS)
  static let padding: CGFloat = 16
  static let smallButtonSize: CGSize = .init(width: 30, height: 30)
#else
  static let padding: CGFloat = 12
  static let smallButtonSize: CGSize = .init(width: 40, height: 40)
#endif
  static let cornerRadius: CGFloat = 20
  static let maxiPhoneScreenWidth: CGFloat = 428
  static let maxiPhoneScreenHeight: CGFloat = 926
  static let tabBarHeight: CGFloat = 94
}

enum UserInterfaceIdiom: Int {
  case unspecified = -1
  case phone = 0
  case pad = 1
  case tv = 2
  case carPlay = 3
  case mac = 5
  case watch = 6

  static var current: UserInterfaceIdiom {
#if os(iOS)
    UserInterfaceIdiom(rawValue: UIDevice.current.userInterfaceIdiom.rawValue) ?? .unspecified
#elseif os(macOS)
    return .mac
#elseif os(watchOS)
    return .watch
#elseif os(tvOS)
    return .tv
#else
    return .unspecified
#endif
  }
}

enum WorkspaceAccent: String, CaseIterable {
  case indigo, violet, rose, amber, forest, teal

  static let preferenceKey = "workspace.accent"

  var title: LocalizedStringKey {
    switch self {
    case .indigo: return "Indigo"
    case .violet: return "Violet"
    case .rose: return "Rose"
    case .amber: return "Amber"
    case .forest: return "Forest"
    case .teal: return "Teal"
    }
  }

  // Keep the sales card dark enough for white text, including in dark mode.
  private var palette: (start: UInt32, end: UInt32, darkTint: UInt32) {
    switch self {
    case .indigo: return (0x2B3BC4, 0x6450DB, 0xA7A5FF)
    case .violet: return (0x6026A4, 0x9240C6, 0xD297FF)
    case .rose: return (0x9D174D, 0xCC3567, 0xFF91B4)
    case .amber: return (0x92400E, 0xB95708, 0xFFB353)
    case .forest: return (0x135538, 0x228251, 0x69D99B)
    case .teal: return (0x075569, 0x087E88, 0x5BD5DE)
    }
  }

  private func color(_ rgb: UInt32) -> Color {
    Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
  }

  func tint(in scheme: ColorScheme) -> Color {
    color(scheme == .dark ? palette.darkTint : palette.end)
  }

  var gradient: LinearGradient {
    LinearGradient(colors: [color(palette.start), color(palette.end)], startPoint: .topLeading, endPoint: .bottomTrailing)
  }
}

extension EnvironmentValues {
  @Entry var workspaceAccent: WorkspaceAccent = .indigo
  @Entry var workspaceTint: Color = .indigo
}
