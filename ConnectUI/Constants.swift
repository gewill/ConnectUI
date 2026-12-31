import CoreGraphics
import Foundation
import SwiftUI

enum LocaleConstants: String, CaseIterable, Identifiable {
  case system, en, zh_Hans = "zh-Hans", zh_Hant = "zh-Hant", ja, ko, es, fr, de

  var id: LocaleConstants { self }

  static func match(_ tag: String) -> Self? {
    let parts = tag.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" })
    guard let code = parts.first else { return nil }
    if code == "zh" {
      if parts.contains("hans") { return .zh_Hans }
      if parts.contains("hant") || parts.contains(where: { ["tw", "hk", "mo"].contains($0) }) { return .zh_Hant }
      return .zh_Hans
    }
    return allCases.first { $0 != .system && $0.rawValue == code }
  }

  static var systemLanguage: Self {
    let global = UserDefaults(suiteName: ".GlobalPreferences")?.stringArray(forKey: "AppleLanguages")
    // The website and the app use English if no preferred language is supported.
    return (global ?? Locale.preferredLanguages).compactMap(match).first ?? .en
  }

  var identifier: String { self == .system ? Self.systemLanguage.rawValue : rawValue }

  var title: LocalizedStringKey {
    switch self {
    case .system: return "Follow system"
    case .en: return "English"
    case .zh_Hans: return "简体中文"
    case .zh_Hant: return "繁體中文"
    case .ja: return "日本語"
    case .ko: return "한국어"
    case .es: return "Español"
    case .fr: return "Français"
    case .de: return "Deutsch"
    }
  }

  static func restored(defaults: UserDefaults, domain: String) -> Self {
    let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    if let injected = arguments["AppleLanguages"] as? [String], !injected.isEmpty {
      // Never persist launch arguments or discard a pending migration.
      return injected.compactMap(match).first ?? .en
    }
    let stored = defaults.persistentDomain(forName: domain) ?? [:]
    let legacy = stored["selectedLocale"] as? String
    defer { if legacy != nil { defaults.removeObject(forKey: "selectedLocale") } }
    if let explicit = stored["AppleLanguages"] as? [String], !explicit.isEmpty {
      return explicit.compactMap(match).first ?? .en
    }
    guard let legacy, let migrated = match(legacy) else { return .system }
    migrated.save(to: defaults)
    return migrated
  }

  func save(to defaults: UserDefaults) {
    if self == .system {
      defaults.removeObject(forKey: "AppleLanguages")
    } else {
      defaults.set([rawValue], forKey: "AppleLanguages")
    }
    defaults.removeObject(forKey: "selectedLocale")
    defaults.synchronize()
  }
}

@MainActor final class AppLanguage: ObservableObject {
  static let shared = AppLanguage()
  @Published private(set) var selection: LocaleConstants

  private init() {
    selection = Bundle.main.bundleIdentifier.map {
      LocaleConstants.restored(defaults: .standard, domain: $0)
    } ?? .system
  }

  func select(_ language: LocaleConstants) {
    language.save(to: .standard)
    selection = language
  }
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
  static let maxiPhoneScreenWidth: CGFloat = 428
  static let maxiPhoneScreenHeight: CGFloat = 926
  static let tabBarHeight: CGFloat = 94
}

enum WorkspaceRadius {
  static let control: CGFloat = 12
  static let notice: CGFloat = 14
  static let card: CGFloat = 18
  static let hero: CGFloat = 20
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
  // True where app artwork sits directly on the accent gradient.
  @Entry var artworkOnAccent = false
}
