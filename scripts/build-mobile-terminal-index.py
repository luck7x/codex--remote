#!/usr/bin/env python3
from __future__ import annotations

import argparse
import os
import re
import signal
import socket
import subprocess
import time
import urllib.request
from pathlib import Path


def existing_file(value: str, label: str) -> Path:
    path = Path(value).expanduser().resolve()
    if not path.is_file():
        raise RuntimeError(f"{label}不存在：{path}")
    return path


def existing_directory(value: str, label: str) -> Path:
    path = Path(value).expanduser().resolve()
    if not path.is_dir():
        raise RuntimeError(f"{label}不存在：{path}")
    return path


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        return int(listener.getsockname()[1])


def fetch_html(port: int, process: subprocess.Popen[bytes]) -> str:
    request = urllib.request.Request(f"http://127.0.0.1:{port}/")
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        if process.poll() is not None:
            detail = (process.stderr.read() if process.stderr else b"").decode("utf-8", "replace").strip()
            raise RuntimeError(f"临时 ttyd 提前退出，代码 {process.returncode}：{detail}")
        try:
            with urllib.request.urlopen(request, timeout=2) as response:
                if response.status == 200:
                    return response.read().decode("utf-8")
        except OSError:
            time.sleep(0.1)
    raise RuntimeError("等待临时 ttyd 页面超时。")


def inject_assets(native_html: str, project_root: Path, auto_start_root: bool) -> str:
    assets = [
        project_root / "web" / "mobile-terminal" / "composer.css",
        project_root / "web" / "mobile-terminal" / "session-sidebar.css",
        project_root / "web" / "mobile-terminal" / "composer.js",
        project_root / "web" / "mobile-terminal" / "session-sidebar.js",
    ]
    for path in assets:
        if not path.is_file():
            raise RuntimeError(f"缺少移动端资源：{path}")

    composer_css, sidebar_css, composer_js, sidebar_js = [
        path.read_text(encoding="utf-8") for path in assets
    ]
    viewport = '<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">'
    viewport_pattern = re.compile(r"<meta[^>]+name=[\"']viewport[\"'][^>]*>", re.IGNORECASE)
    if viewport_pattern.search(native_html):
        enhanced = viewport_pattern.sub(viewport, native_html)
    else:
        enhanced = native_html.replace("<head>", f"<head>\n{viewport}", 1)

    root_meta = '\n<meta name="remote-codex-auto-start-root" content="true">' if auto_start_root else ""
    styles = (
        f'{root_meta}\n<style id="ttyd-mobile-composer-style">\n{composer_css}\n</style>\n'
        f'<style id="ttyd-mobile-session-sidebar-style">\n{sidebar_css}\n</style>\n'
    )
    scripts = (
        f'\n<script id="ttyd-mobile-composer-script">\n{composer_js}\n</script>\n'
        f'<script id="ttyd-mobile-session-sidebar-script">\n{sidebar_js}\n</script>\n'
    )
    enhanced = enhanced.replace("</head>", f"{styles}</head>", 1)
    enhanced = enhanced.replace("</body>", f"{scripts}</body>", 1)

    required = (
        'id="ttyd-mobile-composer-style"',
        'id="ttyd-mobile-session-sidebar-style"',
        'id="ttyd-mobile-composer-script"',
        'id="ttyd-mobile-session-sidebar-script"',
    )
    if any(marker not in enhanced for marker in required):
        raise RuntimeError("注入移动端资源失败。")
    if len(viewport_pattern.findall(enhanced)) != 1:
        raise RuntimeError("生成页面必须且只能包含一个 viewport。")
    return enhanced


def stop_process(process: subprocess.Popen[bytes]) -> None:
    if process.poll() is not None:
        return
    if os.name == "nt":
        process.terminate()
    else:
        os.killpg(process.pid, signal.SIGTERM)
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        if os.name == "nt":
            process.kill()
        else:
            os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=5)


def build(args: argparse.Namespace) -> None:
    project_root = Path(__file__).resolve().parent.parent
    ttyd = existing_file(args.ttyd, "ttyd")
    shell = existing_file(args.shell, "shell")
    workdir = existing_directory(args.working_directory, "工作目录")
    output = Path(args.output).expanduser().resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    port = free_port()
    command = [str(ttyd), "-i", "127.0.0.1", "-p", str(port), "-w", str(workdir), str(shell)]
    command.extend(args.shell_arg)
    process = subprocess.Popen(
        command,
        cwd=str(workdir),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0) if os.name == "nt" else 0,
        start_new_session=os.name != "nt",
    )
    try:
        native_html = fetch_html(port, process)
        if len(native_html) < 100_000 or "<script" not in native_html or "</body>" not in native_html:
            raise RuntimeError("ttyd 返回内容不是预期的单文件页面。")
        enhanced = inject_assets(native_html, project_root, args.auto_start_root)
        temporary = output.with_name(f".{output.name}.{os.getpid()}.tmp")
        temporary.write_text(enhanced, encoding="utf-8")
        os.replace(temporary, output)
    finally:
        stop_process(process)
    print(f"已生成：{output}")


def main() -> None:
    parser = argparse.ArgumentParser(description="从本机 ttyd 页面生成 Remote Codex 移动端页面。")
    parser.add_argument("--output", required=True)
    parser.add_argument("--ttyd", required=True)
    parser.add_argument("--shell", required=True)
    parser.add_argument("--working-directory", required=True)
    parser.add_argument("--shell-arg", action="append", default=[])
    parser.add_argument("--auto-start-root", action="store_true")
    build(parser.parse_args())


if __name__ == "__main__":
    main()
