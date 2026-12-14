#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MacMediaDownloader"
APP_BUNDLE="${ROOT_DIR}/dist/${APP_NAME}.app"
DMG_PATH="${ROOT_DIR}/dist/${APP_NAME}.dmg"
STAGING_DIR="/tmp/${APP_NAME}-dmg-staging"

bash "${ROOT_DIR}/scripts/build_app.sh"

rm -rf "${STAGING_DIR}" "${DMG_PATH}"
mkdir -p "${STAGING_DIR}"
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

hdiutil create \
    -volname "MediaDownloader" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"

rm -rf "${STAGING_DIR}"
echo "Built DMG installer: ${DMG_PATH}"
