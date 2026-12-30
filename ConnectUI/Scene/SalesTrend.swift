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
  @ObservedObject var model: ReportViewModel
  var units = false
  @State private var cursor: Int?

  private func amount(_ row: SaleReportModel) -> Double {
    units ? Double(row.units) : row.revenue
  }

  private func display(_ row: SaleReportModel) -> String {
    units ? row.units.formatted() : row.revenue.formatted(.currency(code: "USD"))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(units ? "Units" : "Estimated proceeds · USD").font(.headline)
        Spacer()
        if model.isLoadingPage { ProgressView().controlSize(.small).tint(.white) }
      }
      if let total = model.totalSaleModel {
        Text(verbatim: display(total)).font(.largeTitle.bold()).monospacedDigit()
        if model.coverage.partial {
          Text("Reports available for \(model.coverage.available.count) of \(model.coverage.days.count) days")
        } else if !model.coverage.failures.isEmpty {
          Text("Cached report")
        } else if !model.previous.isEmpty {
          let prior = model.previous.reduce(0.0) { $0 + amount($1.total) }
          if prior > 0 {
            HStack {
              Text("vs. previous period")
              let change = (amount(total) - prior) / prior
              if abs(change) < 0.0005 {
                Text(0.0, format: .percent.precision(.fractionLength(1)))
              } else {
                Text(change, format: .percent.precision(.fractionLength(1)).sign(strategy: .always()))
              }
            }
          }
        }
        if model.coverage.days.count > 1 {
          if model.grouped {
            Text("Daily average by report period").font(.caption)
          }
          SalesPlot(trend: model.trend, previous: model.previous, grouped: model.grouped,
                    count: model.coverage.days.count, complete: !model.coverage.partial && model.coverage.failures.isEmpty,
                    units: units, cursor: cursor, select: { cursor = $0 })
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
      } else {
        Text("—").font(.largeTitle)
        Text(model.isLoadingPage ? "Loading sales reports" : "No sales reports available.")
      }
    }
    .onChange(of: model.coverage.days) { _ in cursor = nil }
    .foregroundStyle(.white)
    .padding(20)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(LinearGradient(colors: [Color(red: 0.17, green: 0.23, blue: 0.77),
                                         Color(red: 0.43, green: 0.32, blue: 0.93)],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 20))
  }
}

// Compare only the inputs to the chart, independent of loading indicators,
// account metadata and updates to other parts of the dashboard.
private struct SalesPlot: View, Equatable {
  let trend, previous: [SalesPoint]
  let grouped: Bool
  let count: Int
  let complete, units: Bool
  let cursor: Int?
  let select: (Int?) -> Void

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.grouped == rhs.grouped && lhs.count == rhs.count && lhs.complete == rhs.complete &&
      lhs.units == rhs.units && lhs.cursor == rhs.cursor && lhs.trend == rhs.trend && lhs.previous == rhs.previous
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

  // Periods have different widths. Draw them together and leave missing
  // days blank, keeping the native chart as the accessibility representation.
  private var periodBars: some View {
    GeometryReader { geometry in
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
      .onTapGesture { location in
        select(PeriodScale.index(at: location.x, width: geometry.size.width, count: count))
      }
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
    }
    .chartYScale(domain: .automatic(includesZero: grouped))
    .chartXScale(domain: -0.5...max(0.5, Double(count) - 0.5))
    .chartXAxis(.hidden).chartYAxis(.hidden)
    .chartOverlay { proxy in
      GeometryReader { geo in
        Rectangle().fill(.clear).contentShape(Rectangle())
          .onTapGesture { location in
            let x = location.x - geo[proxy.plotAreaFrame].minX
            select(proxy.value(atX: x, as: Double.self).map { Int($0.rounded()) })
          }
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
