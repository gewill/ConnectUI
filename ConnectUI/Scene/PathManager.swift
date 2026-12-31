//
//  PathManager.swift
//  ConnectUI
//
//  Created by will on 09/08/2023.
//

import SwiftUI

class PathManager: ObservableObject {
  @Published var path = NavigationPath()
  struct WidgetRequest: Equatable {
    let id = UUID()
    let route: DashboardSnapshot.Route
  }
  @Published var widgetRequest: WidgetRequest?
  @Published var requestedReview: String?

  enum Target: Hashable {
    case settingsView, connectKeyView, languageView, cacheView
    case licenses, openSource(OpenSourceModel), app(String), reviews(String)
  }
}
