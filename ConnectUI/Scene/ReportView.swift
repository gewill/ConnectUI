//
//  ReportView.swift
//  ConnectUI
//
//  Created by will on Constant.padding23/2/19.
//

import SwiftUI

struct ReportView: View {
  @Environment(\.workspaceShowsPageTitle) private var showsPageTitle
  @Environment(\.locale) private var locale
  @EnvironmentObject var pathManager: PathManager
  @EnvironmentObject var store: Store
  @ObservedObject var viewModel: ReportViewModel
  @Binding var units: Bool

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        menuView
        SalesTrend(model: viewModel, units: units)
        if viewModel.isLoadingPage { loadingView }
        if !viewModel.coverage.affected.isEmpty {
          ReportStatusView(coverage: viewModel.coverage, loading: viewModel.isLoadingPage) {
            viewModel.loadApps(retryAffected: true)
          }
        }
        reportList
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
      #if os(macOS)
        Button {
          viewModel.loadApps()
        } label: {
          Label("Refresh", systemImage: "arrow.clockwise")
        }
        .disabled(viewModel.isLoadingPage)
      #endif
      if !store.connectKeyModel.isValid || store.connectKeyModel.vendorNumber.isEmpty {
        Button {
          pathManager.path.append(PathManager.Target.connectKeyView)
        } label: {
          HStack {
            Image(systemName: "questionmark.key.filled")
            Text(store.connectKeyModel.isValid ? "Vendor number (required for sales)" : "Missing `Connect API Key` or invalid")
          }
        }
        .tint(.pink)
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
    .buttonStyle(WorkspacePress())
    .accessibilityLabel(Text(target, style: .date))
  }

  var loadingView: some View {
    HStack(spacing: 12) {
      ProgressView().controlSize(.small)
      Text("Loading sales reports").font(.callout)
      Spacer(minLength: 0)
      Button { viewModel.cancelTask() } label: {
        Label("Stop", systemImage: "stop.circle").frame(minHeight: 44)
      }.fixedSize()
    }
    .padding(.horizontal, 12)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
  }

  var reportList: some View {
    LazyVStack(alignment: .leading, spacing: 14) {
      Text(viewModel.coverage.partial ? "Partial total" : "Product ranking").font(.headline)
      Picker("Sort by", selection: $units) {
        Text("Revenue").tag(false)
        Text("Units").tag(true)
      }.pickerStyle(.segmented).labelsHidden()
      if let total = viewModel.totalSaleModel {
        summary(total)
      }
      let products = units ? viewModel.unitsRanking : viewModel.ranking
      ForEach(products) { row in
        let model = row.model
        VStack(alignment: .leading, spacing: 14) {
          Divider()
          HStack {
            Text(model.productType == .iap ? "IAP" : "App").font(.caption).foregroundStyle(.secondary)
            Text(verbatim: model.title).font(.headline)
          }
          summary(model)
          let value = units ? Double(model.units) : model.revenue
          if let first = products.first?.model {
            let maxValue = units ? Double(first.units) : first.revenue
            if value > 0 && maxValue > 0 {
              ProgressView(value: value / maxValue)
            }
          }
        }
      }
    }.proCard()
  }

  private func summary(_ model: SaleReportModel) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack { values(model) }.fixedSize(horizontal: true, vertical: false)
      VStack(alignment: .leading) { values(model) }
    }
  }

  @ViewBuilder private func values(_ model: SaleReportModel) -> some View {
    Text(model.revenue, format: .currency(code: "USD")).bold()
    Text("Units") + Text(" ") + Text(model.units.formatted(.number.locale(locale)))
    if model.productType != .iap {
      Text("Updates") + Text(" ") + Text(model.update.formatted(.number.locale(locale)))
    }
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
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Constant.cornerRadius))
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
