# Remote Codex

手机通过 Tailscale HTTPS/WSS 连接 Windows 或 Apple Silicon macOS 电脑上的 ttyd，电脑端运行真实 shell/Codex 会话，手机端只做展示和输入控制。

## 架构

```text
手机浏览器
   │ HTTPS/WSS
Tailscale Serve（Tailnet only）
   │ http://127.0.0.1:7681
电脑 ttyd + xterm.js
   │
PowerShell / Codex CLI
```

电脑端是唯一真实终端；手机端不创建第二个终端、不解析 Codex，也不接管任意外部 Terminal 窗口。

## 访问地址

安装脚本会根据电脑当前登录的 Tailnet 动态输出类似下面的地址：

```text
https://your-device.your-tailnet.ts.net/
```

- Serve 代理到 `http://127.0.0.1:7681`；
- ttyd 只监听 `127.0.0.1`；
- 正式认证由 Serve 注入 `Tailscale-User-Login`；
- 不要把 ttyd 改为监听 `0.0.0.0`；
- 不要把真实客户 Tailnet 域名提交到 Git。

## Windows PowerShell 快速安装

不需要 WSL。支持 Windows 10/11，初始机器需要 Microsoft `winget`。首次拉取前，在 PowerShell 中运行：

```powershell
winget install --id Git.Git -e --source winget
```

关闭并重新打开 PowerShell，然后运行：

```powershell
git clone https://github.com/luck7x/codex--remote.git
cd codex--remote
powershell -ExecutionPolicy Bypass -File .\Setup-RemoteCodex-Windows.ps1
```

安装脚本会检查或安装 PowerShell 7、Python、ttyd、Tailscale 和 Codex；Tailscale/OpenAI 账号只在官方登录流程中输入。根据提示填写 Windows 绝对工作目录，例如 `D:\\work\\project`。安装完成后，手机登录同一 Tailnet 并打开脚本输出的动态 HTTPS 地址。

日常启停：

```powershell
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Start-RemoteCodex-Windows.ps1
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Status-RemoteCodex-Windows.ps1
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Stop-RemoteCodex-Windows.ps1
```

## macOS Apple Silicon 交付入口

当前 Windows 正式链路之外，P6 提供 Apple Silicon 客户的引导交付入口：`Setup-RemoteCodex-macOS.command`。它会检测并安装 Tailscale、Homebrew/Python/ttyd，调用 OpenAI 官方 Codex 安装和登录流程，并等待客户在 Tailscale 官方界面登录自己的账号；程序不读取或保存客户凭据。登录成功后，LaunchAgent 使用客户自己的 Tailnet 动态配置 Serve 地址。

Mac 使用 `/Users/...`、`/Volumes/...` 等 POSIX 工作目录，默认状态目录为 `~/Library/Application Support/RemoteCodex`，shell 为 `/bin/zsh`。Windows 的 PowerShell、盘符、`.exe` 和进程树实现不用于 Mac。完整步骤、停止/卸载和实机验证边界见 [`docs/MACOS-DELIVERY.md`](docs/MACOS-DELIVERY.md)。

Mac 交付包构建命令：

```powershell
python scripts/build-macos-delivery.py --output "$env:TEMP\\RemoteCodex-macOS-Apple-Silicon.zip"
```

检查状态：

```powershell
Get-NetTCPConnection -LocalPort 7681 -State Listen
tailscale serve status
```

## 手机输入

`web/mobile-terminal/composer.js` 和 `web/mobile-terminal/composer.css` 是唯一的手机输入模块：

- 底部单行输入框，使用手机系统键盘输入；界面只显示简洁占位符和 `↵` 按钮；
- 输入框有文字时，第一次回车或点击 `↵` 只写入当前命令行，不附加 Enter；
- 输入框清空后，再按一次回车或点击 `↵` 才执行当前命令；
- 快捷键：`Esc`、`Ctrl+C`、`Tab`、上/下/左/右方向键；
- `Ctrl+V` 把手机剪贴板放入输入框，不自动执行；
- 输入内容中的换行、Tab 和控制字符会被处理，避免首次写入误执行。

重新生成 ttyd 页面：

```powershell
pwsh -NoLogo -NoProfile -NonInteractive `
  -File scripts/build-mobile-terminal-index.ps1 `
  -OutputPath "$env:LOCALAPPDATA\remote-terminal-agent\ttyd-mobile-index.html" `
  -WorkingDirectory $env:USERPROFILE
