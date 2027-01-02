import Foundation
import StoreKit
import SwiftUI

enum ShopItem: String, CaseIterable, Identifiable, Codable {
  case pro = "org.gewill.ConnectUI.pro.lifetime"
  case small = "org.gewill.ConnectUI.tip.small"
  case medium = "org.gewill.ConnectUI.tip.medium"
  case large = "org.gewill.ConnectUI.tip.large"
  var id: String { rawValue }
  var type: Product.ProductType { self == .pro ? .nonConsumable : .consumable }
}

// This is a display cache, never a source of entitlements or consumable fulfillment.
// Build 53 wrote only paid and revoked. Keep unmatched IDs until StoreKit can classify them.
struct TipLedger: Codable, Equatable {
  struct Entry {
    let id: UInt64
    let item: ShopItem
    let refunded: Bool

    init(_ id: UInt64, _ item: ShopItem, refunded: Bool = false) {
      self.id = id
      self.item = item
      self.refunded = refunded
    }

    init?(_ transaction: StoreKit.Transaction) {
      guard transaction.productType == .consumable,
            let item = ShopItem(rawValue: transaction.productID), item != .pro else { return nil }
      self.init(transaction.id, item, refunded: transaction.revocationDate != nil)
    }
  }

  private var paid = Set<UInt64>()
  private var revoked = Set<UInt64>()
  private var tiers: [UInt64: ShopItem]?
  var count: Int { paid.count }
  var unclassified: Int { paid.filter { tiers?[$0] == nil }.count }
  func count(for item: ShopItem) -> Int { paid.filter { tiers?[$0] == item }.count }

  static func read(_ url: URL) throws -> Self {
    do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
    catch CocoaError.fileReadNoSuchFile { return Self() }
  }

  mutating func apply(_ entries: [Entry], at url: URL) throws {
    var next = self
    for entry in entries where entry.item != .pro {
      if entry.refunded {
        next.revoked.insert(entry.id)
        next.paid.remove(entry.id)
        next.tiers?.removeValue(forKey: entry.id)
      } else if !next.revoked.contains(entry.id) {
        next.paid.insert(entry.id)
        if next.tiers == nil { next.tiers = [:] }
        next.tiers?[entry.id] = entry.item
      }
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
  @Published private(set) var ledger: TipLedger?
  var tips: Int? { ledger?.count }
  @Published private(set) var checkingTips = false
  var waitingForTips: Bool { checkingTips && tips == 0 }
  private var historyTask: Task<Bool, Never>?
  private var historyGeneration = 0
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
    ledger = try? TipLedger.read(file)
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
    _ = await refreshTips()
  }

  // Never finish transactions from history. Only the live/unfinished channel delivers.
  @discardableResult func refreshTips(force: Bool = false) async -> Bool {
    if !force, let historyTask { return await historyTask.value }
    checkingTips = true
    historyGeneration += 1
    let generation = historyGeneration
    let task = Task {
      var entries: [TipLedger.Entry] = []
      var verified = true
      for await result in StoreKit.Transaction.all {
        switch result {
        case .verified(let transaction):
          if let entry = TipLedger.Entry(transaction) { entries.append(entry) }
        case .unverified(let transaction, _):
          if TipLedger.Entry(transaction) != nil { verified = false }
        }
      }
      do {
        // Merge after suspension so purchases and refunds received mid-scan survive.
        try record(entries)
        return verified
      } catch { return false }
    }
    historyTask = task
    defer {
      if generation == historyGeneration {
        historyTask = nil
        checkingTips = false
      }
    }
    return await task.value
  }

  private func record(_ entries: [TipLedger.Entry]) throws {
    var next = try TipLedger.read(file)
    try next.apply(entries, at: file)
    if next != ledger { ledger = next }
  }

  func refresh() async {
    revision += 1
    let current = revision
    var active = false
    for await case .verified(let transaction) in StoreKit.Transaction.currentEntitlements
      where transaction.productID == ShopItem.pro.id && transaction.productType == .nonConsumable {
      if transaction.revocationDate == nil { active = true }
    }
    if current == revision && !Task.isCancelled { pro = active }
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
        guard let entry = TipLedger.Entry(transaction) else { return false }
        try record([entry])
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

  func restore(tipHistory: Bool = false) async {
    guard !busy else { return }
    busy = true
    message = nil
    defer { busy = false }
    do {
      try await AppStore.sync()
      await refresh()
      if tipHistory {
        // A scan started before sync may have an older snapshot.
        message = await refreshTips(force: true) ? "Tip history checked." : "Restore failed. Try again."
      } else {
        // macOS can finish sync before the entitlement snapshot catches up.
        // Never repeat sync (which can prompt) or grant access from history.
        for delay in [250, 750, 1000] {
          guard !pro else { break }
          try await Task.sleep(for: .milliseconds(delay))
          await refresh()
        }
        try Task.checkCancellation()
        message = pro ? "Pro restored." : "No Pro purchase found."
      }
    } catch is CancellationError {
      return
    } catch {
      message = Self.restoreFailure(error)
    }
  }

  static func restoreFailure(_ error: Error) -> LocalizedStringKey {
    switch error {
    case StoreKitError.userCancelled:
      return "Restore cancelled."
    case StoreKitError.networkError, is URLError:
      return "Check your connection and restore again."
    default:
      return "Could not sync purchases. Check your App Store sign-in and try again."
    }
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
