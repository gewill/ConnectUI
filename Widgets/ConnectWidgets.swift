import SwiftUI
import WidgetKit

@main
struct ConnectWidgets: WidgetBundle {
  var body: some Widget {
    SalesWidget()
    OverviewWidget()
    StatusWidget()
    ReviewsWidget()
  }
}

private struct SalesWidget: Widget {
  var body: some WidgetConfiguration { DashboardKind.sales.configuration }
}
private struct OverviewWidget: Widget {
  var body: some WidgetConfiguration { DashboardKind.overview.configuration }
}
private struct StatusWidget: Widget {
  var body: some WidgetConfiguration { DashboardKind.status.configuration }
}
private struct ReviewsWidget: Widget {
  var body: some WidgetConfiguration { DashboardKind.reviews.configuration }
}

private extension DashboardKind {
  @MainActor var configuration: some WidgetConfiguration {
    let section = self
    return StaticConfiguration(kind: section.kind, provider: LocalProvider()) { entry in
      DashboardView(section: section, snapshot: entry.value)
    }
    .configurationDisplayName(LocalizedStringKey(section.title))
    .description(LocalizedStringKey(section.descriptionKey))
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .contentMarginsDisabled()
  }
}

private extension DashboardKind {
  var shortTitle: String {
    switch self {
    case .sales: return "Revenue"
    case .status: return "Versions"
    case .reviews: return "Reviews"
    case .overview: return title
    }
  }
  var descriptionKey: String {
    switch self {
    case .sales: return "Estimated proceeds · USD"
    case .overview: return "Sales and reviews at a glance"
    case .status: return "Version Information"
    case .reviews: return "Customer Reviews"
    }
  }
  var icon: String {
    switch self {
    case .sales: return "chart.bar.fill"
    case .overview: return "square.grid.2x2.fill"
    case .status: return "checkmark.seal.fill"
    case .reviews: return "text.bubble.fill"
    }
  }
}

struct LocalEntry: TimelineEntry {
  let date = Date()
  let value: DashboardSnapshot?
}

struct LocalProvider: TimelineProvider {
  func placeholder(in context: Context) -> LocalEntry { LocalEntry(value: .example) }
  func getSnapshot(in context: Context, completion: @escaping (LocalEntry) -> Void) {
    completion(LocalEntry(value: context.isPreview ? .example : DashboardFile.shared?.read()))
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<LocalEntry>) -> Void) {
    let entry = LocalEntry(value: DashboardFile.shared?.read())
    completion(Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(3600))))
  }
}

extension DashboardSnapshot {
  static var example: Self {
    var data = Self(scope: UUID())
    data.language = LocaleConstants.systemLanguage.rawValue
    data.appCount = 3
    data.sales = .init(amount: 128.64, units: 286, range: "12/01 – 12/07", partial: false,
                       points: [8, 18, 14, 23, 17, 21, 27], updated: Date(), change: 0.126, refunds: 2)
    data.versions = [.init(app: "1", name: "ConnectUI", platform: "iOS", number: "2.0", state: "in_review")]
    data.reviews = [.init(app: "1", id: "1", name: "ConnectUI", title: "★★★★★", stars: 5, date: Date())]
    return data
  }
}

struct DashboardView: View {
  let section: DashboardKind
  let snapshot: DashboardSnapshot?
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var scheme
  @Environment(\.widgetRenderingMode) private var mode
  private var small: Bool { family == .systemSmall }
  private var large: Bool { family == .systemLarge }
  private var accent: WorkspaceAccent { WorkspaceAccent(rawValue: snapshot?.accent ?? "") ?? .indigo }
  private var ink: Color { mode == .fullColor ? accent.tint(in: scheme) : .primary }
  private var locale: Locale { Locale(identifier: snapshot?.language ?? LocaleConstants.systemLanguage.rawValue) }

  private var destination: URL? {
    guard let data = snapshot else { return URL(string: "connectui://open") }
    let row = section == .status ? data.versions.first?.app : section == .reviews ? data.reviews.first?.id : nil
    return data.url(section, row: row)
  }

