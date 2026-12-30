//
//  PathManager.swift
//  ConnectUI
//
//  Created by will on 09/08/2023.
//

import SwiftUI

class PathManager: ObservableObject {
  @Published var path = NavigationPath()

  enum Target: Hashable {
    case settingsView, connectKeyView, languageView, cacheView
    case licenses, openSource(OpenSourceModel), app(String), reviews(String)
  }
}
