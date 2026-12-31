import AppStoreConnect_Swift_SDK
import Foundation

struct AppVersionInfo: Codable, Equatable {
  let liveVersion: String?
  let upcomingVersion: String?
  let stateKey: String
  // Optional for Realm snapshots saved before linked-build artwork.
  var liveID: String?
  var upcomingID: String?
}

typealias PlatformVersions = [PlatformType: AppVersionInfo]

extension Dictionary where Key == PlatformType, Value == AppVersionInfo {
  func storeURL(appID: String) -> URL? {
    guard let id = UInt64(appID), id > 0, String(id) == appID,
          values.contains(where: { $0.liveVersion != nil }) else { return nil }
    return URL(string: "https://apps.apple.com/app/id\(id)")
  }
}

extension APIProvider {
  func versions(for appID: String) async throws -> PlatformVersions {
    let request = APIEndpoint.v1.apps.id(appID).appStoreVersions.get(parameters: .init(limit: 200))
    var versions: [AppStoreVersion] = []
    for try await page in paged(request) {
      versions.append(contentsOf: page.data)
    }
    // PagedRequest returns nil on cancellation, even halfway through a response.
    try Task.checkCancellation()
    return versions.getVersionsByPlatform()
  }
}

extension Array where Element == AppStoreVersion {
  // Absence from a truncated page is inconclusive. A changed known row or
  // a new candidate takes precedence over an otherwise valid cache hit.
  func agrees(with snapshot: PlatformVersions) -> Bool {
    let ids = Set(map(\.id))
    let visible = getVersionsByPlatform()
    for platform in PlatformType.allCases {
      let old = snapshot[platform], current = visible[platform]
      if let id = old?.liveID, ids.contains(id), current?.liveID != id { return false }
      if let id = old?.upcomingID, ids.contains(id), current?.upcomingID != id { return false }
      guard let current else { continue }
      guard let old else { return false }
      if let live = current.liveVersion,
         current.liveID != old.liveID || live != old.liveVersion { return false }
      if let next = current.upcomingVersion,
         current.upcomingID != old.upcomingID || next != old.upcomingVersion ||
         current.stateKey != old.stateKey { return false }
    }
    return true
  }

  func getVersionsByPlatform() -> PlatformVersions {
    var result: PlatformVersions = [:]
    let groups = Dictionary(grouping: self) { $0.attributes?.platform }
    let platforms: [Platform: PlatformType] = [.ios: .iOS, .macOs: .mac, .tvOs: .appleTV]
    for (platform, key) in platforms {
      let candidates = (groups[platform] ?? []).compactMap(VersionCandidate.init)
      let live = candidates.filter { $0.state == "live" }.max()
      let next = candidates.filter { item in
        item.state != "live" && (live.map { item > $0 } ?? true)
      }.max()
      guard let state = next?.state ?? live?.state else { continue }
      result[key] = AppVersionInfo(liveVersion: live?.number, upcomingVersion: next?.number, stateKey: state,
                                   liveID: live?.id, upcomingID: next?.id)
    }
    return result
  }
}

private struct VersionCandidate: Comparable {
  let id: String
  let number: String
  let state: String

  init?(_ version: AppStoreVersion) {
    guard let attributes = version.attributes, let number = attributes.versionString,
          !number.isEmpty,
          let status = attributes.appStoreState?.rawValue ?? attributes.appVersionState?.rawValue
    else { return nil }
    id = version.id
    self.number = number
    // Keep removed, replaced and unknown records out of both columns.
    switch status {
    case "READY_FOR_SALE", "READY_FOR_DISTRIBUTION":
      state = "live"
    case "PREPARE_FOR_SUBMISSION":
      state = "preparing_for_submit"
    case "IN_REVIEW", "WAITING_FOR_REVIEW", "PENDING_APPLE_RELEASE",
         "PENDING_DEVELOPER_RELEASE", "DEVELOPER_REJECTED", "REJECTED",
         "METADATA_REJECTED", "INVALID_BINARY", "READY_FOR_REVIEW", "ACCEPTED",
         "PENDING_CONTRACT", "PROCESSING_FOR_APP_STORE", "PROCESSING_FOR_DISTRIBUTION",
         "WAITING_FOR_EXPORT_COMPLIANCE", "PREORDER_READY_FOR_SALE":
      state = status.lowercased()
    default:
      return nil
    }
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.number.compare(rhs.number, options: .numeric) == .orderedAscending
  }
}
