#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="MinimalistViewer"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"

# Read version from Info.plist (defaults to 0.1.0)
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "${ROOT_DIR}/Info.plist" 2>/dev/null || echo "0.1.0")"
DMG_PATH="${ROOT_DIR}/build/${APP_NAME}-${VERSION}-arm64.dmg"
STAGING_DIR="/tmp/mv-dmg-staging"

# Ensure release .app is freshly built
"${ROOT_DIR}/scripts/build_app.sh" release

echo "Staging DMG contents..."
rm -rf "${STAGING_DIR}" "${DMG_PATH}"
mkdir -p "${STAGING_DIR}"
cp -R "${APP_BUNDLE}" "${STAGING_DIR}/${APP_NAME}.app"
ln -s /Applications "${STAGING_DIR}/Applications"

echo "Creating ${DMG_PATH}..."
hdiutil create \
    -volname "Minimalist Viewer ${VERSION}" \
    -srcfolder "${STAGING_DIR}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"

rm -rf "${STAGING_DIR}"
echo "DMG ready: ${DMG_PATH}"
ls -lh "${DMG_PATH}"
