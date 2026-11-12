#!/bin/bash
# Build AeroOfflineRecorder for Apple Silicon, embed whisper-cli, ad-hoc sign, wrap a .dmg.
# Does NOT install into /Applications, does NOT launch the app, does NOT touch MeetingRecorder.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/sbin:/usr/bin:/bin:$PATH"

APP_NAME="AeroOfflineRecorder"
VERSION="${VERSION:-0.1.0}"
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
codesign --force --sign - --timestamp=none "$APP/Contents/Helpers/whisper-cli"
codesign --force --sign - --timestamp=none --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --verbose=2 "$APP" || true
codesign --display --verbose=2 "$APP" || true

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
