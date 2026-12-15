#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="LumiLyric"
BUNDLE_ID="com.zhenghuan.LumiLyric"
INSTALL_PATH="${LUMILYRIC_INSTALL_PATH:-/Applications/${APP_NAME}.app}"
[[ "$INSTALL_PATH" = /* ]] || INSTALL_PATH="$PWD/$INSTALL_PATH"

SIGN_IDENTITY="${SIGN_IDENTITY:-${CODESIGN_IDENTITY:-${LUMILYRIC_SIGN_IDENTITY:-}}}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  # Use the hash to distinguish certificates with identical display names.
  # An empty or unavailable keychain is normal on a fresh Mac.
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null |
    awk '/"Apple Development/ && !found { print $2; found = 1 }')" || SIGN_IDENTITY=""
  if [[ -z "$SIGN_IDENTITY" ]]; then
    echo "==> No Apple Development identity available. Using local ad-hoc signing."
    SIGN_IDENTITY="-"
  fi
fi

if [[ "$INSTALL_PATH" != *.app || -L "$INSTALL_PATH" ]]; then
  echo "ERROR: Choose a non-symlink .app installation path." >&2
  exit 1
fi

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/lumilyric-pkg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

echo "==> [1/5] Building ${APP_NAME} (Release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${APP_NAME}"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: Release binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> [2/5] Generating vector AppIcon.icns..."
ICONSET_DIR="${STAGING_DIR}/AppIcon.iconset"
swift "${ROOT_DIR}/scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "${STAGING_DIR}/AppIcon.icns"

echo "==> [3/5] Assembling ${APP_NAME}.app bundle..."
BUNDLE_DIR="${STAGING_DIR}/${APP_NAME}.app"
mkdir -p "${BUNDLE_DIR}/Contents/MacOS" "${BUNDLE_DIR}/Contents/Resources"
cp "$BIN_PATH" "${BUNDLE_DIR}/Contents/MacOS/${APP_NAME}"
chmod +x "${BUNDLE_DIR}/Contents/MacOS/${APP_NAME}"
cp "${STAGING_DIR}/AppIcon.icns" "${BUNDLE_DIR}/Contents/Resources/AppIcon.icns"

cat > "${BUNDLE_DIR}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>LumiLyric 需要连接 Spotify 和 Apple Music 以获取当前播放歌曲、进度与封面，并支持上一首、播放/暂停与下一首控制。</string>
</dict>
</plist>
EOF

echo "==> [4/5] Signing and verifying ${APP_NAME}.app..."
codesign --force --deep --sign "$SIGN_IDENTITY" --timestamp=none "$BUNDLE_DIR"
codesign --verify --deep --strict --verbose=2 "$BUNDLE_DIR"

echo "==> [5/5] Installing to ${INSTALL_PATH}..."
mkdir -p "$(dirname "$INSTALL_PATH")"
if [[ -e "$INSTALL_PATH" ]]; then
  existing_id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$INSTALL_PATH/Contents/Info.plist" 2>/dev/null || true)"
  if [[ "$existing_id" != "$BUNDLE_ID" ]]; then
    echo "ERROR: Refusing to replace a different application at $INSTALL_PATH." >&2
    exit 1
  fi
  if [[ "$INSTALL_PATH" = "/Applications/${APP_NAME}.app" ]] && pgrep -x "$APP_NAME" >/dev/null; then
    pkill -x "$APP_NAME" || true
    sleep 0.4
  fi
  rm -rf "$INSTALL_PATH"
fi
cp -R "$BUNDLE_DIR" "$INSTALL_PATH"

codesign --verify --deep --strict --verbose=2 "$INSTALL_PATH"

echo "==> Done! Installed and verified: ${INSTALL_PATH}"
