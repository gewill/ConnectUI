import SwiftUI

struct OverviewView: View {
  @Environment(\.workspaceShowsPageTitle) private var showsPageTitle
  @Environment(\.locale) private var locale
  let catalog: AppsListViewModel
  @ObservedObject var sales: ReportViewModel
  let inbox: ReviewInbox
  @Binding var page: WorkspacePage
  @Binding var units: Bool
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { geo in
      let wide = geo.size.width >= 640 && type < .xxLarge
      let secondaryWidth = min(400, max(250, geo.size.width * 0.34))
      let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 14))
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          #if os(iOS)
          NetworkHelp(catalog: catalog)
          #endif
          if !showsPageTitle && wide {
            HStack {
              Text("Overview").font(.largeTitle.bold())
              Spacer()
              period.fixedSize()
            }
          } else {
            if !showsPageTitle { Text("Overview").font(.title.bold()) }
            period
          }
          layout {
            Button { units = false; page = .sales } label: { SalesTrend(model: sales, linked: true) }
              .buttonStyle(WorkspacePress())
            metrics(wide: wide).frame(width: wide ? secondaryWidth : nil)
          }
          if !sales.coverage.affected.isEmpty && !sales.isLoadingPage {
            Button { page = .sales } label: {
              HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text("Check report coverage").font(.callout).multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
              }
              .padding(.horizontal, 14).padding(.vertical, 6)
              .frame(minHeight: 44)
              .noticeSurface()
              .contentShape(Rectangle())
            }.buttonStyle(WorkspacePress())
          }
          layout {
            OverviewApps(catalog: catalog, page: $page)
            OverviewReviews(catalog: catalog, inbox: inbox, page: $page).frame(width: wide ? secondaryWidth : nil)
          }
        }.padding(16).frame(maxWidth: 1240).frame(maxWidth: .infinity)
      }
      .refreshable {
        sales.loadApps()
        await catalog.loadApps(using: provider.map(AppCatalog.live), force: true)
        await inbox.load(catalog.inboxApps, force: true)
        await sales.task?.value
      }
    }
  }

  private var period: some View {
    ReportPeriod(selection: sales.rangeSelection)
  }

  private func metrics(wide: Bool) -> some View {
    let layout = wide || type >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
    return layout {
      Button { units = true; page = .sales } label: {
        VStack(alignment: .leading, spacing: 8) {
          Label { Text("Units") } icon: { Image(systemName: "shippingbox.fill").foregroundStyle(.teal) }
          HStack {
            let total = sales.totalSaleModel?.units.formatted(.number.locale(locale)) ?? "—"
            Text(verbatim: total).font(.title.bold()).monospacedDigit()
              .contentTransition(.numericText())
              .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: total)
            if wide && !sales.grouped && !sales.coverage.partial && sales.trend.count > 1 {
              Spacer()
              UnitsSparkline(points: sales.trend)
            }
          }
          Text(sales.coverage.partial ? "Partial total" : "Apps and IAP").font(.caption).foregroundStyle(.secondary)
        }.frame(maxHeight: wide ? .infinity : nil, alignment: .leading).proCard()
      }
      Button { page = .reviews } label: {
        RatingCard(catalog: catalog, inbox: inbox, wide: wide)
      }
    }.buttonStyle(WorkspacePress())
  }
}

private struct RatingCard: View {
  @Environment(\.locale) private var locale
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject var inbox: ReviewInbox
  let wide: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label { Text("Review average") } icon: { Image(systemName: "star.fill").foregroundStyle(.orange) }
      let count = inbox.items.count
      let sum = inbox.items.reduce(0) { $0 + $1.review.rating }
      let average = count == 0 ? "—" : (Double(sum) / Double(count)).formatted(.number.precision(.fractionLength(1)).locale(locale))
      Text(verbatim: average)
        .font(.title.bold()).monospacedDigit()
        .contentTransition(.numericText())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: average)
      if count == 0 && (catalog.waitingForSummary || inbox.loading) {
        ProgressView().controlSize(.small).frame(height: 16)
      } else {
        Text("Latest sample · \(count)").font(.caption).foregroundStyle(.secondary)
      }
    }.frame(maxHeight: wide ? .infinity : nil, alignment: .leading).proCard()
  }
}

