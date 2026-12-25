# 在 iPhone 和 iPad 上安装

!!! note "即将推出"
    Buddy 尚未在这个平台上发布。发布后，本页会提供获取它的链接；在此之前，本页提到的获取渠道还没有 Buddy。

iPhone 和 iPad 版 Buddy 从 App Store 获取。

## 系统要求 { #requirements }

- 运行 iOS 或 iPadOS 15.1 或更高版本的 iPhone 或 iPad。

## 获取 Buddy { #get-buddy }

像其他应用一样从 App Store 安装 Buddy。iPhone 和 iPad 上是同一个应用。

## 首次打开与权限 { #first-launch-and-permissions }

从主屏幕打开 Buddy。它不会在启动时请求权限，而是在你第一次使用需要权限的功能时才请求，iOS 会在每次请求时显示 Buddy 的说明：

- **麦克风**：第一次点击麦克风进行听写，或开始[通话](../tools/call.md)时：“Buddy 使用麦克风进行听写、语音对话和口语练习。”如果拒绝，Buddy 会提示“语音输入需要麦克风权限。请在系统设置中开启。”
- **相机**：第一次拍照时（聊天和工坊中的**拍照**，OCR 和翻译中的**拍照**，画图**添加参考图**中的**拍照**）：“Buddy 使用相机拍摄聊天和画图附件、进行 OCR 及翻译图片。”
- **照片**：选择照片（**照片**、**选取图片**）不需要任何权限，Buddy 只会拿到你选中的照片。第一次把图片保存到相册时（画图中的**保存到设备**，或翻译后的图片），iOS 会询问是否允许 Buddy 添加照片：“Buddy 将生成的图片保存到你的照片图库。”
- **本地网络**：Buddy 第一次连接你在本地网络中设置的服务器或代理（例如另一台电脑上的 Ollama 或 LM Studio）时：“Buddy 会连接你配置的本地 AI 服务器和代理，例如 Ollama、LM Studio 或其他设备上的代理。”不允许时，Buddy 无法连接该服务器；之后可以在 iPhone 的“设置 → 隐私与安全性 → 本地网络”中开启。

如果拒绝了相机权限，Buddy 会提示“请在系统设置中允许访问照片或相机，然后重新选择图片。”；如果相机被屏幕使用时间或设备管理限制，Buddy 会说明这一点。如果拒绝了添加照片，保存时会提示“无法保存图片。请检查存储权限后重试。”

Buddy 不会请求发送通知。生成回复或图片时切换到其他应用，iOS 会给 Buddy 一段由 iOS 决定的后台时间；时间用完后，工作会停在已完成的位置。

你可以从“文件”App 或其他应用，在 Buddy 中打开它的备份（`.bbk`）、分享的智能体、技能和 MCP 服务器（`.bs`），以及 Markdown、文本和 JSON 格式的技能和智能体（见[智能体](../tools/agents.md)）。

## 更新 { #updates }

和其他应用一样，在 App Store 中更新 Buddy。“设置 → 关于”中的**检查更新**（“向 App Store 查询是否有新版本。”）只在你点击时向你账户所在国家或地区的 App Store 查询，然后显示**Buddy 已是最新版本。**或**新版本 1.2.0 已发布。**；**打开 App Store** 会打开 Buddy 在那里的页面，在那里更新。见[检查更新](../settings/index.md#check-for-updates)。

## 卸载 { #uninstall }

像删除其他应用一样删除 Buddy：在主屏幕上长按它的图标，然后选择移除 App。这通常也会删除设备上 Buddy 的数据；如需在此之前清除数据（包括 API 密钥），请使用**设置 → 关于 → 删除所有数据**。见[数据位置与删除](other.md#data-location-and-removal)。

设备的 iCloud 和 Finder 备份不包含 Buddy 的数据，你的 API 密钥也只保留在这台设备上。要把 Buddy 迁移到新的 iPhone 或 iPad，请在**设置 → 备份与恢复**中制作加密备份，再在新设备上恢复（见[备份与恢复](../settings/backup.md)和[隐私](../privacy.md)）。

## 安装之后 { #after-installing }

请继续阅读[快速上手](../getting-started.md)。
