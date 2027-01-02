import StoreKit
import StoreKitTest
import XCTest

final class ShopTests: XCTestCase {
  let file = URL.temporaryDirectory.appending(path: UUID().uuidString)

  func testAccountLimit() {
    XCTAssertTrue(AccountAccess.canEdit(original: nil, selected: nil, pro: false))
    XCTAssertTrue(AccountAccess.canEdit(original: "A", selected: "A", pro: false))
    XCTAssertFalse(AccountAccess.canEdit(original: nil, selected: "A", pro: false))
    XCTAssertFalse(AccountAccess.canEdit(original: "B", selected: "A", pro: false))
    XCTAssertTrue(AccountAccess.canEdit(original: nil, selected: "A", pro: true))
    XCTAssertTrue(AccountAccess.canEdit(original: "B", selected: "A", pro: true))
  }

  func testCommitAfterRevocation() {
    func update(_ ids: [String], _ selected: String, pro: Bool = false) throws {
      try AccountAccess.validate(pro: pro, selected: "A", previousCount: 2,
                                 nextSelection: selected, nextIDs: ids)
    }
    XCTAssertThrowsError(try update(["A", "B", "C"], "C"))
    XCTAssertThrowsError(try update(["A", "B"], "B"))
    XCTAssertNoThrow(try update(["A", "B"], "A"))
    XCTAssertNoThrow(try update(["B"], "B"))
    XCTAssertNoThrow(try update(["A", "B"], "B", pro: true))
  }

