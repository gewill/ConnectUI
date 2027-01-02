//
//  SettingsView.swift
//  ConnectUI
//
//  Created by will on 05/08/2023.
//

import SwiftUI

struct SettingsView: View {
  @ObservedObject private var shop = Purchases.shared
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Namespace private var themeSelection
  @AppStorage(DashboardSnapshot.hideKey) private var hideWidgets = false
  @State private var showPro = false
  @State private var showTips = false
  @State private var showWidgetGuide = false
  @EnvironmentObject private var store: Store
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.workspaceTint) private var tint
  @ObservedObject private var language = AppLanguage.shared
  @AppStorage("workspace.appearance") private var appearance = 0
  @AppStorage(WorkspaceAccent.preferenceKey) private var accent = WorkspaceAccent.indigo
  #if os(macOS)
  @AppStorage(InterfaceScale.key) private var scale = InterfaceScale.normal
  #endif
  private let storeURL = URL(string: "https://apps.apple.com/app/id1672859290")!

  var body: some View {
    GeometryReader { geometry in
      let wide = geometry.size.width >= (type >= .xxLarge ? 960 : 760)
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if wide {
            Text("Settings").font(.largeTitle.bold())
            HStack(alignment: .top, spacing: 16) {
              VStack(spacing: 16) {
                appearanceCard
                MarbleIconPicker()
              }
              .frame(maxWidth: .infinity, alignment: .topLeading)
              VStack(spacing: 16) {
                general
                about
              }
              .frame(maxWidth: .infinity, alignment: .topLeading)
            }
          } else {
            general
            appearanceCard
            MarbleIconPicker()
            about
          }
        }
        .padding(16)
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
      }
      .navigationTitle(wide ? "" : "Settings")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
    }
    .background(tint.opacity(0.046))
    // Keep the sheet alive when a size change replaces the settings columns.
    .sheet(isPresented: $showWidgetGuide) { ManualView(chapter: .widgets) }
  }

  private var appearanceCard: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Appearance").font(.title2.bold())
        Spacer()
        ManualButton(chapter: .appearance)
      }
      #if os(macOS)
      ViewThatFits(in: .horizontal) {
        HStack {
          Text("Interface scale").font(.headline)
          Spacer()
          scalePicker.fixedSize()
        }
        VStack(alignment: .leading, spacing: 8) {
          Text("Interface scale").font(.headline)
          scalePicker
        }
      }
      Divider()
      #endif
      WorkspacePicker("Appearance", selection: $appearance) {
        Text("System").tag(0)
        Text("Light").tag(1)
        Text("Dark").tag(2)
      }
      Divider()
      HStack {
        Text("Theme color").font(.headline)
        Spacer()
        Text(accent.title).foregroundStyle(.secondary)
      }
      HStack(spacing: 0) {
        ForEach(WorkspaceAccent.allCases, id: \.self) { option in
          let selected = accent == option
          Button {
            guard !selected else { return }
            accent = option
            Haptic.selection()
          } label: {
            Circle().fill(option.gradient)
              .frame(width: 32, height: 32)
              .overlay {
                if selected {
                  Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .transition(.controlSwap)
                }
              }
              .padding(4)
              .overlay {
                if selected {
                  Circle().strokeBorder(tint, lineWidth: 2)
                    .matchedGeometryEffect(id: "accent", in: themeSelection)
                }
              }
              .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: accent)
              .frame(maxWidth: .infinity, minHeight: 44)
              .contentShape(Rectangle())
          }
          .buttonStyle(WorkspacePress(.control))
          .accessibilityLabel(Text(option.title))
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
    }.proCard()
  }

  #if os(macOS)
  private var scalePicker: some View {
    Picker("Interface scale", selection: $scale) {
      ForEach(InterfaceScale.allCases, id: \.rawValue) { option in
        Text(verbatim: "\(option.rawValue)%").tag(option)
      }
    }
    .labelsHidden()
    .pickerStyle(.segmented)
  }
  #endif

  private var general: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("General").font(.title2.bold()).padding(.bottom, 6)
      Button { showPro = true } label: {
        SettingsRow("ConnectUI Pro", "person.2.badge.gearshape", detail: shop.pro ? Text("Pro unlocked") : nil)
      }.sheet(isPresented: $showPro) { ShopView(isTip: false) }
      Divider()
      Button { showTips = true } label: {
        SettingsRow("Tips", "heart", detail: shop.waitingForTips ? Text("Checking tip history…") : shop.tips.map { Text(verbatim: $0.formatted()) })
      }.sheet(isPresented: $showTips) { ShopView(isTip: true) }
      Divider()
      Button { showWidgetGuide = true } label: {
        SettingsRow("How to add widgets", "plus.rectangle.on.rectangle")
      }
      Divider()
      Toggle("Hide widget data", isOn: $hideWidgets).frame(minHeight: 44)
      Divider()
      ManualButton(chapter: .demo, expanded: true)
      Divider()
      NavigationLink(value: PathManager.Target.connectKeyView) {
        SettingsRow("Accounts", "person.2.fill", detail: Text(verbatim: store.connectKeyModel.displayName))
      }
      Divider()
      DemoButton()
      Divider()
      NavigationLink(value: PathManager.Target.languageView) {
        SettingsRow("Language", "globe", detail: Text(language.selection.title))
      }
      Divider()
      NavigationLink(value: PathManager.Target.alerts) {
        SettingsRow("Notifications", "bell.badge")
      }
      .disabled(!store.connectKeyModel.hasAccount)
      Divider()
      if store.demoTeam == nil {
        NavigationLink(value: PathManager.Target.cacheView) {
          SettingsRow("Caches", "internaldrive.fill")
        }
      } else { Text("Demo explanation").font(.footnote).foregroundStyle(.secondary) }
    }.buttonStyle(WorkspacePress()).proCard()
  }

  private var about: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 12) {
        CurrentMarbleIcon().frame(width: 44, height: 44)
        VStack(alignment: .leading, spacing: 3) {
          Text(verbatim: "ConnectUI").font(.title2.bold())
          Text(verbatim: Bundle.main.appVersionInfo).font(.subheadline).foregroundStyle(.secondary)
        }
      }.padding(.bottom, 8)
      Divider()
      Link(destination: URL(string: "mailto:support@gewill.org?subject=ConnectUI%20support")!) {
        SettingsRow("Feedback", "envelope", accessory: "arrow.up.right")
      }
      Text(verbatim: "support@gewill.org")
        .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
      Text("Do not include API keys, account IDs, sales reports or customer data.")
        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Divider()
      Link(destination: URL(string: "?action=write-review", relativeTo: storeURL)!.absoluteURL) {
        SettingsRow("Review on App Store", "star", accessory: "arrow.up.right")
      }
      Divider()
      LegalLinks()
      Divider()
      ShareLink(item: storeURL) {
        SettingsRow("Share App to friends", "square.and.arrow.up", accessory: nil)
      }
      Divider()
      NavigationLink(value: PathManager.Target.licenses) {
        SettingsRow("Open Source", "chevron.left.forwardslash.chevron.right")
      }
    }.buttonStyle(WorkspacePress()).proCard()
  }
}

