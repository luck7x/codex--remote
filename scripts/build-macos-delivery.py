#!/usr/bin/env python3
from __future__ import annotations

import argparse
import hashlib
import os
import tempfile
import zipfile
from pathlib import Path

PACKAGE_ROOT = "RemoteCodex-macOS-Apple-Silicon"
FILES = {
    "Setup-RemoteCodex-macOS.command": 0o755,
    "Start-RemoteCodex-macOS.command": 0o755,
    "Stop-RemoteCodex-macOS.command": 0o755,
    "Status-RemoteCodex-macOS.command": 0o755,
    "scripts/build-mobile-terminal-index.py": 0o644,
    "scripts/macos-host.py": 0o644,
    "scripts/session-manager-server.py": 0o644,
    "web/mobile-terminal/composer.css": 0o644,
    "web/mobile-terminal/composer.js": 0o644,
    "web/mobile-terminal/session-sidebar.css": 0o644,
    "web/mobile-terminal/session-sidebar.js": 0o644,
    "docs/MACOS-DELIVERY.md": 0o644,
    "THIRD-PARTY-LICENSES.md": 0o644,
}


def add_file(archive: zipfile.ZipFile, source: Path, destination: str, mode: int) -> None:
    if not source.is_file():
        raise RuntimeError(f"缺少交付文件：{source}")
    info = zipfile.ZipInfo(f"{PACKAGE_ROOT}/{destination}", date_time=(2026, 1, 1, 0, 0, 0))
    info.create_system = 3
    info.external_attr = (0o100000 | mode) << 16
    info.compress_type = zipfile.ZIP_DEFLATED
    archive.writestr(info, source.read_bytes())


def build(output: Path) -> None:
    root = Path(__file__).resolve().parent.parent
    output = output.expanduser().resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_name(f".{output.name}.{os.getpid()}.tmp")
    with zipfile.ZipFile(temporary, "w") as archive:
        for relative, mode in FILES.items():
            add_file(archive, root / relative, relative, mode)
    os.replace(temporary, output)
    digest = hashlib.sha256(output.read_bytes()).hexdigest()
    print(f"交付包：{output}")
    print(f"SHA256：{digest}")


def main() -> None:
    parser = argparse.ArgumentParser(description="生成 Apple Silicon Remote Codex 交付 ZIP。")
    parser.add_argument(
        "--output",
        default=str(Path(tempfile.gettempdir()) / "RemoteCodex-macOS-Apple-Silicon.zip"),
    )
    args = parser.parse_args()
    build(Path(args.output))


if __name__ == "__main__":
    main()