private struct OverviewApps: View {
  @ObservedObject var catalog: AppsListViewModel
  @Binding var page: WorkspacePage
  @EnvironmentObject private var path: PathManager

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Apps").font(.title2.bold())
        if catalog.isLoading { ProgressView().controlSize(.small) }
        Spacer()
        Button { page = .apps } label: { Text("View all").frame(minHeight: 44) }.buttonStyle(WorkspacePress()).foregroundStyle(.tint)
      }
      if catalog.needsAccount {
        AccountPrompt()
      } else if let error = catalog.loadError, !catalog.showsNetworkHelp {
        RetryNotice(message: error) {
          Task { await catalog.loadApps(using: provider.map(AppCatalog.live)) }
        }
      }
      if catalog.appModels.isEmpty {
        if catalog.isLoading { SkeletonRows(count: 3) }
        else if catalog.loadError == nil { Text("No Apps Found").foregroundStyle(.secondary) }
      }
      ForEach(Array(catalog.appModels.prefix(5)), id: \.appId) { app in
        Divider()
        Button { path.path.append(PathManager.Target.app(app.appId)) } label: {
          HStack {
            AppArtwork(name: app.name, image: catalog.appIcons[app.appId], size: 40)
            VStack(alignment: .leading, spacing: 6) {
              Text(verbatim: app.name).font(.headline)
              ForEach(PlatformType.allCases, id: \.self) { platform in
                if let info = catalog.versionDetails[app.appId]?[platform] {
                  PlatformStatus(platform: platform, info: info)
                }
              }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.secondary)
          }.contentShape(Rectangle())
        }.buttonStyle(WorkspacePress())
      }
    }.proCard()
  }
}

// Hold the place of rows that have not loaded yet.
private struct SkeletonRows: View {
  let count: Int

  var body: some View {
    ForEach(0..<count, id: \.self) { _ in
      Divider()
      HStack {
        RoundedRectangle(cornerRadius: 40 * 0.22).fill(.primary.opacity(0.08)).frame(width: 40, height: 40)
        VStack(alignment: .leading, spacing: 6) {
          Text(verbatim: "Application").font(.headline)
          Text(verbatim: "Platform and version").font(.subheadline)
        }.redacted(reason: .placeholder)
        Spacer(minLength: 0)
      }
      .accessibilityHidden(true)
    }
  }
}

private struct OverviewReviews: View {
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject var inbox: ReviewInbox
  @Binding var page: WorkspacePage
  @EnvironmentObject private var path: PathManager

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Latest reviews").font(.title2.bold())
        if inbox.loading || catalog.waitingForSummary { ProgressView().controlSize(.small) }
        Spacer()
        Button { page = .reviews } label: { Text("View all").frame(minHeight: 44) }.buttonStyle(WorkspacePress()).foregroundStyle(.tint)
      }
      ReviewUpdateTime(inbox: inbox)
      if inbox.showingCachedReviews { Text("Cached reviews").font(.caption).foregroundStyle(.secondary) }
      if let error = inbox.failure {
        RetryNotice(message: error) { Task { await inbox.load(catalog.inboxApps) } }
      } else if !catalog.waitingForSummary && !inbox.loading && inbox.items.isEmpty { Text("No customer reviews yet.").foregroundStyle(.secondary) }
      ForEach(inbox.items.prefix(3)) { item in
        Divider()
        Button { path.path.append(PathManager.Target.reviews(item.appID)) } label: {
          InboxRow(item: item, image: catalog.appIcons[item.appID])
        }.buttonStyle(WorkspacePress())
      }
    }.proCard()
  }
}
