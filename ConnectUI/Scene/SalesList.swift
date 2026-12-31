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

extension AppsListViewModel {
  // Reports carry the Apple ID. Older imports may only match by SKU.
  func app(id: String, sku: String) -> AppModel? {
    appModels.first { $0.appId == id } ?? appModels.first { !sku.isEmpty && $0.sku == sku }
  }
}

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

  private var rows: [SalesEntry] {
    model.entries.filter { row in
      switch kind {
      case .all: return true
      case .app: return row.model.productType != .iap
      case .iap: return row.model.productType == .iap
      }
    }.sorted(by: sort, ascending: ascending, units: units)
  }

  var body: some View {
    if let total = model.totalSaleModel {
      LazyVStack(alignment: .leading, spacing: 0) {
        header(total).padding(.bottom, 10)
        WorkspacePicker("Metric", selection: $units) {
          Text("Revenue").tag(false)
          Text("Units").tag(true)
        }.padding(.bottom, 8)
        let rows = rows
        if rows.isEmpty {
          Text("No matching products").foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 72)
        } else if wide {
          columns
        }
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          Divider()
          SalesRowView(entry: row, rank: index + 1, units: units,
                       share: share(row.model, of: total), wide: wide,
                       selected: filter?.keys == [row.id], catalog: catalog) {
            Haptic.selection()
            filter = filter?.keys == [row.id] ? nil : SalesFilter(keys: [row.id], title: row.model.title)
          }
        }
      }
      .proCard()
      // The overview can choose the metric while this page stays mounted.
      .onChange(of: units) { value in
        if sort == .revenue || sort == .units { sort = value ? .units : .revenue }
      }
    }
  }

  private func share(_ row: SaleReportModel, of total: SaleReportModel) -> Double? {
    let value = row.amount(units: units), whole = total.amount(units: units)
    return value > 0 && whole > 0 ? value / whole : nil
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
        Picker("Type", selection: $kind) {
          Text("All").tag(Kind.all)
          Text("App").tag(Kind.app)
          Text("IAP").tag(Kind.iap)
        }
      } label: {
        Label("Filter and sort", systemImage: kind == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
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
  let size: CGFloat

  var body: some View {
    if model.productType == .iap {
      SalesSymbol(name: "bag.fill", size: size)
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
  static let amount: CGFloat = 104, count: CGFloat = 74, portion: CGFloat = 92

  let entry: SalesEntry
  let rank: Int
  let units: Bool
  let share: Double?
  let wide: Bool
  let selected: Bool
  let catalog: AppsListViewModel
  let toggle: () -> Void
  @EnvironmentObject private var path: PathManager
  @Environment(\.locale) private var locale
  @Environment(\.dynamicTypeSize) private var type
  private var model: SaleReportModel { entry.model }

  var body: some View {
    Button(action: toggle) {
      VStack(spacing: 6) {
        if wide { columns } else { compact }
        if !wide, let share { bar(share) }
      }
      .padding(.vertical, 9)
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
      if model.productType != .iap, let app = catalog.app(id: model.id, sku: entry.id) {
        let id = app.appId
        Button { path.path.append(.app(id)) } label: { Label("App details", systemImage: "info.circle") }
      }
    }
  }

  private var identity: some View {
    HStack(spacing: Self.spacing) {
      Group {
        // Mark the filter with a symbol as well as the tinted background.
        if selected {
          Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.tint)
        } else {
          Text(verbatim: rank.formatted(.number.locale(locale))).foregroundStyle(.secondary)
        }
      }
      .font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
      .frame(width: 24)
      SalesArtwork(catalog: catalog, model: model, sku: entry.id, size: 34)
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: model.title).font(.subheadline.weight(.semibold))
          .lineLimit(2).multilineTextAlignment(.leading)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) { details }.fixedSize()
          VStack(alignment: .leading, spacing: 3) { details }
        }
      }
    }
  }

  @ViewBuilder private var details: some View {
    Text(model.productType == .iap ? "IAP" : "App")
      .font(.caption2.weight(.medium))
      .padding(.horizontal, 7).padding(.vertical, 2)
      .background(.primary.opacity(0.07), in: Capsule())
    if model.units < 0 {
      Label("Refunds", systemImage: "arrow.uturn.backward").font(.caption)
    }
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
        if let share { bar(share) }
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
    let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .top, spacing: 10))
    return layout {
      identity.frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: stacked ? .leading : .trailing, spacing: 3) {
        Text(verbatim: model.display(units: units, locale: locale))
          .font(.subheadline.weight(.semibold).monospacedDigit())
        HStack(spacing: 6) {
          if entry.change(units: units) != nil { change }
          if let share {
            Text(verbatim: percent(share)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
      }
      .fixedSize()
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
