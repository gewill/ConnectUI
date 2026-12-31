import SwiftUI

extension SalesSort {
  var title: LocalizedStringKey {
    switch self {
    case .revenue: return "Revenue"
    case .units: return "Units"
    case .updates: return "Updates"
    case .change: return "Change"
    case .name: return "Name"
    }
  }
}

extension SalesDimension {
  // Report values stay untranslated except for country names.
  func title(_ key: String, locale: Locale) -> String {
    guard !key.isEmpty else { return Self.unknown(locale) }
    switch self {
    case .product: return key
    case .country: return locale.localizedString(forRegionCode: key) ?? key
    case .device: return key == "Desktop" ? "Mac" : key
    }
  }

  // Titles are plain strings, so look them up in the language chosen in the
  // app. The main bundle keeps the launch language until a restart.
  static func unknown(_ locale: Locale) -> String {
    let bundle = Bundle.main.url(forResource: locale.identifier, withExtension: "lproj").flatMap(Bundle.init(url:)) ?? .main
    return bundle.localizedString(forKey: "Unknown", value: nil, table: nil)
  }

  static func flag(_ code: String) -> String? {
    let letters = Array(code.unicodeScalars)
    guard letters.count == 2, letters.allSatisfy({ ("A"..."Z").contains($0) }) else { return nil }
    return String(String.UnicodeScalarView(letters.compactMap { UnicodeScalar(0x1F1E6 + $0.value - 65) }))
  }

  static func symbol(_ device: String) -> String {
    switch device {
    case "iPhone": return "iphone"
    case "iPad": return "ipad"
    case "iPod touch": return "ipodtouch"
    case "Desktop": return "desktopcomputer"
    case "Apple TV": return "appletv"
    case "Apple Watch": return "applewatch"
    case "Apple Vision":
      if #available(iOS 17, macOS 14, *) { return "visionpro" }
      return "eyeglasses"
    default: return "questionmark.square.dashed"
    }
  }
}

extension AppsListViewModel {
  // Reports carry the Apple ID. Older imports may only match by SKU.
  func app(id: String, sku: String) -> AppModel? {
    appModels.first { $0.appId == id } ?? appModels.first { !sku.isEmpty && $0.sku == sku }
  }
}

#if os(macOS)
// On macOS 27.3 a lazy stack below the visible area can loop forever once
// assistive technology reads the page. It keeps switching between its
// estimated and measured height, which freezes the app.
private typealias SalesStack = VStack
#else
private typealias SalesStack = LazyVStack
#endif

struct SalesList: View {
  private enum Kind { case all, app, iap }

  @ObservedObject var model: ReportViewModel
  let catalog: AppsListViewModel
  @Binding var units: Bool
  @Binding var filter: SalesFilter?
  let wide: Bool
  @Environment(\.locale) private var locale
  @State private var sort: SalesSort
  @State private var ascending = false
  @State private var kind = Kind.all
  @State private var dimension = SalesDimension.product
  @State private var expanded: Set<String> = []

  init(model: ReportViewModel, catalog: AppsListViewModel, units: Binding<Bool>,
       filter: Binding<SalesFilter?>, wide: Bool) {
    self.model = model
    self.catalog = catalog
    _units = units
    _filter = filter
    self.wide = wide
    _sort = State(initialValue: units.wrappedValue ? .units : .revenue)
  }

  // Sorting by an amount also selects the metric shown in the chart.
  private var order: Binding<SalesSort> {
    Binding(get: { sort }, set: { value in
      sort = value
      ascending = value == .name
      if value == .revenue { units = false }
      if value == .units { units = true }
    })
  }

  private func rows(parents: [String: String]) -> [SalesEntry] {
    let values = model.entries(by: dimension) { dimension.title($0, locale: locale) }
    let shown: [SalesEntry]
    switch dimension == .product ? kind : .all {
    case .all: shown = dimension == .product ? values.grouped(parents: parents) : values
    case .app: shown = values.filter { $0.model.productType != .iap }
    case .iap: shown = values.filter { $0.model.productType == .iap }
    }
    return shown.sorted(by: sort, ascending: ascending, units: units)
  }

