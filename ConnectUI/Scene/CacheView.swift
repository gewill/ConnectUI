import RealmSwift
import SwiftUI

enum AccountCache: String, CaseIterable, Identifiable {
  case icons, apps, sales
  var id: Self { self }
  var title: LocalizedStringKey {
    switch self {
    case .icons: return "Clear app icon cache"
    case .apps: return "Clear app data cache"
    case .sales: return "Clear sales reports"
    }
  }
  var scope: LocalizedStringKey {
    switch self {
    case .icons: return "App icons and build artwork"
    case .apps: return "App directory, versions and reviews"
    case .sales: return "Sales reports and summaries"
    }
  }

  @MainActor func clearRows(in realm: Realm, account: String) async throws {
    guard !account.isEmpty, account != "__" else { throw CancellationError() }
    try await realm.asyncWrite {
      let apps = realm.objects(AppModel.self).where { $0.accountID == account }
      switch self {
      case .icons: for app in apps { app.iconData = nil }
      case .apps: realm.delete(apps)
      case .sales: realm.delete(realm.objects(SaleModel.self).where { $0.connectKeyId == account })
      }
    }
  }
}

struct CacheView: View {
  let realm: Realm
  @EnvironmentObject private var store: Store
  @State private var pending: AccountCache?
  @State private var session = UUID()
  // Progress and results belong to the card that was tapped.
  private struct Outcome { let kind: AccountCache; let cleared: Bool }
  @State private var clearing: AccountCache?
  @State private var outcome: Outcome?
  @State private var iconSize = "—"
  @AppStorage(UserDefaultsKeys.requestDataIgnoreCaches.rawValue) private var ignore = false

  private var accountLabel: String {
    let key = store.connectKeyModel
    return [key.nickname ?? "", key.vendorNumber, key.privateKeyID, key.issuerID]
      .filter { !$0.isEmpty }.joined(separator: " · ")
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if store.connectKeyModel.hasAccount {
          Text(verbatim: accountLabel).font(.subheadline).foregroundStyle(.secondary).privacySensitive()
        } else {
          Text("Connect your API key to see your apps")
        }
        ForEach(AccountCache.allCases) { kind in
          VStack(alignment: .leading, spacing: 10) {
            Text(kind.scope).font(.headline)
            summary(kind).font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 10) {
              Button(role: .destructive) {
                outcome = nil
                session = store.sessionID
                pending = kind
              } label: {
                Label(kind.title, systemImage: "trash").frame(minHeight: 30)
              }
              .buttonStyle(.bordered)
              .disabled(store.clearing || !store.connectKeyModel.hasAccount)
              ZStack {
                if clearing == kind { ProgressView().controlSize(.small) }
              }.frame(width: 20, height: 20)
            }
            if let outcome, outcome.kind == kind {
              Label {
                Text(outcome.cleared ? "Cache cleared." : "Could not finish clearing the cache. Check the account and retry.")
              } icon: {
                Image(systemName: outcome.cleared ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                  .foregroundStyle(outcome.cleared ? Color.green : Color.orange)
              }.font(.callout)
            }
          }.proCard()
        }
        Toggle("Request data, ignore database caches", isOn: $ignore).proCard()
      }.padding().frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .navigationTitle("Caches")
    .toolbar { ToolbarItem(placement: .primaryAction) { ManualButton(chapter: .cache) } }
    .task(id: store.sessionID) { await updateSize() }
    .onChange(of: store.sessionID) { _ in pending = nil; outcome = nil }
    .alert("Clear only this account?", isPresented: Binding(
      get: { pending != nil }, set: { if !$0 { pending = nil } }
    ), presenting: pending) { kind in
      Button(kind.title, role: .destructive) {
        let expected = session
        Task {
          clearing = kind
          do {
            try await store.clear(kind, in: realm, session: expected)
            outcome = Outcome(kind: kind, cleared: true)
          } catch {
            outcome = Outcome(kind: kind, cleared: false)
          }
          clearing = nil
          await updateSize()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: { kind in
      Text(kind.scope) + Text(verbatim: "\n") + Text(verbatim: accountLabel)
    }
  }

  private func updateSize() async {
    let session = store.sessionID
    let id = store.connectKeyModel.id
    let bytes = realm.objects(AppModel.self).where { $0.accountID == id }
      .reduce(store.buildIconSize) { $0 + Int64($1.iconData?.count ?? 0) }
    let size = await store.publicIcons.getCacheSizeFormatted(additional: bytes)
    if session == store.sessionID { iconSize = size }
  }

  private func summary(_ kind: AccountCache) -> Text {
    let id = store.connectKeyModel.id
    guard store.connectKeyModel.hasAccount else { return Text("—") }
    switch kind {
    case .icons: return Text(iconSize)
    case .apps:
      let apps = realm.objects(AppModel.self).where { $0.accountID == id }
      let bytes = apps.reduce(store.overviewCacheSize) { $0 + Int64($1.versionSnapshot?.count ?? 0) }
      let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
      return Text("Apps") + Text(verbatim: " · \(apps.count) · ≈ " + size)
    case .sales:
      let count = realm.objects(SaleModel.self).where { $0.connectKeyId == id }.count
      return Text("Sales reports") + Text(verbatim: " · \(count)")
    }
  }
}
