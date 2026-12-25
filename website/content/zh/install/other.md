# 平台

Buddy 可在 Linux、macOS、Windows、Android 以及 iPhone 和 iPad 上运行。目前还没有任何平台发布；各平台的指南会说明发布后从哪里获取 Buddy。

| 平台 | 状态 | 运行环境 |
| --- | --- | --- |
| [Linux](linux.md) | 即将推出 | 64 位 Intel 和 AMD 电脑（x86-64） |
| [macOS](macos.md) | 即将推出 | 搭载 Apple 芯片的 Mac，macOS 12 Monterey 或更高版本 |
| [Windows](windows.md) | 即将推出 | Windows 10 1809 版或更高版本，64 位（x64） |
| [Android](android.md) | 即将推出 | Android 7.0 或更高版本 |
| [iPhone 和 iPad](ios.md) | 即将推出 | iOS 或 iPadOS 15.1 或更高版本 |

本站的指南适用于所有平台。某项功能在某个平台上表现不同或不可用时，指南中会特别说明。

## 数据位置与删除 { #data-location-and-removal }

数据库 `buddy.ba` 和名为 `buddy.ba.v<N>.bak` 的升级前副本保存在应用支持目录，而非文档目录：

| 平台 | 位置 |
| --- | --- |
| Windows | `%APPDATA%\asingingbird\Buddy` |
| macOS（沙盒版） | `~/Library/Containers/io.github.asingingbird.Buddy/Data/Library/Application Support/io.github.asingingbird.Buddy` |
| iOS | 应用容器内的 `Library/Application Support` |
| Android | 应用内部文件目录（主用户为 `/data/user/0/io.github.asingingbird.buddy/files`） |


卸载前可使用**设置 → 关于 → 删除所有数据**清除 Buddy 当前使用的数据和凭据。桌面卸载程序可能保留上述目录，需手动删除。移动端卸载通常会删除应用容器，但仍取决于系统备份行为。你在其他位置保存的导出文件需自行删除。

升级前的恢复副本可能仍包含你后来删除的项目。每份副本会在对应升级成功后保留 7 天，之后 Buddy 会在下一次成功打开数据库时将其删除；删除所有数据会立即删除这些副本。

支持目录也包含附件、通话录音及下载的语音/OCR 模型。凭据、临时文件及安全恢复升级前 `.bak` 的步骤见[隐私](../privacy.md)。
