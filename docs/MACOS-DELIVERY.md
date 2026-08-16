# macOS Apple Silicon 交付说明

## 支持范围

当前交付包面向 Apple Silicon，要求 macOS Monterey 12 或更高版本。Windows 正式链路保持不变；macOS 包使用 `/bin/zsh`、POSIX 路径、LaunchAgent 和客户自己的 Tailscale Tailnet。

该包是可双击运行的引导版，不是已签名、已 notarize 的 `.app`。首次打开 `.command` 时，macOS 可能要求在 Finder 中右键选择“打开”。

## 客户需要准备

- 可访问互联网；
- 自己的 Tailscale 账号和 Tailnet；
- 可用于 Codex 的 ChatGPT 账号或既有 Codex 登录；
- 安装 Tailscale、Apple 命令行工具和 Homebrew 时所需的 macOS 管理员授权。

账号密码只输入 Tailscale 和 OpenAI 官方界面。Remote Codex 不读取、不保存也不传递这些凭据。

## 安装

1. 解压 `RemoteCodex-macOS-Apple-Silicon.zip`。
2. 双击 `Setup-RemoteCodex-macOS.command`。
3. 如果尚未安装 Tailscale，完成官方 `.pkg` 安装和网络扩展授权。
4. 在 Tailscale 官方客户端或浏览器中登录自己的账号。
5. 如有提示，在 OpenAI 官方流程中登录 Codex。
6. 在 macOS 文件夹选择器中选择默认工作目录。
7. 如果 Tailscale 首次要求启用 HTTPS/Serve，在官方页面批准后返回安装窗口重试。

安装成功后会显示当前 Tailscale 账号、实际工作目录和客户 Tailnet 下的动态 HTTPS 地址。客户手机也必须登录同一 Tailnet或被授予访问权限。

## 日常使用

- `Start-RemoteCodex-macOS.command`：启动本地服务并恢复 Tailscale Serve 路由。
- `Status-RemoteCodex-macOS.command`：显示根服务、会话管理器和访问地址状态。
- `Stop-RemoteCodex-macOS.command`：停止服务并只关闭 Remote Codex 使用的 Serve 路径。

服务还会通过用户级 LaunchAgent 在登录 macOS 后启动。所有本地 HTTP 服务只监听 `127.0.0.1`。

## 本机目录

```text
~/Library/Application Support/RemoteCodex/
├── app/
├── config.json
├── logs/
├── sessions.json
└── ttyd-mobile-index.html
```

LaunchAgent 位于：

```text
~/Library/LaunchAgents/com.remote-codex.root.plist
~/Library/LaunchAgents/com.remote-codex.sessions.plist
```

路径由平台 API 和参数数组传递，不使用 Windows 盘符或反斜杠。安装与验收必须覆盖空格、中文、Unicode 和 `/Volumes/...` 外置磁盘路径。

## 安全边界

- Tailscale、会话 API 和 ttyd 的账号/流量边界仍由客户 Tailnet 控制。
- 程序不会写入 Tailscale Auth Key、OpenAI API Key、密码或浏览器 Cookie。
- 如果 `/`、`/api` 或 `/sessions` 已被客户其他 Tailscale Serve 服务占用，安装器会拒绝覆盖。
- 停止脚本不会执行 `tailscale serve reset`，避免删除客户其他 Serve 配置。

## 卸载

先运行 `Stop-RemoteCodex-macOS.command`。随后在 Finder 中将以下项目移入废纸篓：

```text
~/Library/Application Support/RemoteCodex
~/Library/LaunchAgents/com.remote-codex.root.plist
~/Library/LaunchAgents/com.remote-codex.sessions.plist
```

Tailscale、Homebrew、Python、ttyd 和 Codex 是独立组件，不由本项目静默卸载。

## 构建交付 ZIP

在项目根目录运行：

```powershell
python scripts/build-macos-delivery.py --output "$env:TEMP\RemoteCodex-macOS-Apple-Silicon.zip"
```

构建器保留 `.command` 的 Unix 可执行位并输出 SHA256。交付 ZIP、截图、测试脚本和诊断结果不要写入项目树。

## 尚需实机验证

Windows 环境只能执行 Python/JavaScript 静态与回归检查，不能验证以下 macOS 行为：

- Tailscale System Extension 和官方登录；
- `/Applications/Tailscale.app` CLI；
- Homebrew arm64 的 ttyd；
- launchd/LaunchAgent；
- POSIX 进程组终止；
- Apple Silicon 上的 Codex TUI、WSS 和标题 spinner。

正式交付前必须在 Apple Silicon 真机完整运行一次安装、登录、创建会话、中文/空格路径、切换、关闭、重启恢复和手机访问验收。
