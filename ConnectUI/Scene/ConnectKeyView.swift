import SwiftUI
import UniformTypeIdentifiers

struct ConnectKeyView: View {
  @EnvironmentObject private var store: Store
  @Environment(\.dismiss) private var dismiss
  @StateObject private var model = ConnectKeyViewModel()
  @State private var importing = false
  @State private var importFailed = false

  var body: some View {
    List {
      if store.vaultUnavailable {
        Section {
          Text("Keychain unavailable. Unlock your device and retry.")
          Button("Retry") { store.retryRestore() }
        }
      } else {
        Section {
          field("Issuer ID", $model.draft.issuerID)
          field("Vendor Number", $model.draft.vendorNumber)
          field("Private Key ID", $model.draft.privateKeyID)
          VStack(alignment: .leading, spacing: 8) {
            Text("Private Key").bold()
            SecureField("Private Key", text: $model.draft.privateKey)
              .privacySensitive()
              .onChange(of: model.draft.privateKey) { value in
                if !value.isEmpty { importFailed = false }
              }
            if !store.connectKeyModel.privateKey.isEmpty {
              Text("Leave blank to reuse the saved key for the same Issuer ID and Key ID.")
                .font(.caption).foregroundStyle(.secondary)
            }
            Button("Import .p8") { importing = true }
            if importFailed { Text("Cannot read the private key file.").foregroundStyle(.red) }
          }
        }
        .autocorrectionDisabled()
        #if os(iOS)
        .textInputAutocapitalization(.never)
        #endif
        Section("Verify") {
          Button("API test") { model.check(using: store.connectKeyModel) }
            .disabled(importFailed || model.state == .checking || store.clearing)
          status
          Button("Save") {
            if model.save(using: store.connectKeyModel, session: store.sessionID, persist: store.save) {
              dismiss()
            }
          }
          .disabled(model.state != .verified || store.clearing)
          Button("Cancel", role: .cancel) { dismiss() }
        }
        Section("Help") {
          Text("Generate-Key")
          Text("Get-Vendor-Number")
        }
      }
    }
    .navigationTitle("Connect API Key")
    .toolbar { ToolbarItem(placement: .primaryAction) { ManualButton(chapter: .manual) } }
    .onAppear { model.begin(store.connectKeyModel, session: store.sessionID) }
    .onChange(of: store.sessionID) { session in
      model.begin(store.connectKeyModel, session: session)
    }
    .onDisappear { model.invalidate() }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
      guard case .success(let url) = result else {
        model.invalidate()
        importFailed = true
        return
      }
      let access = url.startAccessingSecurityScopedResource()
      defer { if access { url.stopAccessingSecurityScopedResource() } }
      model.invalidate()
      guard url.pathExtension.lowercased() == "p8",
            let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...16384).contains(size),
            let pem = try? String(contentsOf: url, encoding: .utf8),
            pem.contains("-----BEGIN PRIVATE KEY-----"), pem.contains("-----END PRIVATE KEY-----"),
            !ConnectKeyModel(privateKey: pem).truePrivateKey.isEmpty else {
        importFailed = true
        return
      }
      importFailed = false
      model.draft.privateKey = ConnectKeyModel(privateKey: pem).truePrivateKey
    }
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
    case .verified: Label("Verified. Save to apply.", systemImage: "checkmark.circle")
    case .invalid: Text("Check the IDs, vendor number and private key.")
    case .rejected: Text("Verification failed. Check network, credentials and sales access.")
    case .saveFailed: Text("Could not save to Keychain. Verify and try again.")
    case .stale: Text("Account changed. Verify again.")
    }
  }
}