// One row layout for links, sheets and navigation in Settings.
struct SettingsRow: View {
  @Environment(\.workspaceTint) private var tint
  private let title: LocalizedStringKey
  private let symbol: String
  private let detail: Text?
  private let accessory: String?

  init(_ title: LocalizedStringKey, _ symbol: String,
       detail: Text? = nil, accessory: String? = "chevron.forward") {
    self.title = title
    self.symbol = symbol
    self.detail = detail
    self.accessory = accessory
  }

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: symbol).foregroundStyle(tint).frame(width: 24).accessibilityHidden(true)
      if let detail {
        ViewThatFits(in: .horizontal) {
          HStack {
            Text(title).fixedSize()
            Spacer(minLength: 6)
            detail.foregroundStyle(.secondary).fixedSize()
          }
          VStack(alignment: .leading, spacing: 4) {
            Text(title)
            detail.font(.subheadline).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
        }
      } else {
        Text(title).multilineTextAlignment(.leading)
        Spacer(minLength: 0)
      }
      if let accessory {
        Image(systemName: accessory).font(.caption.bold()).foregroundStyle(.tertiary).accessibilityHidden(true)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 44)
    .contentShape(Rectangle())
  }
}

#if os(iOS)
@MainActor
private final class SystemMarbleIcon: ObservableObject {
  static let shared = SystemMarbleIcon()
  @Published private(set) var selection = UIApplication.shared.alternateIconName ?? MarbleIcon.catseye.rawValue

  func refresh() {
    selection = UIApplication.shared.alternateIconName ?? MarbleIcon.catseye.rawValue
  }
}
#endif

