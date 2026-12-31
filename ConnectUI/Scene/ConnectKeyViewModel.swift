import AppStoreConnect_Swift_SDK
import SwiftUI

enum APIAccess: Equatable {
  case allowed, denied, unavailable, unchecked, offline, limited, unauthorized, failed

  static func classify(_ error: Error) -> Self {
    switch error {
    case APIProvider.Error.requestFailure(let status, _, _):
      switch status {
      case 401: return .unauthorized
      case 403: return .denied
      case 404: return .unavailable
      case 429: return .limited
      default: return .failed
      }
    case APIProvider.Error.requestExecutorError(let cause): return classify(cause)
    case let url as URLError:
      switch url.code {
      case .notConnectedToInternet, .dataNotAllowed, .networkConnectionLost, .timedOut,
           .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return .offline
      default: return .failed
      }
    default: return .failed
    }
  }

  var title: LocalizedStringKey {
    switch self {
    case .allowed: return "Available"
    case .denied: return "Access denied"
    case .unavailable: return "No data for this request"
    case .unchecked: return "Not checked"
    case .offline: return "Network error"
    case .limited: return "Rate limited"
    case .unauthorized: return "Authentication failed"
    case .failed: return "Check failed"
    }
  }
}

struct APIAccessReport: Equatable {
  var apps = APIAccess.unchecked
  var versions = APIAccess.unchecked
  var reviews = APIAccess.unchecked
  var sales = APIAccess.unchecked
  var verified: Bool {
    let checks = [apps, versions, reviews, sales]
    return checks.contains(.allowed) && !checks.contains(.unauthorized)
  }

  static func probe(_ request: () async throws -> Void) async -> APIAccess {
    do {
      try Task.checkCancellation()
      try await request()
      return .allowed
    } catch { return .classify(error) }
  }

  // Only retry the first read while the system establishes a network route.
  static func initialProbe(delays: [UInt64] = [500_000_000, 1_500_000_000],
                           _ request: () async throws -> Void) async -> APIAccess {
    var result = await probe(request)
    for delay in delays {
      guard result == .offline, !Task.isCancelled else { break }
      do { try await Task.sleep(nanoseconds: delay) } catch { break }
      result = await probe(request)
    }
    return result
  }

  static func live(_ key: ConnectKeyModel) async throws -> Self {
    let config = try APIConfiguration(issuerID: key.issuerID, privateKeyID: key.privateKeyID, privateKey: key.truePrivateKey)
    let api = APIProvider(configuration: config)
    var result = Self()
    var sample: String?
    result.apps = await initialProbe {
      let page = try await api.request(APIEndpoint.v1.apps.get(parameters: .init(limit: 1)))
      sample = page.data.first?.id
    }
    if result.apps == .unauthorized || result.apps == .limited || result.apps == .offline { return result }
    if let id = sample {
      result.versions = await probe {
        _ = try await api.request(APIEndpoint.v1.apps.id(id).appStoreVersions.get(parameters: .init(limit: 1)))
      }
      if result.versions == .unauthorized || result.versions == .limited { return result }
      result.reviews = await probe {
        _ = try await api.request(APIEndpoint.v1.apps.id(id).customerReviews.get(parameters: .init(limit: 1)))
      }
      if result.reviews == .unauthorized || result.reviews == .limited { return result }
    }
    if !key.vendorNumber.isEmpty {
      result.sales = await probe {
        let day = Date.now.addingTimeInterval(-4 * 86400).string()
        _ = try await SalesSource.live(accountID: key.id, vendor: key.vendorNumber, api: api).fetch(day)
      }
    }
    return result
  }
}

@MainActor final class ConnectKeyViewModel: ObservableObject {
  enum State: Equatable { case editing, checking, verified, invalid, rejected, saveFailed, stale, duplicate }
  @Published var draft = ConnectKeyModel() {
    didSet { if draft != oldValue { invalidate() } }
  }
  @Published private(set) var state = State.editing
  @Published private(set) var report: APIAccessReport?
  private var session: UUID?
  private var ticket = UUID()
  private var task: Task<Void, Never>?
  private var verified: ConnectKeyModel?

  func begin(_ saved: ConnectKeyModel, session: UUID) {
    guard self.session != session else { return }
    self.session = session
    draft = ConnectKeyModel(issuerID: saved.issuerID, vendorNumber: saved.vendorNumber, privateKeyID: saved.privateKeyID, nickname: saved.nickname)
    invalidate()
  }

  func invalidate() {
    task?.cancel()
    task = nil
    ticket = UUID()
    verified = nil
    report = nil
    state = .editing
  }

  func candidate(using saved: ConnectKeyModel) -> ConnectKeyModel? {
    var key = draft
    key.issuerID = key.issuerID.trimmingCharacters(in: .whitespacesAndNewlines)
    key.vendorNumber = key.vendorNumber.trimmingCharacters(in: .whitespacesAndNewlines)
    key.privateKeyID = key.privateKeyID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard UUID(uuidString: key.issuerID) != nil,
          key.vendorNumber.allSatisfy({ $0.isASCII && $0.isNumber }),
          !key.privateKeyID.isEmpty, key.privateKeyID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
    if key.privateKey.isEmpty && key.issuerID == saved.issuerID && key.privateKeyID == saved.privateKeyID {
      key.privateKey = saved.privateKey
    }
    key.privateKey = key.truePrivateKey
    guard !key.privateKey.isEmpty else { return nil }
    key.nickname = key.nickname?.trimmingCharacters(in: .whitespacesAndNewlines)
    key.isValid = false
    return key
  }

  func check(using saved: ConnectKeyModel, validate: @escaping (ConnectKeyModel) async throws -> APIAccessReport = APIAccessReport.live) {
    invalidate()
    guard let key = candidate(using: saved) else { state = .invalid; return }
    state = .checking
    let current = ticket
    task = Task { [weak self] in
      do {
        let result = try await validate(key)
        guard let self, !Task.isCancelled, self.ticket == current else { return }
        self.report = result
        guard result.verified else { self.state = .rejected; return }
        self.verified = key
        self.state = .verified
      } catch {
        guard !Task.isCancelled, self?.ticket == current else { return }
        self?.state = .invalid
      }
    }
  }

  func importKey(_ url: URL) -> Bool {
    invalidate()
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    guard url.pathExtension.lowercased() == "p8",
          let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...16384).contains(size),
          let pem = try? String(contentsOf: url, encoding: .utf8),
          pem.contains("-----BEGIN PRIVATE KEY-----"), pem.contains("-----END PRIVATE KEY-----") else { return false }
    let value = ConnectKeyModel(privateKey: pem).truePrivateKey
    guard !value.isEmpty else { return false }
    draft.privateKey = value
    return true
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
    } catch AccountBook.Failure.duplicate {
      invalidate()
      state = .duplicate
      return false
    } catch {
      verified = nil
      state = .saveFailed
      return false
    }
  }
}
