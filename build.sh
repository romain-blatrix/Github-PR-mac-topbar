#!/usr/bin/env bash
# Builds PRBar.app into ./build.
#
#   ./build.sh            build only
#   ./build.sh --install  build, copy to /Applications and launch
#   ./build.sh --zip      build and package build/PRBar.zip to share
#
# Environment (all optional):
#   BUNDLE_ID   app identifier; also names the Keychain item and the settings file
#               (default: io.github.prbar.PRBar)
#   VERSION     version shown in Finder (default: latest git tag, else 1.0)
#   UNIVERSAL=1 build for Apple Silicon and Intel (needs full Xcode)
set -euo pipefail
cd "$(dirname "$0")"

APP="PRBar"
OUT="build/$APP.app"
BUNDLE_ID="${BUNDLE_ID:-io.github.prbar.PRBar}"
VERSION="${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || true)}"
VERSION="${VERSION:-1.0}"

ARCH_FLAGS=()
if [[ "${UNIVERSAL:-0}" == "1" ]]; then
  ARCH_FLAGS=(--arch arm64 --arch x86_64)
fi

swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN_DIR="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)"

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"
cp "$BIN_DIR/$APP" "$OUT/Contents/MacOS/$APP"
cp Resources/Info.plist "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BUNDLE_ID" "$OUT/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$OUT/Contents/Info.plist"

# App icon: AppIcon.png (1024px) → AppIcon.icns
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$OUT/Contents/Resources/AppIcon.icns"

# Ad-hoc signature so notifications, Keychain and launch at login work.
codesign --force --sign - --timestamp=none "$OUT"

echo "Built $OUT ($BUNDLE_ID $VERSION)"

case "${1:-}" in
  --install)
    pkill -x "$APP" 2>/dev/null || true
    rm -rf "/Applications/$APP.app"
    cp -R "$OUT" /Applications/
    # Refresh the icon macOS shows in notifications and Finder.
    touch "/Applications/$APP.app"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/$APP.app" || true
    open "/Applications/$APP.app"
    echo "Installed to /Applications and launched."
    ;;
  --zip)
    rm -f "build/$APP.zip"
    ditto -c -k --keepParent "$OUT" "build/$APP.zip"
    echo "Packaged build/$APP.zip"
    ;;
esac
