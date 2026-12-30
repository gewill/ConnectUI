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
  @ObservedObject private var language = AppLanguage.shared
  @State private var database = Result { try RealmProvider.open() }
  let store = Store.shared
  @StateObject var pathManager = PathManager()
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
            #if os(macOS)
            .frame(minWidth: 650, minHeight: 460)
            #endif
            .environmentObject(store)
            .environmentObject(pathManager)
            .environment(\.realmConfiguration, realm.configuration)
        case .failure:
          DatabaseFailureView { database = Result { try RealmProvider.open() } }
        }
      }
      .environment(\.locale, Locale(identifier: language.selection.identifier))
    }
    .commands {
      CommandGroup(replacing: .newItem) {}
      #if os(macOS)
      InterfaceScaleCommands()
      #endif
    }
  }
}

#if os(macOS)
enum InterfaceScale: Int, CaseIterable {
  case normal = 100, medium = 110, large = 125, maximum = 150
  static let key = "workspace.interfaceScale"
  var factor: CGFloat { CGFloat(rawValue) / 100 }
  var larger: Self { Self.allCases.first { $0.rawValue > rawValue } ?? self }
  var smaller: Self { Self.allCases.last { $0.rawValue < rawValue } ?? self }
}

private struct InterfaceScaleCommands: Commands {
  @AppStorage(InterfaceScale.key) private var scale = InterfaceScale.normal

  var body: some Commands {
    CommandGroup(after: .toolbar) {
      Divider()
      Button("Zoom in") { scale = scale.larger }
        .keyboardShortcut("+", modifiers: .command)
        .disabled(scale == .maximum)
      Button("Zoom out") { scale = scale.smaller }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(scale == .normal)
      Button("Actual size") { scale = .normal }
        .keyboardShortcut("0", modifiers: .command)
    }
  }
}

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
