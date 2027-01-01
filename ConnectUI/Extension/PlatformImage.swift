//
//  PlatformImage.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import Foundation
import ImageIO
import CryptoKit
import SwiftUI

#if os(macOS)
import AppKit

typealias PlatformImage = NSImage
#else
import UIKit

typealias PlatformImage = UIImage

#endif

struct IconRequest: Hashable {
  let id: String
  let bundle: String
}

// One shared pipeline for list and detail. Cache the original bytes outside Realm.
actor AppIconCache {
  static func scoped(to account: String, root: URL = .cachesDirectory) -> AppIconCache {
    let name = SHA256.hash(data: Data(account.utf8)).map { String(format: "%02x", $0) }.joined()
    return AppIconCache(directory: root.appendingPathComponent("ConnectUI/AccountIcons/").appendingPathComponent(name))
  }
  static let cleared = Notification.Name("ConnectUI.iconsCleared")
  private let directory: URL
  private let fetch: @Sendable (URL) async throws -> Data
  private let workspace = WorkspaceSession()
  private var lookups: [UUID: Task<[Lookup.Item], Error>] = [:]
  private var pending: [IconRequest: Task<Data?, Never>] = [:]
  private var generation = UUID()

  init(directory: URL,
       fetch: (@Sendable (URL) async throws -> Data)? = nil) {
    self.directory = directory
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 10
    config.timeoutIntervalForResource = 20
    config.httpMaximumConnectionsPerHost = 6
    let session = URLSession(configuration: config)
    self.fetch = fetch ?? { url in
      let (data, response) = try await session.data(from: url)
      guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
      return data
    }
  }

  private struct Lookup: Decodable {
    struct Item: Decodable {
      let trackId: Int
      let bundleId: String
      let artworkUrl512: URL?
    }
    let resultCount: Int
    let results: [Item]
  }

  private func file(_ app: IconRequest) -> URL {
    let hash = SHA256.hash(data: Data((app.id + ":" + app.bundle).utf8))
    return directory.appendingPathComponent(hash.map { String(format: "%02x", $0) }.joined())
  }

  static func valid(_ data: Data) -> Bool {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
    return CGImageSourceGetStatus(source) == .statusComplete && CGImageSourceGetCount(source) > 0
  }

  func load(_ apps: [IconRequest], builds: BuildIconSource? = nil, force: Bool = false,
            receive: @escaping @MainActor ([IconRequest: Data]) -> Void) async {
    guard workspace.allowsNetwork, !Task.isCancelled else { return }
    let epoch = generation
    var missing: [IconRequest] = []
    var fallback: [IconRequest] = []
    var jobs: [IconRequest: Task<Data?, Never>] = [:]
    var cached: [IconRequest: Data] = [:]
    for app in apps where !app.bundle.isEmpty && Int(app.id) != nil {
      if let job = pending[app] { jobs[app] = job; continue }
      let url = file(app)
      if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
         let data = try? Data(contentsOf: url), data.isEmpty || Self.valid(data) {
        let age = Date().timeIntervalSince(date)
        if (!force || !data.isEmpty) && age >= 0 && age < (data.isEmpty ? 600 : 86400) {
          if data.isEmpty { fallback.append(app) } else { cached[app] = data }
          continue
        }
        if !data.isEmpty { cached[app] = data }
      }
      missing.append(app)
    }
    for offset in stride(from: 0, to: missing.count, by: 40) {
      let batch = Array(missing[offset..<min(offset + 40, missing.count)])
      let lookupID = UUID()
      let lookup = Task { [fetch] in
        defer { lookups[lookupID] = nil }
        guard workspace.allowsNetwork, !Task.isCancelled else { throw CancellationError() }
        let ids = batch.map(\.id).joined(separator: ",")
        guard let url = URL(string: "https://itunes.apple.com/lookup?id=\(ids)") else { throw URLError(.badURL) }
        let result = try JSONDecoder().decode(Lookup.self, from: await fetch(url))
        guard result.results.count == result.resultCount else { throw URLError(.badServerResponse) }
        return result.results
      }
      lookups[lookupID] = lookup
      for app in batch {
        let job = Task<Data?, Never> {
          defer { if generation == epoch { pending[app] = nil } }
          do {
            let records = try await lookup.value
            guard workspace.allowsNetwork, !Task.isCancelled else { return nil }
            let data: Data
            if let item = records.first(where: { String($0.trackId) == app.id }) {
              guard item.bundleId == app.bundle, let url = item.artworkUrl512,
                    url.scheme == "https", url.host?.hasSuffix(".mzstatic.com") == true else { return nil }
              data = try await fetch(url)
              guard Self.valid(data) else { return nil }
            } else {
              // Only cache a confirmed miss, never a network or decoding failure.
              data = Data()
            }
            guard workspace.allowsNetwork, generation == epoch, !Task.isCancelled else { return nil }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(to: file(app), options: .atomic)
            return data
          } catch { return nil }
        }
        pending[app] = job
        jobs[app] = job
      }
    }
    // Deliver disk hits in one publication, then stream new downloads as they finish.
    if workspace.allowsNetwork && !cached.isEmpty && !Task.isCancelled { await receive(cached) }
    await withTaskGroup(of: (IconRequest, Data?).self) { group in
      for (app, job) in jobs { group.addTask { (app, await job.value) } }
      for await (app, data) in group {
        guard workspace.allowsNetwork, epoch == generation, !Task.isCancelled else { return }
        if let data, !data.isEmpty { await receive([app: data]) }
        else if data != nil || cached[app] == nil { fallback.append(app) }
      }
    }
    if workspace.allowsNetwork, let builds, !fallback.isEmpty, epoch == generation, !Task.isCancelled {
      await builds.cache.load(fallback, force: force, resolve: builds.resolve, download: { [workspace, fetch] url in
        guard workspace.allowsNetwork, !Task.isCancelled else { throw CancellationError() }
        return try await fetch(url)
      }, receive: receive)
    }
  }

  func cancelPending() {
    for lookup in lookups.values { lookup.cancel() }
    lookups.removeAll()
    generation = UUID()
    for job in pending.values { job.cancel() }
    pending.removeAll()
  }

  func clearCache() throws {
    cancelPending()
    do { try FileManager.default.removeItem(at: directory) }
    catch CocoaError.fileNoSuchFile { }
  }

  func getCacheSizeFormatted(additional: Int64 = 0) -> String {
    let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    let total = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    return ByteCountFormatter.string(fromByteCount: Int64(total) + additional, countStyle: .file)
  }
}
