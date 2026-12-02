#!/bin/bash
# Build an unsigned Apple Silicon .dmg of AeroOfflineRecorder.
#
# Run this on an Apple Silicon Mac with macOS 14.4 or newer, from the repo root.
# Xcode and XcodeGen are required (`brew install xcodegen`). The first run needs
# internet to clone and build whisper.cpp. Override the bundled binary with
# WHISPER_CLI=/path/to/whisper-cli if you already have an arm64 build.
#
#   git fetch --tags origin
#   git checkout v0.1.1
#   ./build_dmg.sh
#   shasum -a 256 dist/AeroOfflineRecorder-0.1.1.dmg
#
# Output: dist/AeroOfflineRecorder-0.1.1.dmg
# This script does not copy the app into /Applications and does not launch it.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/sbin:/usr/bin:/bin:$PATH"

APP_NAME="AeroOfflineRecorder"
VERSION="${VERSION:-0.1.1}"
ROOT="$PWD"
DIST="$ROOT/dist"
APP="$DIST/$APP_NAME.app"
ENTITLEMENTS="$ROOT/App/AeroOfflineRecorder.entitlements"
DMG="$DIST/${APP_NAME}-${VERSION}.dmg"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "This build is Apple Silicon only (got $(uname -m))." >&2
  exit 1
fi

command -v xcodegen >/dev/null 2>&1 || { echo "Install xcodegen (brew install xcodegen)" >&2; exit 1; }
command -v xcodebuild >/dev/null 2>&1 || { echo "Xcode is required" >&2; exit 1; }

bundle_whisper() {
  local dest="$1"
  if [[ -n "${WHISPER_CLI:-}" && -x "${WHISPER_CLI}" ]]; then
    echo "==> Using WHISPER_CLI=$WHISPER_CLI"
    cp -f "$WHISPER_CLI" "$dest"
    chmod +x "$dest"
    return 0
  fi
  if [[ -x "$ROOT/dist/whisper-cli" ]]; then
    echo "==> Using previously built dist/whisper-cli"
    cp -f "$ROOT/dist/whisper-cli" "$dest"
    chmod +x "$dest"
    return 0
  fi

  echo "==> Building whisper.cpp (arm64) so whisper-cli can be bundled"
  if [[ ! -d "$ROOT/whisper.cpp/.git" ]]; then
    rm -rf "$ROOT/whisper.cpp"
    git clone --depth 1 https://github.com/ggml-org/whisper.cpp.git "$ROOT/whisper.cpp"
  fi
  cmake -S "$ROOT/whisper.cpp" -B "$ROOT/whisper.cpp/build" \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.4 \
    -DGGML_METAL=ON
  cmake --build "$ROOT/whisper.cpp/build" --config Release -j "$(sysctl -n hw.ncpu)" --target whisper-cli
  local built=""
  for c in \
    "$ROOT/whisper.cpp/build/bin/whisper-cli" \
    "$ROOT/whisper.cpp/build/whisper-cli"
  do
    [[ -x "$c" ]] && built="$c" && break
  done
  if [[ -z "$built" ]]; then
    built="$(find "$ROOT/whisper.cpp/build" -name whisper-cli -type f -perm -111 | head -n 1 || true)"
  fi
  if [[ -z "$built" ]]; then
    echo "whisper-cli was not produced. Stop." >&2
    exit 1
  fi
  mkdir -p "$ROOT/dist"
  cp -f "$built" "$ROOT/dist/whisper-cli"
  cp -f "$built" "$dest"
  chmod +x "$dest"

  # Shared libraries must travel with the binary, and rpath must be relocatable
  # (@loader_path). A default whisper.cpp build points rpath at the local build/bin.
  local bindir
  bindir="$(dirname "$built")"
  local helpers
  helpers="$(dirname "$dest")"
  shopt -s nullglob
  for lib in "$bindir"/lib*.dylib; do
    cp -a "$lib" "$helpers/"
  done
  fix_rpath() {
    local f="$1"
    [[ -L "$f" ]] && return 0
    local paths
    paths=$(otool -l "$f" | awk '/cmd LC_RPATH/{c=1;next} c && /path/{print $2; c=0}')
    for p in $paths; do
      if [[ "$p" != "@loader_path" && "$p" != "@executable_path" ]]; then
        install_name_tool -delete_rpath "$p" "$f" || true
      fi
    done
    if ! otool -l "$f" | awk '/cmd LC_RPATH/{c=1;next} c && /path/{print $2; c=0}' | grep -qx '@loader_path'; then
      install_name_tool -add_rpath '@loader_path' "$f" || true
    fi
  }
  fix_rpath "$dest"
  for lib in "$helpers"/lib*.dylib; do
    fix_rpath "$lib"
  done
}

echo "==> Generating Xcode project"
xcodegen generate

echo "==> Building (Release, arm64)"
rm -rf build
mkdir -p build && touch build/.metadata_never_index
xcodebuild \
  -project AeroOfflineRecorder.xcodeproj \
  -scheme AeroOfflineRecorder \
  -configuration Release \
  -derivedDataPath build \
  -destination 'platform=macOS,arch=arm64' \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  build

BUILT="build/Build/Products/Release/${APP_NAME}.app"
if [[ ! -d "$BUILT" ]]; then
  echo "Build product not found: $BUILT" >&2
  exit 1
fi

echo "==> Staging app in dist/ (not installing)"
rm -rf "$DIST/$APP_NAME.app" "$DIST/dmg"
mkdir -p "$DIST"
ditto "$BUILT" "$APP"
mkdir -p "$APP/Contents/Helpers"
bundle_whisper "$APP/Contents/Helpers/whisper-cli"

echo "==> Ad-hoc signing"
for f in "$APP/Contents/Helpers"/lib*.dylib "$APP/Contents/Helpers/whisper-cli"; do
  [[ -e "$f" && ! -L "$f" ]] || continue
  codesign --force --sign - --timestamp=none "$f"
done
codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --verbose=2 "$APP" || true
codesign --display --verbose=2 "$APP" || true

# xcodegen generate rewrites App/Info.plist. Without explicit info.properties it
# replaces $(MARKETING_VERSION) / $(CURRENT_PROJECT_VERSION) with 1.0 / 1, and the
# built app reports that even when the pbxproj still says 0.1.1 / 2.
echo "==> Checking staged app version"
PLIST="$APP/Contents/Info.plist"
SHORT=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")
BUILD_NUM=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")
if [[ "$SHORT" != "0.1.1" || "$BUILD_NUM" != "2" ]]; then
  echo "Staged ${APP_NAME}.app has CFBundleShortVersionString=${SHORT} CFBundleVersion=${BUILD_NUM}; expected 0.1.1 and 2." >&2
  exit 1
fi

echo "==> Creating $DMG"
rm -rf "$DIST/dmg"
mkdir -p "$DIST/dmg"
ditto "$APP" "$DIST/dmg/${APP_NAME}.app"
ln -s /Applications "$DIST/dmg/Applications"
cp "$ROOT/docs/INSTALL.txt" "$DIST/dmg/Как открыть.txt"
rm -f "$DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$DIST/dmg" -ov -format UDZO "$DMG"
rm -rf "$DIST/dmg"

echo "Done: $DMG"
ls -lh "$DMG"
echo "The app was not launched and was not copied to /Applications."
