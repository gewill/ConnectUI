//
//  ReportView.swift
//  ConnectUI
//
//  Created by will on Constant.padding23/2/19.
//

import RealmSwift
import SwiftUI

struct ReportView: View {
  @EnvironmentObject var pathManager: PathManager
  @EnvironmentObject var store: Store
  @StateObject private var viewModel: ReportViewModel

  init(realm: Realm) {
    _viewModel = StateObject(wrappedValue: ReportViewModel(realm: realm))
  }

  @AppStorage("ReportViewColumnsName") var columnsName: ColumnsName = .adaptive

  var body: some View {
    ZStack {
      Color.clear.ignoresSafeArea()
        .background(Material.ultraThickMaterial)
        .background(Image.background4)
      ScrollView(.vertical, showsIndicators: true) {
        menuView
          .padding(Constant.padding)

        Divider().padding(.horizontal)
        loadingView

        if !viewModel.coverage.affected.isEmpty {
          ReportStatusView(coverage: viewModel.coverage, loading: viewModel.isLoadingPage) {
            viewModel.loadApps(retryAffected: true)
          }
          .padding(.horizontal, Constant.padding)
        }
        reportList
          .padding(Constant.padding)
      }
    }
    .refreshable {
      viewModel.loadApps()
      await viewModel.task?.value
    }
    .onAppear { viewModel.loadApps() }
    .onDisappear { viewModel.cancelTask() }
    .onChange(of: store.connectKeyModel.id) { _ in viewModel.loadApps() }
    .onChange(of: store.connectKeyModel.isValid) { _ in viewModel.loadApps() }
  }

  var menuView: some View {
    LazyVGrid(columns: ColumnsName.adaptive.columms, spacing: Constant.padding) {
      Picker("Range", selection: $viewModel.reportRange) {
        ForEach(ReportRange.allCases) { name in
          Text(name.rawValue.localizedStringKey)
        }
      }
      .pickerStyle(.segmented)
      .onChange(of: viewModel.reportRange) { _ in
        viewModel.loadApps()
      }

      HStack(alignment: .center, spacing: 0.0) {
        DatePicker("Select date", selection: $viewModel.selectedDate, displayedComponents: .date)
          .onChange(of: viewModel.selectedDate) { _ in
            viewModel.loadApps()
          }

        Button {
          if viewModel.reportRange == .thisMonth {
            viewModel.selectedDate = viewModel.selectedDate.previousMonth
          } else {
            viewModel.selectedDate = viewModel.selectedDate.yesterday
          }
        } label: {
          Image.chevronLeft
            .font(.headline)
        }
        .frame(width: 44, height: 44)
        Button {
          if viewModel.reportRange == .thisMonth {
            viewModel.selectedDate = viewModel.selectedDate.nextMonth
          } else {
            viewModel.selectedDate = viewModel.selectedDate.tomorrow
          }
        } label: {
          Image.chevronRight
            .font(.headline)
        }
        .frame(width: 44, height: 44)
      }
      #if os(macOS)
        Button {
          viewModel.loadApps()
        } label: {
          Label("Refresh", systemImage: "arrow.clockwise")
        }
        .disabled(viewModel.isLoadingPage)
      #endif
      if store.connectKeyModel.isValid == false {
        Button {
          pathManager.path.append(PathManager.Target.connectKeyView)
        } label: {
          HStack {
            Image(systemName: "questionmark.key.filled")
            Text("Missing `Connect API Key` or invalid")
          }
        }
        .tint(.pink)
        .buttonStyle(.borderedProminent)
      }
    }
  }

  var loadingView: some View {
    VStack {
      if viewModel.isLoadingPage {
        HStack(spacing: 8.0) {
          ProgressView().progressViewStyle(.circular)
          Text("Loading sales reports")
          Button {
            viewModel.cancelTask()
          } label: {
            Label("Stop", systemImage: "stop.circle")
          }
          .disabled(!viewModel.isLoadingPage)
        }
        .padding(8)
        .background(.ultraThinMaterial)
        .cornerRadius(Constant.cornerRadius)
        .shadow(radius: 3)
        .padding(8)
      }
    }
  }

  var reportList: some View {
    LazyVGrid(columns: ColumnsName.adaptive.columms, spacing: Constant.padding) {
      totalView

      ForEach(viewModel.dailySaleModels) { model in
        VStack(alignment: .leading, spacing: Constant.padding) {
          HStack {
            if model.productType == .iap {
              Text("IAP")
            } else {
              Text("App")
            }
            Divider()
            Text(model.title)
              .font(.title3)
          }
          Text(model.showDateRange)

          Divider()
          HStack {
            VStack {
              Text(model.revenue.currencyString())
                .bold()
              Text("Revenue")
            }
            Spacer()
            VStack {
              Text(model.units.description)
                .bold()
              Text("Units")
            }

            Spacer()
            VStack {
              Text(model.productType != .iap ? model.update.description : .noValueSymbol)
                .bold()
              Text("Updates")
            }
          }
        }
        .padding()
        .background(Material.regular)
        .background(
          LinearGradient(
            colors: Color.Gradient.kashmir,
            startPoint: .top,
            endPoint: .bottom
          )
        )
        .cornerRadius(Constant.cornerRadius)
        .shadow(radius: 3)
      }
    }
  }

  var totalView: some View {
    VStack {
      if let model = viewModel.totalSaleModel {
        VStack(alignment: .leading, spacing: Constant.padding) {
          Text(viewModel.coverage.partial ? "Partial total" : "Total")
            .font(.title3)
          Text(model.showDateRange)
          Divider()
          HStack {
            VStack {
              Text(model.revenue.currencyString())
                .bold()
              Text("Revenue")
            }
            Spacer()
            VStack {
              Text(model.units.description)
                .bold()
              Text("Units")
            }

            Spacer()
            VStack {
              Text(model.update.description)
                .bold()
              Text("Updates")
            }
          }
        }
        .padding()
        .background(Material.regular)
        .background(
          LinearGradient(
            colors: Color.Gradient.noonToDusk,
            startPoint: .top,
            endPoint: .bottom
          )
        )
        .cornerRadius(Constant.cornerRadius)
        .shadow(radius: 3)
      }
    }
  }
}

#if DEBUG
#Preview {
  if let realm = RealmProvider.preview {
    ReportView(realm: realm)
      .environmentObject(Store.shared)
      .environmentObject(PathManager())
  }
}
#endif

struct ReportStatusView: View {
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
        Text("Refresh failed. Showing cached data from \(timestamp.formatted(date: .abbreviated, time: .shortened)).")
      }
      DisclosureGroup("Report details") {
        ForEach(coverage.affected, id: \.self) { day in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: day).monospacedDigit()
            if let date = coverage.available[day] {
              Text("Cached \(date.formatted(date: .abbreviated, time: .shortened))")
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
    case .credentials: return "Check your API key and sales permissions."
    case .unavailable: return "Report unavailable."
    case .invalidReport: return "Empty or invalid report."
    case .storage: return "Could not save the report."
    case .request(let code): return "App Store Connect returned HTTP \(String(code))."
    case .other: return "Could not load the report."
    }
  }
}
