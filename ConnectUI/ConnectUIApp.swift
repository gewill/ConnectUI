//
//  ConnectUIApp.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import FileKit
import SwiftUI
import RealmSwift

#if os(macOS)
import AppKit
#endif

@main
struct ConnectUIApp: App {
  @State private var database = Result { try RealmProvider.open() }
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
      Group {
        switch database {
        case .success(let realm):
          MainView(realm: realm)
            .environmentObject(store)
            .environmentObject(pathManager)
            .environment(\.realmConfiguration, realm.configuration)
        case .failure:
          DatabaseFailureView { database = Result { try RealmProvider.open() } }
        }
      }
      .environment(\.locale, Locale(identifier: selectedLocale.identifier))
    }
    .commands {
      CommandGroup(replacing: .newItem) {}
    }
  }
}

#if os(macOS)
// MARK: - AppDelegate

class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    if let name = UserDefaults.standard.string(forKey: MarbleIcon.preferenceKey),
       let icon = MarbleIcon(rawValue: name) {
      icon.applyToDock()
    }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }
}
#endif

struct DatabaseFailureView: View {
  let retry: () -> Void

  var body: some View {
    VStack(spacing: 16) {
      Text("Could not open the local database.").font(.headline)
      Text("Your database was not deleted. Check available storage and try again.")
      Button("Retry", action: retry)
    }
    .multilineTextAlignment(.center)
    .padding()
  }
}
