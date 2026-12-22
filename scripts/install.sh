#!/bin/bash
# Builds Orbit in Release and copies it to /Applications.
# Run from the project root: bash scripts/install.sh
set -e
set -o pipefail

SCHEME="Orbit"
BUILD_DIR="/tmp/orbit-release"
APP="$BUILD_DIR/Build/Products/Release/Orbit.app"
DEST="/Applications/Orbit.app"
LOG="$BUILD_DIR/build.log"

echo "🔨 Building ${SCHEME} (Release)…"
rm -rf "$APP"
mkdir -p "$BUILD_DIR"
xcodebuild \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath "$BUILD_DIR" \
  build 2>&1 | tee "$LOG" | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | grep -v "^ *warning:" \
  || { echo "❌ Build failed — full log: ${LOG}" >&2; exit 1; }

if [ ! -d "$APP" ]; then
  echo "❌ Build did not produce ${APP}" >&2
  exit 1
fi

echo "📦 Installing to ${DEST}…"
rm -rf "$DEST"
cp -R "$APP" "$DEST"

echo "✅ Orbit installed — open from Launchpad or Spotlight"
open "$DEST"
