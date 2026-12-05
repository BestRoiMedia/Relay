#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
DIST_DIR="$ROOT_DIR/dist"
APP_PATH="$BUILD_DIR/app/Relay.app"
VERSION="${RELAY_VERSION:-1.0.0}"
DMG_NAME="Relay-${VERSION}-arm64.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"

echo "==> Building Release arm64 Relay.app..."
cmake -S "$ROOT_DIR" -B "$BUILD_DIR" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
cmake --build "$BUILD_DIR" --parallel

echo "==> Verifying bundle signature..."
codesign --verify --deep --strict "$APP_PATH"

echo "==> Staging DMG contents..."
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/relay-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

cp -R "$APP_PATH" "$STAGE_DIR/Relay.app"
ln -s /Applications "$STAGE_DIR/Applications"
if [[ -f "$ROOT_DIR/app/resources/Relay.icns" ]]; then
  cp "$ROOT_DIR/app/resources/Relay.icns" "$STAGE_DIR/.VolumeIcon.icns"
fi

mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH"

echo "==> Creating compressed disk image $DMG_PATH..."
hdiutil create \
  -volname "Relay" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "==> Done: $DMG_PATH"
mkdir -p "$BUILD_DIR" && touch "$BUILD_DIR/.metadata_never_index"
ls -lh "$DMG_PATH"
