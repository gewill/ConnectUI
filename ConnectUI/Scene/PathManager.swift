//
//  PathManager.swift
//  ConnectUI
//
//  Created by will on 09/08/2023.
//

import SwiftUI

class PathManager: ObservableObject {
  @Published var path: [Target] = []
  // Mirrors the page shown by this window so menu commands know what applies.
  @Published var page = WorkspacePage.overview
  // Menu commands ask the visible page to act. Each request changes the value.
  @Published var requestedPage: WorkspacePage?
  @Published private(set) var refreshRequest = 0
  @Published private(set) var searchRequest = 0
  struct WidgetRequest: Equatable {
    let id = UUID()
    let route: DashboardSnapshot.Route
    var alert: AlertEvent? = nil
  }
  @Published var widgetRequest: WidgetRequest?
  @Published var requestedReview: String?

  enum Target: Hashable {
    case alerts, settingsView, connectKeyView, languageView, cacheView
    case licenses, openSource(OpenSourceModel), app(String), reviews(String)
  }

  private var showsApp: Bool {
    switch path.last {
    case .app?, .reviews?: return true
    default: return false
    }
  }

  var canRefresh: Bool { path.isEmpty || showsApp }
  var canSearch: Bool { path.isEmpty ? page == .apps || page == .reviews : showsApp }

  func show(_ page: WorkspacePage) {
    if !path.isEmpty { path.removeAll() }
    requestedPage = page
  }

  func openSettings() {
    if let index = path.lastIndex(of: .settingsView) {
      let extra = path.count - index - 1
      if extra > 0 { path.removeLast(extra) }
    } else {
      path.append(.settingsView)
    }
  }

  func refresh() { refreshRequest += 1 }
  func search() { searchRequest += 1 }
}
