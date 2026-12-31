#!/usr/bin/env bash
# Build, sign and install Melo. Keep the SwiftPM product and bundle ID stable for upgrades.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Melo"
SWIFT_PRODUCT="LumiLyric"
BUNDLE_ID="com.zhenghuan.LumiLyric"
DEFAULT_PATH="/Applications/${APP_NAME}.app"
LEGACY_PATH="/Applications/LumiLyric.app"
INSTALL_PATH="${MELO_INSTALL_PATH:-${LUMILYRIC_INSTALL_PATH:-$DEFAULT_PATH}}"
[[ "$INSTALL_PATH" = /* ]] || INSTALL_PATH="$PWD/$INSTALL_PATH"

bundle_id_at() {
  /usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null || true
}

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

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/melo-pkg.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT

echo "==> [1/5] Building ${APP_NAME} (Release)..."
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$(swift build -c release --show-bin-path)/${SWIFT_PRODUCT}"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "ERROR: Release binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "==> [2/5] Generating Melo AppIcon.icns..."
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
    <string>1.3.0</string>
    <key>CFBundleVersion</key>
    <string>130</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsLocalNetworking</key>
        <true/>
    </dict>
    <key>NSLocalNetworkUsageDescription</key>
    <string>连接你在多端同步中指定的局域网 MeloSync 服务器，汇总各设备的听歌记录。</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppleEventsUsageDescription</key>
    <string>${APP_NAME} 需要连接 Spotify 和 Apple Music 以获取当前播放歌曲、进度与封面，并支持上一首、播放/暂停与下一首控制。</string>
</dict>
</plist>
EOF

echo "==> [4/5] Signing and verifying ${APP_NAME}.app..."
codesign --force --deep --sign "$SIGN_IDENTITY" --timestamp=none "$BUNDLE_DIR"
codesign --verify --deep --strict --verbose=2 "$BUNDLE_DIR"

if [[ ( "$INSTALL_PATH" = "$DEFAULT_PATH" || "$INSTALL_PATH" = "$LEGACY_PATH" ) &&
      -d "$LEGACY_PATH" && "$(bundle_id_at "$LEGACY_PATH")" = "$BUNDLE_ID" ]]; then
  if pgrep -x LumiLyric >/dev/null; then
    echo "Please quit LumiLyric before installing Melo so it can finish saving your data. Then run this script again." >&2
    exit 1
  fi
  if [[ "$INSTALL_PATH" = "$DEFAULT_PATH" ]]; then
    echo "==> Melo shares settings and history with LumiLyric. Do not run both apps together."
    echo "==> After verifying Melo, move only the old ${LEGACY_PATH} to the Trash."
  fi
fi

echo "==> [5/5] Installing ${APP_NAME} to ${INSTALL_PATH}..."
mkdir -p "$(dirname "$INSTALL_PATH")"
if [[ -e "$INSTALL_PATH" ]]; then
  if [[ "$(bundle_id_at "$INSTALL_PATH")" != "$BUNDLE_ID" ]]; then
    echo "ERROR: Refusing to replace a different application at $INSTALL_PATH." >&2
    exit 1
  fi
  if [[ "$INSTALL_PATH" = "$DEFAULT_PATH" ]] && pgrep -x "$APP_NAME" >/dev/null; then
    echo "Please quit ${APP_NAME} and run this script again to finish upgrading." >&2
    exit 1
  fi
  rm -rf "$INSTALL_PATH"
fi
cp -R "$BUNDLE_DIR" "$INSTALL_PATH"

codesign --verify --deep --strict --verbose=2 "$INSTALL_PATH"

echo "==> ${APP_NAME} installed and verified: ${INSTALL_PATH}"
