import CryptoKit
import Foundation

// The Realm rows remain authoritative. Keep freshness metadata, reviews and private
// build artwork encrypted and bound to the credential and their purpose.
// The serial queue protects the only mutable field and orders all filesystem operations.
final class OverviewCache: @unchecked Sendable {
  enum Part: String { case catalog, inbox, icons }
  private let key: SymmetricKey
  private let directory: URL
  private let queue = DispatchQueue(label: "ConnectUI.overview-cache", qos: .utility)
  private var retired = false

  init?(_ credentials: ConnectKeyModel, root: URL = URL.cachesDirectory) {
    guard credentials.isValid, !credentials.truePrivateKey.isEmpty else { return nil }
    let account = Data(credentials.id.utf8)
    key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(credentials.truePrivateKey.utf8)),
                                 salt: account, info: Data("ConnectUI.overview.v1".utf8), outputByteCount: 32)
    let name = SHA256.hash(data: account).map { String(format: "%02x", $0) }.joined()
    directory = root.appendingPathComponent("ConnectUI/Overview/\(name)", isDirectory: true)
  }

  func read<T: Decodable & Sendable>(_ part: Part, as: T.Type) async -> T? {
    await withCheckedContinuation { continuation in
      queue.async { [self] in
        let url = directory.appendingPathComponent(part.rawValue)
        guard !retired, let data = try? Data(contentsOf: url) else { return continuation.resume(returning: nil) }
        do {
          let box = try AES.GCM.SealedBox(combined: data)
          let bytes = try AES.GCM.open(box, using: key, authenticating: Data(part.rawValue.utf8))
          continuation.resume(returning: try JSONDecoder().decode(T.self, from: bytes))
        } catch {
          try? FileManager.default.removeItem(at: url)
          continuation.resume(returning: nil)
        }
      }
    }
  }

  func write<T: Encodable & Sendable>(_ value: T, to part: Part) async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async { [self] in
        defer { continuation.resume() }
        guard !retired else { return }
        let url = directory.appendingPathComponent(part.rawValue)
        do {
          let box = try AES.GCM.seal(JSONEncoder().encode(value), using: key, authenticating: Data(part.rawValue.utf8))
          guard let sealed = box.combined else { return }
          try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
          try sealed.write(to: url, options: .atomic)
        } catch {
          try? FileManager.default.removeItem(at: url)
        }
      }
    }
  }

  var iconSize: Int64 {
    Int64((try? directory.appendingPathComponent(Part.icons.rawValue).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
  }

  var size: Int64 {
    [Part.catalog, .inbox].reduce(0) { bytes, part in
      let url = directory.appendingPathComponent(part.rawValue)
      return bytes + Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }
  }

  func delete(_ parts: [Part]) throws {
    try queue.sync {
      guard !retired else { throw CancellationError() }
      for part in parts {
        do { try FileManager.default.removeItem(at: directory.appendingPathComponent(part.rawValue)) }
        catch CocoaError.fileNoSuchFile { }
      }
    }
  }

  func remove(_ part: Part) {
    queue.sync {
      guard !retired else { return }
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(part.rawValue))
    }
  }

  // Serialize logout with outstanding writes so an old task cannot recreate the files.
  func retire(purge: Bool) {
    queue.sync {
      retired = true
      if purge { try? FileManager.default.removeItem(at: directory) }
    }
  }
}
