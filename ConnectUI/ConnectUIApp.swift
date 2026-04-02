//
//  ConnectUIApp.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import FileKit
import SwiftUI

#if os(macOS)
import AppKit
#endif

@main
struct ConnectUIApp: App {
  let store = Store.shared
  @StateObject var pathManager = PathManager()
  @AppStorage(UserDefaultsKeys.selectedLocale.rawValue) var selectedLocale: LocaleConstants = .system
#if os(macOS)
  @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
#endif

  // MARK: - life cycle

  init() {
    print("📦: \(Path.userDocuments)")
  }

  var body: some Scene {
    WindowGroup {
      MainView()
        .environmentObject(store)
        .environmentObject(pathManager)
        .environment(\.locale, Locale(identifier: selectedLocale.identifier))
        .environment(\.realmConfiguration, RealmProvider.main.configuration)
    }
    .commands {
      CommandGroup(replacing: .newItem) {}
    }
  }
}

#if os(macOS)
// MARK: - AppDelegate

class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }
}
#endif
