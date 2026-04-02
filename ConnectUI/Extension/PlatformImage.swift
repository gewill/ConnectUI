//
//  PlatformImage.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import Foundation
import SwiftUI

#if os(macOS)
import AppKit

typealias PlatformImage = NSImage
#else
import UIKit

typealias PlatformImage = UIImage

// Add convenience initializer for UIImage to match NSImage API
extension UIImage {
  convenience init?(contentsOf url: URL) {
    guard let data = try? Data(contentsOf: url),
          let image = UIImage(data: data) else {
      return nil
    }
    self.init(data: data)
  }
}
#endif

// MARK: - Platform Image Extension

extension PlatformImage {
  var pngData: Data? {
#if os(macOS)
    guard let cgImage = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
    bitmapRep.size = size
    return bitmapRep.representation(using: .png, properties: [:])
#else
    return pngData()
#endif
  }
}

// MARK: - App Icon Cache

class AppIconCache {
  static let shared = AppIconCache()

  private let memoryCache = NSCache<NSString, PlatformImage>()
  private let fileManager = FileManager.default
  private let cacheDirectory: URL

  private init() {
    let cachesPath = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    cacheDirectory = cachesPath.appendingPathComponent("ConnectUI/AppIcons", isDirectory: true)
    try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    memoryCache.countLimit = 100
    memoryCache.totalCostLimit = 100 * 1024 * 1024
  }

  func getIcon(for bundleID: String) -> PlatformImage? {
    let key = bundleID as NSString
    if let cachedImage = memoryCache.object(forKey: key) {
      return cachedImage
    }
    if let fileURL = fileURL(for: bundleID),
       fileManager.fileExists(atPath: fileURL.path),
       let image = PlatformImage(contentsOf: fileURL) {
      memoryCache.setObject(image, forKey: key)
      return image
    }
    return nil
  }

  func saveIcon(_ image: PlatformImage, for bundleID: String) {
    let key = bundleID as NSString
    memoryCache.setObject(image, forKey: key)
    if let fileURL = fileURL(for: bundleID),
       let pngData = image.pngData {
      try? pngData.write(to: fileURL)
    }
  }

  func clearCache() {
    memoryCache.removeAllObjects()
    try? fileManager.removeItem(at: cacheDirectory)
    try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
  }

  func getCacheSizeFormatted() -> String {
    var totalSize: Int64 = 0
    do {
      let files = try fileManager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey])
      for file in files {
        let resourceValues = try file.resourceValues(forKeys: [.fileSizeKey])
        totalSize += Int64(resourceValues.fileSize ?? 0)
      }
    } catch {}
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: totalSize)
  }

  private func fileURL(for bundleID: String) -> URL? {
    let sanitizedID = bundleID.replacingOccurrences(of: ".", with: "_")
    return cacheDirectory.appendingPathComponent("\(sanitizedID).png")
  }
}
