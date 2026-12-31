//
//  AppsListView.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import RealmSwift
import SwiftUI

struct AppsListView: View {
  @Environment(\.workspaceTint) private var workspaceTint
  @ObservedObject var viewModel: AppsListViewModel

  @EnvironmentObject var pathManager: PathManager
  var active = true
  @FocusState private var searching: Bool
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.workspaceShort) private var short

  private var allowsSplit: Bool {
    #if os(iOS)
    UIDevice.current.userInterfaceIdiom != .phone
    #else
    true
    #endif
  }

  var body: some View {
    GeometryReader { geometry in
      let split = allowsSplit && geometry.size.width >= (type >= .xxLarge ? 820 : 680) && !viewModel.appModels.isEmpty
      let column = min(404, max(type >= .xxLarge ? 316 : 276, geometry.size.width * 0.36))
      HStack(spacing: 0) {
        catalog(split: split)
          .frame(width: split ? column : nil)
        if split {
          Divider()
          if let app = selectedApp {
            AppView(appId: app.appId, cachedApp: app, embedded: true, active: active)
              // A filtered first match is already shown as selected. Remember
              // that same ID when the search expands or is cleared.
              .onAppear { viewModel.selectedAppID = app.appId }
              .id(app.appId)
          } else if viewModel.showsNetworkHelp {
            #if os(iOS)
            ScrollView { NetworkHelp(catalog: viewModel).padding() }
            #endif
          } else if !viewModel.searchText.isEmpty {
            emptyStateView.frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            VStack(spacing: 12) {
              Image(systemName: "square.grid.2x2").font(.largeTitle)
              Text("Select an app")
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }
    }
  }

  private var selectedApp: AppModel? {
    if let selection = viewModel.selectedAppID,
       let app = viewModel.filteredApps.first(where: { $0.appId == selection }) {
      return app
    }
    return viewModel.filteredApps.first
  }

  private func catalog(split: Bool) -> some View {
    VStack(alignment: .leading, spacing: short ? 6 : 12) {
      // Keep the same field mounted when the software keyboard shortens the window.
      let inline = short && !split
      let header = inline ? AnyLayout(HStackLayout(spacing: 8)) : AnyLayout(VStackLayout(spacing: 8))
      header {
        if !(short && searching) {
          HStack(spacing: 8) {
            Text("Apps").font(short ? .headline : .title2.bold())
            Text(viewModel.filteredApps.count, format: .number)
              .font(.subheadline.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
            if !inline { Spacer() }
            if active {
              WorkspaceRefresh(loading: viewModel.isLoading) { Task { await refresh() } }
            }
          }
        }
        search
      }
      .padding(.horizontal, 16)
      #if os(iOS)
      if !split && viewModel.showsNetworkHelp {
        ScrollView { NetworkHelp(catalog: viewModel) }
          .scrollDismissesKeyboard(.immediately)
      }
      #endif
      if viewModel.needsAccount {
        ScrollView { AccountPrompt() }
      } else if let error = viewModel.loadError, !viewModel.showsNetworkHelp {
        RetryNotice(message: error) { Task { await viewModel.loadApps(using: provider.map(AppCatalog.live)) } }
      }
      if viewModel.filteredApps.isEmpty {
        if viewModel.showsNetworkHelp || (split && !viewModel.searchText.isEmpty) || (viewModel.appModels.isEmpty && viewModel.loadError != nil) {
          if split || (!viewModel.showsNetworkHelp && !viewModel.needsAccount) { Spacer() }
        } else {
          emptyStateView.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      } else {
        let selectedID = split ? selectedApp?.appId : nil
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 10) {
              ForEach(viewModel.filteredApps, id: \.appId) { app in
                appCard(for: app, split: split, selected: selectedID == app.appId)
              }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
          }
          .scrollDismissesKeyboard(.immediately)
          .refreshable { await refresh() }
          .onChange(of: split) { showingDetail in
            if showingDetail, let selectedID { proxy.scrollTo(selectedID, anchor: .center) }
          }
          .onChange(of: viewModel.searchText) { query in
            if query.isEmpty, let selectedID {
              proxy.scrollTo(selectedID, anchor: .center)
            }
          }
        }
      }
    }
    .padding(.top, short ? 4 : 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onChange(of: active) { if !$0 { searching = false } }
    .accessibilityHidden(!active)
    .background(.primary.opacity(0.032))
  }

  @ViewBuilder private var search: some View {
    if active {
      WorkspaceSearch(title: "Search apps", text: $viewModel.searchText, focus: $searching)
    } else {
      Color.clear.frame(height: 44)
    }
  }

  private func refresh() async {
    await viewModel.loadApps(using: provider.map(AppCatalog.live), force: true)
  }

  // MARK: - Views

  private var emptyStateView: some View {
    ViewThatFits(in: .vertical) {
      VStack(spacing: 16) {
        Image(systemName: viewModel.searchText.isEmpty ? "square.grid.2x2" : "magnifyingglass")
          .font(.system(size: 40))
          .foregroundStyle(.tint)
        emptyStateContent
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { emptyStateContent }
        VStack(spacing: 6) { emptyStateContent }
      }
      ScrollView {
        VStack(spacing: 6) { emptyStateContent }
          .frame(maxWidth: .infinity)
      }
    }
    .padding(.horizontal, 12)
  }

  @ViewBuilder private var emptyStateContent: some View {
    if !viewModel.searchText.isEmpty {
      Text("No matching apps").font(.headline)
      Button("Clear search") { viewModel.searchText = "" }
    } else if viewModel.isLoading {
      Text("Loading apps…")
    } else {
      Text("No Apps Found").font(.headline)
    }
  }

  private func appCard(for app: AppModel, split: Bool, selected: Bool) -> some View {
    Button {
      searching = false
      viewModel.selectedAppID = app.appId
      if !split {
        pathManager.path.append(PathManager.Target.app(app.appId))
      }
    } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 12) {
          AppArtwork(name: app.name, image: viewModel.appIcons[app.appId], size: 40)
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: app.name)
              .font(.headline)
              .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: app.sku)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .truncationMode(.middle)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          if selected {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
          } else if !split {
            Image(systemName: "chevron.forward")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
        }
        if !(short && searching), let versions = viewModel.versionDetails[app.appId], !versions.isEmpty {
          Divider()
          ForEach(PlatformType.allCases, id: \.self) { platform in
            if let info = versions[platform] {
              PlatformStatus(platform: platform, info: info)
            }
          }
        }
      }
      .padding(12)
      .background(.background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .fill(selected ? workspaceTint.opacity(0.075) : .clear)
          .allowsHitTesting(false)
      }
      .overlay {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
          .strokeBorder(selected ? workspaceTint : Color.primary.opacity(0.09), lineWidth: selected ? 1.5 : 1)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(WorkspacePress())
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

struct AppArtwork: View {
  @Environment(\.workspaceAccent) private var workspaceAccent
  let name: String
  let image: PlatformImage?
  let size: CGFloat

  var body: some View {
    Group {
      if let image {
        #if os(macOS)
        Image(nsImage: image).resizable().scaledToFill()
        #else
        Image(uiImage: image).resizable().scaledToFill()
        #endif
      } else {
        RoundedRectangle(cornerRadius: size * 0.22)
          .fill(workspaceAccent.gradient)
          .overlay {
            Text(verbatim: String(name.prefix(1)).uppercased())
              .font(.system(size: size * 0.48, weight: .semibold, design: .rounded))
              .foregroundStyle(.white)
          }
      }
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
    .accessibilityHidden(true)
  }
}

extension AppsListViewModel {
  var showsNetworkHelp: Bool {
    #if os(iOS)
    recoveryID != nil && appModels.isEmpty
    #else
    false
    #endif
  }
}

#if os(iOS)
struct NetworkHelp: View {
  @ObservedObject var catalog: AppsListViewModel
  @Environment(\.openURL) private var openURL

  var body: some View {
    if catalog.showsNetworkHelp {
      VStack(alignment: .leading, spacing: 8) {
        Label("Check network access", systemImage: "wifi.exclamationmark").font(.headline)
        Text("Check your connection and allow wireless data for ConnectUI in Settings.")
          .font(.callout).fixedSize(horizontal: false, vertical: true)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 16) { actions }
          VStack(alignment: .leading, spacing: 4) { actions }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding()
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
  }

  @ViewBuilder private var actions: some View {
    Button {
      if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    } label: { Text("Open Settings").frame(minHeight: 44) }
    Button {
      Task { await catalog.loadApps(using: provider.map(AppCatalog.live)) }
    } label: { Text("Retry").frame(minHeight: 44) }
    .disabled(catalog.isLoading)
  }
}
#endif

extension AppsListViewModel {
  var needsAccount: Bool {
    loadError != nil && appModels.isEmpty && !Store.shared.connectKeyModel.hasAccount
  }
}

struct AccountPrompt: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Connect your API key to see your apps").font(.callout)
      NavigationLink(value: PathManager.Target.connectKeyView) {
        Label("Accounts", systemImage: "person.crop.circle.badge.plus")
          .frame(minHeight: 32)
      }.buttonStyle(.borderedProminent)
    }
    .padding(12)
    .frame(maxWidth: 720, alignment: .leading)
    .background(.background, in: RoundedRectangle(cornerRadius: 14))
    .padding(.horizontal, 12)
  }
}

struct RetryNotice: View {
  let message: LocalizedStringKey
  let retry: () -> Void

  var body: some View {
    HStack {
      Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer()
      Button(action: retry) {
        Text("Retry").fixedSize().frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 6)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
  }
}

#if DEBUG
#Preview {
  if let realm = RealmProvider.preview {
    AppsListView(viewModel: AppsListViewModel(realm: realm, accountID: "preview"))
      .environmentObject(Store.shared)
      .environmentObject(PathManager())
  }
}
#endif
