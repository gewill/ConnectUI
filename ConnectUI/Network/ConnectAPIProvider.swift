//
//  ConnectAPIProvider.swift
//  ConnectUI
//
//  Created by will on 05/08/2023.
//

import AppStoreConnect_Swift_SDK
import Foundation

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
  #if DEBUG
  let executor: RequestExecutor = ReportProbe.enabled ? ReportProbe() : DefaultRequestExecutor()
  #else
  let executor = DefaultRequestExecutor()
  #endif
  return try? APIProvider(configuration: APIConfiguration(
    issuerID: key.issuerID, privateKeyID: key.privateKeyID, privateKey: key.truePrivateKey
  ), requestExecutor: executor)
}
