//
//  AppStoreVersionExtension.swift
//  ConnectUI
//
//  Created by will on 2023/2/15.
//

import AppStoreConnect_Swift_SDK
import Foundation

// MARK: - App Store Version Extension

extension Array where Element == AppStoreVersion {
  /// 返回【上架版本 + 最新后续版本 + 状态】，按平台分组
  /// - Returns: 按平台划分的版本信息字典
  func getVersionsByPlatform() -> [PlatformType: (
    liveVersion: String?,
    upcomingVersion: String?,
    stateKey: String
  )] {
    // 按平台分组版本
    let versionsByPlatform = Dictionary(grouping: self) { version in
      version.attributes?.platform?.rawValue ?? "UNKNOWN"
    }

    var result: [PlatformType: (
      liveVersion: String?,
      upcomingVersion: String?,
      stateKey: String
    )] = [:]

    // 处理 iOS 版本
    if let iosVersions = versionsByPlatform["IOS"] {
      result[.iOS] = getLatestAppStatus(allVersions: iosVersions)
    }

    // 处理 macOS 版本
    if let macVersions = versionsByPlatform["MAC_OS"] {
      result[.mac] = getLatestAppStatus(allVersions: macVersions)
    }

    // 处理 tvOS 版本
    if let tvVersions = versionsByPlatform["TV_OS"] {
      result[.appleTV] = getLatestAppStatus(allVersions: tvVersions)
    }

    return result
  }

  /// 返回【上架版本 + 最新后续版本 + 状态】，纯英文，i18n 安全
  private func getLatestAppStatus(
    allVersions: [AppStoreVersion]
  ) -> (
    liveVersion: String?,
    upcomingVersion: String?,
    stateKey: String
  ) {
    // 线上在售版本
    let live = allVersions.first(where: {
      $0.attributes?.appStoreState == .readyForSale
    })

    // 所有非线上版本，按优先级排序（使用 rawValue 字符串比较）
    let priorityOrder = [
      "IN_REVIEW",
      "WAITING_FOR_REVIEW",
      "PENDING_APPLE_RELEASE",
      "PREPARING_FOR_SUBMIT",
      "DEVELOPER_REJECTED",
      "REJECTED",
    ]

    let upcoming = allVersions
      .filter({ $0.attributes?.appStoreState != .readyForSale })
      .compactMap { version -> (AppStoreVersion, String)? in
        guard let state = version.attributes?.appStoreState else { return nil }
        return (version, state.rawValue)
      }
      .sorted { a, b in
        let p1 = priorityOrder.firstIndex(of: a.1) ?? 999
        let p2 = priorityOrder.firstIndex(of: b.1) ?? 999
        return p1 < p2
      }
      .first?.0

    let state = upcoming?.attributes?.appStoreState

    // 纯英文状态 key（可直接用于多语言表、debug、接口展示）
    var stateKey = "live"
    if let state = state {
      switch state.rawValue {
      case "IN_REVIEW":
        stateKey = "in_review"
      case "WAITING_FOR_REVIEW":
        stateKey = "waiting_for_review"
      case "PENDING_APPLE_RELEASE":
        stateKey = "pending_apple_release"
      case "PREPARING_FOR_SUBMIT":
        stateKey = "preparing_for_submit"
      case "DEVELOPER_REJECTED":
        stateKey = "developer_rejected"
      case "REJECTED":
        stateKey = "rejected"
      case "READY_FOR_SALE":
        stateKey = "live"
      case "DEVELOPER_REMOVED_FROM_SALE":
        stateKey = "removed_from_sale"
      default:
        stateKey = "unknown"
      }
    }

    return (
      liveVersion: live?.attributes?.versionString,
      upcomingVersion: upcoming?.attributes?.versionString,
      stateKey: stateKey
    )
  }
}
