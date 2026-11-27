#!/bin/sh
set -eu

REPO="stefanoshea/xclane"
INSTALL_DIR="${XCLANE_INSTALL_DIR:-$HOME/.local/bin}"
VERSION="${XCLANE_VERSION:-latest}"
CLIENT="${XCLANE_CLIENT:-}"

usage() {
    cat <<'EOF'
Install xclane on macOS (Apple Silicon prebuilt release or Intel source build).

Usage:
  install.sh [--client <antigravity|claude|codex|all>] [--version <vX.Y.Z|latest>] [--dir <path>]

Environment variables:
  XCLANE_VERSION      Release tag to install (default: latest)
  XCLANE_INSTALL_DIR  Destination directory (default: $HOME/.local/bin)
  XCLANE_CLIENT       Optional client integration to configure after install
EOF
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --client)
            [ "$#" -ge 2 ] || { echo "error: --client requires a value" >&2; exit 2; }
            CLIENT="$2"
            shift 2
            ;;
        --version)
            [ "$#" -ge 2 ] || { echo "error: --version requires a value" >&2; exit 2; }
            VERSION="$2"
            shift 2
            ;;
        --dir)
            [ "$#" -ge 2 ] || { echo "error: --dir requires a value" >&2; exit 2; }
            INSTALL_DIR="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [ "$(uname -s)" != "Darwin" ]; then
    echo "error: xclane supports macOS (Darwin) only." >&2
    exit 1
fi

ARCH="$(uname -m)"

if [ "$VERSION" = "latest" ]; then
    EFFECTIVE_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")"
    TAG="${EFFECTIVE_URL##*/}"
    case "$TAG" in
        v*) ;;
        *)
            echo "error: failed to resolve latest release tag from $EFFECTIVE_URL" >&2
            exit 1
            ;;
    esac
else
    case "$VERSION" in
        v*) TAG="$VERSION" ;;
        *) TAG="v$VERSION" ;;
    esac
fi

TMPDIR="$(mktemp -d "${TMPDIR:-/tmp}/xclane-install.XXXXXX")"
trap 'rm -rf "$TMPDIR"' EXIT

echo "Installing xclane $TAG ($ARCH) to $INSTALL_DIR..."

if [ "$ARCH" = "arm64" ]; then
    TARBALL="xclane-${TAG}-macos-arm64.tar.gz"
    BASE_URL="https://github.com/$REPO/releases/download/${TAG}"
    curl -fsSL "$BASE_URL/$TARBALL" -o "$TMPDIR/$TARBALL"
    curl -fsSL "$BASE_URL/${TARBALL}.sha256" -o "$TMPDIR/${TARBALL}.sha256"
    (cd "$TMPDIR" && shasum -a 256 -c "${TARBALL}.sha256")
    tar -xzf "$TMPDIR/$TARBALL" -C "$TMPDIR"
    mkdir -p "$INSTALL_DIR"
    install -m 755 "$TMPDIR/xclane" "$INSTALL_DIR/xclane"
elif [ "$ARCH" = "x86_64" ]; then
    if ! command -v swift >/dev/null 2>&1; then
        echo "error: prebuilt binaries are published for arm64; Intel builds require Swift 6 / Xcode Command Line Tools." >&2
        exit 1
    fi
    SRC_TARBALL="$TMPDIR/src.tar.gz"
    curl -fsSL "https://github.com/$REPO/archive/refs/tags/${TAG}.tar.gz" -o "$SRC_TARBALL"
    tar -xzf "$SRC_TARBALL" -C "$TMPDIR"
    SRC_DIR="$(find "$TMPDIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
    [ -n "$SRC_DIR" ] || { echo "error: failed to locate extracted source directory" >&2; exit 1; }
    (cd "$SRC_DIR" && swift build -c release)
    mkdir -p "$INSTALL_DIR"
    install -m 755 "$SRC_DIR/.build/release/xclane" "$INSTALL_DIR/xclane"
else
    echo "error: unsupported macOS architecture: $ARCH" >&2
    exit 1
fi

INSTALLED_VERSION="$("$INSTALL_DIR/xclane" --version)"
echo "Installed $INSTALLED_VERSION at $INSTALL_DIR/xclane"

if [ -n "$CLIENT" ]; then
    "$INSTALL_DIR/xclane" plugin install --client "$CLIENT" --skip-binary
fi

case ":$PATH:" in
    *":$INSTALL_DIR:"*) ;;
    *)
        echo ""
        echo "Note: $INSTALL_DIR is not on your PATH. Add it with:"
        echo "  export PATH=\"$INSTALL_DIR:\$PATH\""
        ;;
esac

if [ -z "$CLIENT" ]; then
    echo ""
    echo "Next: configure MCP/skills/hooks for Antigravity, Claude Code, and Codex:"
    echo "  xclane plugin install --client all"
fi
