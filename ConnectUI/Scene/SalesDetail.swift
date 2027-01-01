import SwiftUI

// A larger chart with axes and the products behind the selected day.
struct SalesDetail: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.locale) private var locale
  @Environment(\.workspaceAccent) private var workspaceAccent
  @Environment(\.dynamicTypeSize) private var type
  @ObservedObject var model: ReportViewModel
  @Binding var units: Bool
  let filter: SalesFilter?
  let catalog: AppsListViewModel
  @State private var cursor: Int?

  var body: some View {
    GeometryReader { proxy in
      // Phones in landscape have no height left for a list below the chart.
      let side = proxy.size.height < 500 && proxy.size.width >= 560
      let content = side ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 16))
      VStack(alignment: .leading, spacing: 12) {
        header
        controls(inline: proxy.size.width >= 560 && type < .xxLarge)
        content {
          chart.frame(maxWidth: .infinity, maxHeight: .infinity)
          if filter == nil, model.totalSaleModel != nil {
            ScrollView { products }
              .frame(maxWidth: side ? 260 : .infinity, maxHeight: side ? .infinity : min(260, proxy.size.height * 0.36))
          }
        }
      }
      .padding(16)
    }
    .foregroundStyle(.white)
    .tint(.white)
    .background { Rectangle().fill(workspaceAccent.gradient).ignoresSafeArea() }
    .environment(\.colorScheme, .dark)
    .environment(\.artworkOnAccent, true)
    .onChange(of: model.coverage.days) { _ in cursor = nil }
  }

  private var header: some View {
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        if let filter {
          Text(verbatim: filter.title).font(.headline).lineLimit(1)
        } else {
          Text(units ? "Units" : "Estimated proceeds · USD").font(.headline)
        }
        if let total = filter.map({ model.slice($0).total }) ?? model.totalSaleModel {
          Text(verbatim: total.display(units: units, locale: locale)).font(.title.bold()).monospacedDigit()
          Text(verbatim: total.showDateRange).font(.caption.monospacedDigit())
        }
      }
      Spacer(minLength: 8)
      ManualButton(chapter: .charts)
      if model.isLoadingPage { ProgressView().controlSize(.small).frame(width: 44, height: 44) }
      Button { dismiss() } label: {
        Image(systemName: "xmark").font(.body.weight(.semibold))
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .buttonStyle(WorkspacePress(.icon))
      .keyboardShortcut(.cancelAction)
      .accessibilityLabel(Text("Close")).help(Text("Close"))
    }
  }

  private func controls(inline: Bool) -> some View {
    let layout = inline ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
    return layout {
      WorkspacePicker("Metric", selection: $units) {
        Text("Revenue").tag(false)
        Text("Units").tag(true)
      }
      ReportPeriod(selection: model.rangeSelection)
    }
  }

  @ViewBuilder private var chart: some View {
    if model.totalSaleModel == nil {
      Group {
        if model.isLoadingPage { Text("Loading sales reports") } else { Text("No sales reports available.") }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      let slice = filter.map(model.slice)
      let plot = SalesPlot(trend: slice?.trend ?? model.trend, previous: slice?.previous ?? model.previous,
                           grouped: model.grouped, count: model.coverage.days.count,
                           complete: !model.coverage.partial && model.coverage.failures.isEmpty,
                           units: units, scrubs: true, cursor: cursor, select: { cursor = $0 },
                           days: model.coverage.days)
      VStack(alignment: .leading, spacing: 8) {
        if model.grouped {
          Text("Daily average by report period").font(.caption)
        } else if plot.comparison {
          HStack(spacing: 16) {
            legend("Current", dash: [])
            legend("Previous", dash: [4, 4]).opacity(0.7)
          }
        }
        plot.equatable().frame(minHeight: 120)
      }
    }
  }

  private func legend(_ title: LocalizedStringKey, dash: [CGFloat]) -> some View {
    HStack(spacing: 6) {
      Path { path in
        path.move(to: CGPoint(x: 0, y: 1))
        path.addLine(to: CGPoint(x: 20, y: 1))
      }
      .stroke(.white, style: StrokeStyle(lineWidth: 2, dash: dash))
      .frame(width: 20, height: 2)
      .accessibilityHidden(true)
      Text(title).font(.caption)
    }
  }

  private var products: some View {
    VStack(alignment: .leading, spacing: 10) {
      let (rows, rest) = model.leaders(at: cursor, units: units)
      let parents = model.parents
      HStack {
        Text("Top products").font(.headline)
        Spacer(minLength: 8)
        if let cursor, model.coverage.days.indices.contains(cursor) {
          let point = model.trend.first { ($0.index..<($0.index + $0.span)).contains(cursor) }
          Text(verbatim: point.map(SalesDay.range(locale)) ?? SalesDay.label(model.coverage.days[cursor], locale: locale))
            .font(.caption)
        }
      }
      if rows.isEmpty && rest == nil { Text("—") }
      ForEach(rows) { row in
        HStack(spacing: 10) {
          SalesArtwork(catalog: catalog, model: row.model, sku: row.key, parent: parents[row.key], size: 26)
          Text(verbatim: row.model.title).font(.subheadline).lineLimit(1)
          Spacer(minLength: 8)
          Text(verbatim: row.model.display(units: units, locale: locale))
            .font(.subheadline.weight(.semibold).monospacedDigit())
            // Shorten the title instead of breaking the amount.
            .lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .combine)
      }
      if let rest {
        HStack(spacing: 10) {
          Text("Other products").font(.subheadline)
          Spacer(minLength: 8)
          Text(verbatim: rest.display(units: units, locale: locale))
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .combine)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