  func testBuild53Migration() throws {
    try Data(#"{"paid":[11,12,13],"revoked":[14]}"#.utf8).write(to: file)
    var ledger = try TipLedger.read(file)
    XCTAssertEqual(ledger.unclassified, 3)
    try ledger.apply([.init(11, .small), .init(12, .small), .init(14, .medium),
                      .init(11, .small), .init(15, .pro)], at: file)
    let restored = try TipLedger.read(file)
    XCTAssertEqual(restored.count, 3)
    XCTAssertEqual(restored.count(for: .small), 2)
    XCTAssertEqual(restored.count(for: .medium), 0)
    XCTAssertEqual(restored.unclassified, 1)
    try ledger.apply([], at: file)
    XCTAssertEqual(ledger, restored)
  }

  func testReplayAndRefund() throws {
    var ledger = TipLedger()
    try ledger.apply([.init(11, .small, refunded: false)], at: file)
    ledger = try TipLedger.read(file)
    try ledger.apply([.init(11, .small, refunded: false)], at: file)
    XCTAssertEqual(ledger.count, 1)
    try ledger.apply([.init(11, .small, refunded: true)], at: file)
    try ledger.apply([.init(11, .small, refunded: false)], at: file)
    XCTAssertEqual(try TipLedger.read(file).count, 0)
    XCTAssertThrowsError(try ledger.apply([.init(12, .small, refunded: false)], at: file.appending(path: "invalid")))
    XCTAssertEqual(ledger.count, 0)
  }

  @MainActor func testPendingAndDelayedApproval() async throws {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Products", withExtension: "storekit"))
    let session = try SKTestSession(contentsOf: url)
    session.resetToDefaultState()
    session.disableDialogs = true
    session.clearTransactions()
    session.askToBuyEnabled = true
    defer { session.clearTransactions(); session.resetToDefaultState() }
    let shop = Purchases(file: file)
    await shop.start()
    await shop.load()
    await shop.buy(.medium)
    XCTAssertEqual(shop.tips, 0)
    let pending = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ShopItem.medium.id })
    try session.approveAskToBuyTransaction(identifier: pending.identifier)
    for _ in 0..<80 where shop.tips == 0 { try await Task.sleep(nanoseconds: 100_000_000) }
    XCTAssertEqual(shop.tips, 1)
    XCTAssertFalse(shop.pro)
    await shop.start()
    XCTAssertEqual(shop.tips, 1)
  }

  @MainActor func testImmediateProRestoreAndRefund() async throws {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Products", withExtension: "storekit"))
    let session = try SKTestSession(contentsOf: url)
    session.resetToDefaultState()
    session.disableDialogs = true
    session.clearTransactions()
    defer { session.clearTransactions(); session.resetToDefaultState() }
    let buyer = Purchases(file: file)
    await buyer.start()
    await buyer.load()
    await buyer.buy(.pro)
    XCTAssertTrue(buyer.pro)
    let restored = Purchases(file: file)
    await restored.restore()
    XCTAssertTrue(restored.pro)
    XCTAssertEqual(restored.message, "Pro restored.")
    let purchase = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ShopItem.pro.id })
    try session.refundTransaction(identifier: purchase.identifier)
    await restored.restore()
    XCTAssertFalse(restored.pro)
    XCTAssertEqual(restored.message, "No Pro purchase found.")
  }

  @MainActor func testRestoreFailures() async throws {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Products", withExtension: "storekit"))
    let session = try SKTestSession(contentsOf: url)
    session.resetToDefaultState()
    session.disableDialogs = true
    session.clearTransactions()
    defer { session.clearTransactions(); session.resetToDefaultState() }
    let shop = Purchases(file: file)
    try await session.setSimulatedError(.generic(.userCancelled), forAPI: .appStoreSync)
    await shop.restore()
    XCTAssertEqual(shop.message, "Restore cancelled.")
    XCTAssertFalse(shop.pro)
    XCTAssertFalse(shop.busy)
    // StoreKitTest can wrap simulated network failures in an unknown system error.
    let offline = StoreKitError.networkError(URLError(.notConnectedToInternet))
    XCTAssertEqual(Purchases.restoreFailure(offline), "Check your connection and restore again.")
    try await session.setSimulatedError(.generic(.unknown), forAPI: .appStoreSync)
    await shop.restore()
    XCTAssertEqual(shop.message, "Could not sync purchases. Check your App Store sign-in and try again.")
    XCTAssertFalse(shop.pro)
    try await session.setSimulatedError(nil, forAPI: .appStoreSync)
    await shop.restore()
    XCTAssertEqual(shop.message, "No Pro purchase found.")
    XCTAssertFalse(shop.pro)
  }

  @MainActor func testLocalStore() async throws {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "Products", withExtension: "storekit"))
    let session = try SKTestSession(contentsOf: url)
    session.resetToDefaultState()
    session.disableDialogs = true
    session.clearTransactions()
    defer { session.clearTransactions(); session.resetToDefaultState() }
    let shop = Purchases(file: file)
    await shop.start()
    await shop.load()
    XCTAssertEqual(shop.products.count, 4)
    XCTAssertFalse(shop.pro)
    try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
    await shop.buy(.small)
    XCTAssertEqual(shop.tips, 0)
    try await session.setSimulatedError(nil, forAPI: .purchase)
    for item in [ShopItem.small, .small, .medium, .large] { await shop.buy(item) }
    XCTAssertEqual(shop.tips, 4)
    XCTAssertFalse(shop.pro)
    XCTAssertEqual(shop.ledger?.count(for: .small), 2)
    let empty = Purchases(file: URL.temporaryDirectory.appending(path: UUID().uuidString))
    XCTAssertEqual(empty.tips, 0)
    await empty.restore(tipHistory: true)
    await empty.refreshTips()
    XCTAssertEqual(empty.tips, 4)
    XCTAssertEqual(empty.ledger?.count(for: .small), 2)
    XCTAssertEqual(empty.ledger?.count(for: .medium), 1)
    XCTAssertEqual(empty.ledger?.count(for: .large), 1)
    let tip = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ShopItem.small.id })
    try session.refundTransaction(identifier: tip.identifier)
    await empty.restore(tipHistory: true)
    await empty.refreshTips()
    XCTAssertEqual(empty.ledger?.count(for: .small), 1)
    XCTAssertEqual(empty.tips, 3)
    let reinstalled = Purchases(file: URL.temporaryDirectory.appending(path: UUID().uuidString))
    await reinstalled.refreshTips()
    XCTAssertEqual(reinstalled.tips, 3)
    XCTAssertEqual(reinstalled.ledger?.count(for: .small), 1)
    XCTAssertEqual(reinstalled.ledger?.unclassified, 0)
    await shop.refreshTips()
    await shop.buy(.pro)
    XCTAssertTrue(shop.pro)
    let second = Purchases(file: file)
    await second.restore()
    XCTAssertTrue(second.pro)
    XCTAssertEqual(second.tips, 3)
    let purchase = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ShopItem.pro.id })
    try session.refundTransaction(identifier: purchase.identifier)
    await second.restore()
    XCTAssertFalse(second.pro)
    XCTAssertEqual(second.tips, 3)
  }
}
