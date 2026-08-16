#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import os
import platform
import plistlib
import shutil
import socket
import subprocess
import sys
import time
from http.client import HTTPConnection
from pathlib import Path
from typing import Any

ROOT_LABEL = "com.remote-codex.root"
MANAGER_LABEL = "com.remote-codex.sessions"
ROOT_PORT = 7681
API_PORT = 7690


def require_macos_arm64() -> None:
    if sys.platform != "darwin":
        raise RuntimeError("该安装入口只能在 macOS 上运行。")
    if platform.machine().lower() not in {"arm64", "aarch64"}:
        raise RuntimeError("当前交付包仅支持 Apple Silicon。")


def state_dir() -> Path:
    configured = os.environ.get("REMOTE_CODEX_STATE_DIR")
    path = Path(configured).expanduser() if configured else Path.home() / "Library" / "Application Support" / "RemoteCodex"
    if not path.is_absolute():
        raise RuntimeError("状态目录必须是绝对路径。")
    return path.resolve()


def launch_agents_dir() -> Path:
    configured = os.environ.get("REMOTE_CODEX_LAUNCH_AGENTS_DIR")
    path = Path(configured).expanduser() if configured else Path.home() / "Library" / "LaunchAgents"
    if not path.is_absolute():
        raise RuntimeError("LaunchAgents 目录必须是绝对路径。")
    return path.resolve()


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


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(temporary, path)