  var body: some View {
    if let total = model.totalSaleModel {
      SalesStack(alignment: .leading, spacing: 0) {
        header(total).padding(.bottom, 10)
        WorkspacePicker("Group by", selection: $dimension) {
          Text("Product").tag(SalesDimension.product)
          Text("Country or region").tag(SalesDimension.country)
          Text("Device").tag(SalesDimension.device)
        }.padding(.bottom, 8)
        let parents = model.parents
        let rows = rows(parents: parents)
        let nested = rows.contains { !$0.children.isEmpty }
        // Days without details are left out, so measure against what is shown.
        let whole = dimension == .product ? total.amount(units: units)
          : rows.reduce(0) { $0 + $1.model.amount(units: units) }
        if dimension != .product, !model.undetailed.isEmpty { missingDetails }
        let picked = rows.flatMap { [$0] + $0.children }.first { $0.id == filter?.id }
        Color.clear.frame(height: 0).onChange(of: picked?.keys) { keys in
          guard let filter, let keys, filter.keys != keys else { return }
          self.filter = SalesFilter(dimension: filter.dimension, id: filter.id, keys: keys, title: filter.title)
        }
        if rows.isEmpty {
          Text(dimension == .product ? "No matching products" : "—").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 72)
        } else if wide {
          columns.padding(.trailing, nested ? SalesRowView.disclosure : 0)
        }
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          Divider()
          line(row, rank: index + 1, whole: whole, nested: nested, parents: parents)
          if expanded.contains(row.id) {
            ForEach(row.children) { child in
              line(child, rank: nil, whole: whole, nested: nested, parents: parents)
            }
          }
        }
      }
      .proCard()
      // The overview can choose the metric while this page stays mounted.
      .onChange(of: units) { value in
        let metric = value ? SalesSort.units : .revenue
        guard sort == .revenue || sort == .units, sort != metric else { return }
        sort = metric
        ascending = false
      }
      .onChange(of: dimension) { _ in filter = nil }
    }
  }

  private func line(_ row: SalesEntry, rank: Int?, whole: Double, nested: Bool, parents: [String: String]) -> some View {
    let target = SalesFilter(dimension: dimension, id: row.id, keys: row.keys, title: row.model.title)
    return HStack(spacing: 0) {
      SalesRowView(entry: row, dimension: dimension, rank: rank, units: units, share: row.model.share(of: whole, units: units),
                   wide: wide, selected: filter?.id == row.id, parent: parents[row.key], catalog: catalog) {
        Haptic.selection()
        filter = filter?.id == row.id ? nil : target
      }
      .overlay(alignment: .leading) {
        // Compact rows keep the arrow under the rank, so that amounts reach
        // the trailing edge. The target extends into the card padding.
        if !wide, !row.children.isEmpty {
          disclosure(row, width: 44, drop: SalesRowView.drop).offset(x: (SalesRowView.marker - 44) / 2)
        }
      }
      if wide, nested {
        Group {
          if row.children.isEmpty { Color.clear } else { disclosure(row, width: SalesRowView.disclosure) }
        }.frame(width: SalesRowView.disclosure, height: 44)
      }
    }
  }

  private func disclosure(_ row: SalesEntry, width: CGFloat, drop: CGFloat = 0) -> some View {
    let open = expanded.contains(row.id)
    return Button {
      if open { expanded.remove(row.id) } else { expanded.insert(row.id) }
    } label: {
      Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
        .padding(.top, drop)
        .frame(width: width, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(WorkspacePress(.icon))
    .accessibilityLabel(Text("IAP") + Text(verbatim: " · " + row.model.title))
    .accessibilityValue(Text(verbatim: (row.children.count - 1).formatted(.number.locale(locale))))
  }

  private var missingDetails: some View {
    let days = model.coverage.available.count
    return VStack(alignment: .leading, spacing: 8) {
      Text("Country and device details are available for \(days - model.undetailed.count) of \(days) days.")
        .font(.subheadline.weight(.semibold))
      Text("Reports cached by earlier versions do not include them.").font(.subheadline)
      Button("Download these reports again") { model.reloadDetails() }
        .buttonStyle(.bordered).disabled(model.isLoadingPage)
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12).noticeSurface().padding(.bottom, 8)
  }

  private func header(_ total: SaleReportModel) -> some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 2) {
        Text(model.coverage.partial ? "Partial total" : "Product ranking").font(.headline)
        // The card above already shows the selected metric.
        HStack(spacing: 10) {
          if units {
            Text(verbatim: total.display(units: false, locale: locale))
          } else {
            Text("Units") + Text(verbatim: " " + total.display(units: true, locale: locale))
          }
          Text("Updates") + Text(verbatim: " " + total.update.formatted(.number.locale(locale)))
        }
        .font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
      }
      Spacer(minLength: 8)
      Menu {
        Picker("Sort by", selection: order) {
          ForEach(SalesSort.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        Picker("Order", selection: $ascending) {
          Text("Descending").tag(false)
          Text("Ascending").tag(true)
        }
        if dimension == .product {
          Picker("Type", selection: $kind) {
            Text("All").tag(Kind.all)
            Text("App").tag(Kind.app)
            Text("IAP").tag(Kind.iap)
          }
        }
      } label: {
        Label("Filter and sort", systemImage: kind == .all || dimension != .product ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
          .labelStyle(.iconOnly).font(.title3).foregroundStyle(.tint)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .workspaceMenu()
      .fixedSize()
      .padding(.vertical, -6)
    }
  }

  private var columns: some View {
    HStack(spacing: SalesRowView.spacing) {
      column(.name).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, SalesRowView.inset)
      column(.revenue).frame(width: SalesRowView.amount, alignment: .trailing)
      column(.units).frame(width: SalesRowView.count, alignment: .trailing)
      column(.updates).frame(width: SalesRowView.count, alignment: .trailing)
      column(.change).frame(width: SalesRowView.count, alignment: .trailing)
      Text("Share of total").font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        .frame(width: SalesRowView.portion, alignment: .trailing)
    }
  }

  private func column(_ value: SalesSort) -> some View {
    Button {
      if sort == value { ascending.toggle() } else { order.wrappedValue = value }
    } label: {
      HStack(spacing: 3) {
        Text(value.title).lineLimit(1).minimumScaleFactor(0.8)
        if sort == value { Image(systemName: ascending ? "chevron.up" : "chevron.down").imageScale(.small) }
      }
      .font(.caption.weight(sort == value ? .semibold : .regular))
      .foregroundStyle(sort == value ? .primary : .secondary)
      .frame(minHeight: 32).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(sort == value ? .isSelected : [])
    .accessibilityValue(sort == value ? Text(ascending ? "Ascending" : "Descending") : Text(verbatim: ""))
  }
}

// Observe the catalog here so that a batch of icons redraws only the icons.
struct SalesArtwork: View {
  @ObservedObject var catalog: AppsListViewModel
  let model: SaleReportModel
  let sku: String
  var parent: String?
  let size: CGFloat

  var body: some View {
    if model.productType == .iap {
      if let parent, let app = catalog.app(id: "", sku: parent) {
        AppArtwork(name: app.name, image: catalog.appIcons[app.appId], size: size)
          .overlay(alignment: .bottomTrailing) {
            Image(systemName: "bag.fill").font(.system(size: size * 0.26)).foregroundStyle(.white)
              .frame(width: size * 0.5, height: size * 0.5)
              .background(.gray, in: Circle())
              .offset(x: size * 0.12, y: size * 0.12)
              .accessibilityHidden(true)
          }
      } else {
        SalesSymbol(name: "bag.fill", size: size)
      }
    } else {
      let app = catalog.app(id: model.id, sku: sku)
      AppArtwork(name: model.title, image: catalog.appIcons[app?.appId ?? model.id], size: size)
    }
  }
}

struct SalesSymbol: View {
  let name: String
  let size: CGFloat

  var body: some View {
    RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
      .fill(.primary.opacity(0.08))
      .overlay { Image(systemName: name).font(.system(size: size * 0.46)).foregroundStyle(.secondary) }
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

private struct SalesRowView: View {
  static let spacing: CGFloat = 10, inset: CGFloat = 78
  static let amount: CGFloat = 104, count: CGFloat = 74, portion: CGFloat = 92, disclosure: CGFloat = 32
  static let marker: CGFloat = 24, drop: CGFloat = 20

  let entry: SalesEntry
  let dimension: SalesDimension
  // Nil for the rows inside an expanded app.
  let rank: Int?
  let units: Bool
  let share: Double?
  let wide: Bool
  let selected: Bool
  let parent: String?
  let catalog: AppsListViewModel
  let toggle: () -> Void
  @EnvironmentObject private var path: PathManager
  @Environment(\.locale) private var locale
  @Environment(\.dynamicTypeSize) private var type
  // Fits "100.0%", so that the bars of all rows end at the same place.
  @ScaledMetric(relativeTo: .caption) private var percentWidth: CGFloat = 42
  private var model: SaleReportModel { entry.model }

  var body: some View {
    Button(action: toggle) {
      Group {
        if wide { columns } else { compact }
      }
      .padding(.vertical, wide ? 9 : 7)
      .frame(minHeight: 44)
      .contentShape(Rectangle())
      .background {
        if selected {
          RoundedRectangle(cornerRadius: WorkspaceRadius.control).fill(.tint.opacity(0.12)).padding(.horizontal, -8)
        }
      }
    }
    .buttonStyle(WorkspacePress(.card))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .contextMenu {
      Button {
        setPaste(string: model.display(units: units, locale: locale))
        Haptic.success()
      } label: { Label("Copy value", systemImage: "doc.on.doc") }
      if dimension == .product, model.productType != .iap, let app = catalog.app(id: model.id, sku: entry.key) {
        let id = app.appId
        Button { path.path.append(.app(id)) } label: { Label("App details", systemImage: "info.circle") }
      }
    }
  }

  private var identity: some View {
    HStack(spacing: Self.spacing) {
      marker
      artwork.frame(width: 34)
      VStack(alignment: .leading, spacing: 3) {
        title
        details
      }
    }
  }

  private var marker: some View {
    // A stack keeps the width when it is empty, which indents the purchases.
    ZStack {
      // Mark the filter with a symbol as well as the tinted background.
      if selected {
        Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.tint)
      } else if let rank {
        Text(verbatim: rank.formatted(.number.locale(locale))).foregroundStyle(.secondary)
      }
    }
    .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
    // Leave room for the arrow that the list draws below the rank.
    .padding(.bottom, wide || entry.children.isEmpty ? 0 : Self.drop)
    .frame(width: Self.marker)
  }

  private var title: some View {
    Text(verbatim: model.title).font(.subheadline.weight(.semibold))
      .lineLimit(2).multilineTextAlignment(.leading)
  }

  @ViewBuilder private var artwork: some View {
    switch dimension {
    case .product: SalesArtwork(catalog: catalog, model: model, sku: entry.key, parent: parent, size: rank == nil ? 26 : 34)
    case .device: SalesSymbol(name: SalesDimension.symbol(entry.key), size: 34)
    case .country:
      if let flag = SalesDimension.flag(entry.key) {
        Text(verbatim: flag).font(.system(size: 26)).accessibilityHidden(true)
      } else {
        SalesSymbol(name: "globe", size: 34)
      }
    }
  }

  // Wrap the numbers below the labels first, and stack everything only for
  // large text.
  private var details: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) { labels; numbers }.fixedSize()
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) { labels }.fixedSize()
        HStack(spacing: 8) { numbers }.fixedSize()
      }
      VStack(alignment: .leading, spacing: 3) { labels; numbers }
    }
  }

  @ViewBuilder private var labels: some View {
    if dimension == .product {
      Group {
        if entry.children.isEmpty {
          Text(model.productType == .iap ? "IAP" : "App")
        } else if !wide {
          // The number of purchases is shorter than their name.
          Text("App") + Text(verbatim: " +" + (entry.children.count - 1).formatted(.number.locale(locale)))
        } else {
          Text("App") + Text(verbatim: " + ") + Text("IAP")
        }
      }
      .font(.caption2.weight(.medium))
      .padding(.horizontal, 7).padding(.vertical, 2)
      .background(.primary.opacity(0.07), in: Capsule())
    }
    if let refunds = model.refunds, refunds > 0 {
      HStack(spacing: 3) {
        Image(systemName: "arrow.uturn.backward").accessibilityHidden(true)
        Text("Refunds") + Text(verbatim: " " + refunds.formatted(.number.locale(locale)))
      }.font(.caption.monospacedDigit())
    }
  }

  @ViewBuilder private var numbers: some View {
    if !wide {
      Group {
        if units {
          Text(verbatim: model.display(units: false, locale: locale))
        } else {
          Text("Units") + Text(verbatim: " " + model.display(units: true, locale: locale))
        }
        if model.update != 0 {
          Text("Updates") + Text(verbatim: " " + model.update.formatted(.number.locale(locale)))
        }
      }
      .font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }
  }

  private var columns: some View {
    HStack(spacing: Self.spacing) {
      identity.frame(maxWidth: .infinity, alignment: .leading)
      value(model.display(units: false, locale: locale), primary: !units, width: Self.amount)
      value(model.display(units: true, locale: locale), primary: units, width: Self.count)
      value(model.productType == .iap ? "—" : model.update.formatted(.number.locale(locale)), primary: false, width: Self.count)
      change.frame(width: Self.count, alignment: .trailing)
      VStack(alignment: .trailing, spacing: 4) {
        Text(verbatim: share.map(percent) ?? "—").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        if let share, share > 0 { bar(share) }
      }.frame(width: Self.portion, alignment: .trailing)
    }
  }

  private func value(_ text: String, primary: Bool, width: CGFloat) -> some View {
    Text(verbatim: text)
      .font(.subheadline.weight(primary ? .semibold : .regular).monospacedDigit())
      .lineLimit(1).minimumScaleFactor(0.7)
      .frame(width: width, alignment: .trailing)
  }

  private var compact: some View {
    let stacked = type >= .xxLarge
    let amount = Text(verbatim: model.display(units: units, locale: locale))
      .font(.subheadline.weight(.semibold).monospacedDigit())
    let line = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
      : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
    return HStack(spacing: Self.spacing) {
      marker
      artwork.frame(width: 34)
      VStack(alignment: .leading, spacing: 3) {
        line {
          title.frame(maxWidth: .infinity, alignment: .leading)
          amount.fixedSize()
        }
        line {
          details.frame(maxWidth: .infinity, alignment: .leading)
          if entry.change(units: units) != nil { change.fixedSize() }
        }
        if let share {
          HStack(spacing: 8) {
            // A net refund has no bar. Keep its space so that percentages line up.
            bar(share).opacity(share > 0 ? 1 : 0)
            Text(verbatim: percent(share)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              .lineLimit(1).minimumScaleFactor(0.7).frame(width: percentWidth, alignment: .trailing)
          }
        }
      }
    }
  }

  private func percent(_ value: Double) -> String {
    value.formatted(.percent.precision(.fractionLength(1)).locale(locale))
  }

  @ViewBuilder private var change: some View {
    if let change = entry.change(units: units) {
      HStack(spacing: 2) {
        if abs(change) >= 0.0005 {
          Image(systemName: change > 0 ? "arrow.up.right" : "arrow.down.right").imageScale(.small).accessibilityHidden(true)
        }
        Text(change, format: .percent.precision(.fractionLength(abs(change) >= 10 ? 0 : 1)).sign(strategy: .always(includingZero: false)).locale(locale))
      }
      .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
    } else {
      Text(verbatim: "—").font(.caption).foregroundStyle(.secondary)
    }
  }

  private func bar(_ share: Double) -> some View {
    Capsule().fill(.primary.opacity(0.08)).frame(height: 4)
      .overlay(alignment: .leading) {
        GeometryReader { proxy in
          Capsule().fill(.tint).frame(width: max(4, proxy.size.width * min(1, share)))
        }
      }
      .accessibilityHidden(true)
  }
}
