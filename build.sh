#!/bin/bash
# Builds PRBar.app from PRBar.swift. No Xcode project needed — just the
# command line tools (xcode-select --install).
#
#   ./build.sh            build into ./build/PRBar.app
#   ./build.sh --install  build, then move it to /Applications and launch it

set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="PRBar"
BUNDLE_ID="dev.local.prbar"
BUILD_DIR="build"
APP_DIR="$BUILD_DIR/$APP_NAME.app"
# Pinned so the binary actually runs on the version Info.plist advertises —
# without this, swiftc targets whatever SDK the build machine happens to have.
MIN_MACOS="13.0"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc not found. Install the Xcode command line tools:"
  echo "  xcode-select --install"
  exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS"

# -parse-as-library: a lone .swift file is otherwise compiled in script mode,
# where top-level code conflicts with the @main entry point.
compile_slice() {
  swiftc -O -parse-as-library \
    -target "$1-apple-macos$MIN_MACOS" \
    -o "$2" "$APP_NAME.swift"
}

NATIVE_ARCH="$(uname -m)"
case "$NATIVE_ARCH" in
  arm64)  OTHER_ARCH="x86_64" ;;
  x86_64) OTHER_ARCH="arm64" ;;
  *)      OTHER_ARCH="" ;;
esac

SLICES=()

echo "Compiling ($NATIVE_ARCH)..."
compile_slice "$NATIVE_ARCH" "$BUILD_DIR/$APP_NAME-$NATIVE_ARCH"
SLICES+=("$BUILD_DIR/$APP_NAME-$NATIVE_ARCH")

# Best effort: a universal binary means Intel Macs can run it too, but a
# missing cross-compilation SDK shouldn't break the build.
if [[ -n "$OTHER_ARCH" ]]; then
  echo "Compiling ($OTHER_ARCH)..."
  if compile_slice "$OTHER_ARCH" "$BUILD_DIR/$APP_NAME-$OTHER_ARCH"; then
    SLICES+=("$BUILD_DIR/$APP_NAME-$OTHER_ARCH")
  else
    echo "Note: couldn't build the $OTHER_ARCH slice — this build is $NATIVE_ARCH only."
  fi
fi

lipo -create "${SLICES[@]}" -output "$APP_DIR/Contents/MacOS/$APP_NAME"
rm -f "${SLICES[@]}"

cat > "$APP_DIR/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>PRBar checks your open browser tabs so that clicking a pull request switches to the tab you already have open, instead of opening a duplicate.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature keeps the Keychain item bound to a stable identity across rebuilds.
codesign --force --sign - "$APP_DIR" >/dev/null 2>&1 || \
  echo "Note: ad-hoc signing failed; the app still runs."

echo "Built $APP_DIR"

if [[ "${1:-}" == "--install" ]]; then
  # `open` only re-activates an app that's already running, so without this the
  # old binary stays in the menu bar and the new build appears to do nothing.
  if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
    echo "Quitting the running copy..."
    osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -x "$APP_NAME" >/dev/null 2>&1 || break
      /bin/sleep 0.2
    done
    pkill -x "$APP_NAME" >/dev/null 2>&1 || true
  fi

  echo "Installing to /Applications..."
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP_DIR" /Applications/
  open "/Applications/$APP_NAME.app"
  echo "Running. Look for the pull request icon in your menu bar."
else
  echo "Try it with:  open $APP_DIR"
fi
