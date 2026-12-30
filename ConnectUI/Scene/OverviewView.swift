import SwiftUI

struct OverviewView: View {
  let catalog: AppsListViewModel
  @ObservedObject var sales: ReportViewModel
  let inbox: ReviewInbox
  @Binding var page: WorkspacePage
  @Binding var units: Bool
  @Environment(\.dynamicTypeSize) private var type

  var body: some View {
    GeometryReader { geo in
      let wide = geo.size.width >= 640 && type < .xxLarge
      let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(spacing: 14))
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          if wide {
            HStack {
              Text("Overview").font(.largeTitle.bold())
              Spacer()
              period.fixedSize()
            }
          } else {
            period
          }
          layout {
            Button { units = false; page = .sales } label: { SalesTrend(model: sales) }
              .buttonStyle(.plain)
            metrics(wide: wide).frame(width: wide ? geo.size.width * 0.34 : nil)
          }
          if !sales.coverage.affected.isEmpty && !sales.isLoadingPage {
            Button { page = .sales } label: {
              Label("Check report coverage", systemImage: "exclamationmark.triangle")
            }
          }
          layout {
            OverviewApps(catalog: catalog, page: $page)
            OverviewReviews(catalog: catalog, inbox: inbox, page: $page).frame(width: wide ? geo.size.width * 0.34 : nil)
          }
        }.padding(16).frame(maxWidth: 1240).frame(maxWidth: .infinity)
      }
      .background(OverviewPrefetch(catalog: catalog, inbox: inbox, sales: sales))
      .refreshable {
        sales.loadApps()
        await catalog.loadApps(using: provider.map(AppCatalog.live), force: true)
        await inbox.load(catalog.inboxApps, force: true)
        await sales.task?.value
      }
    }
  }

  private var period: some View {
    Picker("Range", selection: $sales.reportRange) {
      ForEach(ReportRange.allCases) { range in Text(range.rawValue.localizedStringKey).tag(range) }
    }.labelsHidden().pickerStyle(.segmented)
      .onChange(of: sales.reportRange) { _ in sales.loadApps() }
  }

  private func metrics(wide: Bool) -> some View {
    let layout = wide || type >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
    return layout {
      Button { units = true; page = .sales } label: {
        VStack(alignment: .leading, spacing: 8) {
          Label("Units", systemImage: "shippingbox.fill").foregroundStyle(.teal)
          HStack {
            Text(verbatim: sales.totalSaleModel?.units.formatted() ?? "—").font(.title.bold())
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
    }.buttonStyle(.plain)
  }
}

private struct OverviewPrefetch: View {
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject var inbox: ReviewInbox
  @ObservedObject var sales: ReportViewModel
  @Environment(\.scenePhase) private var phase

  private var readyToPrefetch: Bool {
    phase == .active && sales.prefetchAllowed && catalog.lastUpdated != nil && !catalog.isLoading &&
      catalog.loadError == nil && !inbox.loading && inbox.failure == nil &&
      !sales.isLoadingPage && !sales.coverage.days.isEmpty && sales.coverage.affected.isEmpty
  }

  var body: some View {
    Color.clear
      .task(id: readyToPrefetch, priority: .utility) {
        guard readyToPrefetch else { return }
        do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
        await sales.prefetch()
      }
      .onChange(of: phase) { if $0 != .active { sales.stopPrefetch() } }
  }
}

private struct RatingCard: View {
  @ObservedObject var catalog: AppsListViewModel
  @ObservedObject var inbox: ReviewInbox
  let wide: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("Review average", systemImage: "star.fill").foregroundStyle(.orange)
      let count = inbox.items.count
      let sum = inbox.items.reduce(0) { $0 + $1.review.rating }
      Text(verbatim: count == 0 ? "—" : (Double(sum) / Double(count)).formatted(.number.precision(.fractionLength(1))))
        .font(.title.bold())
      if count == 0 && (catalog.waitingForSummary || inbox.loading) {
        ProgressView().controlSize(.small)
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
        if catalog.isLoading && !catalog.appModels.isEmpty { ProgressView().controlSize(.small) }
        Spacer()
        Button("View all") { page = .apps }.buttonStyle(.plain).foregroundStyle(.indigo)
      }
      if let error = catalog.loadError {
        RetryNotice(message: error) {
          Task { await catalog.loadApps(using: provider.map(AppCatalog.live)) }
        }
      }
      if catalog.appModels.isEmpty {
        if catalog.isLoading { ProgressView() }
        else { Text("No Apps Found").foregroundStyle(.secondary) }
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
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }.proCard()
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
        Text("Latest reviews").font(.headline)
        Spacer()
        Button("View all") { page = .reviews }.buttonStyle(.plain).foregroundStyle(.indigo)
      }
      ReviewUpdateTime(inbox: inbox)
      if inbox.showingCachedReviews { Text("Cached reviews").font(.caption).foregroundStyle(.secondary) }
      if inbox.loading || catalog.waitingForSummary { ProgressView() }
      if let error = inbox.failure { Text(error).font(.caption) }
      else if !catalog.waitingForSummary && !inbox.loading && inbox.items.isEmpty { Text("No customer reviews yet.").foregroundStyle(.secondary) }
      ForEach(inbox.items.prefix(3)) { item in
        Divider()
        Button { path.path.append(PathManager.Target.reviews(item.appID)) } label: {
          InboxRow(item: item, image: catalog.appIcons[item.appID])
        }.buttonStyle(.plain)
      }
    }.proCard()
  }
}
