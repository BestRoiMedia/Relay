#!/usr/bin/env bash
set -euo pipefail

BIN_DIR="$HOME/.local/bin"

if [[ -x "$BIN_DIR/relay" ]]; then
  "$BIN_DIR/relay" shell-remove || true
fi

for tool in relay relay-helper relay-hook; do
  if [[ -L "$BIN_DIR/$tool" || -f "$BIN_DIR/$tool" ]]; then
    rm -f "$BIN_DIR/$tool"
    echo "Removed $BIN_DIR/$tool"
  fi
done

for app_path in "/Applications/Relay.app" "$HOME/Applications/Relay.app"; do
  if [[ -d "$app_path" ]]; then
    rm -rf "$app_path"
    echo "Removed $app_path"
  fi
done

echo "Relay uninstalled cleanly."
