#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_SRC="$BUILD_DIR/app/Relay.app"
BIN_DIR="$HOME/.local/bin"

INSTALL_DIR="/Applications"
if [[ "${1:-}" == "--user" ]]; then
  INSTALL_DIR="$HOME/Applications"
fi

if [[ ! -d "$APP_SRC" ]]; then
  echo "==> Building Release arm64 Relay.app..."
  cmake -S "$ROOT_DIR" -B "$BUILD_DIR" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
  cmake --build "$BUILD_DIR" --parallel
fi

mkdir -p "$INSTALL_DIR"
APP_DST="$INSTALL_DIR/Relay.app"

echo "==> Installing Relay.app to $APP_DST..."
rm -rf "$APP_DST"
cp -R "$APP_SRC" "$APP_DST"
codesign --force --deep --sign - "$APP_DST" >/dev/null 2>&1 || true

# Prevent Spotlight/LaunchServices from showing build/app/Relay.app as a duplicate app
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREG" ]]; then
  "$LSREG" -u "$APP_SRC" >/dev/null 2>&1 || true
  "$LSREG" -f "$APP_DST" >/dev/null 2>&1 || true
fi
rm -rf "$APP_SRC"
mkdir -p "$BUILD_DIR" && touch "$BUILD_DIR/.metadata_never_index"

echo "==> Installing CLI helpers to $BIN_DIR..."
mkdir -p "$BIN_DIR"
for tool in relay relay-helper relay-hook; do
  ln -sf "$APP_DST/Contents/Helpers/$tool" "$BIN_DIR/$tool"
done

echo ""
echo "Installed:"
echo "  App: $APP_DST"
echo "  CLI: $BIN_DIR/relay (linked to bundled helpers)"
echo ""
echo "Next steps:"
echo "  1. Open Relay from Applications (or run: open \"$APP_DST\")"
echo "  2. Watch a terminal session: relay watch -- <your-agent-cli>"
echo "  3. Optional project hooks:   relay hook-install /path/to/project"
echo "  4. Optional shell wrapper:   relay shell-setup <command>"
