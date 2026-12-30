//
//  MainView.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import SwiftUI
import RealmSwift

struct MainView: View {
  let realm: Realm
  @EnvironmentObject var pathManager: PathManager
  @EnvironmentObject var store: Store

  var body: some View {
    NavigationStack(path: $pathManager.path) {
      TabView {
        AppsListView(realm: realm, accountID: store.connectKeyModel.id)
          .id(store.connectKeyModel.id)
          .tabItem {
            Label("Apps", systemImage: "square.grid.2x2")
          }
        ReportView(realm: realm)
          .tabItem {
            Label("Reports", systemImage: "chart.bar.fill")
          }
      }
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Button {
            pathManager.path.append(PathManager.Target.settingsView)
          } label: {
            Image(systemName: "gear")
          }
        }
      }
      .navigationDestination(for: PathManager.Target.self) { target in
        destinationView(for: target)
      }
    }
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
    case let .openSource(model):
      if let model = model {
        OpenSourceDetailView(model: model)
      }
    case let .app(appId):
      let cached = realm.object(ofType: AppModel.self, forPrimaryKey: appId)
      AppView(appId: appId, cachedApp: cached?.accountID == store.connectKeyModel.id ? cached : nil)
        .id(store.connectKeyModel.id)
        .environmentObject(store)
    default:
      EmptyView()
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
