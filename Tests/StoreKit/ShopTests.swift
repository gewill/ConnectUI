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

  func testReplayAndRefund() throws {
    var ledger = TipLedger()
    try ledger.apply(11, refunded: false, at: file)
    ledger = try TipLedger.read(file)
    try ledger.apply(11, refunded: false, at: file)
    XCTAssertEqual(ledger.count, 1)
    try ledger.apply(11, refunded: true, at: file)
    try ledger.apply(11, refunded: false, at: file)
    XCTAssertEqual(try TipLedger.read(file).count, 0)
    XCTAssertThrowsError(try ledger.apply(12, refunded: false, at: file.appending(path: "invalid")))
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
    await shop.buy(.pro)
    XCTAssertTrue(shop.pro)
    let second = Purchases(file: file)
    await second.restore()
    XCTAssertTrue(second.pro)
    XCTAssertEqual(second.tips, 4)
    let purchase = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == ShopItem.pro.id })
    try session.refundTransaction(identifier: purchase.identifier)
    await second.restore()
    XCTAssertFalse(second.pro)
    XCTAssertEqual(second.tips, 4)
  }
}
