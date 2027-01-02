import SwiftUI
import UniformTypeIdentifiers

struct AccountsView: View {
  private struct Editor: Identifiable {
    let id = UUID()
    let original: String?
  }
  @EnvironmentObject private var store: Store
  @EnvironmentObject private var navigation: PathManager
  @ObservedObject private var shop = Purchases.shared
  @State private var showPro = false
  @State private var editor: Editor?
  @State private var changing: ConnectKeyModel?
  @State private var removing: ConnectKeyModel?
  @State private var renaming: ConnectKeyModel?
  @State private var name = ""
  @State private var failed = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if store.vaultUnavailable {
          StatusLine("Keychain unavailable. Unlock your device and retry.", .warning)
          Button { store.retryRestore() } label: { Text("Retry").frame(minHeight: 30) }.buttonStyle(.bordered)
        } else {
          Button { Task { await store.refreshAccounts() } } label: {
            Label("Refresh iCloud Keychain", systemImage: "arrow.triangle.2.circlepath")
              .frame(minHeight: 30)
          }.buttonStyle(.bordered).disabled(store.syncState == .reading)
          switch store.syncState {
          case .failed: StatusLine("Keychain unavailable. Unlock your device and retry.", .warning)
          case .conflict: StatusLine("Matching accounts found. Local credentials were preserved.", .warning)
          case .reading: ProgressView().controlSize(.small)
          case .checked:
            StatusLine("Checked this device’s Keychain. Other devices may take time to update.", .success).font(.caption)
          case .idle: EmptyView()
          }
          ForEach(store.book.keys, id: \.id) { key in
            VStack(alignment: .leading, spacing: 10) {
              if key.id == store.book.selected {
                Label("Active account", systemImage: "checkmark.circle.fill")
                  .foregroundStyle(.tint).font(.subheadline)
              }
              Label(LocalizedStringKey(key.cloudID == nil ? "Only on this device" : "iCloud Keychain"),
                    systemImage: key.cloudID == nil ? "lock" : "icloud").font(.caption)
              Text(verbatim: key.displayName).font(.headline)
              Text(verbatim: [key.vendorNumber, key.privateKeyID].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
              Text(verbatim: key.issuerID).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
              HStack {
                if key.id != store.book.selected {
                  Button {
                    guard shop.pro else { showPro = true; return }
                    do {
                      try store.update { try $0.select(key.id) }
                      // The replacement workspace starts on Overview. Expose it
                      // so its normal loaders can fill gaps in this account's cache.
                      navigation.path.removeAll()
                    } catch { failed = true }
                  } label: {
                    Label("Switch account", systemImage: shop.pro ? "arrow.left.arrow.right" : "lock.fill")
                  }
                    .buttonStyle(.borderedProminent)
                }
                Spacer()
                Menu {
                  Button { openEditor(key.id) } label: {
                    if key.id != store.book.selected && !shop.pro {
                      Label("Edit account", systemImage: "lock.fill")
                    } else { Text("Edit account") }
                  }
                  Button("Rename") { name = key.nickname ?? ""; renaming = key }
                  Button { changing = key } label: {
                    Text(LocalizedStringKey(key.cloudID == nil ? "Sync with iCloud" : "Keep only on this device"))
                  }
                  Divider()
                  Button("Remove account", role: .destructive) { removing = key }
                } label: {
                  Label("Manage", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .workspaceMenu()
                .fixedSize(horizontal: true, vertical: false)
              }
            }
            .privacySensitive().proCard()
            .overlay {
              if key.id == store.book.selected {
                RoundedRectangle(cornerRadius: WorkspaceRadius.card).strokeBorder(.tint, lineWidth: 1.5)
                  .allowsHitTesting(false)
              }
            }
          }
          Button { openEditor(nil) } label: {
            Label("Add account", systemImage: !shop.pro && store.book.selected != nil ? "lock.fill" : "plus.circle").frame(minHeight: 30)
          }.buttonStyle(.bordered)
          Text("New accounts stay local until you enable sync. Cached data stays on each device.").font(.callout).foregroundStyle(.secondary)
        }
      }.padding().frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .disabled(store.clearing)
    .navigationTitle("Accounts")
    .task { await store.refreshAccounts() }
    .toolbar { ToolbarItem(placement: .primaryAction) { ManualButton(chapter: .accounts) } }
    .sheet(isPresented: $showPro) { ShopView(isTip: false) }
    .sheet(item: $editor) { item in
      NavigationStack { ConnectKeyView(original: item.original).workspaceScale() }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }
    .alert("Rename", isPresented: showing($renaming), presenting: renaming) { key in
      TextField("Account name", text: $name)
      Button("Save") {
        change {
          guard $0.keys.contains(key) else { throw AccountSync.Failure.conflict }
          try $0.rename(key.id, to: name)
        }
      }
      Button("Cancel", role: .cancel) {}
    }
    .alert("iCloud Keychain", isPresented: showing($changing), presenting: changing) { key in
      Button {
        do { try store.setSync(key.cloudID == nil, for: key) }
        catch { failed = true }
      } label: { Text(LocalizedStringKey(key.cloudID == nil ? "Sync with iCloud" : "Keep only on this device")) }
      Button("Cancel", role: .cancel) {}
    } message: { key in
      Text(verbatim: key.displayName + "\n") + (key.cloudID == nil
        ? Text("Sync this account and its private key to your trusted devices. Turn on iCloud Passwords & Keychain in system settings.")
        : Text("Keep a local copy here and remove the synced credentials from your other devices."))
    }
    .alert("Remove account", isPresented: showing($removing), presenting: removing) { key in
      Button("Remove account", role: .destructive) {
        change {
          guard $0.keys.contains(key) else { throw AccountBook.Failure.missing }
          try $0.remove(key.id)
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { key in
      Text(verbatim: key.displayName + " · " + key.privateKeyID + "\n") + (key.cloudID == nil
        ? Text("Removes local credentials only. Clear cached data separately before removal.")
        : Text("Remove credentials from all synced devices? Cached data will remain."))
    }
    .alert("Could not update accounts. Try again.", isPresented: $failed) {
      Button("Done", role: .cancel) {}
    }
  }

  private func openEditor(_ original: String?) {
    if AccountAccess.canEdit(original: original, selected: store.book.selected, pro: shop.pro) {
      editor = Editor(original: original)
    } else { showPro = true }
  }

  private func showing<T>(_ id: Binding<T?>) -> Binding<Bool> {
    Binding(get: { id.wrappedValue != nil }, set: { if !$0 { id.wrappedValue = nil } })
  }

  private func change(_ action: (inout AccountBook) throws -> Void) {
    do { try store.update(action) } catch { failed = true }
  }
}

// Color marks the symbol only. The text keeps the primary color for contrast.
private struct StatusLine: View {
  enum Kind {
    case success, warning, failure, neutral

    var symbol: String {
      switch self {
      case .success: return "checkmark.circle.fill"
      case .warning: return "exclamationmark.triangle.fill"
      case .failure: return "xmark.circle.fill"
      case .neutral: return "minus.circle"
      }
    }

    var color: Color {
      switch self {
      case .success: return .green
      case .warning: return .orange
      case .failure: return .red
      case .neutral: return .secondary
      }
    }
  }

  let message: LocalizedStringKey
  let kind: Kind

  init(_ message: LocalizedStringKey, _ kind: Kind) {
    self.message = message
    self.kind = kind
  }

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: kind.symbol).foregroundStyle(kind.color).accessibilityHidden(true)
      Text(message).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
    }
  }
}

private extension APIAccess {
  var kind: StatusLine.Kind {
    switch self {
    case .allowed: return .success
    case .denied, .unauthorized: return .failure
    case .unavailable, .unchecked: return .neutral
    case .offline, .limited, .failed: return .warning
    }
  }
}

struct ConnectKeyView: View {
  let original: String?
  private var saved: ConnectKeyModel {
    store.book.keys.first { $0.id == original } ?? ConnectKeyModel()
  }
  @EnvironmentObject private var store: Store
  @ObservedObject private var shop = Purchases.shared
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model = ConnectKeyViewModel()
  @Environment(\.scenePhase) private var phase
  @Environment(\.openURL) private var openURL
  @State private var importing = false
  @State private var importFailed = false

