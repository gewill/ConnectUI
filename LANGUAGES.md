# ConnectUI 语言映射

App 偏好、资源目录、内置手册、官网路径和 HTML lang 使用同一 BCP-47 标识。表内 ASC 列用于已有商店本地化选择官网链接，不自动创建商店翻译。路径为营销页面，支持页面在同一目录下追加 support。

| 语言 | App 与手册 | 官网目录 | 可映射的 ASC 本地化 |
| --- | --- | --- | --- |
| English | en | /en/ | en-US、en-GB、en-CA、en-AU |
| 简体中文 | zh-Hans | /zh-Hans/ | zh-Hans |
| 繁體中文 | zh-Hant | /zh-Hant/ | zh-Hant |
| 日本語 | ja | /ja/ | ja |
| 한국어 | ko | /ko/ | ko |
| Español | es | /es/ | es-ES、es-MX |
| Français | fr | /fr/ | fr-FR、fr-CA |
| Deutsch | de | /de/ | de-DE |

按偏好顺序取第一个支持的语言。中文优先使用显式文字体系，未指定时 TW、HK、MO 走繁体，其他中文走简体。忽略其他语言的地区后缀，无匹配时回退英文。官网语言路径优先于浏览器首选项，根路径按浏览器偏好跳转。

应用显式选择只存入 AppleLanguages。启动参数只影响该次运行，持久域优先于旧 selectedLocale，跟随系统移除覆盖。手册默认跟随 App，手册内另选语言仅影响手册。切换后部分系统界面重启后更新。

在 App 仓库运行 `python3 Tests/check-language.py`，更新手册时在官网仓库运行 `python3 -B check.py ../ConnectUI/ConnectUI/Manual.json`。商店的可用语言以 [Apple 本地化列表](https://developer.apple.com/help/app-store-connect/reference/app-information/app-store-localizations/) 为准。
