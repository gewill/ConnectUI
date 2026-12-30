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
