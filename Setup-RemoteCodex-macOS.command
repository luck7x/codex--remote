#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TAILSCALE_PKG_URL="https://pkgs.tailscale.com/stable/Tailscale-latest-macos.pkg"
CODEX_INSTALL_URL="https://chatgpt.com/codex/install.sh"

pause_on_error() {
  local code=$?
  if [[ $code -ne 0 ]]; then
    printf '\n安装未完成。请保留上方错误信息并联系交付方。\n'
    read -r -p "按 Enter 关闭…" _
  fi
}
trap pause_on_error EXIT

step() {
  printf '\n\033[1;36m==> %s\033[0m\n' "$1"
}

require_platform() {
  [[ "$(uname -s)" == "Darwin" ]] || { echo "该安装入口只能在 macOS 上运行。" >&2; exit 1; }
  [[ "$(uname -m)" == "arm64" ]] || { echo "当前交付包仅支持 Apple Silicon。" >&2; exit 1; }
  local major
  major="$(sw_vers -productVersion | cut -d. -f1)"
  [[ "$major" -ge 12 ]] || { echo "需要 macOS Monterey 12 或更高版本。" >&2; exit 1; }
}

find_tailscale() {
  local candidate
  for candidate in \
    "$(command -v tailscale 2>/dev/null || true)" \
    "/Applications/Tailscale.app/Contents/MacOS/Tailscale" \
    "/opt/homebrew/bin/tailscale"; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

install_tailscale_if_needed() {
  if find_tailscale >/dev/null; then
    return
  fi
  step "安装 Tailscale 官方客户端"
  local package="${TMPDIR:-/tmp}/Tailscale-latest-macos.pkg"
  curl -fL "$TAILSCALE_PKG_URL" -o "$package"
  open "$package"
  echo "请在系统安装器中完成 Tailscale 安装和网络扩展授权。程序会自动等待。"
  for _ in $(seq 1 600); do
    if find_tailscale >/dev/null; then
      return
    fi
    sleep 1
  done
  echo "等待 Tailscale 安装超时。" >&2
  exit 1
}

ensure_command_line_tools() {
  if xcode-select -p >/dev/null 2>&1; then
    return
  fi
  step "安装 Apple 命令行工具"
  xcode-select --install >/dev/null 2>&1 || true
  echo "请在系统窗口完成安装，然后回到这里。"
  read -r -p "安装完成后按 Enter 继续…" _
  xcode-select -p >/dev/null 2>&1 || { echo "尚未安装 Apple 命令行工具。" >&2; exit 1; }
}

ensure_homebrew() {
  local brew_path
  brew_path="$(command -v brew 2>/dev/null || true)"
  if [[ -z "$brew_path" && -x /opt/homebrew/bin/brew ]]; then
    brew_path=/opt/homebrew/bin/brew
  fi
  if [[ -z "$brew_path" ]]; then
    step "安装 Homebrew 依赖管理器"
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    brew_path=/opt/homebrew/bin/brew
  fi
  [[ -x "$brew_path" ]] || { echo "Homebrew 安装失败。" >&2; exit 1; }
  eval "$("$brew_path" shellenv)"
  BREW_PATH="$brew_path"
}

find_codex() {
  local candidate
  for candidate in \
    "$(command -v codex 2>/dev/null || true)" \
    "/opt/homebrew/bin/codex" \
    "$HOME/.local/bin/codex" \
    "$HOME/.codex/bin/codex" \
    "$HOME/bin/codex"; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

ensure_codex() {
  if ! find_codex >/dev/null; then
    step "安装 OpenAI Codex CLI"
    curl -fsSL "$CODEX_INSTALL_URL" | sh
  fi
  local codex_path
  codex_path="$(find_codex)" || { echo "Codex 安装完成后仍未找到可执行文件。" >&2; exit 1; }
  "$codex_path" --version
  if ! "$codex_path" login status >/dev/null 2>&1; then
    step "登录 Codex"
    echo "接下来使用 OpenAI 官方登录流程；本程序不会读取账号或密码。"
    "$codex_path" login
  fi
  "$codex_path" login status >/dev/null 2>&1 || { echo "Codex 尚未登录。" >&2; exit 1; }
  CODEX_PATH="$codex_path"
}

wait_for_tailscale_login() {
  local tailscale="$1"
  open -a Tailscale >/dev/null 2>&1 || true
  local status
  status="$("$tailscale" status --json 2>/dev/null || true)"
  if ! grep -Eq '"BackendState"[[:space:]]*:[[:space:]]*"Running"' <<<"$status"; then
    step "登录客户自己的 Tailscale"
    echo "请在 Tailscale 官方客户端或浏览器中登录。本程序不会读取账号或密码。"
    "$tailscale" up || true
    for _ in $(seq 1 300); do
      status="$("$tailscale" status --json 2>/dev/null || true)"
      if grep -Eq '"BackendState"[[:space:]]*:[[:space:]]*"Running"' <<<"$status"; then
        break
      fi
      sleep 2
    done
  fi
  grep -Eq '"BackendState"[[:space:]]*:[[:space:]]*"Running"' <<<"$status" || {
    echo "等待 Tailscale 登录超时。" >&2
    exit 1
  }
}

choose_workdir() {
  local selected
  if selected="$(osascript -e 'POSIX path of (choose folder with prompt "请选择 Codex 默认工作目录")' 2>/dev/null)"; then
    if [[ "$selected" != "/" ]]; then
      selected="${selected%/}"
    fi
  else
    selected="$HOME"
  fi
  [[ -d "$selected" ]] || { echo "工作目录不存在：$selected" >&2; exit 1; }
  printf '%s\n' "$selected"
}

require_platform
install_tailscale_if_needed
ensure_command_line_tools
ensure_homebrew
BREW="$BREW_PATH"

step "安装本地运行依赖"
"$BREW" install python ttyd
PYTHON="$(command -v python3)"
TTYD="$("$BREW" --prefix ttyd)/bin/ttyd"
[[ -x "$PYTHON" && -x "$TTYD" ]] || { echo "未找到 Python 或 ttyd。" >&2; exit 1; }

TAILSCALE="$(find_tailscale)"
wait_for_tailscale_login "$TAILSCALE"
ensure_codex
CODEX="$CODEX_PATH"
WORKDIR="$(choose_workdir)"

step "安装并启动 Remote Codex Host"
"$PYTHON" "$SCRIPT_DIR/scripts/macos-host.py" install \
  --workdir "$WORKDIR" \
  --ttyd "$TTYD" \
  --python "$PYTHON" \
  --tailscale "$TAILSCALE" \
  --codex "$CODEX"

step "配置客户 Tailnet 的 HTTPS 地址"
RESULT=""
for attempt in 1 2 3; do
  if RESULT="$("$PYTHON" "$SCRIPT_DIR/scripts/macos-host.py" configure)"; then
    break
  fi
  if [[ "$attempt" -lt 3 ]]; then
    echo "如果 Tailscale 打开了 HTTPS/Serve 官方授权页面，请完成授权。"
    read -r -p "授权完成后按 Enter 重试…" _
  fi
done
[[ -n "$RESULT" ]] || { echo "Tailscale Serve 配置失败。" >&2; exit 1; }

ACCOUNT="$(printf '%s' "$RESULT" | "$PYTHON" -c 'import json,sys; print(json.load(sys.stdin).get("account", ""))')"
URL="$(printf '%s' "$RESULT" | "$PYTHON" -c 'import json,sys; print(json.load(sys.stdin).get("url", ""))')"

printf '\n\033[1;32mRemote Codex 已启动。\033[0m\n'
[[ -n "$ACCOUNT" ]] && printf 'Tailscale 账号：%s\n' "$ACCOUNT"
printf '工作目录：%s\n' "$WORKDIR"
if [[ -n "$URL" ]]; then
  printf '访问地址：%s\n' "$URL"
  open "$URL" >/dev/null 2>&1 || true
else
  echo "服务已运行，但暂未读取到 HTTPS 地址；请查看 Tailscale Serve 状态。"
fi
printf '以后可运行：%s scripts/macos-host.py status\n' "$PYTHON"
read -r -p "按 Enter 关闭安装窗口…" _
