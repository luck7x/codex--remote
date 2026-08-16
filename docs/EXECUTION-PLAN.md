# 个人远程终端：当前执行范围

## 目标

手机通过 Tailscale HTTPS/WSS 连接 Windows 或 Apple Silicon macOS 电脑上的 ttyd，看到电脑真实 shell/Codex 终端输出，并通过手机输入控制同一个 ttyd 会话。Windows 当前已正式验收；macOS 使用客户自己的 Tailscale 账号和 Tailnet，先通过引导包交付。

## 架构

```text
手机浏览器
  -> Tailscale Serve（Tailnet only HTTPS/WSS）
  -> /                     -> 127.0.0.1:7681 根 ttyd
  -> /api                  -> 127.0.0.1:7690 会话管理 API
  -> /sessions/<id>        -> 独立 ttyd + 平台 shell PTY
  -> Codex CLI
```

电脑端是真实终端；手机端只是展示和输入层。不实现第二套终端，不解析 Codex 协议，不调用 Orca/Paseo 成品平台。

## 手机交互

模块位置：`web/mobile-terminal/`

- 单行输入框使用手机系统键盘；
- 有文字时第一次回车只写入终端当前命令行；
- 输入框为空时第二次回车才发送真正的 Enter；
- 快捷键：Esc、Ctrl+C、Ctrl+V、Tab、上/下/左/右；
- Ctrl+V 只把剪贴板放入输入框，不自动执行；
- 保留唯一 viewport，移动层不替换 ttyd/xterm.js 渲染核心。

## 会话边界

根 ttyd 与会话管理器创建的每个条目都对应真实电脑端 ttyd/平台 shell PTY。侧边栏可创建、命名、指定绝对工作目录、改名、切换和关闭会话；同页持久 ttyd 视图避免顶层刷新，地址栏固定根路径。红绿状态直接来自各 xterm 收到的 Codex TUI 原生标题 spinner：活动 turn 为绿，完成/等待/空闲为红。网页仍无法发现或接管任意外部 Terminal/Codex 窗口；工作目录由电脑端按平台路径规则校验。

## 安全边界

- ttyd 和会话 API 只监听 `127.0.0.1`；
- Tailscale Serve 只在 Tailnet 暴露；
- 正式认证使用 Serve 注入的 `Tailscale-User-Login`；
- 不使用公网服务器、云端中继或长期密码 URL；
- 普通 WebSocket 重连不等于 PTY/Codex 会话恢复。

## 当前阶段

- 已通过：本机 ttyd/PowerShell、Tailscale Serve、桌面 HTTPS/WSS、Android Chrome 中文输入和 Codex CLI 基线；
- 已实现：精简的手机单行两段式输入、快捷键、电脑端并发会话 API、真实多 PTY 的 Codex 会话侧边栏、新会话自动启动 Codex 和 PowerShell 手动启停命令；
- 已验收：正式 Tailnet 浏览器创建中文路径会话后自动进入 Codex、精简界面文案、WSS/PTY 命令输出、稳定根 URL、失效路由 fallback、无离站提示同页双向切换、缓冲区保留、真实 Codex turn spinner 红绿转换、关闭清理与管理器启停；
- P6 已实现首版源码入口：macOS arm64 引导脚本、POSIX 路径/状态目录、zsh、LaunchAgent、Tailscale 官方登录等待和动态 Serve URL 读取；
- P6 尚未实机验收：macOS Tailscale System Extension、Homebrew arm64 ttyd、LaunchAgent、Codex TUI 和 Apple Silicon WSS；
- 默认不做：WSL/tmux 持久会话，除非明确要求断线后恢复同一 Codex 会话。

## 文件规则

当前工作树只保留运行源码、配置、必要文档和项目记忆。测试源码、浏览器截图、测试 JSON、临时日志和构建结果不作为项目文件保留；如需追溯，使用 Git 历史提交。
