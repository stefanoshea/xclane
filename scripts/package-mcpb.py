#!/usr/bin/env python3
"""Package an xclane binary into an MCP Bundle (.mcpb) archive with manifest.json and SHA-256 checksum."""

from __future__ import annotations

import argparse
import hashlib
import json
import stat
import sys
import zipfile
from pathlib import Path


def build_manifest(version: str) -> bytes:
    """Build the UTF-8 encoded MCPB manifest.json payload."""
    manifest = {
        "manifest_version": "0.3",
        "name": "xclane",
        "display_name": "XCLane",
        "version": version,
        "description": "Warm Xcode build lanes, shared LLVM CAS, and managed simulator pooling for AI agents",
        "author": {
            "name": "Stefan O'Shea",
            "url": "https://github.com/stefanoshea",
        },
        "repository": {
            "type": "git",
            "url": "https://github.com/stefanoshea/xclane.git",
        },
        "homepage": "https://github.com/stefanoshea/xclane",
        "license": "MIT",
        "server": {
            "type": "binary",
            "entry_point": "bin/xclane",
            "mcp_config": {
                "command": "${__dirname}/bin/xclane",
                "args": ["mcp"],
            },
        },
        "compatibility": {
            "platforms": ["darwin"],
        },
        "keywords": ["xcode", "swift", "ios", "macos", "simulator", "build", "worktrees", "mcp"],
    }
    return (json.dumps(manifest, indent=2) + "\n").encode("utf-8")


def package_mcpb(bin_path: Path, version: str, output_path: Path) -> str:
    """Create the .mcpb zip archive, write <output>.sha256, and return the hex SHA-256."""
    if not bin_path.is_file():
        raise FileNotFoundError(f"Binary not found: {bin_path}")

    output_path.parent.mkdir(parents=True, exist_ok=True)
    manifest_bytes = build_manifest(version)
    bin_bytes = bin_path.read_bytes()

    with zipfile.ZipFile(output_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        manifest_info = zipfile.ZipInfo("manifest.json")
        manifest_info.create_system = 3
        manifest_info.external_attr = (stat.S_IFREG | 0o644) << 16
        zf.writestr(manifest_info, manifest_bytes)

        bin_info = zipfile.ZipInfo("bin/xclane")
        bin_info.create_system = 3
        bin_info.external_attr = (stat.S_IFREG | 0o755) << 16
        zf.writestr(bin_info, bin_bytes)

    digest = hashlib.sha256(output_path.read_bytes()).hexdigest()
    sha_path = Path(f"{output_path}.sha256")
    sha_path.write_text(f"{digest}  {output_path.name}\n", encoding="utf-8")
    return digest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Package xclane into an .mcpb bundle.")
    parser.add_argument("--bin", required=True, type=Path, help="Path to the compiled xclane binary.")
    parser.add_argument("--version", required=True, help="Semantic version string (e.g. 0.5.2).")
    parser.add_argument("--output", required=True, type=Path, help="Output .mcpb file path.")
    args = parser.parse_args(argv)

    digest = package_mcpb(args.bin, args.version, args.output)
    print(digest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
