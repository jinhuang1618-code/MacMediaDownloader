#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MacMediaDownloader"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

cd "${ROOT_DIR}"
export TMPDIR="/tmp"
export CLANG_MODULE_CACHE_PATH="/tmp/mmd-clang-cache"
mkdir -p "${TMPDIR}" "${CLANG_MODULE_CACHE_PATH}"

swift build -c release --disable-sandbox --cache-path "/tmp/mmd-swiftpm-cache"

BIN_PATH="$(swift build -c release --disable-sandbox --cache-path "/tmp/mmd-swiftpm-cache" --show-bin-path)/${APP_NAME}"

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp "${BIN_PATH}" "${MACOS_DIR}/${APP_NAME}"
chmod +x "${MACOS_DIR}/${APP_NAME}"

if [ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

if [ -f "${ROOT_DIR}/Resources/StatusBarIcon.png" ]; then
    cp "${ROOT_DIR}/Resources/StatusBarIcon.png" "${RESOURCES_DIR}/StatusBarIcon.png"
fi

if [ -f "${ROOT_DIR}/Resources/StatusBarIcon@2x.png" ]; then
    cp "${ROOT_DIR}/Resources/StatusBarIcon@2x.png" "${RESOURCES_DIR}/StatusBarIcon@2x.png"
fi

if [ -d "${ROOT_DIR}/Resources/bin" ]; then
    cp -R "${ROOT_DIR}/Resources/bin" "${RESOURCES_DIR}/bin"
    chmod +x "${RESOURCES_DIR}/bin/yt-dlp" "${RESOURCES_DIR}/bin/ffmpeg" 2>/dev/null || true
    if [ -d "${RESOURCES_DIR}/bin/lib" ]; then
        for dylib in "${RESOURCES_DIR}/bin/lib/"*.dylib; do
            [ -f "${dylib}" ] && codesign --force --sign - "${dylib}"
        done
    fi
    [ -f "${RESOURCES_DIR}/bin/ffmpeg" ] && codesign --force --sign - "${RESOURCES_DIR}/bin/ffmpeg"
    [ -f "${RESOURCES_DIR}/bin/yt-dlp" ] && codesign --force --sign - "${RESOURCES_DIR}/bin/yt-dlp"
fi

cat > "${CONTENTS_DIR}/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>${APP_NAME}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.local.${APP_NAME}</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>MediaDownloader MVP</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoads</key>
        <true/>
    </dict>
</dict>
</plist>
EOF

codesign --force --deep --sign - "${APP_BUNDLE}"
echo "Built app bundle: ${APP_BUNDLE}"