```

生成器只注入唯一 viewport、手机输入模块和会话侧边栏，不替换 ttyd/xterm.js。

## 会话侧边栏

侧边栏由电脑端会话管理器提供真实数据。每个条目对应一套独立的 ttyd / PowerShell PTY，包含自定义名称、绝对工作目录、当前选中状态和访问路径。用户可以在浏览器中创建、改名、关闭并来回切换会话。新建 Codex 会话时，页面会在 xterm 就绪后自动启动 Codex，无需先进入 PowerShell 手动输入命令。切换使用同页持久 ttyd 视图，不进行顶层页面导航；地址栏始终保持稳定根路径 `/`，已经打开的终端缓冲区也会保留。

状态只使用两种颜色，直接复用 Codex TUI 写入 xterm 的原生活动信号：

- 绿色“Codex 执行中”：xterm 标题收到 Codex 的盲文 spinner 帧；
- 红色“Codex 空闲”：spinner 停止并稳定，包含 turn 完成、尚未开始和等待用户的情况。

Codex 的 BEL/OSC 9 完成通知只作辅助，因为它受终端焦点和通知配置影响；不安装 hooks，也不把 Codex 进程存在误当成正在执行任务。

根目录 `/` 是原有真实终端；管理器创建的会话挂载在 `/sessions/<id>/`。同页视图仍直接加载这些 ttyd 页面，终端 HTML、WebSocket、ANSI 和 PTY 全部由 ttyd/xterm.js 处理。管理器还提供 `/sessions` fallback，失效的旧会话 URL 会回到根页而不是 404。

### 手动启用

在项目根目录运行：

```powershell
pwsh -NoLogo -NoProfile -NonInteractive `
  -File scripts/session-manager.ps1 `
  -Command start
```

这是用户需要的正式启用命令。它会：

1. 启动只监听 `127.0.0.1:7690` 的并发会话 API；
2. 在 Tailscale Serve 中添加 Tailnet-only `/api` 路由；
3. 让网页“新建 Codex 会话”创建真实 ttyd/PowerShell PTY，并在 xterm 就绪后自动启动 Codex；
4. 为每个新会话添加 `/sessions/<id>` HTTPS/WSS 路由。

查看状态或停止：

```powershell
pwsh -NoLogo -NoProfile -NonInteractive -File scripts/session-manager.ps1 -Command status
pwsh -NoLogo -NoProfile -NonInteractive -File scripts/session-manager.ps1 -Command stop
```

`start` 可以重复执行；已经启用时会返回同一服务 PID。`stop` 会关闭管理器创建的会话并移除对应 Serve 路由，不会终止原有根 ttyd。

### 设计依据

- Orca 的可折叠侧边栏使用真实 workspace/session 标识进行路由，不把路径收藏误当作会话。
- Agent Terminal 由电脑端项目、tab、cwd、PID 和 agent 事件驱动状态展示。
- [OpenAI Advanced Configuration](https://developers.openai.com/codex/config-advanced) 说明 `notify` 当前只支持 `agent-turn-complete`，无法单独提供 turn 开始信号。
- [Codex TUI 官方源码](https://github.com/openai/codex/blob/636e505c5cd809bdce37314f77130ffb4e45c46b/codex-rs/tui/src/chatwidget/status_surfaces.rs#L18-L31) 定义了活动期间的 `⠋…⠏` terminal-title spinner；本项目直接监听 xterm 的 `onTitleChange`，任务完成后静态标题和 BEL 都会收敛到红色，并把 Action Required/等待用户归入红色空闲态。

浏览器不能接管任意已经打开的 Windows Terminal；侧边栏只管理根 ttyd 或本会话管理器明确登记的真实终端。

## 当前实现范围

Windows 已验收范围支持一个原有根会话和任意多个由管理器创建的 Codex 会话，每个新会话由真实 ttyd/PowerShell PTY 承载并自动启动 Codex。Apple Silicon 引导版复用同一会话 API 和前端，改用 `/bin/zsh`、POSIX 路径、LaunchAgent 和客户动态 Tailnet 地址；会话登记服务仍由 Python 标准库提供并发本地 HTTP API，不引入第二套终端渲染器。Mac 源码入口已完成，但必须通过 Apple Silicon 实机验收后才能标记为正式交付。

## 安全边界

- ttyd 只绑定 `127.0.0.1`，Serve 只在 Tailnet 暴露；
- 不把密码、Token 或身份头放入 Git、URL、日志或二维码；
- 网页只发送终端字节，不解析 Codex 协议；
- WebSocket 重连不等于恢复原 PTY；需要持久会话时再单独引入 tmux。

## 文档

- `docs/EXECUTION-PLAN.md`：精简执行范围
- `docs/TROUBLESHOOTING.md`：排障、回滚和卸载
- `docs/WINDOWS-DELIVERY.md`：无 WSL 的 Windows PowerShell 拉取、安装、更新和排障
- `docs/MACOS-DELIVERY.md`：Apple Silicon 安装、登录、动态 Tailnet 和实机验收
- `THIRD-PARTY-LICENSES.md`：当前依赖许可证