def build_path(*executables: Path) -> str:
    directories = [str(path.parent) for path in executables]
    directories.extend(["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
    return ":".join(dict.fromkeys(directories))


def launch_agent(label: str, arguments: list[str], working_directory: Path, environment: dict[str, str], log_prefix: Path) -> dict[str, Any]:
    return {
        "Label": label,
        "ProgramArguments": arguments,
        "WorkingDirectory": str(working_directory),
        "EnvironmentVariables": environment,
        "RunAtLoad": True,
        "KeepAlive": False,
        "ProcessType": "Interactive",
        "StandardOutPath": str(log_prefix.with_suffix(".out.log")),
        "StandardErrorPath": str(log_prefix.with_suffix(".err.log")),
    }


def write_plist(path: Path, value: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    with temporary.open("wb") as stream:
        plistlib.dump(value, stream, sort_keys=True)
    os.replace(temporary, path)


def launchctl(*arguments: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["/bin/launchctl", *arguments],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=check,
    )


def reload_agent(label: str, plist_path: Path) -> None:
    domain = f"gui/{os.getuid()}"
    launchctl("bootout", domain, str(plist_path), check=False)
    result = launchctl("bootstrap", domain, str(plist_path), check=False)
    if result.returncode != 0:
        raise RuntimeError(f"无法启动 {label}：{result.stderr.strip() or result.stdout.strip()}")


def port_open(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as client:
        client.settimeout(0.3)
        return client.connect_ex(("127.0.0.1", port)) == 0


def wait_for_port(port: int, timeout: float = 15) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if port_open(port):
            return
        time.sleep(0.15)
    raise RuntimeError(f"等待本地端口 {port} 启动超时。")


def install(args: argparse.Namespace) -> None:
    require_macos_arm64()
    root = Path(__file__).resolve().parent.parent
    ttyd = existing_file(args.ttyd, "ttyd")
    python = existing_file(args.python, "Python")
    tailscale = existing_file(args.tailscale, "Tailscale CLI")
    codex = existing_file(args.codex, "Codex")
    shell = existing_file(args.shell, "shell")
    workdir = existing_directory(args.workdir, "工作目录")

    state = state_dir()
    if not (state / "config.json").is_file() and (port_open(ROOT_PORT) or port_open(API_PORT)):
        raise RuntimeError("默认本地端口已被其他进程占用，拒绝覆盖。")
    app = state / "app"
    logs = state / "logs"
    app.mkdir(parents=True, exist_ok=True)
    logs.mkdir(parents=True, exist_ok=True)
    installed_server = app / "session-manager-server.py"
    installed_host = app / "macos-host.py"
    shutil.copy2(root / "scripts" / "session-manager-server.py", installed_server)
    shutil.copy2(root / "scripts" / "macos-host.py", installed_host)

    index = state / "ttyd-mobile-index.html"
    subprocess.run(
        [
            str(python),
            str(root / "scripts" / "build-mobile-terminal-index.py"),
            "--output", str(index),
            "--ttyd", str(ttyd),
            "--shell", str(shell),
            "--shell-arg=-l",
            "--working-directory", str(workdir),
            "--auto-start-root",
        ],
        check=True,
    )

    environment = {
        "HOME": str(Path.home()),
        "LANG": "en_US.UTF-8",
        "LC_ALL": "en_US.UTF-8",
        "PATH": build_path(ttyd, python, tailscale, codex),
        "REMOTE_CODEX_STATE_DIR": str(state),
        "REMOTE_CODEX_WORKDIR": str(workdir),
        "TTYD_PATH": str(ttyd),
        "TTYD_SHELL_PATH": str(shell),
        "TAILSCALE_PATH": str(tailscale),
    }
    root_arguments = [
        str(ttyd),
        "-W", "-i", "127.0.0.1", "-p", str(ROOT_PORT),
        "-H", "Tailscale-User-Login", "-P", "5",
        "-I", str(index),
        "-t", "fontSize=18", "-t", "lineHeight=1.2",
        "-w", str(workdir),
        str(shell), "-l",
    ]
    manager_arguments = [str(python), str(installed_server), "--port", str(API_PORT)]
    agents = launch_agents_dir()
    root_plist = agents / f"{ROOT_LABEL}.plist"
    manager_plist = agents / f"{MANAGER_LABEL}.plist"
    write_plist(root_plist, launch_agent(ROOT_LABEL, root_arguments, workdir, environment, logs / "root"))
    write_plist(manager_plist, launch_agent(MANAGER_LABEL, manager_arguments, app, environment, logs / "sessions"))

    config = {
        "version": 1,
        "platform": "macos-arm64",
        "stateDir": str(state),
        "workdir": str(workdir),
        "ttyd": str(ttyd),
        "python": str(python),
        "tailscale": str(tailscale),
        "codex": str(codex),
        "shell": str(shell),
        "rootPort": ROOT_PORT,
        "apiPort": API_PORT,
        "rootPlist": str(root_plist),
        "managerPlist": str(manager_plist),
    }
    write_json(state / "config.json", config)
    reload_agent(ROOT_LABEL, root_plist)
    reload_agent(MANAGER_LABEL, manager_plist)
    wait_for_port(ROOT_PORT)
    wait_for_port(API_PORT)
    print(json.dumps({"ok": True, "stateDir": str(state), "workdir": str(workdir)}, ensure_ascii=False))


def read_config() -> dict[str, Any]:
    path = state_dir() / "config.json"
    if not path.is_file():
        raise RuntimeError("尚未安装 Remote Codex Host。")
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict) or value.get("version") != 1:
        raise RuntimeError("Remote Codex Host 配置无效。")
    return value


def run_tailscale(config: dict[str, Any], *arguments: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [str(config["tailscale"]), *arguments],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=check,
    )


def serve_status(config: dict[str, Any]) -> dict[str, Any]:
    result = run_tailscale(config, "serve", "status", "--json", check=False)
    if result.returncode != 0:
        raise RuntimeError(result.stderr.strip() or "无法读取 Tailscale Serve 状态。")
    return json.loads(result.stdout)


def serve_urls(status: dict[str, Any]) -> list[str]:
    urls: list[str] = []
    for value in status.get("Web", {}).keys():
        host = str(value)
        if host.startswith("https://"):
            urls.append(host)
        else:
            urls.append(f"https://{host.removesuffix(':443')}")
    return sorted(urls)


def route_handlers(status: dict[str, Any]) -> dict[str, Any]:
    handlers: dict[str, Any] = {}
    for site in status.get("Web", {}).values():
        if isinstance(site, dict) and isinstance(site.get("Handlers"), dict):
            handlers.update(site["Handlers"])
    return handlers


def ensure_route_available(config: dict[str, Any], path: str, expected_port: int) -> None:
    try:
        status = serve_status(config)
    except RuntimeError:
        # 首次启用 HTTPS 时 Serve status 可能尚未可读；让 serve 命令返回官方授权 URL。
        return
    handler = route_handlers(status).get(path)
    if handler is None:
        return
    serialized = json.dumps(handler, ensure_ascii=False)
    if f"127.0.0.1:{expected_port}" not in serialized:
        raise RuntimeError(f"Tailscale Serve 路径 {path} 已被其他服务占用，拒绝覆盖。")


def configure(args: argparse.Namespace) -> None:
    require_macos_arm64()
    config = read_config()
    if not port_open(ROOT_PORT) or not port_open(API_PORT):
        raise RuntimeError("Remote Codex 本地服务尚未运行。")
    ensure_route_available(config, "/", ROOT_PORT)
    ensure_route_available(config, "/api", API_PORT)
    ensure_route_available(config, "/sessions", API_PORT)
    commands = [
        ("根页面", ["serve", "--bg", "--yes", f"http://127.0.0.1:{ROOT_PORT}"]),
        ("会话 API", ["serve", "--bg", "--yes", "--set-path", "/api", f"http://127.0.0.1:{API_PORT}"]),
        ("失效会话回退", ["serve", "--bg", "--yes", "--set-path", "/sessions", f"http://127.0.0.1:{API_PORT}/fallback"]),
    ]
    for label, command in commands:
        result = run_tailscale(config, *command, check=False)
        if result.returncode != 0:
            detail = "\n".join(part for part in (result.stdout.strip(), result.stderr.strip()) if part)
            raise RuntimeError(f"无法配置{label}：{detail}")
    status = serve_status(config)
    handlers = route_handlers(status)
    expected_routes = {"/": ROOT_PORT, "/api": API_PORT, "/sessions": API_PORT}
    for path, port in expected_routes.items():
        if path not in handlers or f"127.0.0.1:{port}" not in json.dumps(handlers[path], ensure_ascii=False):
            raise RuntimeError(f"Tailscale Serve 路径 {path} 配置后未生效。")
    urls = serve_urls(status)
    url = urls[0] if urls else ""
    tailscale = run_tailscale(config, "status", "--json", check=False)
    account = ""
    if tailscale.returncode == 0:
        value = json.loads(tailscale.stdout)
        user_id = str(value.get("Self", {}).get("UserID", ""))
        account = str(value.get("User", {}).get(user_id, {}).get("LoginName", ""))
    print(json.dumps({"ok": True, "url": url, "account": account}, ensure_ascii=False))


def start(_: argparse.Namespace) -> None:
    require_macos_arm64()
    config = read_config()
    reload_agent(ROOT_LABEL, Path(config["rootPlist"]))
    reload_agent(MANAGER_LABEL, Path(config["managerPlist"]))
    wait_for_port(int(config["rootPort"]))
    wait_for_port(int(config["apiPort"]))
    configure(argparse.Namespace())


def manager_shutdown(config: dict[str, Any]) -> None:
    path = state_dir() / "session-manager.state.json"
    if not path.is_file():
        return
    try:
        state = json.loads(path.read_text(encoding="utf-8"))
        token = state.get("shutdownToken")
        if not token:
            return
        connection = HTTPConnection("127.0.0.1", int(config["apiPort"]), timeout=3)
        connection.request("POST", "/shutdown", headers={"X-Session-Manager-Token": str(token), "Content-Length": "0"})
        response = connection.getresponse()
        response.read()
        connection.close()
    except (OSError, ValueError, json.JSONDecodeError):
        return


def stop(args: argparse.Namespace) -> None:
    require_macos_arm64()
    config = read_config()
    manager_shutdown(config)
    time.sleep(0.3)
    domain = f"gui/{os.getuid()}"
    launchctl("bootout", domain, str(config["managerPlist"]), check=False)
    launchctl("bootout", domain, str(config["rootPlist"]), check=False)
    if args.disable_serve:
        for path in ("/api", "/sessions", "/"):
            run_tailscale(config, "serve", "--bg", "--yes", "--set-path", path, "off", check=False)
    print(json.dumps({"ok": True, "stopped": True}, ensure_ascii=False))


def status(_: argparse.Namespace) -> None:
    require_macos_arm64()
    config = read_config()
    url = ""
    try:
        urls = serve_urls(serve_status(config))
        url = urls[0] if urls else ""
    except (RuntimeError, json.JSONDecodeError):
        pass
    print(json.dumps({
        "ok": port_open(int(config["rootPort"])) and port_open(int(config["apiPort"])),
        "rootRunning": port_open(int(config["rootPort"])),
        "managerRunning": port_open(int(config["apiPort"])),
        "url": url,
        "workdir": config["workdir"],
        "stateDir": config["stateDir"],
    }, ensure_ascii=False))


def main() -> None:
    parser = argparse.ArgumentParser(description="管理 Apple Silicon 上的 Remote Codex Host。")
    commands = parser.add_subparsers(dest="command", required=True)
    install_parser = commands.add_parser("install")
    install_parser.add_argument("--workdir", required=True)
    install_parser.add_argument("--ttyd", required=True)
    install_parser.add_argument("--python", required=True)
    install_parser.add_argument("--tailscale", required=True)
    install_parser.add_argument("--codex", required=True)
    install_parser.add_argument("--shell", default="/bin/zsh")
    install_parser.set_defaults(handler=install)
    configure_parser = commands.add_parser("configure")
    configure_parser.set_defaults(handler=configure)
    start_parser = commands.add_parser("start")
    start_parser.set_defaults(handler=start)
    status_parser = commands.add_parser("status")
    status_parser.set_defaults(handler=status)
    stop_parser = commands.add_parser("stop")
    stop_parser.add_argument("--disable-serve", action="store_true")
    stop_parser.set_defaults(handler=stop)
    args = parser.parse_args()
    try:
        args.handler(args)
    except (RuntimeError, OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        print(f"错误：{error}", file=sys.stderr)
        raise SystemExit(1) from error


if __name__ == "__main__":
    main()
