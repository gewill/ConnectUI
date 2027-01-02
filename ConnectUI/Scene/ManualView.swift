import ImageIO
import SwiftUI

enum ManualChapter: String, Codable {
  case demo, manual, accounts, overview, apps, sales, charts, reviews, widgets, alerts, appearance, cache, pro
}

struct ManualButton: View {
  let chapter: ManualChapter
  var expanded = false
  @State private var presented = false

  var body: some View {
    Button { presented = true } label: {
      if expanded {
        SettingsRow("User manual", "book")
      } else {
        Label("User manual", systemImage: "questionmark.circle")
          .labelStyle(.iconOnly).frame(width: 44, height: 44).contentShape(Rectangle())
      }
    }
    .sheet(isPresented: $presented) { ManualView(chapter: chapter) }
  }
}

private struct Guide: Decodable {
  struct Page: Decodable, Identifiable {
    struct Step: Decodable { let title, body: String }
    let id: ManualChapter
    let title, intro, note, caption: String
    let steps: [Step]
    let images: [String]
  }
  let title, name, language: String
  let pages: [Page]

  var strings: Bundle {
    Bundle.main.path(forResource: language, ofType: "lproj")
      .flatMap { Bundle(path: $0) } ?? .main
  }

  func captureLabel(_ image: String, fallback: String) -> String {
    let titles = ["widget-sales": "Sales reports", "widget-overview": "Overview",
                  "widget-status": "Review status", "widget-reviews": "Latest reviews"]
    guard let key = titles[image] else { return fallback }
    return strings.localizedString(forKey: key, value: nil, table: nil)
  }

  static let books: [String: Guide] = {
    guard let url = Bundle.main.url(forResource: "Manual", withExtension: "json"),
          let data = try? Data(contentsOf: url) else { return [:] }
    return (try? JSONDecoder().decode([String: Guide].self, from: data)) ?? [:]
  }()
}

@MainActor private enum ManualDevice {
  // A narrow iPad window still shows the iPad guide.
  static let name: String = {
    #if os(iOS)
    if UIDevice.current.userInterfaceIdiom == .phone { return "iPhone" }
    if UIDevice.current.userInterfaceIdiom == .pad { return "iPad" }
    #endif
    return "Mac"
  }()

  static func directory(_ language: String) -> String {
    let base = "ManualScreens/" + language
    return name == "Mac" ? base : base + "/" + name
  }
}

struct ManualView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var appLanguage = AppLanguage.shared
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @AppStorage("manual.language") private var override = ""
  @State var chapter: ManualChapter
  @State private var demoPhoto = 0

  private var guide: Guide? {
    let match = appLanguage.selection.identifier
    return Guide.books[override] ?? Guide.books[match] ?? Guide.books["en"]
  }

  var body: some View {
    NavigationStack {
      Group {
        if let guide, let page = guide.pages.first(where: { $0.id == chapter }) {
          ScrollView {
            VStack(alignment: .leading, spacing: 18) {
              Picker(guide.title, selection: $chapter) {
                ForEach(guide.pages) { Text($0.title).tag($0.id) }
              }.pickerStyle(.menu)
              if page.id == .widgets {
                WidgetInstructions(bundle: guide.strings)
              } else {
                Text(page.title).font(.title.bold())
                Text(page.intro).foregroundStyle(.secondary)
              }
              if page.id == .demo, page.images.count == DemoWorkspace.teams.count {
                Picker(page.title, selection: $demoPhoto) {
                  ForEach(DemoWorkspace.teams.indices, id: \.self) { index in
                    Text(verbatim: DemoWorkspace.teams[index]).tag(index)
                  }
                }.pickerStyle(.segmented)
                ManualCapture(language: guide.language, name: page.images[demoPhoto],
                              label: page.title + " · " + DemoWorkspace.teams[demoPhoto])
                  .id(demoPhoto)
                  .frame(maxWidth: ManualDevice.name == "iPhone" ? 245 : 560)
                  .frame(maxWidth: .infinity)
              } else {
                let minimum: CGFloat = page.id == .widgets ? 210 : 280
                let columns = ManualDevice.name == "iPhone" && page.id == .charts
                  ? Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)
                  : [GridItem(.adaptive(minimum: minimum), spacing: 12)]
                LazyVGrid(columns: columns, spacing: 12) {
                  ForEach(page.images, id: \.self) { name in
                    ManualCapture(language: guide.language, name: name, label: guide.captureLabel(name, fallback: page.title))
                      .frame(maxWidth: ManualDevice.name == "iPhone" && ![.widgets, .accounts, .pro].contains(page.id) ? 260 : nil)
                  }
                }
              }
              Text(page.caption.replacingOccurrences(of: "Mac", with: ManualDevice.name)).font(.caption).foregroundStyle(.secondary)
              ForEach(page.steps.indices.dropFirst(page.id == .widgets ? 1 : 0), id: \.self) { index in
                let step = page.steps[index]
                VStack(alignment: .leading, spacing: 5) {
                  Text(page.id == .widgets ? step.title : "\(index + 1). " + step.title).font(.headline)
                  Text(step.body)
                }
              }
              Text(page.note).padding().noticeSurface()
              if let index = guide.pages.firstIndex(where: { $0.id == chapter }) {
                Divider()
                ForEach([index - 1, index + 1], id: \.self) { next in
                  if guide.pages.indices.contains(next) {
                    let item = guide.pages[next]
                    Button { chapter = item.id } label: {
                      HStack {
                        if next < index { Image(systemName: "chevron.backward") }
                        Text(item.title)
                        Spacer()
                        if next > index { Image(systemName: "chevron.forward") }
                      }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                  }
                }
              }
            }.frame(maxWidth: 700, alignment: .leading).padding()
              .frame(maxWidth: .infinity)
          }
          .id(page.id.rawValue + guide.name)
          .transition(.opacity)
        } else {
          let language = LocaleConstants.match(override)?.identifier ?? appLanguage.selection.identifier
          Link("User manual", destination: URL(string: "https://connectui.gewill.org")!
            .appendingPathComponent(language).appendingPathComponent(chapter.rawValue))
        }
      }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: chapter)
      .workspaceScale()
      .navigationTitle(guide?.title ?? "ConnectUI")
      #if os(iOS)
      .navigationBarTitleDisplayMode(.inline)
      #endif
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(Text("Close"))
        }
        ToolbarItem(placement: .primaryAction) {
          Menu {
            Picker("Language", selection: $override) {
              Text("Follow app language").tag("")
              ForEach(Guide.books.keys.sorted(), id: \.self) { code in
                Text(Guide.books[code]?.name ?? code).tag(code)
              }
            }
          } label: { Label("Language", systemImage: "globe") }
        }
      }
    }
    #if os(macOS)
    .frame(minWidth: 450, idealWidth: 640, minHeight: 420, idealHeight: 660)
    #endif
  }
}

