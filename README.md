# ConnectUI

[![Download_on_the_App_Store_Badge_CZ_RGB_blk_092917](assets/Download_on_the_App_Store_Badge_CNSC_RGB_blk_092917.svg)](https://apps.apple.com/app/id1672859290)

官方文档：https://developer.apple.com/documentation/appstoreconnectapi

SDK：https://github.com/AvdLee/appstoreconnect-swift-sdk.git



## 开发指南

- [Native Pro 界面设计规范](docs/UI_DESIGN.md)
- [多语言维护](LANGUAGES.md)

## 发版前运行脚本，更新汇率

```bash
swift ./updateCurrency.swift
```

## Generate Licenses

添加开源库可手动执行，也可添加fastlane自动执行。

```shell
tribute export ./ConnectUI/licenses.json
```

## 内购开发

ConnectUI 使用 StoreKit 2。单账户可使用所有业务功能，Pro 一次性购买解锁多账户。打赏为可重复购买的消耗型商品，本机累计次数与 Pro 权益独立。参见[隔离测试说明](Tests/StoreKit/README.md)。

## 许可证

ConnectUI 源码采用 [MIT 许可证](LICENSE)，版权归 2023–2026 Ge Will 所有。修改和再分发时请保留版权与许可声明。第三方依赖和素材沿用各自的许可，详见[依赖许可](ConnectUI/licenses.json)与[其他来源](ConnectUI/ManualEntryLicenses.json)。
