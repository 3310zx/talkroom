#!/usr/bin/env python3
"""创建 GitHub Release 并一次性上传 macOS dmg、macOS pkg、Android apk。

用法（在工程根目录执行）：

    # 1) 先构建三端产物
    flutter build macos --release
    scripts/macos/build_macos_pkg.sh        # 产出 build/macos/pkg/talkroom_v<版本>.pkg
    flutter build apk --release

    # 2) 发版（版本号默认取 pubspec.yaml）
    python3 scripts/release/create_github_release.py

常用参数：

    --tag v1.2.26         指定 tag（默认 v<pubspec version>）
    --body-file notes.md  指定 Release 说明（默认自动生成一段最小说明）
    --apk/--dmg/--pkg     显式指定产物路径（默认按约定位置自动查找）
    --dry-run             只校验产物与参数，不调用 GitHub API

凭据来源：优先环境变量 GH_TOKEN / GITHUB_TOKEN，否则用
`git credential fill` 从系统凭据助手（macOS 为 Keychain）读取，脚本不会
打印或落盘 Token。
"""

from __future__ import annotations

import argparse
import json
import mimetypes
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

DEFAULT_REPO = "3310zx/talkroom"
ROOT = Path(__file__).resolve().parents[2]
API = "https://api.github.com"


def read_version() -> str:
    """从 pubspec.yaml 读取版本号（去掉 +build 后缀）。"""
    pubspec = ROOT / "pubspec.yaml"
    text = pubspec.read_text(encoding="utf-8")
    match = re.search(r"^version:\s*([^\s#]+)", text, re.MULTILINE)
    if not match:
        sys.exit("读取失败：pubspec.yaml 中没有 version 字段")
    return match.group(1).split("+")[0]


def get_token() -> str:
    for key in ("GH_TOKEN", "GITHUB_TOKEN"):
        token = os.environ.get(key, "").strip()
        if token:
            print(f"TOKEN_SOURCE=env:{key}")
            return token
    try:
        out = subprocess.run(
            ["git", "credential", "fill"],
            input="protocol=https\nhost=github.com\n\n",
            capture_output=True,
            text=True,
            check=True,
            cwd=ROOT,
        ).stdout
    except (subprocess.CalledProcessError, FileNotFoundError) as exc:
        sys.exit(f"无法从 git 凭据助手读取 GitHub 凭据：{exc}")
    for line in out.splitlines():
        if line.startswith("password="):
            token = line.split("=", 1)[1].strip()
            if token:
                print(f"TOKEN_SOURCE=git-credential len={len(token)}")
                return token
    sys.exit("git 凭据助手未返回 password（请先配置 GitHub PAT）")


def api(method: str, url: str, token: str, payload: dict | None = None) -> tuple[int, dict]:
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("X-GitHub-Api-Version", "2022-11-28")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=180) as resp:
            body = resp.read().decode() or "{}"
            return resp.status, json.loads(body)
    except urllib.error.HTTPError as exc:
        body = exc.read().decode() or "{}"
        try:
            return exc.code, json.loads(body)
        except json.JSONDecodeError:
            return exc.code, {"raw": body}


def upload(asset_url: str, path: Path, token: str) -> tuple[int, dict]:
    size = path.stat().st_size
    ctype = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
    url = f"{asset_url}?name={urllib.parse.quote(path.name)}&label={urllib.parse.quote(path.name)}"
    req = urllib.request.Request(url, data=path.read_bytes(), method="POST")
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("Accept", "application/vnd.github+json")
    req.add_header("Content-Type", ctype)
    req.add_header("Content-Length", str(size))
    try:
        with urllib.request.urlopen(req, timeout=1800) as resp:
            print(f"UPLOADED {path.name} size={size}")
            return resp.status, json.loads(resp.read().decode() or "{}")
    except urllib.error.HTTPError as exc:
        print(f"UPLOAD_FAILED {path.name} status={exc.code} body={exc.read().decode()[:300]}")
        return exc.code, {}


def resolve_asset(explicit: str | None, candidates: list[Path], label: str) -> Path | None:
    if explicit:
        path = Path(explicit).expanduser().resolve()
        if not path.exists():
            sys.exit(f"{label} 不存在：{path}")
        return path
    for candidate in candidates:
        if candidate.exists():
            return candidate
    return None


