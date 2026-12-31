//
//  ReportView.swift
//  ConnectUI
//
//  Created by will on Constant.padding23/2/19.
//

import SwiftUI

struct ReportView: View {
  @Environment(\.workspaceShowsPageTitle) private var showsPageTitle
  @EnvironmentObject var pathManager: PathManager
  @EnvironmentObject var store: Store
  @Environment(\.dynamicTypeSize) private var type
  @Environment(\.locale) private var locale
  @ObservedObject var viewModel: ReportViewModel
  // Rows observe the catalog themselves, so icons never rebuild the page.
  let catalog: AppsListViewModel
  @Binding var units: Bool
  @State private var filter: SalesFilter?
  @Binding var expanded: Bool
  let onChartDismiss: () -> Void

  var body: some View {
    GeometryReader { proxy in
      page(wide: proxy.size.width >= 700 && type < .xxLarge)
    }
    #if os(iOS)
    .fullScreenCover(isPresented: $expanded, onDismiss: onChartDismiss) {
      SalesDetail(model: viewModel, units: $units, filter: filter, catalog: catalog)
    }
    #else
    .sheet(isPresented: $expanded, onDismiss: onChartDismiss) {
      SalesDetail(model: viewModel, units: $units, filter: filter, catalog: catalog)
        .workspaceScale()
        // Sheets on the Mac fall back to the system locale.
        .environment(\.locale, locale)
        .frame(minWidth: 640, idealWidth: 900, minHeight: 480, idealHeight: 640)
    }
    #endif
  }

  private func page(wide: Bool) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        menuView
        SalesTrend(model: viewModel, units: units, filter: filter,
                   refresh: { viewModel.loadApps() }, stop: { viewModel.cancelTask() },
                   expand: { expanded = true }, clear: { filter = nil })
        if !viewModel.coverage.affected.isEmpty {
          ReportStatusView(coverage: viewModel.coverage, loading: viewModel.isLoadingPage) {
            viewModel.loadApps(retryAffected: true)
          }
        }
        SalesList(model: viewModel, catalog: catalog, units: $units, filter: $filter, wide: wide)
      }.padding(16).frame(maxWidth: 960).frame(maxWidth: .infinity)
    }
    .refreshable {
      viewModel.loadApps()
      await viewModel.task?.value
    }
  }

  var menuView: some View {
    VStack(spacing: 12) {
      if !showsPageTitle {
        Text("Sales reports").font(.title.bold()).frame(maxWidth: .infinity, alignment: .leading)
      }
      ReportPeriod(selection: viewModel.rangeSelection)

      if viewModel.coverage.days.count >= 28 {
        Toggle("Daily detail", isOn: $viewModel.dailyDetail)
          .onChange(of: viewModel.dailyDetail) { _ in viewModel.loadApps() }
      }

      HStack(spacing: 4) {
        dateStep(forward: false)
        Spacer(minLength: 0)
        DatePicker("Select date", selection: $viewModel.selectedDate, displayedComponents: .date)
          .labelsHidden()
          .datePickerStyle(.compact)
          .onChange(of: viewModel.selectedDate) { _ in viewModel.loadApps() }
        Spacer(minLength: 0)
        dateStep(forward: true)
      }
      if !store.connectKeyModel.isValid || store.connectKeyModel.vendorNumber.isEmpty {
        Button {
          pathManager.path.append(PathManager.Target.connectKeyView)
        } label: {
          HStack {
            Image(systemName: "questionmark.key.filled")
            Text(store.connectKeyModel.isValid ? "Vendor number (required for sales)" : "Missing `Connect API Key` or invalid")
          }
        }
        .buttonStyle(.borderedProminent)
      }
    }
  }

  private func dateStep(forward: Bool) -> some View {
    let monthly = viewModel.reportRange == .thisMonth
    let date = viewModel.selectedDate
    let target = monthly ? (forward ? date.nextMonth : date.previousMonth)
                         : (forward ? date.tomorrow : date.yesterday)
    return Button { viewModel.selectedDate = target } label: {
      Image(systemName: forward ? "chevron.forward" : "chevron.backward")
        .font(.headline).foregroundStyle(.tint)
        .frame(width: 44, height: 44)
        .background(.quaternary, in: Circle())
        .contentShape(Rectangle())
    }
    .buttonStyle(WorkspacePress(.control))
    .accessibilityLabel(Text(target, style: .date))
  }
}

struct ReportStatusView: View {
  @Environment(\.locale) private var locale
  let coverage: ReportCoverage
  let loading: Bool
  let retry: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Reports available for \(coverage.available.count) of \(coverage.days.count) days")
        .font(.headline)
      if coverage.partial {
        Text("Missing days are excluded from totals.")
      }
      if !coverage.failures.isEmpty, let timestamp = coverage.affected.compactMap({ coverage.available[$0] }).min() {
        Text("Refresh failed. Showing cached data from \(timestamp.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale))).")
      }
      DisclosureGroup("Report details") {
        ForEach(coverage.affected, id: \.self) { day in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: day).monospacedDigit()
            if let date = coverage.available[day] {
              Text("Cached \(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(locale)))")
            } else {
              Text("Missing report")
            }
            if let reason = coverage.failures[day] {
              Text(reason.message).foregroundStyle(.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 4)
        }
      }
      if !loading {
        Button("Retry affected days", action: retry)
          .buttonStyle(.bordered)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding()
    .noticeSurface()
  }
}

private extension ReportFailure {
  var message: LocalizedStringKey {
    switch self {
    case .offline: return "Offline"
    case .network: return "Network request failed."
    case .credentials: return "Authentication failed"
    case .forbidden: return "Access denied"
    case .unavailable: return "Report unavailable."
    case .invalidReport: return "Empty or invalid report."
    case .storage: return "Could not save the report."
    case .request(let code): return "App Store Connect returned HTTP \(String(code))."
    case .other: return "Could not load the report."
    }
  }
}

struct ReportPeriod: View {
  @Binding var selection: ReportRange
  var body: some View {
    WorkspacePicker("Range", selection: $selection) {
      ForEach(ReportRange.allCases) { range in
        Text(range.rawValue.localizedStringKey).tag(range)
      }
    }
  }
}
