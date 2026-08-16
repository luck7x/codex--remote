from __future__ import annotations

import argparse
import base64
import ctypes
import glob
import json
import os
import secrets
import shutil
import signal
import socket
import subprocess
import threading
import time
from http.client import HTTPConnection
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit
from uuid import uuid4

def default_state_dir() -> Path:
    configured = os.environ.get("REMOTE_CODEX_STATE_DIR")
    if configured:
        path = Path(configured).expanduser()
        if not path.is_absolute():
            raise RuntimeError("REMOTE_CODEX_STATE_DIR 必须是绝对路径。")
        return path
    if os.name == "nt":
        local_app_data = os.environ.get("LOCALAPPDATA")
        if not local_app_data:
            raise RuntimeError("未设置 LOCALAPPDATA。")
        return Path(local_app_data) / "remote-terminal-agent"
    home = Path.home()
    if not home.is_absolute():
        raise RuntimeError("无法确定用户主目录。")
    return home / "Library" / "Application Support" / "RemoteCodex"


STATE_DIR = default_state_dir()
STATE_PATH = STATE_DIR / "session-manager.state.json"
SESSIONS_PATH = STATE_DIR / "sessions.json"
INDEX_PATH = STATE_DIR / "ttyd-mobile-index.html"
ROOT_PORT = int(os.environ.get("REMOTE_CODEX_ROOT_PORT", "7681"))


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_name(f"{path.name}.{uuid4().hex}.tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding="utf-8")
    os.replace(temporary, path)


def read_json(path: Path, default: Any) -> Any:
    if not path.is_file():
        return default
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise RuntimeError(f"状态文件无效：{path} ({error})") from error


def find_executable(name: str, fallback: str) -> str:
    resolved = shutil.which(name)
    if resolved:
        return str(Path(resolved).resolve())
    matches = glob.glob(fallback, recursive=True)
    if matches:
        return str(Path(matches[0]).resolve())
    raise RuntimeError(f"未找到 {name}")


def ttyd_path() -> str:
    configured = os.environ.get("TTYD_PATH")
    if configured:
        path = Path(configured).expanduser().resolve()
        if path.is_file():
            return str(path)
    if os.name == "nt":
        return find_executable(
            "ttyd.exe",
            str(Path(os.environ["LOCALAPPDATA"]) / "Microsoft" / "WinGet" / "Packages" / "**" / "ttyd.exe"),
        )
    return find_executable("ttyd", "/opt/homebrew/bin/ttyd")


def shell_path() -> str:
    configured = os.environ.get("TTYD_SHELL_PATH") or os.environ.get("TTYD_POWERSHELL_PATH")
    if configured:
        path = Path(configured).expanduser().resolve()
        if path.is_file():
            return str(path)
    if os.name == "nt":
        return find_executable(
            "pwsh.exe",
            str(Path(os.environ["ProgramFiles"]) / "PowerShell" / "7" / "pwsh.exe"),
        )
    return find_executable("zsh", "/bin/zsh")


def tailscale_path() -> str:
    configured = os.environ.get("TAILSCALE_PATH")
    if configured:
        path = Path(configured).expanduser().resolve()
        if path.is_file():
            return str(path)
    if os.name == "nt":
        return find_executable(
            "tailscale.exe",
            str(Path(os.environ["ProgramFiles"]) / "Tailscale" / "tailscale.exe"),
        )
    return find_executable("tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale")


def process_executable(pid: int) -> str | None:
    if pid <= 0:
        return None
    if os.name == "nt":
        process_query_limited_information = 0x1000
        handle = ctypes.windll.kernel32.OpenProcess(process_query_limited_information, False, pid)
        if not handle:
            return None
        try:
            size = ctypes.c_ulong(32768)
            buffer = ctypes.create_unicode_buffer(size.value)
            ok = ctypes.windll.kernel32.QueryFullProcessImageNameW(handle, 0, buffer, ctypes.byref(size))
            return buffer.value if ok else None
        finally:
            ctypes.windll.kernel32.CloseHandle(handle)
    result = subprocess.run(
        ["/bin/ps", "-p", str(pid), "-o", "comm="],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    value = result.stdout.strip()
    return value or None


def process_is(pid: int, filename: str) -> bool:
    executable = process_executable(pid)
    return bool(executable and Path(executable).name.casefold() == Path(filename).name.casefold())


def stop_process_tree(pid: int, filename: str) -> bool:
    if not process_is(pid, filename):
        return False
    if os.name == "nt":
        result = subprocess.run(
            [str(Path(os.environ["SystemRoot"]) / "System32" / "taskkill.exe"), "/PID", str(pid), "/T", "/F"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        return result.returncode == 0
    try:
        process_group = os.getpgid(pid)
        if process_group != pid:
            return False
        os.killpg(process_group, signal.SIGTERM)
        for _ in range(20):
            if process_executable(pid) is None:
                return True
            time.sleep(0.1)
        os.killpg(process_group, signal.SIGKILL)
        return True
    except ProcessLookupError:
        return True
    except OSError:
        return False


def port_is_open(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as client:
        client.settimeout(0.25)
        return client.connect_ex(("127.0.0.1", port)) == 0


def root_ttyd_running() -> bool:
    connection = HTTPConnection("127.0.0.1", ROOT_PORT, timeout=1)
    try:
        connection.request("GET", "/", headers={"Tailscale-User-Login": "local-session-manager"})
        response = connection.getresponse()
        response.read(1)
        return response.status == 200 and response.getheader("Server", "").lower().startswith("ttyd/")
    except OSError:
        return False
    finally:
        connection.close()


def free_port() -> int:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
        listener.bind(("127.0.0.1", 0))
        return int(listener.getsockname()[1])


def serve_status() -> dict[str, Any]:
    result = subprocess.run(
        [tailscale_path(), "serve", "status", "--json"],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError("无法读取 Tailscale Serve 状态。")
    return json.loads(result.stdout)


def serve_route_exists(path: str) -> bool:
    for site in serve_status().get("Web", {}).values():
        if path in site.get("Handlers", {}):
            return True
    return False


def add_serve_route(path: str, target: str) -> None:
    result = subprocess.run(
        [tailscale_path(), "serve", "--bg", "--yes", "--set-path", path, target],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(f"无法添加 Tailscale Serve 路由：{path} ({result.stderr.strip()})")


def remove_serve_route(path: str) -> None:
    if not serve_route_exists(path):
        return
    result = subprocess.run(
        [tailscale_path(), "serve", "--bg", "--yes", "--set-path", path, "off"],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(f"无法移除 Tailscale Serve 路由：{path} ({result.stderr.strip()})")


class SessionRegistry:
    def __init__(self) -> None:
        self.lock = threading.RLock()
        saved = read_json(SESSIONS_PATH, [])
        if isinstance(saved, dict):
            saved = [saved]
        if not isinstance(saved, list) or not all(isinstance(item, dict) for item in saved):
            saved = []
        self.sessions: list[dict[str, Any]] = saved
        self._refresh_states()
        self._save()

    def _save(self) -> None:
        write_json(SESSIONS_PATH, self.sessions)

    def _refresh_states(self) -> None:
        changed = False
        for session in self.sessions:
            terminal_state = "running" if process_is(int(session.get("pid", 0)), Path(ttyd_path()).name) else "stopped"
            if session.get("state") != "stopped" or session.get("terminalState") != terminal_state:
                session["state"] = "stopped"
                session["terminalState"] = terminal_state
                changed = True
        if changed:
            self._save()

    @staticmethod
    def root_session() -> dict[str, Any]:
        configured = os.environ.get("REMOTE_CODEX_WORKDIR")
        root_path = Path(configured).expanduser() if configured else Path.home()
        return {
            "id": "current-terminal",
            "name": "当前会话",
            "path": str(root_path.resolve()),
            "url": "/",
            "port": ROOT_PORT,
            "pid": 0,
            "state": "stopped",
            "terminalState": "running" if root_ttyd_running() else "stopped",
            "managed": False,
        }

    def list(self) -> list[dict[str, Any]]:
        with self.lock:
            self._refresh_states()
            return [self.root_session(), *[dict(session) for session in self.sessions]]

    def create(self, name: str, working_directory: str) -> dict[str, Any]:
        clean_name = str(name or "").strip()
        if not 1 <= len(clean_name) <= 48:
            raise ValueError("会话名称必须为 1-48 个字符。")
        raw_path = Path(str(working_directory or ""))
        if not raw_path.is_absolute():
            raise ValueError("工作目录必须是绝对路径。")
        resolved = raw_path.resolve(strict=True)
        if not resolved.is_dir():
            raise ValueError("工作目录不存在或不是目录。")
        if not INDEX_PATH.is_file():
            raise RuntimeError(f"未找到生成后的 ttyd 页面：{INDEX_PATH}")

        session_id = uuid4().hex[:12]
        port = free_port()
        route = f"/sessions/{session_id}"
        if os.name == "nt":
            safe_cwd = str(Path(os.environ["USERPROFILE"]).resolve())
            escaped = str(resolved).replace("'", "''")
            encoded = base64.b64encode(f"Set-Location -LiteralPath '{escaped}'".encode("utf-16-le")).decode("ascii")
            shell_args = [shell_path(), "-NoLogo", "-NoProfile", "-NoExit", "-EncodedCommand", encoded]
        else:
            safe_cwd = str(resolved)
            shell_args = [shell_path(), "-l"]
        executable = ttyd_path()
        args = [
            executable,
            "-W", "-i", "127.0.0.1", "-p", str(port),
            "-H", "Tailscale-User-Login", "-P", "5",
            "-I", str(INDEX_PATH), "-b", route,
            "-t", "fontSize=18", "-t", "lineHeight=1.2",
            "-w", str(resolved),
            *shell_args,
        ]
        process = subprocess.Popen(
            args,
            cwd=safe_cwd,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0) if os.name == "nt" else 0,
            start_new_session=os.name != "nt",
        )
        try:
            for _ in range(30):
                if process.poll() is not None:
                    raise RuntimeError(f"ttyd 会话启动后立即退出，代码 {process.returncode}。")
                if port_is_open(port):
                    break
                threading.Event().wait(0.05)
            else:
                raise RuntimeError("ttyd 会话监听端口启动超时。")
            add_serve_route(route, f"http://127.0.0.1:{port}{route}")
        except Exception:
            stop_process_tree(process.pid, Path(executable).name)
            raise

        session = {
            "id": session_id,
            "name": clean_name,
            "path": str(resolved),
            "url": f"{route}/",
            "port": port,
            "pid": process.pid,
            "state": "stopped",
            "terminalState": "running",
            "managed": True,
        }
        with self.lock:
            self.sessions.append(session)
            self._save()
        return dict(session)

    def rename(self, session_id: str, name: str) -> dict[str, Any]:
        clean_name = str(name or "").strip()
        if not 1 <= len(clean_name) <= 48:
            raise ValueError("会话名称必须为 1-48 个字符。")
        with self.lock:
            session = next((item for item in self.sessions if item["id"] == session_id), None)
            if not session:
                raise KeyError("会话不存在。")
            session["name"] = clean_name
            self._save()
            return dict(session)

    def remove(self, session_id: str) -> dict[str, Any]:
        with self.lock:
            session = next((item for item in self.sessions if item["id"] == session_id), None)
            if not session:
                raise KeyError("会话不存在。")
            stop_process_tree(int(session.get("pid", 0)), Path(ttyd_path()).name)
            remove_serve_route(f"/sessions/{session_id}")
            self.sessions = [item for item in self.sessions if item["id"] != session_id]
            self._save()
            return dict(session)

    def close_all(self) -> None:
        with self.lock:
            for session in list(self.sessions):
                stop_process_tree(int(session.get("pid", 0)), Path(ttyd_path()).name)
                try:
                    remove_serve_route(f"/sessions/{session['id']}")
                except RuntimeError:
                    pass
            self.sessions = []
            self._save()


class SessionServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = False

    def __init__(self, address: tuple[str, int], shutdown_token: str) -> None:
        super().__init__(address, SessionHandler)
        self.registry = SessionRegistry()
        self.shutdown_token = shutdown_token


class SessionHandler(BaseHTTPRequestHandler):
    server: SessionServer
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: Any) -> None:
        return

    def _path(self) -> str:
        path = urlsplit(self.path).path
        if path == "/api":
            return "/"
        if path.startswith("/api/"):
            return path[4:]
        return path

    def _body(self) -> dict[str, Any]:
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError as error:
            raise ValueError("Content-Length 无效。") from error
        if length <= 0:
            return {}
        try:
            return json.loads(self.rfile.read(length).decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise ValueError("JSON 请求体无效。") from error

    def _json(self, status: int, value: Any) -> None:
        data = json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def _redirect(self, location: str) -> None:
        self.send_response(302)
        self.send_header("Location", location)
        self.send_header("Content-Length", "0")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Connection", "close")
        self.end_headers()

    def _dispatch(self) -> None:
        path = self._path()
        method = self.command
        if method == "GET" and path.startswith("/fallback"):
            self._redirect("/")
            return
        if method == "GET" and path in ("/", "/health"):
            self._json(200, {"ok": True, "pid": os.getpid()})
            return
        if method == "GET" and path == "/sessions":
            self._json(200, {"sessions": self.server.registry.list()})
            return
        if method == "POST" and path == "/sessions":
            body = self._body()
            session = self.server.registry.create(body.get("name", ""), body.get("path", ""))
            self._json(201, {"session": session})
            return
        parts = path.strip("/").split("/")
        if len(parts) == 2 and parts[0] == "sessions" and len(parts[1]) == 12:
            if method == "PATCH":
                session = self.server.registry.rename(parts[1], self._body().get("name", ""))
                self._json(200, {"session": session})
                return
            if method == "DELETE":
                session = self.server.registry.remove(parts[1])
                self._json(200, {"session": session})
                return
        if method == "POST" and path == "/shutdown":
            supplied = self.headers.get("X-Session-Manager-Token", "")
            if not secrets.compare_digest(supplied, self.server.shutdown_token):
                self._json(403, {"error": "无权停止会话管理器。"})
                return
            self._json(200, {"ok": True})
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return
        self._json(404, {"error": "接口不存在。"})

    def do_GET(self) -> None:
        self._handle()

    def do_POST(self) -> None:
        self._handle()

    def do_PATCH(self) -> None:
        self._handle()

    def do_DELETE(self) -> None:
        self._handle()

    def _handle(self) -> None:
        try:
            self._dispatch()
        except KeyError as error:
            self._json(404, {"error": str(error.args[0])})
        except (ValueError, RuntimeError, OSError, subprocess.SubprocessError) as error:
            self._json(400, {"error": str(error)})


def serve(port: int) -> None:
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    shutdown_token = secrets.token_urlsafe(32)
    server = SessionServer(("127.0.0.1", port), shutdown_token)
    write_json(
        STATE_PATH,
        {
            "version": 2,
            "pid": os.getpid(),
            "port": port,
            "executable": str(Path(os.sys.executable).resolve()),
            "shutdownToken": shutdown_token,
        },
    )
    try:
        server.serve_forever(poll_interval=0.2)
    finally:
        server.registry.close_all()
        server.server_close()
        write_json(STATE_PATH, {"version": 2, "pid": 0, "port": port, "stopped": True})


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=7690)
    args = parser.parse_args()
    serve(args.port)


if __name__ == "__main__":
    main()
