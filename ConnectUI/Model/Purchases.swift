import Foundation
import StoreKit
import SwiftUI

enum ShopItem: String, CaseIterable, Identifiable {
  case pro = "org.gewill.ConnectUI.pro.lifetime"
  case small = "org.gewill.ConnectUI.tip.small"
  case medium = "org.gewill.ConnectUI.tip.medium"
  case large = "org.gewill.ConnectUI.tip.large"
  var id: String { rawValue }
  var type: Product.ProductType { self == .pro ? .nonConsumable : .consumable }
}

// Delivery precedes finish(). Retain revocations so replay cannot count a refund.
struct TipLedger: Codable, Equatable {
  private var paid = Set<UInt64>()
  private var revoked = Set<UInt64>()
  var count: Int { paid.count }

  static func read(_ url: URL) throws -> Self {
    do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
    catch CocoaError.fileReadNoSuchFile { return Self() }
  }

  mutating func apply(_ id: UInt64, refunded: Bool, at url: URL) throws {
    var next = self
    if refunded {
      next.revoked.insert(id)
      next.paid.remove(id)
    } else if !next.revoked.contains(id) {
      next.paid.insert(id)
    }
    guard self != next else { return }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(next).write(to: url, options: .atomic)
    self = next
  }
}

@MainActor final class Purchases: ObservableObject {
  static let shared = Purchases()
  @Published private(set) var pro = false
  @Published private(set) var tips: Int?
  @Published private(set) var products: [ShopItem: Product] = [:]
  @Published private(set) var busy = false
  @Published private(set) var loading = false
  @Published private(set) var message: LocalizedStringKey?
  private let file: URL
  private var listener: Task<Void, Never>?
  private var revision = 0
  private var pending: ShopItem?

  init(file: URL = URL.applicationSupportDirectory.appending(path: "Purchases/tips.json")) {
    self.file = file
    tips = try? TipLedger.read(file).count
  }

  deinit { listener?.cancel() }

  func start() async {
    if listener == nil {
      listener = Task { [weak self] in
        for await result in StoreKit.Transaction.updates {
          guard let self, !Task.isCancelled else { return }
          _ = await self.deliver(result)
        }
      }
    }
    await refresh()
    for await result in StoreKit.Transaction.unfinished {
      _ = await deliver(result)
    }
  }

  func refresh() async {
    revision += 1
    let current = revision
    var active = false
    for await case .verified(let transaction) in StoreKit.Transaction.currentEntitlements
      where transaction.productID == ShopItem.pro.id && transaction.productType == .nonConsumable {
      if transaction.revocationDate == nil { active = true }
    }
    if current == revision { pro = active }
  }

  func load() async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    do {
      let items = try await Product.products(for: ShopItem.allCases.map(\.id))
      for product in items {
        if let item = ShopItem(rawValue: product.id), product.type == item.type { products[item] = product }
      }
    } catch { products = [:] }
  }

  private func deliver(_ result: VerificationResult<StoreKit.Transaction>) async -> Bool {
    guard case .verified(let transaction) = result,
          let item = ShopItem(rawValue: transaction.productID), transaction.productType == item.type else {
      message = "Purchase could not be verified."
      return false
    }
    let refunded = transaction.revocationDate != nil
    if item == .pro {
      revision += 1
      pro = !refunded
    } else {
      do {
        var ledger = try TipLedger.read(file)
        try ledger.apply(transaction.id, refunded: refunded, at: file)
        tips = ledger.count
      } catch {
        message = "Tip not saved. Reopen the app to retry without paying again."
        return false
      }
    }
    if pending == item {
      pending = nil
      message = item == .pro || refunded ? nil : "Thank you for your support!"
    }
    await transaction.finish()
    return !refunded
  }

  func buy(_ item: ShopItem) async {
    guard !busy, let product = products[item], item != .pro || !pro else { return }
    busy = true
    message = nil
    defer { busy = false }
    do {
      switch try await product.purchase() {
      case .success(let result):
        if await deliver(result), item != .pro { message = "Thank you for your support!" }
      case .pending:
        pending = item
        message = "Awaiting approval"
      case .userCancelled: break
      @unknown default: message = "Purchase failed. Try again."
      }
    } catch { message = "Purchase failed. Try again." }
  }

  func restore() async {
    guard !busy else { return }
    busy = true
    message = nil
    defer { busy = false }
    do {
      try await AppStore.sync()
      await refresh()
      if !pro { message = "No Pro purchase found." }
    } catch { message = "Restore failed. Try again." }
  }

  func clearMessage() { if !busy { message = nil } }
}

enum AccountAccess {
  struct ProRequired: Error {}
  static func validate(pro: Bool, selected: String?, previousCount: Int,
                       nextSelection: String?, nextIDs: [String]) throws {
    guard !pro else { return }
    guard let selected else {
      if nextIDs.count > 1 { throw ProRequired() }
      return
    }
    let addsAccount = nextIDs.count > previousCount
    let switches = nextSelection != selected && nextIDs.contains(selected)
    if addsAccount || switches { throw ProRequired() }
  }

  static func canEdit(original: String?, selected: String?, pro: Bool) -> Bool {
    pro || original == selected
  }
}
