import SwiftUI
import RealmSwift
import UserNotifications

struct AlertSettings: View {
  let realm: Realm
  @ObservedObject private var alerts = AlertCenter.shared
  @EnvironmentObject private var store: Store
  @Environment(\.scenePhase) private var phase
  @Environment(\.openURL) private var openURL
  @State private var busy = false

  private var apps: [AppModel] {
    realm.objects(AppModel.self).filter { !$0.isArchived && $0.accountID == store.connectKeyModel.id }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }

  private func binding<T>(_ get: @escaping (AlertOptions) -> T, _ set: @escaping (inout AlertOptions, T) -> Void) -> Binding<T> {
    Binding(get: { get(alerts.options) }, set: { value in
      guard !busy else { return }
      var next = alerts.options
      set(&next, value)
      busy = true
      Task { await alerts.configure(next); busy = false }
    })
  }

  private func notice(_ text: LocalizedStringKey) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
      Text(text).font(.callout).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
    }.padding(14).noticeSurface()
  }

  private func preview(_ kind: AlertKind) {
    let app = apps.first { alerts.options.includes($0.appId) }
    let review = store.reviewInbox().items.first {
      alerts.options.includes($0.appID) && $0.review.rating <= alerts.options.maximumStars
    }
    let dates = AlertHistory.dates(Date())
    let event = AlertEvent(kind: kind, app: kind == .review ? review?.appID ?? "" : kind == .status ? app?.appId ?? "" : "",
                           item: kind == .review ? review?.review.id ?? "" : "sample",
                           date: kind == .weekly ? dates.week : dates.daily[0])
    let owner = store.sessionID
    Task {
      guard owner == store.sessionID, store.demoTeam != nil else { return }
      guard kind != .review && kind != .status || !event.app.isEmpty else { alerts.failed = true; return }
      alerts.failed = false
      _ = await alerts.send(event, detail: kind == .review ? review?.review.title ?? "" : kind == .status ? app?.name ?? "" : "")
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Text("Notifications").font(.largeTitle.bold())
          Spacer()
          ManualButton(chapter: .alerts)
        }
        VStack(alignment: .leading, spacing: 12) {
          Text(verbatim: store.connectKeyModel.displayName).font(.headline)
          Text(store.demoTeam == nil ? LocalizedStringKey("Only the active account is checked. Background checks depend on the system.") : LocalizedStringKey("Demo notifications"))
            .font(.callout).foregroundStyle(.secondary)
          ForEach(AlertKind.allCases, id: \.self) { kind in
            Divider()
            Toggle(LocalizedStringKey(kind.rawValue), isOn: binding({ $0.kinds.contains(kind) }) {
              if $1 { $0.kinds.insert(kind) } else { $0.kinds.remove(kind) }
            }).accessibilityIdentifier("alerts." + kind.rawValue)
            if kind == .review && alerts.options.kinds.contains(.review) {
              Picker("Maximum rating", selection: binding({ $0.maximumStars }) { $0.maximumStars = $1 }) {
                ForEach(1...5, id: \.self) { Text(verbatim: "≤ \($0) ★").tag($0) }
              }
            }
          }
          Divider()
          Toggle("Hide notification details", isOn: binding({ $0.hide }) { $0.hide = $1 })
        }.proCard()
        if alerts.denied {
          notice("Allow notifications in System Settings.")
        }
        #if os(iOS)
        if store.demoTeam == nil && alerts.options.enabled && alerts.backgroundUnavailable {
          notice("Background App Refresh is off. Checks resume when you open ConnectUI.")
        }
        if alerts.denied || (store.demoTeam == nil && alerts.options.enabled && alerts.backgroundUnavailable) {
          Button("Open Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
          }
        }
        #endif
        if alerts.failed {
          if alerts.options.enabled && store.demoTeam == nil {
            RetryNotice(message: "Could not complete the check. Try again.") {
              Task { await alerts.check(manual: true) }
            }.disabled(alerts.running)
          } else {
            notice("Could not complete the check. Try again.")
          }
        }
        if alerts.options.enabled {
          if store.demoTeam == nil {
            #if os(macOS)
            Toggle("Check when ConnectUI is closed", isOn: Binding(
              get: { alerts.registered }, set: { alerts.setAgent($0) }))
            #endif
            if let date = alerts.lastCheck { Text("Updated \(date.formatted())").font(.caption) }
            Button("Check now") { Task { await alerts.check(manual: true) } }
              .buttonStyle(.borderedProminent).disabled(alerts.running)
          } else {
            let enabled = AlertKind.allCases.filter { alerts.options.kinds.contains($0) }
            if enabled.count == 1, let kind = enabled.first {
              Button("Demo notification") { preview(kind) }.buttonStyle(.borderedProminent)
            } else {
              Menu("Demo notification") {
                ForEach(enabled, id: \.self) { kind in
                  Button(LocalizedStringKey(kind.rawValue)) { preview(kind) }
                }
              }
            }
          }
          Button("Turn off notifications", role: .destructive) {
            var next = alerts.options
            next.kinds.removeAll()
            Task { await alerts.configure(next) }
          }
        }
        VStack(alignment: .leading, spacing: 12) {
          Toggle("All apps", isOn: binding({ $0.allApps }) { $0.allApps = $1 })
          if !alerts.options.allApps {
            Text("Select apps for sales, refunds, versions and reviews. API alerts apply to the account.")
              .font(.callout).foregroundStyle(.secondary)
            ForEach(apps, id: \.appId) { app in
              let id = app.appId
              Toggle(app.name, isOn: binding({ $0.apps.contains(id) }) {
                if $1 { $0.apps.insert(id) } else { $0.apps.remove(id) }
              })
            }
          }
        }.proCard()
      }
      .toggleStyle(.switch).disabled(busy).frame(maxWidth: 640).padding(16)
    }
    .task(id: phase) {
      if phase == .active {
        alerts.denied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
      }
    }
  }
}
