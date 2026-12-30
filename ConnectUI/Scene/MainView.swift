//
//  MainView.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import SwiftUI
import RealmSwift

struct MainView: View {
  @Environment(\.colorScheme) private var colorScheme
  let realm: Realm
  @EnvironmentObject var pathManager: PathManager
  @EnvironmentObject var store: Store

  @AppStorage(WorkspaceAccent.preferenceKey) private var accent = WorkspaceAccent.indigo
  @AppStorage("workspace.appearance") private var appearance = 0

  var body: some View {
    NavigationStack(path: $pathManager.path) {
      NativeWorkspace(realm: realm, accountID: store.connectKeyModel.id, appearance: $appearance)
        .id(store.sessionID)
        #if os(iOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
        .navigationDestination(for: PathManager.Target.self, destination: destinationView)
    }
    .preferredColorScheme(appearance == 0 ? nil : (appearance == 1 ? .light : .dark))
    .environment(\.workspaceAccent, accent)
    .environment(\.workspaceTint, accent.tint(in: colorScheme))
    .tint(accent.tint(in: colorScheme))
    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
  }

  @ViewBuilder
  func destinationView(for target: PathManager.Target) -> some View {
    switch target {
    case .settingsView:
      SettingsView()
    case .connectKeyView:
      ConnectKeyView()
    case .languageView:
      ChangeLanguageScene()
    case .cacheView:
      CacheView(realm: realm)
    case .licenses:
      OpenSourceScene()
    case let .openSource(model):
      OpenSourceDetailView(model: model)
    case let .app(appId), let .reviews(appId):
      let cached = realm.object(ofType: AppModel.self, forPrimaryKey: appId)
      AppView(appId: appId, cachedApp: cached?.accountID == store.connectKeyModel.id ? cached : nil, showReviews: target == .reviews(appId))
        .id([store.sessionID.uuidString, appId])
    }
  }
}

#if DEBUG
#Preview {
  if let realm = RealmProvider.preview {
    MainView(realm: realm)
      .environmentObject(Store.shared)
      .environmentObject(PathManager())
  }
}
#endif
