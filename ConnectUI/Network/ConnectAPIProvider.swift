//
//  ConnectAPIProvider.swift
//  ConnectUI
//
//  Created by will on 05/08/2023.
//

import AppStoreConnect_Swift_SDK
import Foundation
import os

/// Go to https://appstoreconnect.apple.com/access/api and create your own key. This is also the page to find the private key ID and the issuer ID.
/// Download the private key and open it in a text editor. Remove the enters and copy the contents over to the private key parameter.
// let configuration = APIConfiguration(
//  issuerID: Keys.issuerID,
//  privateKeyID: Keys.privateKeyID,
//  privateKey: Keys.privateKey
// )

// var provider: APIProvider = .init(configuration: configuration)
let store = Store.shared

var provider: APIProvider? = makeProvider(store.connectKeyModel)

func makeProvider(_ key: ConnectKeyModel) -> APIProvider? {
  guard !key.truePrivateKey.isEmpty, DemoWorkspace.saved == nil else { return nil }
  #if DEBUG
  let executor: RequestExecutor = ReportProbe.enabled ? ReportProbe() : DefaultRequestExecutor()
  #else
  let executor = DefaultRequestExecutor()
  #endif
  return try? APIProvider(configuration: APIConfiguration(
    issuerID: key.issuerID, privateKeyID: key.privateKeyID, privateKey: key.truePrivateKey
  ), requestExecutor: SessionExecutor(base: executor))
}

// Switching back to the same real account must not reactivate an old request.
struct WorkspaceSession: Sendable {
  private static let current = OSAllocatedUnfairLock(initialState: UUID())
  private let id = current.withLock { $0 }

  static func rotate() { current.withLock { $0 = UUID() } }
  var allowsNetwork: Bool { Self.current.withLock { $0 == id } && DemoWorkspace.saved == nil }
}

struct SessionExecutor: RequestExecutor {
  let base: RequestExecutor
  let session = WorkspaceSession()
  func execute(_ request: URLRequest, completion: @escaping (Result<Response<Data>, Error>) -> Void) {
    guard session.allowsNetwork else { return completion(.failure(CancellationError())) }
    base.execute(request, completion: completion)
  }

  func download(_ request: URLRequest, completion: @escaping (Result<Response<URL>, Error>) -> Void) {
    guard session.allowsNetwork else { return completion(.failure(CancellationError())) }
    base.download(request, completion: completion)
  }
}
