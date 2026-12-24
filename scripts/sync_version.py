#!/usr/bin/env python3
"""Sync the package version from `control` into files that repeat it.

The canonical version lives in `control`. build.sh runs this script before
building so MCPServer.m and the Preferences bundle Info.plist cannot drift.
"""

from pathlib import Path
import re
import sys

ROOT = Path(__file__).resolve().parent.parent


def read_version():
    control = (ROOT / "control").read_text(encoding="utf-8")
    match = re.search(r"^Version:\s*(\S+)\s*$", control, re.MULTILINE)
    if not match:
        sys.exit("sync_version: `Version:` not found in control")
    version = match.group(1)
    if not re.fullmatch(r"[0-9][0-9A-Za-z.+:~-]*", version):
        sys.exit(f"sync_version: unexpected version format: {version!r}")
    return version


def sync(path, pattern, replacement, version, required=True):
    text = path.read_text(encoding="utf-8")
    new_text, count = re.subn(pattern, replacement.format(version=version), text)
    if count == 0:
        if required:
            sys.exit(f"sync_version: pattern not found in {path}")
        return
    if new_text != text:
        path.write_text(new_text, encoding="utf-8")
        print(f"sync_version: updated {path.relative_to(ROOT)} -> {version}")


def main():
    version = read_version()
    sync(
        ROOT / "src/core/MCPServer.m",
        r'(#define MCP_SERVER_VERSION\s+@")[^"]+(")',
        r'\g<1>{version}\g<2>',
        version,
    )
    sync(
        ROOT / "prefs/Resources/Info.plist",
        r'(<key>CFBundleShortVersionString</key>\s*<string>)[^<]*(</string>)',
        r'\g<1>{version}\g<2>',
        version,
    )
    sync(
        ROOT / "prefs/Resources/Info.plist",
        r'(<key>CFBundleVersion</key>\s*<string>)[^<]*(</string>)',
        r'\g<1>{version}\g<2>',
        version,
    )
    for doc_name in ("README.md", "README_EN.md"):
        sync(
            ROOT / doc_name,
            r'("server":"ios-mcp","version":")[^"]+(")',
            r'\g<1>{version}\g<2>',
            version,
            required=False,
        )


if __name__ == "__main__":
    main()
