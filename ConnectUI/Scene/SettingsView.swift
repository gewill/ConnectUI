//
//  SettingsView.swift
//  ConnectUI
//
//  Created by will on 05/08/2023.
//

import SwiftUI

struct SettingsView: View {
  @Environment(\.openURL) var openURL
  let appStoreUrl = "https://apps.apple.com/app/id1672859290"
  let writeReview = "?action=write-review"

  var body: some View {
    ScrollView {
      VStack {
        Group {
          NavigationLink(value: PathManager.Target.connectKeyView) {
            HStack {
              Text("Connect API Key")
              Spacer()
              Image.chevronRight
            }
            .contentShape(Rectangle())
          }

          NavigationLink(value: PathManager.Target.languageView) {
            HStack {
              Text("Language")
              Spacer()
              Image.chevronRight
            }
            .contentShape(Rectangle())
          }

          NavigationLink(value: PathManager.Target.cacheView) {
            HStack {
              Text("Caches")
              Spacer()
              Image.chevronRight
            }
            .contentShape(Rectangle())
          }
        }
        .buttonStyle(.plain)
        .padding()
        .background(.ultraThinMaterial)
        .cornerRadius(Constant.cornerRadius)
        .shadow(radius: 3)
      }
      .padding()

      MarbleIconPicker()
        .padding(.horizontal)

      VStack {
        Group {
          HStack(alignment: .center, spacing: Constant.padding) {
            Text("App Version")
            Spacer()
            Text(Bundle.main.appVersionInfo)
          }

          Button(action: {
            openURL(URL(string: appStoreUrl + writeReview)!)
          }, label: {
            HStack {
              Text("Review on App Store")
              Spacer()
              Image.chevronRight
            }
          })

          HStack {
            ShareLink(item: URL(string: appStoreUrl)!) {
              Text("Share App to friends")
            }
            Spacer()
            Image.chevronRight
          }
          
          NavigationLink(value: PathManager.Target.licenses) {
            HStack {
              Text("Open Source")
              Spacer()
              Image.chevronRight
            }
            .contentShape(Rectangle())
          }
        }
        .buttonStyle(.plain)
        .padding()
        .background(.ultraThinMaterial)
        .cornerRadius(Constant.cornerRadius)
        .shadow(radius: 3)
      }
      .padding()
    }
    .toolbar {
      ToolbarItem(placement: .principal) {
        Text("Settings").font(.title)
      }
    }
  }
}

struct SettingsView_Previews: PreviewProvider {
  static var previews: some View {
    SettingsView()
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
  #if os(iOS)
  @Environment(\.scenePhase) private var scenePhase
  @State private var selection = UIApplication.shared.alternateIconName ?? MarbleIcon.catseye.rawValue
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
          if phase == .active { refresh() }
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
      Text("Dock Icon").font(.headline)
      #else
      Text("App Icon").font(.headline)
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
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Constant.cornerRadius))
    .shadow(radius: 3)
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
              if selected {
                Image(systemName: "checkmark.circle.fill")
                  .font(.system(size: 19, weight: .bold))
                  .foregroundStyle(.white, .indigo)
                  .background(.white, in: Circle())
                  .offset(x: 4, y: 3)
                  .accessibilityHidden(true)
              }
            }
          Text(icon.title).font(.caption).fontWeight(selected ? .semibold : .regular)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }

  private func select(_ icon: MarbleIcon) {
    guard selection != icon.rawValue else { return }
    #if os(iOS)
    guard !changing else { return }
    changing = true
    Task { @MainActor in
      defer {
        refresh()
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

  #if os(iOS)
  private func refresh() {
    selection = UIApplication.shared.alternateIconName ?? MarbleIcon.catseye.rawValue
  }
  #endif
}
