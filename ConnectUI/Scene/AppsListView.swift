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
  @State private var selection: String?
  var active = true
  @FocusState private var searching: Bool

  private var allowsSplit: Bool {
    #if os(iOS)
    UIDevice.current.userInterfaceIdiom != .phone
    #else
    true
    #endif
  }

  var body: some View {
    GeometryReader { geometry in
      let split = allowsSplit && geometry.size.width >= 640
      HStack(spacing: 0) {
        catalog(split: split)
          .frame(width: split ? min(380, max(274, geometry.size.width * 0.35)) : nil)
        if split {
          Divider()
          if let app = selectedApp {
            AppView(appId: app.appId, cachedApp: app, embedded: true)
              // A filtered first match is already shown as selected. Remember
              // that same ID when the search expands or is cleared.
              .onAppear { selection = app.appId }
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
    if let selection,
       let app = viewModel.filteredApps.first(where: { $0.appId == selection }) {
      return app
    }
    return viewModel.filteredApps.first
  }

  private func catalog(split: Bool) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Apps").font(.title2.bold())
        Text(viewModel.filteredApps.count, format: .number)
          .font(.subheadline.weight(.medium))
          .foregroundStyle(.secondary)
          .monospacedDigit()
        Spacer()
        if viewModel.isLoading {
          ProgressView().controlSize(.small)
        } else if active {
          Button { Task { await refresh() } } label: {
            Label("Refresh", systemImage: "arrow.clockwise")
              .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
          }
          .buttonStyle(.plain)
        }
      }
      .padding(.horizontal, 16)
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        if active {
          TextField("Search apps", text: $viewModel.searchText)
            .textFieldStyle(.plain)
            .focused($searching)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #endif
        } else {
          Spacer()
        }
        if active && !viewModel.searchText.isEmpty {
          Button { viewModel.searchText = "" } label: {
            Label("Clear search", systemImage: "xmark.circle.fill")
              .labelStyle(.iconOnly).foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
        }
      }
      .onChange(of: active) { if !$0 { searching = false } }
      .padding(10)
      .frame(minHeight: 44)
      .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
      .padding(.horizontal, 16)
      #if os(iOS)
      if !split && viewModel.showsNetworkHelp {
        ScrollView { NetworkHelp(catalog: viewModel) }
          .scrollDismissesKeyboard(.immediately)
      }
      #endif
      if let error = viewModel.loadError, !viewModel.showsNetworkHelp {
        RetryNotice(message: error) { Task { await viewModel.loadApps(using: provider.map(AppCatalog.live)) } }
      }
      if viewModel.filteredApps.isEmpty {
        if viewModel.showsNetworkHelp || (split && !viewModel.searchText.isEmpty) || (viewModel.appModels.isEmpty && viewModel.loadError != nil) {
          if split || !viewModel.showsNetworkHelp { Spacer() }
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
          .onChange(of: viewModel.searchText) { query in
            if query.isEmpty, let selectedID {
              proxy.scrollTo(selectedID, anchor: .center)
            }
          }
        }
      }
    }
    .padding(.top, 12)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityHidden(!active)
    .background(.primary.opacity(0.032))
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
      if split {
        selection = app.appId
      } else {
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
          if !split {
            Image(systemName: "chevron.right")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
        }
        if let versions = viewModel.versionDetails[app.appId], !versions.isEmpty {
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
    .buttonStyle(.plain)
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

struct RetryNotice: View {
  let message: LocalizedStringKey
  let retry: () -> Void

  var body: some View {
    HStack {
      Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
      Spacer()
      Button("Retry", action: retry).fixedSize()
    }
    .padding()
    .background(.regularMaterial)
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
