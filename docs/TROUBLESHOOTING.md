# 排障、回滚与卸载

## macOS Apple Silicon 首次安装

运行 `Setup-RemoteCodex-macOS.command` 后，客户必须在 Tailscale 官方客户端或浏览器中完成自己的账号登录；程序只轮询 `tailscale status --json`，不会接收密码。若尚未安装 Tailscale，先完成官方 `.pkg` 和网络扩展授权。

常见本机检查：

```shell
tailscale status --json
/Applications/Tailscale.app/Contents/MacOS/Tailscale serve status --json
/opt/homebrew/bin/ttyd --version
codex --version
codex login status
```

如果服务已安装但没有启动：

```text
Start-RemoteCodex-macOS.command
```

如果客户取消了文件夹选择，安装器会使用 `$HOME`；重新安装可以再次选择工作目录。Mac 工作目录必须使用 `/Users/...` 或 `/Volumes/...`，不能填写 `C:\Users\...`。

## macOS Tailscale / Serve 无法访问

1. 确认 Mac 和手机登录同一 Tailnet，或客户已向手机账号授予访问权限。
2. 确认 `BackendState` 为 `Running`，且 Tailscale 设备在线。
3. 如果首次启用 HTTPS/Serve，完成 Tailscale 官方授权页面后，在安装窗口重试。
4. 访问地址必须使用安装器输出的客户动态 `*.ts.net` 地址，不能使用开发机地址。
5. 如果 `/`、`/api` 或 `/sessions` 已被其他 Serve 配置占用，安装器会拒绝覆盖；先由客户确认现有 Serve 配置。
6. 不要让 ttyd 或会话 API 监听 `0.0.0.0`，不要使用公网中继。

## Tailscale / Serve 无法访问

1. 确认电脑和手机登录同一 Tailnet。
2. 运行 `tailscale status`、`tailscale ip -4`、`tailscale serve status`。
3. Serve 应为 Tailnet only，并代理到 `http://127.0.0.1:7681`。
4. 不要让 ttyd 监听 `0.0.0.0`，不要使用公网中继。

## ttyd 无法访问

```powershell
Get-NetTCPConnection -LocalPort 7681 -State Listen
Get-CimInstance Win32_Process -Filter "ProcessId=<OwningProcess>"
```

- 监听地址必须是 `127.0.0.1`；
- 正式 ttyd 使用 `-H Tailscale-User-Login`；
- 监听存在不等于 HTTP 健康。当前项目不自动接管或重启不属于本项目登记的 ttyd；
- 核对 PID、可执行路径和命令行后再手动重启，不要按端口模糊杀进程。

## 手机输入

- 输入框有文字时，第一次回车只写入终端当前命令行；
- 输入框为空时，第二次回车才发送真正的 Enter；
- `Ctrl+V` 只读取剪贴板到输入框，无法读取时可长按输入框粘贴；
- `Esc`、`Ctrl+C`、`Tab`、方向键直接发送到当前 ttyd PTY；
- 中文输入法组词时，页面不会拦截正在 composing 的 Enter；
- 页面主体是电脑 ttyd 的真实输出，不是手机端另一个终端。

## 会话管理器

启用并查看状态：

```powershell
pwsh -NoLogo -NoProfile -NonInteractive -File scripts/session-manager.ps1 -Command start
pwsh -NoLogo -NoProfile -NonInteractive -File scripts/session-manager.ps1 -Command status
```

正常状态应满足：

- `127.0.0.1:7690` 只有一个监听 PID；
- `tailscale serve status` 包含 `/api`；
- `https://<device>.<tailnet>.ts.net/api/health` 返回 `ok: true`；
- 每个管理会话有独立 `/sessions/<id>` 路由和 ttyd PID；
- 点击“新建 Codex 会话”后，页面在 xterm 就绪时自动发送一次 `codex` 和 Enter，无需手动启动；
- Codex 空闲、turn 完成或等待用户时显示红色“Codex 空闲”；
- Codex TUI 原生标题 spinner 出现时立即显示绿色“Codex 执行中”，spinner 停止并稳定约 0.7 秒后恢复红色。

会话切换通过同页持久 ttyd 视图完成，地址栏保持 `/`，不应出现“离开网站并刷新”的浏览器提示；首次打开某个会话需要加载其 ttyd 页面，之后来回切换会保留该终端缓冲区。失效的 `/sessions/<id>/` URL 由 fallback 自动重定向到根页。

如果网页显示“会话管理器未启用”，先运行上面的 `start`。如果状态文件陈旧，重复执行 `start` 会依据健康 API 和本项目服务命令行重新收敛到唯一实例。

安全停止：

```powershell
pwsh -NoLogo -NoProfile -NonInteractive -File scripts/session-manager.ps1 -Command stop
```

该命令只关闭由本管理器登记的 ttyd，会保留根 `7681` ttyd。浏览器仍不能自动发现或接管任意外部 Windows Terminal/Codex 窗口。

## WebSocket / 手机断线

自动重连不等于恢复原 PTY 或 Codex 会话。若必须断线后继续并重新附着同一会话，再单独启用 WSL/tmux 并验收。

## 回滚

```powershell
git status --short
git log --oneline -5
git restore --source=<已确认提交> -- <明确文件>
```

当前输入模块位于 `web/mobile-terminal/`。旧的 Orca 研究实现保留在 Git 历史提交中，不作为当前运行模块。

## 卸载

- 核对 PID 后停止 ttyd，确认 `7681` 不再监听；
- 需要移除 Serve 时，在用户确认后执行 `tailscale serve reset`；
- 删除项目或构建产物前优先使用 Git 归档/回滚，避免误删用户文件；
- Tailscale 和 ttyd 是独立系统组件，不由本项目自动卸载。
