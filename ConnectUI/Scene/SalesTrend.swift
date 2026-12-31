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
  var filter: SalesFilter?
  var refresh: (() -> Void)?
  var stop: (() -> Void)?
  var expand: (() -> Void)?
  var clear: (() -> Void)?
  @State private var cursor: Int?

  private func display(_ row: SaleReportModel) -> String { row.display(units: units, locale: locale) }

  var body: some View {
    let slice = filter.map(model.slice)
    let trend = slice?.trend ?? model.trend
    let previous = slice?.previous ?? model.previous
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(units ? "Units" : "Estimated proceeds · USD").font(.headline)
        Spacer(minLength: 8)
        ZStack {
          if model.isLoadingPage { ProgressView().controlSize(.small).tint(.white) }
        }.frame(width: 20, height: 20)
        if let expand, model.totalSaleModel != nil, model.coverage.days.count > 1 {
          Button(action: expand) {
            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.body.weight(.semibold))
              .frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(WorkspacePress(.icon))
          .accessibilityLabel(Text("Full screen chart")).help(Text("Full screen chart"))
          .padding(.vertical, -12)
        }
        if let refresh { reloadButton(refresh) }
        if linked {
          Image(systemName: "chevron.forward").font(.caption.bold()).opacity(0.8).accessibilityHidden(true)
        }
      }
      if let filter, let clear {
        Button(action: clear) {
          HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal.decrease")
            Text(verbatim: filter.title).lineLimit(1)
            Image(systemName: "xmark").font(.caption.bold())
          }
          .font(.subheadline.weight(.semibold))
          .padding(.horizontal, 10).padding(.vertical, 5)
          .background(.white.opacity(0.18), in: Capsule())
          .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(WorkspacePress(.control))
        .accessibilityHint(Text("Reset filters")).help(Text("Reset filters"))
        .padding(.vertical, -8)
      }
      if let total = model.totalSaleModel.map({ slice?.total ?? $0 }) {
        Text(verbatim: display(total)).font(.largeTitle.bold()).monospacedDigit()
          .contentTransition(.numericText())
          .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: display(total))
        if model.coverage.partial {
          Text("Reports available for \(model.coverage.available.count) of \(model.coverage.days.count) days")
        } else if !model.coverage.failures.isEmpty {
          Text("Cached report")
        } else if !previous.isEmpty {
          let prior = previous.reduce(0.0) { $0 + $1.total.amount(units: units) }
          if prior > 0 {
            HStack(spacing: 8) {
              Text("vs. previous period")
              changeCapsule((total.amount(units: units) - prior) / prior)
            }
          }
        }
        if model.coverage.days.count > 1 {
          if model.grouped {
            Text("Daily average by report period").font(.caption)
          }
          SalesPlot(trend: trend, previous: previous, grouped: model.grouped,
                    count: model.coverage.days.count, complete: !model.coverage.partial && model.coverage.failures.isEmpty,
                    units: units, scrubs: !linked, cursor: cursor, select: { cursor = $0 })
            .equatable().frame(height: 100)
        }
        if let cursor, model.coverage.days.indices.contains(cursor) {
          let point = trend.first(where: { ($0.index..<($0.index + $0.span)).contains(cursor) })
          HStack {
            Text(verbatim: point?.total.showDateRange ?? model.coverage.days[cursor])
            if let point {
              Text(verbatim: display(point.total))
            } else if filter != nil {
              // The report may exist without the selected country or device.
              Text(verbatim: "—")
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
struct SalesPlot: View, Equatable {
  @Environment(\.locale) private var locale
  let trend, previous: [SalesPoint]
  let grouped: Bool
  let count: Int
  let complete, units: Bool
  let scrubs: Bool
  let cursor: Int?
  let select: (Int?) -> Void
  // Calendar days for the axis. Nil draws the compact chart without axes.
  var days: [String]?
  @State private var hovering = false
  // Room for one date label and the gap beside it, such as "12月29日".
  @ScaledMetric(relativeTo: .caption2) private var dateWidth: CGFloat = 54
  @ScaledMetric(relativeTo: .caption2) private var dateHeight: CGFloat = 20

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.grouped == rhs.grouped && lhs.count == rhs.count && lhs.complete == rhs.complete &&
      lhs.units == rhs.units && lhs.scrubs == rhs.scrubs && lhs.cursor == rhs.cursor && lhs.days == rhs.days && lhs.trend == rhs.trend && lhs.previous == rhs.previous
  }

  private func amount(_ row: SaleReportModel) -> Double { row.amount(units: units) }

  var comparison: Bool {
    !grouped && complete && !previous.isEmpty && previous.allSatisfy { $0.span == 1 }
  }

  var body: some View {
    if let days {
      GeometryReader { proxy in
        // The amount labels take about one date label from the plot.
        let ticks = SalesAxis.ticks(count: count, width: proxy.size.width - dateWidth, label: dateWidth)
        plot
          .chartXAxis {
            AxisMarks(values: ticks.map(Double.init)) { _ in
              AxisGridLine().foregroundStyle(.white.opacity(0.12))
            }
          }
          .chartYAxis {
            AxisMarks { value in
              AxisGridLine().foregroundStyle(.white.opacity(0.18))
              AxisValueLabel {
                if let number = value.as(Double.self) {
                  Text(verbatim: axis(number)).foregroundStyle(.white.opacity(0.8))
                }
              }
            }
          }
          // Axis labels ignore their anchor on macOS 27, which shifts them off
          // the day and drops the last one. Place the dates directly.
          .chartOverlay { chart in
            GeometryReader { geo in
              let frame = geo[chart.plotAreaFrame]
              ForEach(ticks.filter(days.indices.contains), id: \.self) { day in
                if let x = chart.position(forX: Double(day)) {
                  Text(verbatim: SalesDay.label(days[day], locale: locale))
                    .font(.caption2).foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1).fixedSize()
                    .position(x: frame.minX + x, y: frame.maxY + dateHeight * 0.65)
                }
              }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
          }
          .padding(.bottom, dateHeight)
      }
    } else if grouped {
      periodBars.accessibilityRepresentation { chart }
    } else {
      chart
    }
  }

  private func axis(_ number: Double) -> String {
    let text = abs(number).formatted(.number.notation(.compactName).locale(locale))
    return (number < 0 ? "−" : "") + (units ? "" : "$") + text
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

  private func scrub(_ x: CGFloat, index: (CGFloat) -> Int?) {
    if let day = index(x), day != cursor { select(day) }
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
      .onSidewaysDrag(enabled: scrubs) { scrub($0, index: index) }
      .onContinuousHover { scan($0, index: index) }
    }
  }

  private var chart: some View {
    plot.chartXAxis(.hidden).chartYAxis(.hidden)
  }

  private var plot: some View {
    Chart {
      if comparison {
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
    .chartYScale(domain: .automatic(includesZero: grouped || days != nil))
    .chartXScale(domain: -0.5...max(0.5, Double(count) - 0.5))
    .chartOverlay { proxy in
      GeometryReader { geo in
        let index: (CGFloat) -> Int? = { position in
          let x = position - geo[proxy.plotAreaFrame].minX
          guard count > 0, let day = proxy.value(atX: x, as: Double.self) else { return nil }
          return Int(min(Double(count - 1), max(0, day)).rounded())
        }
        Rectangle().fill(.clear).contentShape(Rectangle())
          .onTapGesture { location in tap(index(location.x)) }
          .onSidewaysDrag(enabled: scrubs) { scrub($0, index: index) }
          .onContinuousHover { scan($0, index: index) }
        if let days, let cursor, days.indices.contains(cursor) {
          let frame = geo[proxy.plotAreaFrame]
          let point = trend.first { ($0.index..<($0.index + $0.span)).contains(cursor) }
          let center = point.map { Double($0.index) + Double($0.span - 1) / 2 } ?? Double(cursor)
          let x = frame.minX + (proxy.position(forX: center) ?? 0)
          callout(point, day: days[cursor])
            .frame(width: 200)
            // Keep the label inside the plot at both ends of the range.
            .position(x: min(max(x, frame.minX + 100), max(frame.minX + 100, frame.maxX - 100)), y: frame.minY + 24)
            .allowsHitTesting(false)
        }
      }
    }
  }

  private func callout(_ point: SalesPoint?, day: String) -> some View {
    VStack(spacing: 1) {
      Text(verbatim: point.map(SalesDay.range(locale)) ?? SalesDay.label(day, locale: locale)).font(.caption)
      if let point {
        Text(verbatim: point.total.display(units: units, locale: locale)).font(.subheadline.bold())
      } else {
        Text(verbatim: "—").font(.subheadline.bold())
      }
    }
    .monospacedDigit()
    .padding(.horizontal, 10).padding(.vertical, 5)
    .foregroundStyle(.black)
    .background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: WorkspaceRadius.control))
  }
}

private extension View {
  // Follow only sideways drags so the page can still scroll vertically.
  @ViewBuilder func onSidewaysDrag(enabled: Bool, action: @escaping (CGFloat) -> Void) -> some View {
    #if os(iOS)
    if #available(iOS 18, *) {
      gesture(SidewaysPan(enabled: enabled, action: action))
    } else {
      sidewaysDrag(enabled: enabled, action: action)
    }
    #else
    sidewaysDrag(enabled: enabled, action: action)
    #endif
  }

  private func sidewaysDrag(enabled: Bool, action: @escaping (CGFloat) -> Void) -> some View {
    simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { value in
      guard abs(value.translation.width) > abs(value.translation.height) else { return }
      action(value.location.x)
    }, including: enabled ? .all : .subviews)
  }
}