// The manual can use a different language from Settings.
private struct WidgetInstructions: View {
  let bundle: Bundle
  @Environment(\.workspaceTint) private var tint

  var body: some View {
    let mac = ManualDevice.name == "Mac"
    VStack(alignment: .leading, spacing: 16) {
      Text(verbatim: bundle.localizedString(forKey: "How to add widgets", value: nil, table: nil))
        .font(.title.bold())
      instruction(1, "arrow.clockwise", "WidgetGuide.prepare")
      instruction(2, mac ? "cursorarrow.click" : "hand.tap", "WidgetGuide." + ManualDevice.name)
      instruction(3, "magnifyingglass", "WidgetGuide.search")
      instruction(4, mac ? "rectangle.on.rectangle" : "plus.circle",
                  mac ? "WidgetGuide.drag" : "WidgetGuide.add")
    }
  }

  private func instruction(_ number: Int, _ icon: String, _ key: String) -> some View {
    HStack(alignment: .top, spacing: 12) {
      Image(systemName: icon).font(.title3).foregroundStyle(tint)
        .frame(width: 40, height: 40)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: WorkspaceRadius.control))
        .accessibilityHidden(true)
      Text(verbatim: "\(number). " + bundle.localizedString(forKey: key, value: nil, table: nil))
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

// Resolve the selected guide language independently of the app language.
private struct ManualCapture: View {
  let language: String
  let name: String
  let label: String
  @State private var picture: CGImage?
  @State private var expanded = false

  var body: some View {
    VStack {
      if let picture {
        let image = Image(decorative: picture, scale: 2).resizable().scaledToFit()
        Button { expanded = true } label: {
          image.clipShape(RoundedRectangle(cornerRadius: WorkspaceRadius.control))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
        .sheet(isPresented: $expanded) {
          NavigationStack {
            GeometryReader { proxy in
              ScrollView([.horizontal, .vertical]) {
                image.frame(width: max(proxy.size.width, CGFloat(picture.width) / 1.5))
              }
            }
            .navigationTitle(label)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("Close") { expanded = false }
              }
            }
          }
          #if os(macOS)
          .frame(minWidth: 440, idealWidth: 900, minHeight: 400, idealHeight: 680)
          #endif
        }
      } else {
        Color.clear.frame(height: 1).accessibilityHidden(true)
      }
    }
    .task(id: language + "/" + name) {
      guard let resources = Bundle.main.resourceURL else { return }
      let file = resources
        .appendingPathComponent(ManualDevice.directory(language))
        .appendingPathComponent(name + ".webp")
      guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return }
      picture = CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
  }
}
