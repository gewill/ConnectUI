import AppStoreConnect_Swift_SDK
import SwiftUI

@MainActor final class ConnectKeyViewModel: ObservableObject {
  enum State: Equatable { case editing, checking, verified, invalid, rejected, saveFailed, stale }
  @Published var draft = ConnectKeyModel() {
    didSet { if draft != oldValue { invalidate() } }
  }
  @Published private(set) var state = State.editing
  private var session: UUID?
  private var ticket = UUID()
  private var task: Task<Void, Never>?
  private var verified: ConnectKeyModel?

  func begin(_ saved: ConnectKeyModel, session: UUID) {
    guard self.session != session else { return }
    self.session = session
    draft = ConnectKeyModel(issuerID: saved.issuerID, vendorNumber: saved.vendorNumber, privateKeyID: saved.privateKeyID)
    invalidate()
  }

  func invalidate() {
    task?.cancel()
    task = nil
    ticket = UUID()
    verified = nil
    state = .editing
  }

  func candidate(using saved: ConnectKeyModel) -> ConnectKeyModel? {
    var key = draft
    key.issuerID = key.issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
    key.vendorNumber = key.vendorNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    key.privateKeyID = key.privateKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard UUID(uuidString: key.issuerID) != nil, !key.vendorNumber.isEmpty,
          key.vendorNumber.allSatisfy({ $0.isASCII && $0.isNumber }),
          !key.privateKeyID.isEmpty, key.privateKeyID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
    if key.privateKey.isEmpty && key.issuerID == saved.issuerID && key.privateKeyID == saved.privateKeyID {
      key.privateKey = saved.privateKey
    }
    key.privateKey = key.truePrivateKey
    guard !key.privateKey.isEmpty else { return nil }
    key.isValid = false
    return key
  }

  func check(using saved: ConnectKeyModel, validate: @escaping (ConnectKeyModel) async throws -> Void = validateLive) {
    invalidate()
    guard let key = candidate(using: saved) else { state = .invalid; return }
    state = .checking
    let current = ticket
    task = Task { [weak self] in
      do {
        try await validate(key)
        guard let self, !Task.isCancelled, self.ticket == current else { return }
        self.verified = key
        self.state = .verified
      } catch {
        guard !Task.isCancelled, self?.ticket == current else { return }
        self?.state = .rejected
      }
    }
  }

  static func validateLive(_ key: ConnectKeyModel) async throws {
    let config = try APIConfiguration(issuerID: key.issuerID, privateKeyID: key.privateKeyID, privateKey: key.truePrivateKey)
    let api = APIProvider(configuration: config)
    _ = try await api.request(APIEndpoint.v1.apps.get(parameters: .init(limit: 1)))
    try Task.checkCancellation()
    let day = Date.now.addingTimeInterval(-4 * 86400).string()
    _ = try await SalesSource.live(accountID: key.id, vendor: key.vendorNumber, api: api).fetch(day)
  }

  func save(using saved: ConnectKeyModel, session: UUID, persist: (ConnectKeyModel) throws -> Void) -> Bool {
    guard state == .verified, self.session == session, var key = verified, candidate(using: saved) == key else {
      invalidate()
      state = .stale
      return false
    }
    key.isValid = true
    do {
      try persist(key)
      draft = ConnectKeyModel()
      invalidate()
      return true
    } catch {
      verified = nil
      state = .saveFailed
      return false
    }
  }
}