  var body: some View {
    if #available(iOS 17, macOS 14, *) {
      card.containerBackground(for: .widget) { background }
    } else {
      card.background(background)
    }
  }

  private var background: some View {
    LinearGradient(colors: [ink.opacity(0.14), ink.opacity(0.02)], startPoint: .topLeading, endPoint: .bottomTrailing)
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: large ? 12 : small ? 3 : 5) {
      HStack(spacing: 6) {
        Image(systemName: section.icon).widgetAccentable()
        Text(LocalizedStringKey(small ? section.shortTitle : section.title))
          .font(small ? .caption.bold() : .subheadline.bold()).lineLimit(1)
        Spacer(minLength: 0)
        if snapshot?.sample == true { Text("Sample").font(.caption2.bold()) }
        else if !small { Text("ConnectUI").font(.caption2.bold()) }
      }.foregroundStyle(ink)
      if let data = snapshot, !data.hidden {
        if data.isPending(section) {
          Spacer(minLength: 0)
          Label("Open ConnectUI", systemImage: "arrow.triangle.2.circlepath").font(.caption)
          Spacer(minLength: 0)
        } else {
          content(data).privacySensitive()
        }
      } else {
        Spacer(minLength: 0)
        Image(systemName: snapshot == nil ? "arrow.up.forward.app" : "lock.fill").font(.title2)
        Text(snapshot == nil ? "Open ConnectUI" : "Widget data hidden").font(.caption)
        Spacer(minLength: 0)
      }
    }
    .padding(small ? 12 : 14)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .environment(\.locale, locale)
    .widgetURL(destination)
  }

  @ViewBuilder private func content(_ data: DashboardSnapshot) -> some View {
    switch section {
    case .sales, .overview:
      if let sale = data.sales {
        Text(verbatim: sale.amount.formatted(.currency(code: "USD").locale(locale)))
          .font(.system(large ? .largeTitle : .title2, design: .rounded, weight: .bold))
          .lineLimit(1).minimumScaleFactor(0.65)
        indicators(sale)
        if section == .sales || large {
          if !sale.partial && sale.points.count > 1 {
            bars(sale.points)
              .frame(maxHeight: large ? 98 : 36).accessibilityHidden(true)
          }
          period(sale.range)
        }
      } else { Text("No sales reports available.").font(.caption) }
      if section == .overview {
        HStack {
          Label(data.sales.map { String($0.units) } ?? "—", systemImage: "shippingbox")
            .accessibilityLabel(Text("Units") + Text(" \(data.sales?.units.description ?? "—")"))
          Label(data.appCount?.description ?? "—", systemImage: "square.stack")
          if let review = data.reviews.first { Label(String(review.stars), systemImage: "star.fill") }
        }.font(.caption.bold()).lineLimit(1)
        if !large, let sale = data.sales { period(sale.range) }
        if large, let review = data.reviews.first { reviewRow(review) }
      }
      Spacer(minLength: 0)
      if let date = data.sales?.updated { stamp(date) }
    case .status:
      if data.versions.isEmpty { Text("No data for this request").font(.caption) }
      ForEach(Array(data.versions.prefix(large ? 5 : small ? 1 : 2).enumerated()), id: \.offset) { _, row in
        let label = VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: row.name).font(.subheadline.bold()).lineLimit(1)
          HStack(spacing: 4) {
            Text(verbatim: "\(row.platform) \(row.number)").foregroundStyle(.secondary)
            if !small { Spacer(minLength: 0) }
            Text(LocalizedStringKey(row.state)).bold()
              .fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(row.priority == 0 ? Color.red : ink)
              .padding(.horizontal, 5).padding(.vertical, 1)
              .background((row.priority == 0 ? Color.red : ink).opacity(0.12), in: Capsule())
          }
        }.font(.caption).lineLimit(small ? 3 : 1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        if small { label } else { Link(destination: data.url(.status, row: row.app)) { label } }
      }
      Spacer(minLength: 0)
      if let date = data.versionDate { stamp(date) }
    case .reviews:
      if data.reviews.isEmpty { Text("No customer reviews yet.").font(.caption) }
      ForEach(Array(data.reviews.prefix(large ? 3 : 1)), id: \.id) { review in
        if small { reviewRow(review) }
        else { Link(destination: data.url(.reviews, row: review.id)) { reviewRow(review) } }
      }
      Spacer(minLength: 0)
      if let date = data.reviewDate { stamp(date) }
    }
  }

  private func reviewRow(_ row: DashboardSnapshot.Review) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(verbatim: row.name).font(.subheadline.bold()).lineLimit(1)
      HStack {
        HStack(spacing: 2) {
          ForEach(1...5, id: \.self) { star in
            Image(systemName: star <= row.stars ? "star.fill" : "star")
          }
        }.foregroundStyle(.orange).accessibilityElement(children: .ignore)
          .accessibilityLabel(Text("\(row.stars) of 5 stars"))
        if !small { Text(row.date, style: .date).foregroundStyle(.secondary) }
      }.font(.caption)
      Text(verbatim: row.title).font(.caption).lineLimit(small ? 1 : 2)
    }
  }

  @ViewBuilder private func indicators(_ sale: DashboardSnapshot.Sales) -> some View {
    let refunds = sale.refunds ?? 0
    if sale.partial || sale.change != nil || refunds > 0 {
      HStack(spacing: 5) {
        if sale.partial {
          Text("Partial total").foregroundStyle(.orange)
        } else if let change = sale.change {
          let flat = abs(change) < 0.0005
          let percent = (flat ? 0.0 : change).formatted(.percent.precision(.fractionLength(1))
            .sign(strategy: flat ? .never : .always()).locale(locale))
          Text(verbatim: percent).monospacedDigit()
            .foregroundStyle(flat ? Color.secondary : change > 0 ? .green : .red)
            .accessibilityLabel(Text("vs. previous period") + Text(verbatim: " " + percent))
          if !small { Text("vs. previous period").foregroundStyle(.secondary) }
        }
        if refunds > 0 {
          HStack(spacing: 2) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
            if !small { Text("Refunds") }
            Text(verbatim: String(refunds))
          }.foregroundStyle(.orange).fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Refunds") + Text(verbatim: " " + String(refunds)))
        }
      }.font(.caption2.bold()).lineLimit(1)
    }
  }

  private func period(_ range: String) -> some View {
    let ends = range.components(separatedBy: " – ")
    let compact = small && ends.count == 2 && ends[0].count == 10 && ends[0].prefix(5) == ends[1].prefix(5)
    let label = compact ? ends.map { String($0.suffix(5)).replacingOccurrences(of: "-", with: "/") }
      .joined(separator: " – ") : range
    return Text(verbatim: label).font(.caption2).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.secondary)
  }

  private func bars(_ points: [Double]) -> some View {
    GeometryReader { area in
      let high = max(points.max() ?? 0, 0)
      let low = min(points.min() ?? 0, 0)
      let scale = max(0, area.size.height - 1) / max(high - low, 0.01)
      let step = area.size.width / Double(max(1, points.count))
      HStack(spacing: 0) {
        ForEach(points.indices, id: \.self) { i in
          let value = points[i]
          RoundedRectangle(cornerRadius: 3)
            .fill(value < 0 ? Color.orange : ink)
            .frame(width: max(step - 2, 1), height: max(abs(value) * scale, 1))
            .offset(y: (high - max(0, value)) * scale)
            .frame(width: step, height: area.size.height, alignment: .top)
        }
      }.clipped()
    }
  }

  private func stamp(_ date: Date) -> some View {
    let time = date.formatted(.dateTime.month(.defaultDigits).day().hour().minute().locale(locale))
    return Group {
      if small { Text(verbatim: time) }
      else { Text("Updated \(time)") }
    }.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
  }
}
