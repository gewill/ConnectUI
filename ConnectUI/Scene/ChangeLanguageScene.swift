import SwiftUI

struct ChangeLanguageScene: View {
  @ObservedObject private var language = AppLanguage.shared
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var changed = false

  var body: some View {
    List(LocaleConstants.allCases) { option in
      Button {
        guard option != language.selection else { return }
        language.select(option)
      } label: {
        HStack {
          VStack(alignment: .leading) {
            Text(option.title)
            if option == .system {
              Text(LocaleConstants.systemLanguage.title).font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer()
          let selected = option == language.selection
          Image(systemName: "checkmark").foregroundStyle(.tint)
            .scaleEffect(selected || reduceMotion ? 1 : 0.7)
            .opacity(selected ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selected)
            .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(option == language.selection ? .isSelected : [])
    }
    .navigationTitle("Language")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    // Present only after the root has propagated the selected locale.
    .onChange(of: language.selection) { _ in changed = true }
    .safeAreaInset(edge: .bottom) {
      if changed { restartNotice.transition(.opacity) }
    }
    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: changed)
  }

  private var restartNotice: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Language changed").font(.headline)
      Text("Some changes take effect after restarting the app.")
        .fixedSize(horizontal: false, vertical: true)
      HStack {
        Spacer()
        #if os(macOS)
        Button("Later") { changed = false }.keyboardShortcut(.cancelAction)
        Button("Restart", action: restart).keyboardShortcut(.defaultAction)
        #else
        Button("OK") { changed = false }.buttonStyle(.borderedProminent)
        #endif
      }
    }
    .padding(24)
    .background(.regularMaterial)
  }

  #if os(macOS)
  private func restart() {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { app, error in
      DispatchQueue.main.async {
        if let error { NSAlert(error: error).runModal(); return }
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        NSApp.terminate(nil)
      }
    }
  }
  #endif
}
