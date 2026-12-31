//
//  SaleModel.swift
//  ConnectUI
//
//  Created by will on 2023/2/19.
//

import Foundation
import RealmSwift

/// 总计后的报告
struct SaleReportModel: Identifiable, Codable, Equatable {
  enum ProductType: String, Codable {
    case saleApp, iap, total
  }

  let id: String
  let title: String
  let productType: ProductType
  let showDateRange: String
  var update: Int
  var units: Int
  /// 根据价格和汇率转换为美元
  var revenue: Double
  /// 退款件数，来自负销量的行。净销量已扣除
  var refunds: Int?
}

/// 销售总报告 https://help.apple.com/app-store-connect/#/dev15f9508ca
/// 总计的手动计算，类型为total
class SaleModel: BaseModel {
  enum ProductType: String {
    case saleApp, saleBundle, update, redwonload, iap, unknown
  }

  @Persisted var id: String { didSet { invalidateSummary() } }
  @Persisted var sku: String { didSet { invalidateSummary() } }
  @Persisted var title: String { didSet { invalidateSummary() } }
  /// 产品销量。负值表示退款；“CMB-C”表示先前购买 App 的 CMB 抵扣；“0”表示部分退款。
  @Persisted var units: Int { didSet { invalidateSummary() } }
  /// 收入
  @Persisted var developerProceeds: Double { didSet { invalidateSummary() } }
  /// 收入的货币种类
  @Persisted var currencyOfProceeds: String { didSet { invalidateSummary() } }
  @Persisted var beginDate: String
  @Persisted var endDate: String
  @Persisted var productTypeIdentifier: String { didSet { invalidateSummary() } }
  // Empty on rows imported before schema 5, until the report is downloaded again.
  @Persisted var countryCode: String { didSet { invalidateSummary() } }
  @Persisted var device: String { didSet { invalidateSummary() } }
  /// 内购所属 App 的 SKU
  @Persisted var parentSKU: String { didSet { invalidateSummary() } }

  var productType: ProductType {
    switch productTypeIdentifier {
    case "1", "1E", "1EP", "1EU", "1F", "1T", "F1":
      return .saleApp
    case "1-B", "F1-B":
      return .saleBundle
    case "F7", "7T", "7F", "7":
      return .update
    case "3F", "3", "F3":
      return .redwonload
    case "FI1", "IA1", "IA1-M", "IA3", "IA9", "IA9-M", "IAY", "IAY-M":
      return .iap
    default: return .unknown
    }
  }

  // MARK: - Add by me
  @Persisted(indexed: true) var connectKeyId: String
  @Persisted(indexed: true) var day: String

  // One row per report carries the derived snapshot. Replacing or clearing
  // its raw rows atomically removes the snapshot as well.
  @Persisted var reportSummary: Data?

  // Imports replace entire periods. Also cover in-place edits to a managed
  // row, including an edit to a row that does not carry the snapshot.
  private func invalidateSummary() {
    guard let realm else { return }
    let key = day, account = connectKeyId
    let rows = realm.objects(SaleModel.self).where { $0.day == key && $0.connectKeyId == account }
    rows.filter("reportSummary != nil").first?.reportSummary = nil
  }
}

extension Double {
  func currencyString(code: String = "USD", simplifyZero: Bool = true) -> String {
    return formatted(.currency(code: code)
      .rounded()
      .precision(.fractionLength(0 ... 1))
      .decimalSeparator(strategy: .automatic)
      .presentation(.standard)
    )
  }
}
