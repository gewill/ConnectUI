import Charts
import SwiftUI

struct SalesPoint: Identifiable, Equatable {
  let index: Int
  let segment: Int
  let total: SaleReportModel
  var span = 1
  var id: String { total.id }
}

struct SalesTrend: View {
  @Environment(\.locale) private var locale
  @Environment(\.workspaceAccent) private var workspaceAccent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ObservedObject var model: ReportViewModel
  var units = false
  // The overview card is itself a button, so it shows an arrow and no controls.
  var linked = false
  var refresh: (() -> Void)?
  var stop: (() -> Void)?
  @State private var cursor: Int?

  private func amount(_ row: SaleReportModel) -> Double {
    units ? Double(row.units) : row.revenue
  }

  private func display(_ row: SaleReportModel) -> String {
    units ? row.units.formatted(.number.locale(locale)) : row.revenue.formatted(.currency(code: "USD").locale(locale))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(units ? "Units" : "Estimated proceeds · USD").font(.headline)
        Spacer(minLength: 8)
        ZStack {
          if model.isLoadingPage { ProgressView().controlSize(.small).tint(.white) }
        }.frame(width: 20, height: 20)
        if let refresh { reloadButton(refresh) }
        if linked {
          Image(systemName: "chevron.forward").font(.caption.bold()).opacity(0.8).accessibilityHidden(true)
        }
      }
      if let total = model.totalSaleModel {
        Text(verbatim: display(total)).font(.largeTitle.bold()).monospacedDigit()
          .contentTransition(.numericText())
          .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: display(total))
        if model.coverage.partial {
          Text("Reports available for \(model.coverage.available.count) of \(model.coverage.days.count) days")
        } else if !model.coverage.failures.isEmpty {
          Text("Cached report")
        } else if !model.previous.isEmpty {
          let prior = model.previous.reduce(0.0) { $0 + amount($1.total) }
          if prior > 0 {
            HStack(spacing: 8) {
              Text("vs. previous period")
              changeCapsule((amount(total) - prior) / prior)
            }
          }
        }
        if model.coverage.days.count > 1 {
          if model.grouped {
            Text("Daily average by report period").font(.caption)
          }
          SalesPlot(trend: model.trend, previous: model.previous, grouped: model.grouped,
                    count: model.coverage.days.count, complete: !model.coverage.partial && model.coverage.failures.isEmpty,
                    units: units, scrubs: !linked, cursor: cursor, select: { cursor = $0 })
            .equatable().frame(height: 100)
        }
        if let cursor, model.coverage.days.indices.contains(cursor) {
          let point = model.trend.first(where: { ($0.index..<($0.index + $0.span)).contains(cursor) })
          HStack {
            Text(verbatim: point?.total.showDateRange ?? model.coverage.days[cursor])
            if let point {
              Text(verbatim: display(point.total))
            } else {
              Text("Missing report")
            }
          }.font(.caption.monospacedDigit())
        } else {
          Text(verbatim: total.showDateRange).font(.caption.monospacedDigit())
        }
      } else if model.isLoadingPage {
        // Match the loaded layout so the card keeps its height.
        Text(verbatim: "$00,000.00").font(.largeTitle.bold()).redacted(reason: .placeholder)
          .accessibilityHidden(true)
        Text("Loading sales reports")
        if model.reportRange != .day1 {
          RoundedRectangle(cornerRadius: WorkspaceRadius.control).fill(.white.opacity(0.08)).frame(height: 100)
            .accessibilityHidden(true)
        }
        Text(verbatim: "0000-00-00").font(.caption.monospacedDigit()).redacted(reason: .placeholder)
          .accessibilityHidden(true)
      } else {
        Text("—").font(.largeTitle)
        Text("No sales reports available.")
      }
    }
    .onChange(of: model.coverage.days) { _ in cursor = nil }
    .foregroundStyle(.white)
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(workspaceAccent.gradient,
                in: RoundedRectangle(cornerRadius: WorkspaceRadius.hero))
  }

  // Refresh and Stop share one slot. Negative padding keeps the 44 point
  // target from making the header taller.
  private func reloadButton(_ refresh: @escaping () -> Void) -> some View {
    let loading = model.isLoadingPage && stop != nil
    return Button {
      if loading { stop?() } else { refresh() }
    } label: {
      ZStack {
        if loading {
          Image(systemName: "stop.circle").transition(.controlSwap)
        } else {
          Image(systemName: "arrow.clockwise").transition(.controlSwap)
        }
      }
      .font(.body.weight(.semibold))
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: loading)
      .frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .buttonStyle(WorkspacePress(.icon))
    .accessibilityLabel(Text(loading ? "Stop" : "Refresh"))
    .help(Text(loading ? "Stop" : "Refresh"))
    .padding(.vertical, -12).padding(.trailing, -12)
  }

  private func changeCapsule(_ change: Double) -> some View {
    let flat = abs(change) < 0.0005
    return HStack(spacing: 4) {
      if flat {
        Text(0.0, format: .percent.precision(.fractionLength(1)))
      } else {
        Image(systemName: change > 0 ? "arrow.up.right" : "arrow.down.right")
          .font(.caption.bold()).accessibilityHidden(true)
        Text(change, format: .percent.precision(.fractionLength(1)).sign(strategy: .always()))
      }
    }
    .font(.subheadline.weight(.semibold).monospacedDigit())
    .padding(.horizontal, 8).padding(.vertical, 2)
    .background(.white.opacity(0.14), in: Capsule())
  }
}

