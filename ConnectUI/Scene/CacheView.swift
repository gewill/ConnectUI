//
//  CacheView.swift
//  ConnectUI
//
//  Created by will on 09/08/2023.
//

import RealmSwift
import SwiftUI

struct CacheView: View {
  let realm: Realm
  @State var isLoadingPage: Bool = false
  @State var appIconCacheSize: String = "0 B"
  @State var appDataCacheSize: String = "0 B"
  @AppStorage(UserDefaultsKeys.requestDataIgnoreCaches.rawValue) var requestDataIgnoreCaches: Bool = false

  private let iconCache = AppIconCache.shared

  var body: some View {
    ScrollView {
      VStack(alignment: .leading) {
        // App Icon Cache Section
        Text("App Icons")
          .font(.title3)
          .padding(.horizontal)

        VStack {
          Group {
            HStack {
              Text("App icon cache size")
              Spacer()
              Text(appIconCacheSize)
                .foregroundColor(.secondary)
            }

            Button {
              Task {
                await iconCache.clearCache()
                await store.buildIcons?.clear()
                // Older versions also kept a duplicate PNG in Realm.
                try? realm.write {
                  for app in realm.objects(AppModel.self) { app.iconData = nil }
                }
                NotificationCenter.default.post(name: AppIconCache.cleared, object: nil)
                updateIconCacheSize()
                updateDataCacheSize()
              }
            } label: {
              HStack {
                Image(systemName: "trash")
                  .foregroundColor(.pink)
                Text("Clear app icon cache")
                  .foregroundColor(.pink)
                Spacer()
              }
              .contentShape(Rectangle())
            }
          }
          .buttonStyle(.plain)
          .padding()
          .background(.ultraThinMaterial)
          .cornerRadius(Constant.cornerRadius)
          .shadow(radius: 3)
        }

        // App Data Cache Section
        Text("App Data")
          .font(.title3)
          .padding(.horizontal)
          .padding(.top)

        VStack {
          Group {
            HStack {
              Text("App data cache size")
              Spacer()
              Text(appDataCacheSize)
                .foregroundColor(.secondary)
            }

            Button {
              store.clearOverviewCache()
              realm.writeAsync {
                let cachedApps = self.realm.objects(AppModel.self)
                self.realm.delete(cachedApps)
              } onComplete: { _ in
                updateDataCacheSize()
              }
            } label: {
              HStack {
                Image(systemName: "trash")
                  .foregroundColor(.pink)
                Text("Clear app data cache")
                  .foregroundColor(.pink)
                Spacer()
              }
              .contentShape(Rectangle())
            }
          }
          .buttonStyle(.plain)
          .padding()
          .background(.ultraThinMaterial)
          .cornerRadius(Constant.cornerRadius)
          .shadow(radius: 3)
        }

        // Database Cache Section
        Text("Database")
          .font(.title3)
          .padding(.horizontal)
          .padding(.top)

        VStack {
          Group {
            Text("All sales reports save in database by default.")
              .font(.subheadline)
              .foregroundColor(.secondary)
              .frame(maxWidth: .infinity, alignment: .leading)

            Button {
              isLoadingPage = true
              let saleModels = realm.objects(SaleModel.self).where {
                $0.connectKeyId == store.connectKeyModel.id
              }
              realm.writeAsync {
                realm.delete(saleModels)
              } onComplete: { _ in
                isLoadingPage = false
              }
            } label: {
              HStack {
                if isLoadingPage {
                  ProgressView().progressViewStyle(.circular)
                    .padding(.trailing)
                } else {
                  Image(systemName: "xmark.circle")
                    .foregroundColor(.pink)
                }
                Text("Clear all database caches")
                  .foregroundColor(.pink)
                Spacer()
              }
              .contentShape(Rectangle())
            }

            Toggle("Request data, ignore database caches", isOn: $requestDataIgnoreCaches)
              .toggleStyle(.automatic)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .buttonStyle(.plain)
          .padding()
          .background(.ultraThinMaterial)
          .cornerRadius(Constant.cornerRadius)
          .shadow(radius: 3)
        }
      }
      .padding()
    }
    .navigationTitle("Caches")
    .toolbar { ToolbarItem(placement: .primaryAction) { ManualButton(chapter: .cache) } }
    .onAppear {
      updateIconCacheSize()
      updateDataCacheSize()
    }
  }

  private func updateIconCacheSize() {
    Task { appIconCacheSize = await iconCache.getCacheSizeFormatted(additional: store.buildIconSize) }
  }

  private func updateDataCacheSize() {
    let cachedApps = realm.objects(AppModel.self)
    var totalSize: Int64 = store.overviewCacheSize

    for app in cachedApps {
      totalSize += Int64(app.versionSnapshot?.count ?? 0)
      if let iconData = app.iconData {
        totalSize += Int64(iconData.count)
      }
    }

    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    self.appDataCacheSize = formatter.string(fromByteCount: totalSize)
  }
}

#if DEBUG
#Preview {
  if let realm = RealmProvider.preview {
    CacheView(realm: realm)
      .environmentObject(Store.shared)
      .environmentObject(PathManager())
  }
}
#endif
