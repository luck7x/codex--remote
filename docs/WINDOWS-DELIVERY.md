# Windows PowerShell 交付说明

## 支持范围

- Windows 10/11；
- 不需要 WSL；
- 使用 Windows PowerShell 完成首次引导，安装后使用 PowerShell 7；
- 需要 Microsoft `winget`（由“应用安装程序”提供）；
- 电脑和手机需要登录同一 Tailscale Tailnet，或具备对应访问权限。

## 第一次拉取

打开 PowerShell：

```powershell
winget install --id Git.Git -e --source winget
```

关闭并重新打开 PowerShell，然后运行：

```powershell
git clone https://github.com/luck7x/codex--remote.git
cd codex--remote
powershell -ExecutionPolicy Bypass -File .\Setup-RemoteCodex-Windows.ps1
```

安装脚本会检查或安装：

- PowerShell 7；
- Python 3.12；
- ttyd；
- Tailscale；
- OpenAI Codex CLI。

Tailscale 和 OpenAI 账号只在官方客户端或浏览器中登录。脚本不会读取或保存密码、Cookie、Token 或 Auth Key。

根据提示输入 Windows 绝对工作目录，例如：

```text
D:\work\project
C:\Users\customer\Documents\project
```

不要在 Windows 中输入 `/Users/...` 形式的 macOS 路径。

## 日常使用

```powershell
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Start-RemoteCodex-Windows.ps1
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Status-RemoteCodex-Windows.ps1
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Stop-RemoteCodex-Windows.ps1
```

`Status` 输出中的 `url` 是客户自己的 Tailnet HTTPS 地址。手机登录同一 Tailnet 后打开该地址。

## 更新

先停止服务，再拉取更新并重新运行安装：

```powershell
pwsh -NoLogo -NoProfile -ExecutionPolicy Bypass -File .\Stop-RemoteCodex-Windows.ps1
git pull --ff-only
powershell -ExecutionPolicy Bypass -File .\Setup-RemoteCodex-Windows.ps1
```

重新运行 Setup 会安全停止该项目登记的根 ttyd 和会话管理器，然后按当前路径重新生成页面和启动服务。

## 状态目录

```text
%LOCALAPPDATA%\remote-terminal-agent\
├── windows-host.config.json
├── session-manager.state.json
├── sessions.json
└── ttyd-mobile-index.html
```

这些文件不能提交到 Git。配置只保存可执行文件路径、工作目录、端口和受管 PID，不保存客户密码。

## 常见问题

### 没有 winget

从 Microsoft Store 安装或更新“应用安装程序”，重新打开 PowerShell后再运行 Setup。

### 执行策略阻止脚本

只对当前命令使用 Bypass：

```powershell
powershell -ExecutionPolicy Bypass -File .\Setup-RemoteCodex-Windows.ps1
```

不需要永久修改系统执行策略。

### Tailscale 尚未登录

```powershell
tailscale status --json
tailscale up
```

完成官方网页登录后重新运行 Setup。

### 端口 7681 或 7690 已被占用

安装器会拒绝覆盖未知进程。先确认占用者，不要按端口模糊结束进程：

```powershell
Get-NetTCPConnection -LocalPort 7681,7690 -State Listen
Get-CimInstance Win32_Process -Filter "ProcessId=<PID>"
```

### Tailscale Serve 路径被占用

安装器不会覆盖客户已有的其他根 Serve 服务。先检查：

```powershell
tailscale serve status --json
```

由客户确认现有配置后再处理，不要直接执行 `tailscale serve reset`。
