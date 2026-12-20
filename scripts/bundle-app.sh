#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/Copycat.app"

echo "Building release binary ($(uname -m))..."
swift build -c release --package-path "$ROOT" "$@"
BIN_DIR="$(swift build -c release --package-path "$ROOT" --show-bin-path "$@")"
BIN_PATH="$BIN_DIR/Copycat"

echo "Packaging $APP_DIR..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources/Fonts"

cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Copycat"
strip -x "$APP_DIR/Contents/MacOS/Copycat" 2>/dev/null || true
cp "$ROOT/Resources/Info.plist" "$APP_DIR/Contents/Info.plist"
BUILD_COMMIT="$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || true)"
BUILD_DATE="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
if [ -n "$BUILD_COMMIT" ]; then
  /usr/libexec/PlistBuddy -c "Delete :CopycatBuildCommit" "$APP_DIR/Contents/Info.plist" >/dev/null 2>&1 || true
  /usr/libexec/PlistBuddy -c "Add :CopycatBuildCommit string $BUILD_COMMIT" "$APP_DIR/Contents/Info.plist" >/dev/null 2>&1 || true
fi
/usr/libexec/PlistBuddy -c "Delete :CopycatBuildDate" "$APP_DIR/Contents/Info.plist" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c "Add :CopycatBuildDate string $BUILD_DATE" "$APP_DIR/Contents/Info.plist" >/dev/null 2>&1 || true
cp "$ROOT/Resources/Fonts/"*.ttf "$APP_DIR/Contents/Resources/Fonts/"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi
if [ -f "$ROOT/Resources/CopycatMark.png" ]; then
  cp "$ROOT/Resources/CopycatMark.png" "$APP_DIR/Contents/Resources/CopycatMark.png"
fi

# Copy only the active Copycat SwiftPM resource bundle (never stale bundles from earlier package names)
for bundle in "$BIN_DIR"/Copycat_*.bundle; do
  if [ -d "$bundle" ]; then
    cp -R "$bundle" "$APP_DIR/Contents/Resources/"
  fi
done

codesign --force --deep --sign - "$APP_DIR" >/dev/null 2>&1 || true

echo "Done: $APP_DIR"
du -sh "$APP_DIR"