#if os(iOS)
// From iOS 18 a SwiftUI drag keeps the enclosing scroll view from moving,
// even as a simultaneous gesture. Refuse vertical pans before they begin.
@available(iOS 18, *)
private struct SidewaysPan: UIGestureRecognizerRepresentable {
  let enabled: Bool
  let action: (CGFloat) -> Void

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
      guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
      let velocity = pan.velocity(in: pan.view)
      return abs(velocity.x) > abs(velocity.y)
    }
  }

  func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

  func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
    let pan = UIPanGestureRecognizer()
    pan.maximumNumberOfTouches = 1
    pan.delegate = context.coordinator
    pan.isEnabled = enabled
    return pan
  }

  func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
    recognizer.isEnabled = enabled
  }

  func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
    guard recognizer.state == .began || recognizer.state == .changed else { return }
    action(context.converter.localLocation.x)
  }
}
#endif

// Report days are calendar dates without a time zone. Format them in UTC.
enum SalesDay {
  static func label(_ day: String, locale: Locale) -> String {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, let zone = TimeZone(secondsFromGMT: 0) else { return day }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return day }
    return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: zone).month(.abbreviated).day())
  }

  static func range(_ locale: Locale) -> (SalesPoint) -> String {
    { point in
      point.total.showDateRange.components(separatedBy: " – ").map { label($0, locale: locale) }.joined(separator: " – ")
    }
  }
}

// Count back from the last day so the newest date always has a label. Skip a
// first label that would run well past the leading edge. A few points may
// extend into the page margin.
enum SalesAxis {
  static func ticks(count: Int, width: CGFloat, label: CGFloat) -> [Int] {
    guard count > 0 else { return [] }
    let day = width / CGFloat(count)
    guard day > 0, label > 0 else { return [count - 1] }
    let step = max(1, Int((label / day).rounded(.up)))
    let ticks = stride(from: count - 1, through: 0, by: -step).filter { (CGFloat($0) + 0.5) * day >= label * 0.36 }
    return ticks.isEmpty ? [count - 1] : ticks.reversed()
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
