#!/bin/bash
# Builds a release PhotoApp.app into ./build
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/PhotoApp"

APP="build/Photo App.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PhotoApp"
cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null
echo "Built: $PWD/$APP"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf "/Applications/Photo App.app"
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/Photo App.app"
fi
