import SwiftUI

enum ManualChapter: String, Codable {
  case manual, overview, apps, sales, reviews, cache
}

struct ManualButton: View {
  let chapter: ManualChapter
  var expanded = false
  @State private var presented = false

  var body: some View {
    Button { presented = true } label: {
      if expanded {
        HStack {
          Label("User manual", systemImage: "book")
          Spacer()
          Image(systemName: "chevron.forward").foregroundStyle(.secondary)
        }.frame(minHeight: 44).contentShape(Rectangle())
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
    struct Row: Decodable {
      let label, value: String
      let highlight: Bool
    }
    struct Step: Decodable { let title, body: String }
    let id: ManualChapter
    let title, intro, note: String
    let steps: [Step]
    let rows: [Row]
  }
  let title, name, caption: String
  let pages: [Page]

  static let books: [String: Guide] = {
    guard let url = Bundle.main.url(forResource: "Manual", withExtension: "json"),
          let data = try? Data(contentsOf: url) else { return [:] }
    return (try? JSONDecoder().decode([String: Guide].self, from: data)) ?? [:]
  }()
}

private struct ManualView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject private var appLanguage = AppLanguage.shared
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.workspaceTint) private var tint
  @AppStorage("manual.language") private var override = ""
  @State var chapter: ManualChapter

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
              Text(page.title).font(.title.bold())
              Text(page.intro).foregroundStyle(.secondary)
              VStack(spacing: 4) {
                ForEach(page.rows.indices, id: \.self) { index in
                  let row = page.rows[index]
                  HStack {
                    Text(row.label)
                    Spacer()
                    Text(row.value).bold()
                  }
                  .padding(10)
                  .background(tint.opacity(row.highlight ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10))
                }
                Text(guide.caption).font(.caption).foregroundStyle(.secondary)
              }.proCard()
              ForEach(page.steps.indices, id: \.self) { index in
                let step = page.steps[index]
                VStack(alignment: .leading, spacing: 5) {
                  Text("\(index + 1). " + step.title).font(.headline)
                  Text(step.body)
                }
              }
              Text(page.note).padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
              ForEach(guide.pages) { item in
                if item.id != chapter {
                  Button { chapter = item.id } label: {
                    HStack { Text(item.title); Spacer(); Image(systemName: "chevron.forward") }
                      .frame(minHeight: 44).contentShape(Rectangle())
                  }
                }
              }
            }.frame(maxWidth: 700, alignment: .leading).padding()
              .frame(maxWidth: .infinity)
          }
          .id(page.id.rawValue + guide.name)
          .transition(.opacity)
        } else {
          Link("User manual", destination: URL(string: "https://connectui.gewill.org/en/manual")!)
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
