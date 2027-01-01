import Foundation
import RealmSwift
import SwiftUI

// These identities have no signing material and never enter AccountBook.save or the vault.
enum DemoWorkspace {
  static let preference = "demo.workspace.v1"
  static let teams = ["North Studio", "Coral Labs"]
  static let apps = [
    ["Orbit Notes", "Fern Journal", "Prism Studio", "Tide Timer", "Lumen Maps", "Sora Focus", "Pebble Lists", "Cove Weather"],
    ["Drift Memo", "Reef Diary", "Wave Palette", "Shell Clock"]
  ]

  static func book(_ team: Int) -> AccountBook {
    let keys = teams.enumerated().map { index, name in
      ConnectKeyModel(issuerID: "connectui-demo", vendorNumber: String(index), privateKeyID: "local",
                      isValid: true, nickname: name)
    }
    return AccountBook(keys: keys, selected: keys[team].id)
  }

  static var saved: Int? {
    guard let i = UserDefaults.standard.object(forKey: preference) as? Int, teams.indices.contains(i) else { return nil }
    return i
  }

  static func appID(_ team: Int, _ index: Int) -> String { "demo-\(team)-\(index)" }

  @MainActor static func reviews(_ id: String) -> [ReviewEntry] {
    guard let i = Int(id.split(separator: "-").last ?? "") else { return [] }
    let language = AppLanguage.shared.selection.identifier
    let bundle = Bundle.main.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
    func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }
    let strings = text("DemoReviews").components(separatedBy: "|")
    guard strings.count == 8 else { return [] }
    let offset = i % 4 * 2
    let now = Calendar.current.startOfDay(for: Date())
    return (0..<5).map { j in
      let time = now.addingTimeInterval(-Double((i + 1 + j * j * 48) * 3600))
      return ReviewEntry(id: "\(id)-\(j)", rating: [5,4,3,2,1][j],
                         title: j == 0 ? strings[offset] : text("DemoTitle\(j)"),
                         body: j == 0 ? strings[offset + 1] : text("DemoBody\(j)"),
                         author: ["Sam","Noa","Mika","Alex","Lee"][(i+j)%5],
                         territory: ["USA","JPN","DEU","FRA"][(i+j)%4], date: time,
                         reply: j % 2 == 1 ? text("DemoReply") : nil)
    }
  }

  @MainActor static func open(_ team: Int) throws -> Realm {
    let db = try Realm(configuration: .init(inMemoryIdentifier: "demo.\(team)",
                                             objectTypes: [SaleModel.self, CurrencyModel.self, AppModel.self]))
    if !db.objects(AppModel.self).isEmpty { return db }
    let account = book(team).current.id
    let calendar = Calendar(identifier: .gregorian)
    let day = DateFormatter()
    day.locale = Locale(identifier: "en_US_POSIX")
    day.calendar = calendar
    day.dateFormat = "yyyy-MM-dd"
    let today = Date()
    let dates = (0...365).compactMap { calendar.date(byAdding: .day, value: -$0, to: today).map(day.string(from:)) }
    let symbols = ["paperplane.fill","leaf.fill","square.stack.3d.up.fill","timer","map.fill","moon.stars.fill","checkmark.circle.fill","cloud.sun.fill"]
    let colors: [Color] = [.indigo,.green,.pink,.orange,.blue,.purple,.teal,.cyan]
    try db.write {
      for (i, name) in apps[team].enumerated() {
        let app = AppModel()
        app.appId = appID(team, i)
        app.name = name
        app.accountID = account
        app.cacheID = AppModel.key(account, app.appId)
        app.sku = "SAMPLE-\(team)-\(i)"
        app.bundleID = "example.demo." + name.lowercased().replacingOccurrences(of: " ", with: "")
        let state = ["in_review", "live", "waiting_for_review", "live"][i%4]
        var versions: PlatformVersions = [.iOS: .init(liveVersion: "2.\(i)", upcomingVersion: state == "live" ? nil : "3.0", stateKey: state)]
        if i % 2 == 0 { versions[.mac] = .init(liveVersion: "1.\(i)", upcomingVersion: nil, stateKey: "live") }
        try app.applyVersions(versions)
        let art = ImageRenderer(content: Image(systemName: symbols[i]).font(.system(size: 68, weight: .medium))
          .foregroundStyle(.white).frame(width: 144, height: 144).background(colors[(i+team*4)%8].gradient))
        #if os(macOS)
        app.iconData = art.nsImage?.tiffRepresentation
        #else
        app.iconData = art.uiImage?.pngData()
        #endif
        db.add(app)
        for (j, date) in dates.enumerated() {
          func add(_ type: String, _ count: Int, _ proceeds: Double) {
            let row = SaleModel()
            let extra = type == "IA1"
            row.id = app.appId + (extra ? ".pro" : "")
            row.sku = app.sku + (extra ? ".pro" : "")
            row.parentSKU = extra ? app.sku : ""
            row.title = name + (extra ? " Pro" : "")
            row.productTypeIdentifier = type
            row.connectKeyId = account
            row.currencyOfProceeds = "USD"
            row.units = count
            row.developerProceeds = proceeds
            row.day = date
            row.countryCode = ["US","JP","DE","FR","CN","KR"][(i+j)%6]
            row.device = ["iPhone","iPad","Mac"][(i+j)%3]
            db.add(row)
          }
          let count = (9-i-team*3) * (3 + ((j*17 + i*3 + j/7) % 11))
          add("1", count, 1.39)
          if i == 0 { add("IA1", count / 4, 3.49) }
          if j % 5 == i { add("1", -1, 1.39) }
          if i == 1 { add("7", count / 2, 0) }
        }
      }
    }
    return db
  }
}

struct DemoButton: View {
  @EnvironmentObject private var store: Store
  var body: some View {
    Button { store.switchDemo(to: store.demoTeam == nil ? 0 : nil) } label: {
      Label(store.demoTeam == nil ? LocalizedStringKey("Try demo") : LocalizedStringKey("Exit demo"),
            systemImage: store.demoTeam == nil ? "play.circle" : "rectangle.portrait.and.arrow.right")
        .frame(minHeight: 32)
    }.disabled(store.clearing)
  }
}

struct DemoAccounts: View {
  @EnvironmentObject private var store: Store
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(DemoWorkspace.teams.indices, id: \.self) { i in
          Button { store.switchDemo(to: i) } label: {
            Label(DemoWorkspace.teams[i], systemImage: store.demoTeam == i ? "checkmark.circle.fill" : "circle")
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
              .contentShape(Rectangle())
          }.buttonStyle(WorkspacePress())
          Divider()
        }
        Text("Demo explanation").font(.callout).foregroundStyle(.secondary)
        DemoButton().buttonStyle(.bordered)
      }.proCard().frame(maxWidth: 640).padding(16)
    }.navigationTitle("Demo mode")
      .toolbar { ToolbarItem(placement: .primaryAction) { ManualButton(chapter: .demo) } }
  }
}

extension Realm {
  var demoScope: String? {
    guard let id = configuration.inMemoryIdentifier, id.hasPrefix("demo.") else { return nil }
    return id
  }
}