struct CurrentMarbleIcon: View {
  #if os(macOS)
  @AppStorage(MarbleIcon.preferenceKey) private var selection = MarbleIcon.catseye.rawValue
  #else
  @ObservedObject private var systemIcon = SystemMarbleIcon.shared
  private var selection: String { systemIcon.selection }
  #endif

  var body: some View {
    Image((MarbleIcon(rawValue: selection) ?? .catseye).preview)
      .resizable()
      .accessibilityHidden(true)
      #if os(iOS)
      .onAppear { systemIcon.refresh() }
      #endif
  }
}

struct SettingsView_Previews: PreviewProvider {
  static var previews: some View {
    SettingsView().environmentObject(Store.shared)
  }
}

enum MarbleIcon: String, CaseIterable {
  case catseye = "MarbleCatseye"
  case rainbow = "MarbleRainbow"
  case galaxy = "MarbleGalaxy"
  case glacier = "MarbleGlacier"

  var preview: String { rawValue + "Preview" }

  var title: LocalizedStringKey {
    switch self {
    case .catseye: return "Cat’s Eye"
    case .rainbow: return "Rainbow"
    case .galaxy: return "Galaxy"
    case .glacier: return "Glacier"
    }
  }

  #if os(macOS)
  static let preferenceKey = "workspace.dockIcon"

  @MainActor
  func applyToDock() {
    guard self != .catseye, let artwork = NSImage(named: preview) else {
      NSApp.applicationIconImage = nil
      return
    }
    // Icon Composer previews are full bleed. Leave the standard macOS icon margin.
    NSApp.applicationIconImage = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { bounds in
      artwork.draw(in: bounds.insetBy(dx: 50, dy: 50))
      return true
    }
  }
  #endif
}

private struct MarbleIconPicker: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.workspaceAccent) private var accent
  #if os(iOS)
  @Environment(\.scenePhase) private var scenePhase
  @ObservedObject private var systemIcon = SystemMarbleIcon.shared
  private var selection: String { systemIcon.selection }
  @State private var changing = false
  @State private var failed = false
  #else
  @AppStorage(MarbleIcon.preferenceKey) private var selection = MarbleIcon.catseye.rawValue
  #endif
  @ScaledMetric(relativeTo: .caption) private var columnWidth: CGFloat = 72

  var body: some View {
    #if os(iOS)
    if UIApplication.shared.supportsAlternateIcons {
      choices
        .disabled(changing)
        .onChange(of: scenePhase) { phase in
          if phase == .active { systemIcon.refresh() }
        }
        .alert("Couldn’t change the app icon. Please try again.", isPresented: $failed) {
          Button("OK", role: .cancel) {}
        }
    }
    #else
    choices
    #endif
  }

  private var choices: some View {
    VStack(alignment: .leading, spacing: 12) {
      #if os(macOS)
      Text("Dock Icon").font(.title2.bold())
      #else
      Text("App Icon").font(.title2.bold())
      #endif
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) { buttons }
          .frame(minWidth: columnWidth * 4 + 18)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
          buttons
        }
      }
      .frame(maxWidth: 440)
      #if os(macOS)
      Text("Changes the Dock icon while ConnectUI is running.")
        .font(.caption).foregroundStyle(.secondary)
      #endif
    }
    .proCard()
  }

  private var buttons: some View {
    ForEach(MarbleIcon.allCases, id: \.self) { icon in
      let selected = selection == icon.rawValue
      Button { select(icon) } label: {
        VStack(spacing: 6) {
          Image(icon.preview)
            .resizable()
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
            .overlay(alignment: .bottomTrailing) {
              Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 19, weight: .bold))
                .foregroundStyle(.white, accent.gradient)
                .background(.white, in: Circle())
                .scaleEffect(selected || reduceMotion ? 1 : 0.7)
                .opacity(selected ? 1 : 0)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
                .offset(x: 4, y: 3)
                .accessibilityHidden(true)
            }
          Text(icon.title).font(.caption).fontWeight(selected ? .semibold : .regular)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(WorkspacePress())
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }

  private func select(_ icon: MarbleIcon) {
    guard selection != icon.rawValue else { return }
    #if os(iOS)
    guard !changing else { return }
    changing = true
    Haptic.selection()
    Task { @MainActor in
      defer {
        systemIcon.refresh()
        changing = false
      }
      do {
        try await UIApplication.shared.setAlternateIconName(icon == .catseye ? nil : icon.rawValue)
      } catch {
        failed = true
      }
    }
    #else
    icon.applyToDock()
    selection = icon.rawValue
    #endif
  }
}