def main() -> None:
    parser = argparse.ArgumentParser(description="创建 GitHub Release 并上传 dmg + pkg + apk")
    parser.add_argument("--repo", default=DEFAULT_REPO)
    parser.add_argument("--tag", default=None)
    parser.add_argument("--name", default=None)
    parser.add_argument("--body-file", default=None)
    parser.add_argument("--apk", default=None)
    parser.add_argument("--dmg", default=None)
    parser.add_argument("--pkg", default=None)
    parser.add_argument("--no-pkg", action="store_true", help="本次不发 pkg（降级为 dmg+apk）")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    version = read_version()
    tag = args.tag or f"v{version}"
    name = args.name or tag

    apk = resolve_asset(
        args.apk,
        [ROOT / "build/app/outputs/flutter-apk/app-release.apk"],
        "APK",
    )
    dmg = resolve_asset(
        args.dmg,
        [
            ROOT / "build/macos/dmg" / f"talkroom_v{version}.dmg",
            ROOT / f"talkroom_v{version}.dmg",
            # 历史发版把 dmg 直接放在工程父目录（workspace/output）下，一并兼容
            ROOT.parent / f"talkroom_v{version}.dmg",
        ],
        "DMG",
    )
    pkg = None
    if not args.no_pkg:
        pkg = resolve_asset(
            args.pkg,
            [ROOT / "build/macos/pkg" / f"talkroom_v{version}.pkg", ROOT / f"talkroom_v{version}.pkg"],
            "PKG",
        )

    missing = [label for label, item in (("APK", apk), ("DMG", dmg)) if item is None]
    if pkg is None and not args.no_pkg:
        missing.append("PKG")
    if missing:
        sys.exit(
            f"缺少产物：{', '.join(missing)}。请先构建：\n"
            "  flutter build macos --release\n"
            "  scripts/macos/build_macos_pkg.sh\n"
            "  flutter build apk --release"
        )

    assets = [item for item in (dmg, pkg, apk) if item is not None]
    print(f"TAG={tag}")
    for item in assets:
        print(f"ASSET {item.name} size={item.stat().st_size} path={item}")
    if args.dry_run:
        print("DRY_RUN 校验通过，未调用 GitHub API")
        return

    if args.body_file:
        body = Path(args.body_file).expanduser().read_text(encoding="utf-8")
    else:
        body = f"{name}\n\n" + "\n".join(f"- {item.name}" for item in assets)

    token = get_token()
    status, release = api("GET", f"{API}/repos/{args.repo}/releases/tags/{tag}", token)
    if status == 200:
        print(f"EXISTING_RELEASE id={release['id']}")
    else:
        status, release = api(
            "POST",
            f"{API}/repos/{args.repo}/releases",
            token,
            {
                "tag_name": tag,
                "target_commitish": "main",
                "name": name,
                "body": body,
                "draft": False,
                "prerelease": False,
            },
        )
        if status not in (200, 201):
            sys.exit(f"创建 Release 失败：status={status} {release}")
        print(f"CREATED_RELEASE id={release['id']}")

    release_id = release["id"]
    upload_url = release["upload_url"].split("{")[0]

    # 清掉同名旧资产，避免重复上传冲突（只删同名，不动其他资产）
    status, existing = api("GET", f"{API}/repos/{args.repo}/releases/{release_id}/assets", token)
    if status == 200:
        wanted = {item.name for item in assets}
        for asset in existing:
            if asset["name"] in wanted:
                api("DELETE", f"{API}/repos/{args.repo}/releases/assets/{asset['id']}", token)
                print(f"REMOVED_OLD_ASSET {asset['name']}")

    for item in assets:
        upload(upload_url, item, token)

    status, latest = api("GET", f"{API}/repos/{args.repo}/releases/latest", token)
    if status == 200:
        print(f"LATEST_TAG={latest['tag_name']} draft={latest['draft']} prerelease={latest['prerelease']}")
        for asset in latest.get("assets", []):
            print(f"  {asset['name']} {asset['size']} {asset['state']}")
    else:
        print(f"LATEST_CHECK_FAILED status={status}")


if __name__ == "__main__":
    main()
