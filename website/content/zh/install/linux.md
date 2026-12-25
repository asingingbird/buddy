# 在 Linux 上安装

!!! note "即将推出"
    Buddy 尚未在这个平台上发布。发布后，本页会提供获取它的链接；在此之前，本页提到的获取渠道还没有 Buddy。

Buddy 的 Linux 版有两种安装方式，任选其一：

| | apt（`.deb`） | Flatpak |
| --- | --- | --- |
| **适用系统** | Ubuntu 24.04、Debian 13、Linux Mint 22 或更新版本，以及基于它们的发行版 | 几乎所有发行版，包括 Ubuntu 22.04、Debian 12 等较旧版本 |
| **更新方式** | 随系统一起更新 | 安装新版本的发布文件 |
| **沙盒隔离** | 否 | 是 |

如果你使用 Ubuntu 24.04 或更新版本，apt 最简单；其他系统请使用 Flatpak。

!!! note "仅支持 64 位电脑"
    Buddy 的 Linux 版运行在 64 位 Intel 和 AMD 电脑（x86-64）上，暂不支持树莓派等 ARM 设备。

## apt（Ubuntu、Debian、Linux Mint）

Buddy 有自己的 apt 软件源。只需添加一次，之后 Buddy 就能像其他软件包一样安装和更新。

### 1. 添加 Buddy 软件源

打开终端并运行：

```bash
sudo curl -fsSLo /usr/share/keyrings/buddy-archive-keyring.gpg \
  https://asingingbird.github.io/buddy/apt/buddy-archive-keyring.gpg
sudo curl -fsSLo /etc/apt/sources.list.d/buddy.sources \
  https://asingingbird.github.io/buddy/apt/buddy.sources
```

第一条命令下载 Buddy 软件包的签名密钥，第二条告诉 apt 软件源的位置。来自该软件源、但没有用这个密钥签名的软件包，apt 都会拒绝安装。

### 2. 安装

```bash
sudo apt update
sudo apt install buddy
```

安装后，Buddy 会出现在应用程序菜单中。你也可以在终端中输入 `buddy` 启动它。

### 数据位置

数据库（`buddy.ba`）、升级前副本（`buddy.ba.v<N>.bak`）和其他应用数据保存在
`$XDG_DATA_HOME/io.github.asingingbird.buddy`，通常为 `~/.local/share/io.github.asingingbird.buddy`。缓存使用 `$XDG_CACHE_HOME/io.github.asingingbird.buddy`，通常为 `~/.cache/io.github.asingingbird.buddy`；Flatpak 的数据和缓存均使用沙盒自己的 XDG 目录。Buddy 不会接管、修改或清理名为 `buddy` 的文件夹。旧数据需通过兼容旧版本导出的加密备份恢复。

其中包含附件、通话录音、语音/OCR 模型及 `secure_store.enc`。临时语音文件使用每用户应用缓存中的私有目录。安全恢复升级前 `.bak` 以及卸载后保留的文件见[隐私](../privacy.md)。

升级前的恢复副本可能仍包含你后来删除的项目。每份副本会在对应升级成功后保留 7 天，之后 Buddy 会在下一次成功打开数据库时将其删除；删除所有数据会立即删除这些副本。

### 更新

Buddy 会随系统一起更新。如只想更新 Buddy：

```bash
sudo apt update && sudo apt install --only-upgrade buddy
```

### 卸载

```bash
sudo apt remove buddy
```

这会删除应用，但保留你的数据。如需同时删除数据，请再删除 `~/.local/share/io.github.asingingbird.buddy`。如果不再使用该软件源，请删除 `/etc/apt/sources.list.d/buddy.sources` 和 `/usr/share/keyrings/buddy-archive-keyring.gpg`。

卸载不会删除你自行导出的备份。

!!! warning "安装时提示 \"Depends: libc6 (>= 2.39)\""
    你的系统版本低于 Buddy 的 `.deb` 所支持的版本（例如 Ubuntu 22.04 或 Debian 12）。apt 会停止安装，以免装上一个无法启动的应用。请改用 [Flatpak](#flatpak)。

## Flatpak（任意发行版） { #flatpak }

### 1. 设置 Flatpak

许多发行版（Linux Mint、Fedora、Pop!_OS 等）已预装并设置好 Flatpak，可直接跳到第 2 步。

**Ubuntu** 默认没有安装 Flatpak，需要设置一次：

```bash
sudo apt install flatpak
flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
```

然后注销并重新登录，这样安装的应用才会出现在菜单中。其他发行版请参阅 [Flatpak 设置指南](https://flatpak.org/setup/)。

### 2. 安装 Buddy

每个版本的安装包文件名都带有版本号，例如 `io.github.asingingbird.buddy-1.2.0.flatpak`。从[最新发布版本](https://github.com/asingingbird/buddy/releases/latest)下载它，然后在保存它的文件夹中运行（把 1.2.0 换成它的版本号）：

```bash
flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak
```

第一次安装时，Flatpak 还会下载 Buddy 运行所需的 GNOME 共享运行环境。

从应用程序菜单启动 Buddy，或运行：

```bash
flatpak run io.github.asingingbird.buddy
```

### 更新与卸载

如需更新，请从发布页面下载新版本的 `.flatpak`，并按同样方式安装，命令中的文件名换成新的版本号；“设置 → 关于”中的**检查更新**会在浏览器中打开该下载并显示这条命令。卸载：

```bash
flatpak uninstall io.github.asingingbird.buddy
```

加上 `--delete-data` 可同时删除你的数据。Flatpak 把数据保存在 `~/.var/app/io.github.asingingbird.buddy`。

数据库和升级前副本持久保存在 `~/.var/app/io.github.asingingbird.buddy/data/io.github.asingingbird.buddy/`，不再保存在沙盒临时的文档或主目录中。

### Flatpak 可以访问什么

Buddy 的 Flatpak 在沙盒中运行，只获得其功能所需的权限：

| 权限 | 用途 |
| --- | --- |
| 网络 | 连接你接入的服务商 |
| 显示与 GPU | 显示窗口，以及运行本地模型 |
| 麦克风与扬声器 | 语音输入、通话和朗读 |

它无法访问你的文件和位置。添加附件或保存文件时，你在系统的文件对话框中选择文件，Buddy 只能看到你选中的那个文件。

## 安装之后

请继续阅读[快速上手](../getting-started.md)。