// Compare only the inputs to the chart, independent of loading indicators,
// account metadata and updates to other parts of the dashboard.
private struct SalesPlot: View, Equatable {
  let trend, previous: [SalesPoint]
  let grouped: Bool
  let count: Int
  let complete, units: Bool
  let scrubs: Bool
  let cursor: Int?
  let select: (Int?) -> Void
  @State private var hovering = false

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.grouped == rhs.grouped && lhs.count == rhs.count && lhs.complete == rhs.complete &&
      lhs.units == rhs.units && lhs.scrubs == rhs.scrubs && lhs.cursor == rhs.cursor && lhs.trend == rhs.trend && lhs.previous == rhs.previous
  }

  private func amount(_ row: SaleReportModel) -> Double {
    units ? Double(row.units) : row.revenue
  }

  var body: some View {
    if grouped {
      periodBars.accessibilityRepresentation { chart }
    } else {
      chart
    }
  }

  // Bars cover several days, so compare the period instead of the day.
  private func tap(_ index: Int?) {
    guard let index else { return }
    // A pointer already selects by hovering. Clicking must not clear it.
    guard !hovering, let cursor else { select(index); return }
    let same = index == cursor || trend.contains { point in
      let days = point.index..<(point.index + point.span)
      return days.contains(index) && days.contains(cursor)
    }
    select(same ? nil : index)
  }

  private func scan(_ phase: HoverPhase, index: (CGFloat) -> Int?) {
    switch phase {
    case .active(let location):
      hovering = true
      if let day = index(location.x), day != cursor { select(day) }
    case .ended:
      hovering = false
      select(nil)
    }
  }

  // Follow only sideways drags so the page can still scroll vertically.
  private func scrub(index: @escaping (CGFloat) -> Int?) -> some Gesture {
    DragGesture(minimumDistance: 12)
      .onChanged { value in
        guard scrubs, abs(value.translation.width) > abs(value.translation.height) else { return }
        if let day = index(value.location.x), day != cursor { select(day) }
      }
  }

  // Periods have different widths. Draw them together and leave missing
  // days blank, keeping the native chart as the accessibility representation.
  private var periodBars: some View {
    GeometryReader { geometry in
      let index: (CGFloat) -> Int? = { PeriodScale.index(at: $0, width: geometry.size.width, count: count) }
      Canvas { context, size in
        let values = trend.map { amount($0.total) / Double($0.span) }
        let scale = PeriodScale(count: count, size: size, values: values)
        for (point, value) in zip(trend, values) {
          let selected = cursor.map { ($0 >= point.index && $0 < point.index + point.span) } ?? false
          let rect = scale.bar(index: point.index, span: point.span, value: value)
          context.fill(Path(rect), with: .color(.white.opacity(selected ? 1 : 0.72)))
        }
      }
      .contentShape(Rectangle())
      .onTapGesture { location in tap(index(location.x)) }
      .simultaneousGesture(scrub(index: index), including: scrubs ? .all : .subviews)
      .onContinuousHover { scan($0, index: index) }
    }
  }

  private var chart: some View {
    Chart {
      if !grouped && previous.allSatisfy({ $0.span == 1 }) && complete {
        ForEach(previous) { p in
          LineMark(x: .value("Day", p.index), y: .value("Previous", amount(p.total)),
                   series: .value("Period", "previous"))
            .interpolationMethod(.monotone)
            .foregroundStyle(.white.opacity(0.45)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
        }
      }
      ForEach(trend) { p in
        if grouped {
          RectangleMark(xStart: .value("Start", Double(p.index) - 0.5),
                        xEnd: .value("End", Double(p.index + p.span) - 0.5),
                        yStart: .value("Zero", 0.0),
                        yEnd: .value("Average", amount(p.total) / Double(p.span)))
            .foregroundStyle(.white.opacity(cursor.map { ($0 >= p.index && $0 < p.index + p.span) } == true ? 1 : 0.72))
        } else {
          LineMark(x: .value("Day", p.index), y: .value("Current", amount(p.total)),
                   series: .value("Period", String(p.segment)))
            .interpolationMethod(.monotone)
            .foregroundStyle(.white).lineStyle(StrokeStyle(lineWidth: 2.5))
          PointMark(x: .value("Day", p.index), y: .value("Current", amount(p.total)))
            .symbolSize(cursor == p.index ? 60 : 10).foregroundStyle(.white)
        }
      }
      if !grouped, let cursor, (0..<count).contains(cursor) {
        RuleMark(x: .value("Day", cursor))
          .foregroundStyle(.white.opacity(0.35)).lineStyle(StrokeStyle(lineWidth: 1))
      }
    }
    .chartYScale(domain: .automatic(includesZero: grouped))
    .chartXScale(domain: -0.5...max(0.5, Double(count) - 0.5))
    .chartXAxis(.hidden).chartYAxis(.hidden)
    .chartOverlay { proxy in
      GeometryReader { geo in
        let index: (CGFloat) -> Int? = { position in
          let x = position - geo[proxy.plotAreaFrame].minX
          guard count > 0, let day = proxy.value(atX: x, as: Double.self) else { return nil }
          return Int(min(Double(count - 1), max(0, day)).rounded())
        }
        Rectangle().fill(.clear).contentShape(Rectangle())
          .onTapGesture { location in tap(index(location.x)) }
          .simultaneousGesture(scrub(index: index), including: scrubs ? .all : .subviews)
          .onContinuousHover { scan($0, index: index) }
      }
    }
  }
}

struct PeriodScale {
  private let day, scale, zero: CGFloat

  init(count: Int, size: CGSize, values: [Double]) {
    let high = max(0, values.max() ?? 0)
    let low = min(0, values.min() ?? 0)
    day = count > 0 ? size.width / CGFloat(count) : 0
    scale = high > low ? size.height / (high - low) : 0
    zero = high * scale
  }

  func bar(index: Int, span: Int, value: Double) -> CGRect {
    CGRect(x: CGFloat(index) * day, y: zero - max(0, value) * scale,
           width: CGFloat(span) * day, height: abs(value) * scale)
  }

  static func index(at x: CGFloat, width: CGFloat, count: Int) -> Int? {
    guard count > 0, width > 0 else { return nil }
    return min(count - 1, max(0, Int(x / width * CGFloat(count))))
  }
}

struct UnitsSparkline: View {
  let points: [SalesPoint]

  var body: some View {
    Chart(points) { point in
      LineMark(x: .value("Day", point.index), y: .value("Units", point.total.units))
        .foregroundStyle(.teal)
    }
    .chartYAxis(.hidden).chartXAxis(.hidden)
    .chartYScale(domain: .automatic(includesZero: false))
    .frame(width: 84, height: 32)
  }
}
