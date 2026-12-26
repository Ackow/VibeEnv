#!/usr/bin/env python3
"""从官方源下载真实的软件与 VS Code 插件高清 PNG 图标到 shared/icons/"""
import json
import os
import pathlib
import subprocess
import tempfile
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
OUT_DIR = ROOT / "shared" / "icons"
OUT_DIR.mkdir(parents=True, exist_ok=True)

HEADERS = {"User-Agent": "VibeEnvStudio-IconFetcher/1.0"}


def download_bytes(url: str, timeout: int = 20) -> bytes:
    req = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def fetch_vscode_extension_icon(ext_id: str, out_name: str) -> bool:
    api_url = "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery"
    payload = {
        "filters": [{
            "criteria": [{"filterType": 7, "value": ext_id}],
            "pageNumber": 1,
            "pageSize": 1,
        }],
        "flags": 0x2 | 0x100,  # IncludeFiles + IncludeLatestVersionOnly
    }
    req = urllib.request.Request(
        api_url,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Content-Type": "application/json",
            "Accept": "application/json;api-version=3.0-preview.1",
            "User-Agent": HEADERS["User-Agent"],
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    exts = data.get("results", [{}])[0].get("extensions", [])
    if not exts:
        raise RuntimeError(f"Marketplace extension not found: {ext_id}")
    files = exts[0].get("versions", [{}])[0].get("files", [])
    icon_url = None
    for f in files:
        if f.get("assetType") == "Microsoft.VisualStudio.Services.Icons.Default":
            icon_url = f.get("source")
            break
    if not icon_url:
        raise RuntimeError(f"No default icon asset for {ext_id}")
    raw = download_bytes(icon_url)
    dest = OUT_DIR / out_name
    dest.write_bytes(raw)
    print(f"OK {out_name} <- {icon_url} ({len(raw)} bytes)")
    return True


def fetch_direct_png(urls: list[str], out_name: str) -> bool:
    last_err = None
    for url in urls:
        try:
            raw = download_bytes(url)
            if raw[:8] == b"\x89PNG\r\n\x1a\n":
                dest = OUT_DIR / out_name
                dest.write_bytes(raw)
                print(f"OK {out_name} <- {url} ({len(raw)} bytes)")
                return True
            else:
                # 可能是 svg/ico，使用 sips 或 qlmanage 转换
                with tempfile.TemporaryDirectory() as tmp:
                    ext = pathlib.Path(url.split("?")[0]).suffix or ".img"
                    src = pathlib.Path(tmp) / f"in{ext}"
                    src.write_bytes(raw)
                    dest = OUT_DIR / out_name
                    r = subprocess.run(["/usr/bin/sips", "-s", "format", "png", "-Z", "256", str(src), "--out", str(dest)], capture_output=True)
                    if r.returncode == 0 and dest.exists() and dest.stat().st_size > 200:
                        print(f"OK {out_name} (converted) <- {url}")
                        return True
        except Exception as e:
            last_err = e
    raise RuntimeError(f"Failed {out_name}: {last_err}")


def main():
    # 1. VS Code 官方插件市场图标（Codex / DBCode / 中文语言包）
    fetch_vscode_extension_icon("openai.chatgpt", "icon_codex.png")
    fetch_vscode_extension_icon("DBCode.dbcode", "icon_dbcode.png")
    fetch_vscode_extension_icon("ms-ceintl.vscode-language-pack-zh-hans", "icon_zh_hans.png")

    # 2. 官方软件真实 PNG 图标
    fetch_direct_png([
        "https://cdn.jsdelivr.net/gh/devicons/devicon@latest/icons/python/python-original.svg",
        "https://www.python.org/static/apple-touch-icon-144x144-precomposed.png",
        "https://upload.wikimedia.org/wikipedia/commons/thumb/c/c3/Python-logo-notext.svg/256px-Python-logo-notext.svg.png",
    ], "icon_python.png")

    fetch_direct_png([
        "https://cdn.jsdelivr.net/gh/devicons/devicon@latest/icons/nodejs/nodejs-original.svg",
        "https://upload.wikimedia.org/wikipedia/commons/thumb/d/d9/Node.js_logo.svg/256px-Node.js_logo.svg.png",
        "https://nodejs.org/static/images/favicons/favicon.png",
    ], "icon_node.png")

    fetch_direct_png([
        "https://git-scm.com/images/logos/downloads/Git-Icon-1788C.png",
        "https://upload.wikimedia.org/wikipedia/commons/thumb/3/3f/Git_icon.svg/256px-Git_icon.svg.png",
    ], "icon_git.png")

    fetch_direct_png([
        "https://code.visualstudio.com/assets/apple-touch-icon.png",
        "https://upload.wikimedia.org/wikipedia/commons/thumb/9/9a/Visual_Studio_Code_1.35_icon.svg/256px-Visual_Studio_Code_1.35_icon.svg.png",
    ], "icon_vscode.png")

    fetch_direct_png([
        "https://raw.githubusercontent.com/farion1231/cc-switch/main/src-tauri/icons/128x128.png",
        "https://cdn.jsdelivr.net/gh/farion1231/cc-switch@main/src-tauri/icons/128x128.png",
    ], "icon_ccswitch.png")

    print("ALL_ICONS_FETCHED")


if __name__ == "__main__":
    main()
