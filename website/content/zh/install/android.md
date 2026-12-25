# 在 Android 上安装

!!! note "即将推出"
    Buddy 尚未在这个平台上发布。发布后，本页会提供获取它的链接；在此之前，本页提到的获取渠道还没有 Buddy。

Buddy 的 Android 版有两种获取方式，任选其一：

| | Google Play | 本网站的 APK |
| --- | --- | --- |
| **安装** | 像其他应用一样从 Google Play 安装 | 下载文件后打开 |
| **更新** | 由 Google Play 安装更新 | 每个新版本需自行下载 |

两者是同一个 Buddy，但不能互相覆盖安装：见[在两者之间切换](#switching)。

## 系统要求 { #requirements }

- Android 7.0 或更高版本。

## Google Play { #google-play }

像其他应用一样从 Google Play 安装 Buddy，Google Play 会让它保持最新。

## 本网站的 APK { #apk }

每个版本为每种处理器各提供一个 APK：

| 文件 | 适用于 |
| --- | --- |
| `app-arm64-v8a-release.apk` | 64 位 ARM（大多数手机） |
| `app-armeabi-v7a-release.apk` | 32 位 ARM（较旧的手机） |
| `app-x86_64-release.apk` | 64 位 x86（Chromebook 和模拟器） |

1. 从发布页面下载适用于你设备的 APK。
2. 打开下载的文件。第一次安装时，Android 会要求你允许打开它的应用（例如浏览器或文件管理器）安装应用。允许后即可安装 Buddy。

以后的版本请继续使用同一个 APK：例如，Android 不允许把 32 位 APK 覆盖安装到 64 位 APK 上。

## 在两者之间切换 { #switching }

Google Play 版 Buddy 与本网站的 APK 使用不同的签名密钥，不能互相覆盖安装。要切换，请先在“设置 → 备份与恢复”中备份，卸载 Buddy，从另一处安装后再恢复备份。

卸载会删除设备上 Buddy 的数据，所以请先备份。备份默认不包含 API 密钥，除非你开启 **API 密钥**：见[备份与恢复](../settings/backup.md)。

## 首次打开与权限 { #first-launch-and-permissions }

从应用列表打开 Buddy。它不会在启动时请求权限，而是在你第一次使用需要权限的功能时才请求：

- **麦克风**：第一次点击麦克风进行听写，或开始[通话](../tools/call.md)时，Android 会询问是否允许 Buddy 录音。如果拒绝，Buddy 会提示“语音输入需要麦克风权限。请在系统设置中开启。”
- **通知**（Android 13 或更高版本）：第一次生成回复或图片时，Android 会询问是否允许 Buddy 显示通知。Buddy 在后台继续完成这些工作时，会显示“Buddy 仍在工作”通知，点击即可返回 Buddy。你可以拒绝，工作仍会照常进行。
- **相机和照片**：Buddy 不会请求这两项权限。**拍照**会打开你的相机应用，**照片**会打开 Android 的照片选择器；Buddy 只会拿到你拍摄或选择的那张照片。
- **保存图片**：**保存到设备**会把图片保存到相册。在 Android 9 或更低版本上，第一次保存时 Android 会请求一次设备存储权限；更高版本不会请求。

其余权限由 Android 直接授予，不会询问：联网（用于连接你接入的服务），以及在后台继续完成回复或图片。

你可以在 Android 的文件选择器中选择文件。对于 Buddy 的备份（`.bbk`）、分享的智能体、技能和 MCP 服务器（`.bs`），以及 Markdown、文本和 JSON 格式的技能和智能体，“打开方式”中会列出 Buddy；“分享”中也会列出 Buddy，纯文本文件除外（见[智能体](../tools/agents.md)）。

## 更新 { #updates }

“设置 → 关于”中的**检查更新**只向你获取 Buddy 的来源查询，并且只在你点击时查询（见[检查更新](../settings/index.md#check-for-updates)）。

- **Google Play** 会像更新其他应用一样更新 Buddy。这一行显示“Buddy 通过 Google Play 保持最新。”，点击后打开 Buddy 在 Google Play 上的页面。
- **APK**：这一行向本网站查询。有新版本时显示**新版本 1.2.0 已发布。**，**下载版本 1.2.0** 会先询问要下载哪个 APK（**选择 APK**）：适用于你设备的那个标有**最适合这台设备**；设备无法运行的显示**无法在这台设备上运行**，Android 无法覆盖安装到现有 Buddy 上的显示**无法替换当前安装**，两者都会变灰。打开下载的 APK，即可覆盖安装旧版本，你的聊天和设置都会保留。**更新说明**显示新版本的变化。

## 卸载 { #uninstall }

像卸载其他应用一样卸载 Buddy：长按它的图标，然后选择卸载。卸载通常也会删除设备上 Buddy 的数据；如需在此之前清除数据（包括 API 密钥），请使用**设置 → 关于 → 删除所有数据**。见[数据位置与删除](other.md#data-location-and-removal)。

## 安装之后 { #after-installing }

请继续阅读[快速上手](../getting-started.md)。
