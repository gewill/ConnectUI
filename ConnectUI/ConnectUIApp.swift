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
  @ObservedObject private var store = Store.shared
#if os(macOS)
  @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
#endif

  // MARK: - life cycle

  init() {
    #if os(macOS)
    if CommandLine.arguments.contains("--check-notifications") {
      // launchd starts the signed host without a window. A running host has its own scheduler.
      guard NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
        .allSatisfy({ $0.processIdentifier == ProcessInfo.processInfo.processIdentifier }) else { exit(0) }
      NSApplication.shared.setActivationPolicy(.prohibited)
      Task { @MainActor in
        let ok = await AlertCenter.shared.runAgent()
        exit(ok ? 0 : 1)
      }
      RunLoop.main.run()
      exit(1)
    }
    #endif
    DashboardWriter.restore()
    AlertCenter.shared.start()
    print("📦: \(Path.userDocuments)")
  }

  var body: some Scene {
    WindowGroup(id: "workspace") {
      AccountRoot(team: store.demoTeam)
        .id(store.demoTeam)
        .environmentObject(store)
        .environment(\.locale, Locale(identifier: language.selection.identifier))
        .onChange(of: language.selection) { _ in
          if store.demoTeam != nil { store.reviewInbox().relocalizeSamples() }
        }
    }
    .commands {
      CommandGroup(replacing: .newItem) {}
      WorkspaceCommands()
      #if os(macOS)
      InterfaceScaleCommands()
      #endif
    }
  }
}

private struct WorkspaceCommands: Commands {
  @FocusedObject private var workspace: PathManager?

  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button("Settings") { workspace?.openSettings() }
        .keyboardShortcut(",", modifiers: .command)
        .disabled(workspace == nil)
    }
    CommandGroup(after: .toolbar) {
      Divider()
      ForEach(WorkspacePage.allCases, id: \.self) { page in
        Button(page.name) { workspace?.show(page) }
          .keyboardShortcut(page.shortcut, modifiers: .command)
          .disabled(workspace == nil)
      }
      Divider()
      Button("Refresh") { workspace?.refresh() }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(workspace?.canRefresh != true)
      Button("Search") { workspace?.search() }
        .keyboardShortcut("f", modifiers: .command)
        .disabled(workspace?.canSearch != true)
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

private struct AccountRoot: View {
  let team: Int?
  @State private var database: Result<Realm, Error>

  // Install the URL handler on the first render, including widget cold launches.
  @MainActor init(team: Int?) {
    self.team = team
    _database = State(initialValue: Result {
      if let team { return try DemoWorkspace.open(team) }
      return try RealmProvider.open()
    })
  }

  private func open() {
    database = Result {
      if let team { return try DemoWorkspace.open(team) }
      return try RealmProvider.open()
    }
  }

  var body: some View {
    Group {
      switch database {
      case .success(let realm):
        MainView(realm: realm)
          .environment(\.realmConfiguration, realm.configuration)
      case .failure:
        VStack {
          DatabaseFailureView { open() }
          if team != nil { DemoButton() }
        }
      }
    }
    #if os(macOS)
    .frame(minWidth: 650, minHeight: 460)
    #endif
  }
}
