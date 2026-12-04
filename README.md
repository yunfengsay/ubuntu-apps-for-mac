# Ubuntu Apps for Mac

在 Mac 菜单栏打开 Ubuntu 工作站上的终端和图形应用。每个 Linux 窗口都可以在 macOS 桌面上单独移动、缩放和输入。程序和文件保存在 Ubuntu 上，连接使用现有的 SSH。

Open your Ubuntu workstation’s GUI applications as individual macOS windows. The native menu-bar launcher discovers desktop entries, forwards windows over SSH and reconnects to running applications.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/launcher-dark.png">
  <img src="docs/launcher.png" width="668" alt="Ubuntu 应用的终端目录，包含默认终端、Alacritty、Ghostty 和 Konsole">
</picture>

## 安装

本版通过源码安装。当前安装脚本面向 Apple Silicon Mac 和 Ubuntu Desktop 24.04 LTS（amd64）。Mac 客户端的部署目标是 macOS 15，构建需要带 macOS 26 SDK 的 Xcode 或 Command Line Tools，以及 Python 3。Ubuntu 端需要 OpenSSH Server 和常规 GNOME 桌面依赖，包括系统 Python 的 PyGObject、D-Bus、curl、GnuPG 和 apt。

**在 Ubuntu 工作站**，用运行图形应用的账户打开终端，执行以下命令。

```sh
git clone https://github.com/yunfengsay/ubuntu-apps-for-mac.git
cd ubuntu-apps-for-mac
bash linux/install.sh
```

安装器从签名的软件源获取 Xpra、Xvfb 和 Cage，解包到该用户的 `~/.local/share/ubuntu-apps/`。安装结束时会输出可发现的桌面应用数量。

**在 Mac** 上先用终端连接一次工作站，核对主机指纹，确认 SSH 密钥或 SSH Agent 能完成登录。下面的 `workstation` 可以换成你的 SSH 配置别名或 `用户名@主机`。

```sh
ssh -o BatchMode=yes -o StrictHostKeyChecking=yes workstation true
git clone https://github.com/yunfengsay/ubuntu-apps-for-mac.git
cd ubuntu-apps-for-mac
bash install-mac.sh
open "$HOME/Applications/Ubuntu 应用.app"
```

首次打开时点 **连接设置**，填写主机或 SSH 别名。用户名和端口留空会沿用 OpenSSH 配置。macOS 首次访问局域网时可能请求授权，允许后按 **⌘R** 刷新。安装器验证下载校验和与 Xpra 原厂签名，并在本机编译和签名启动器。

## 使用

| 操作 | 入口 |
| --- | --- |
| 找应用 | 点击菜单栏的终端图标，选择「显示应用列表」，键入名称或关键词 |
| 打开 Ubuntu 默认终端 | 在启动器按 **⌘T**，或点击菜单栏的「打开终端」 |
| 在 Mac 终端里使用 Ubuntu shell | 按 **⇧⌘T**，或在菜单栏选择「用 Mac 终端连接」。使用系统「终端」的 SSH 连接，历史输出由 Mac 本地滚动 |
| 打开选中的应用 | **回车**或双击对应行；同名安装项会显示来源或桌面 ID |
| 用应用打开 Ubuntu 文件 | 选中应用，按 **⌘O**，输入 Ubuntu 文件的绝对路径 |
| 打开原生 Wayland 应用 | 选中应用，按 **⇧⌘W**；也可用 **⇧⌘O** 输入可执行文件路径 |
| 在 Finder 浏览 Ubuntu 文件夹 | 选择「Finder 文件…」，输入 Ubuntu 目录的绝对路径。使用完毕可在 Finder 或「连接」菜单推出 |
| 恢复上次的窗口 | 菜单栏选择「重新连接窗口」，或在启动器按 **⌘K** |
| 关闭当前 Ubuntu 图形窗口 | 在该窗口中按 **⌘W**。Ubuntu 应用会收到普通的窗口关闭请求，并可提示保存或取消 |
| 收起启动器 | **⌘W** 或点红色关闭按钮；菜单栏入口仍然可用 |
| 退出 | 启动器中按 **⌘Q**，或点菜单栏里的「退出 Ubuntu 应用」 |

应用目录在 Mac 按 SSH 主机、用户和端口缓存。再次打开时可以立即搜索。应用图标从 Ubuntu 桌面主题按需读取并缓存在 Mac，列表可见后即可打开应用。超过五分钟后再次打开列表会在后台刷新，也可以随时按 **⌘R**。查看列表与保留菜单栏入口均不会启动 Ubuntu 图形会话。第一次打开远程程序时，Mac 窗口客户端与 Ubuntu 图形服务同时准备。关闭最后一个远程窗口后，Ubuntu 图形会话会退出。退出启动器会断开连接，仍然打开的远程程序可以在下次连接后继续使用。

macOS 26 的导航区域使用 AppKit 的 Liquid Glass，旧系统和「减少透明度」设置使用系统材质。X11 应用通过 Xpra seamless 转发窗口，原生 Wayland 应用通过嵌套的 Cage 显示。需要物理显示器、特定 GPU 或桌面系统服务的应用取决于远端环境。Finder 共享使用 SFTP 与仅监听 Mac 回环接口的 WebDAV 挂载，macOS 可能另行请求网络宗卷权限。

Dock 和 **⌘Tab** 中的「Ubuntu 窗口」代表当前连接的 Linux 图形窗口，「Ubuntu 应用」是菜单栏启动器。打字时，客户端会在短时间内通过已有 SSH 隧道发送 Xpra 探测包，减少无线连接在两次按键之间进入省电状态的机会。停止打字约一秒后，额外探测自动结束。

同机测量中，2.1.0 首次打开终端窗口的中位数从 3.83 秒降至 2.38 秒。2.2.0 的远程终端按键更新中位数从 72 毫秒降至 46 毫秒，较慢的按键和滚动仍有明显等待。[测量方法、样本数与逐轮读数](docs/performance.md)

## 项目结构

| 路径 | 职责 |
| --- | --- |
| `mac/main.swift`、`PickerView.swift` | AppKit 应用目录、菜单栏、搜索、连接设置 |
| `mac/Workstation.swift`、`Connection.swift` | SSH 配置、按主机缓存目录、启动和恢复远程会话 |
| `mac/window-host.m`、`mac/viewer.py` | macOS 窗口应用身份、Xpra 客户端与输入处理 |
| `mac/FileShare.swift` | Finder 挂载与推出 |
| `linux/bridge.py`、`linux/xpra` | 发现已安装桌面应用，管理用户级显示和应用生命周期 |
| `artwork/render-icon.swift` | 生成应用图标的可编辑源文件 |

安装好依赖后，`bash build-mac.sh` 会重建 Mac 启动器和窗口组件。可通过 `UBUNTU_APP_OUTPUT` 指定启动器路径，通过 `UBUNTU_SIGN_IDENTITY` 选择自己的代码签名身份。窗口组件与 Xpra 一同安装在 `~/Library/Application Support/Ubuntu Apps/`。Mac 端运行日志位于 `~/Library/Logs/Ubuntu Apps/viewer.log`。

## 许可

启动器、桥接程序与图标按 **GNU GPL v2 或更新版本** 开源。依赖在安装时由各自项目提供，保留其原有许可。[项目许可](LICENSE) · [Xpra seamless](https://xpra-org.github.io/xpra/Usage/Seamless.html) · [Cage](https://github.com/cage-kiosk/cage) · [rclone](https://github.com/rclone/rclone)
