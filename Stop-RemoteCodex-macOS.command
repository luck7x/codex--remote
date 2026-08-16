#!/bin/bash
set -euo pipefail

STATE_DIR="$HOME/Library/Application Support/RemoteCodex"
HOST="$STATE_DIR/app/macos-host.py"
PYTHON="$(command -v python3 2>/dev/null || true)"
[[ -n "$PYTHON" && -x "$PYTHON" ]] || PYTHON="/opt/homebrew/bin/python3"
[[ -x "$PYTHON" ]] || { echo "未找到 Python，请重新运行 Setup-RemoteCodex-macOS.command。" >&2; exit 1; }
[[ -f "$HOST" ]] || { echo "尚未安装 Remote Codex Host。" >&2; exit 1; }

"$PYTHON" "$HOST" stop --disable-serve
read -r -p "按 Enter 关闭…" _