  var body: some View {
    List {
      if store.vaultUnavailable {
        Section {
          Text("Keychain unavailable. Unlock your device and retry.")
          Button("Retry") { store.retryRestore() }
        }
      } else if !AccountAccess.canEdit(original: original, selected: store.book.selected, pro: shop.pro) {
        Text("All other features are free with one account.")
      } else {
        Section {
          field("Account name", Binding(get: { model.draft.nickname ?? "" }, set: { model.draft.nickname = $0 }))
          if saved.cloudID != nil { Text("Keep this account local before changing its IDs.").font(.caption) }
          field("Issuer ID", $model.draft.issuerID).disabled(saved.cloudID != nil)
          field("Vendor number (required for sales)", $model.draft.vendorNumber).disabled(saved.cloudID != nil)
          field("Private Key ID", $model.draft.privateKeyID).disabled(saved.cloudID != nil)
          VStack(alignment: .leading, spacing: 8) {
            Text("Private Key").bold()
            SecureField("Private Key", text: $model.draft.privateKey)
              .privacySensitive()
              .onChange(of: model.draft.privateKey) { value in
                if !value.isEmpty { importFailed = false }
              }
            if !saved.privateKey.isEmpty {
              Text("Leave blank to reuse the saved key for the same Issuer ID and Key ID.")
                .font(.caption).foregroundStyle(.secondary)
            }
            Button { importing = true } label: {
              Label("Import .p8", systemImage: "doc.badge.plus").frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.borderless)
            if importFailed { StatusLine("Cannot read the private key file.", .failure) }
          }
        }
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        Section("Verify") {
          Button("API test") { model.check(using: saved) }
            .disabled(importFailed || model.state == .checking || store.clearing)
          status
          if let report = model.report {
            #if os(iOS)
            if report.apps == .offline {
              Text("Check your connection and allow wireless data for ConnectUI in Settings.")
              Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
              }
            }
            #endif
            access("Apps", report.apps)
            access("Versions", report.versions)
            access("Customer Reviews", report.reviews)
            access("Sales reports", report.sales)
            Text("Versions and reviews are checked on one app. Sales uses one daily report.")
              .font(.caption).foregroundStyle(.secondary)
          }
          Button("Save and activate") {
            if model.save(using: saved, session: store.sessionID, persist: { key in
              try store.update { try $0.save(key, replacing: original) }
            }) {
              dismiss()
            }
          }
          .disabled(model.state != .verified || store.clearing)
        }
        Section("Help") {
          Text("Generate-Key")
          Text("Get-Vendor-Number")
        }
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle("Connect API Key")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
    .toolbar {
      ToolbarItem(placement: .cancellationAction) {
        Button("Cancel", role: .cancel) { dismiss() }
      }
      ToolbarItem(placement: .primaryAction) { ManualButton(chapter: .manual) }
    }
    .onAppear { model.begin(saved, session: store.sessionID) }
    .onChange(of: phase) { value in
      if value == .active, model.report?.apps == .offline, model.state == .rejected,
         !store.clearing, !importFailed {
        model.check(using: saved)
      }
    }
    .onChange(of: saved) { _ in if original != nil { dismiss() } }
    .onChange(of: store.sessionID) { _ in dismiss() }
    .onDisappear { model.invalidate() }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
      switch result {
      case .success(let url): importFailed = !model.importKey(url)
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled {
          model.invalidate()
          importFailed = true
        }
      }
    }
  }

  private func access(_ label: LocalizedStringKey, _ status: APIAccess) -> some View {
    LabeledContent { StatusLine(status.title, status.kind) } label: { Text(label) }
  }

  private func field(_ name: LocalizedStringKey, _ value: Binding<String>) -> some View {
    VStack(alignment: .leading) {
      Text(name).bold()
      TextField(name, text: value).privacySensitive()
    }
  }

  @ViewBuilder private var status: some View {
    switch model.state {
    case .editing: EmptyView()
    case .checking: ProgressView("Testing...")
    case .verified: StatusLine("Verified. Save to apply.", .success)
    case .invalid: StatusLine("Check the IDs, vendor number and private key.", .failure)
    case .rejected: StatusLine("No verified access. Check the results below.", .failure)
    case .duplicate: StatusLine("This account already exists. Edit it instead.", .warning)
    case .saveFailed: StatusLine("Could not save to Keychain. Verify and try again.", .failure)
    case .stale: StatusLine("Account changed. Verify again.", .warning)
    }
  }
}
