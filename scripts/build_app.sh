#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="MinimalistViewer"
APP_BUNDLE="${ROOT_DIR}/build/${APP_NAME}.app"

# Support CommandLineTools directly if Xcode.app is not selected
if [[ -d "/Library/Developer/CommandLineTools" && ! -d "/Applications/Xcode.app" ]]; then
    export DEVELOPER_DIR="/Library/Developer/CommandLineTools"
    SWIFT_BIN="/Library/Developer/CommandLineTools/usr/bin/swift"
else
    SWIFT_BIN="swift"
fi

echo "Building ${APP_NAME} (${CONFIG})..."
cd "${ROOT_DIR}"
mkdir -p /tmp/mv-cache
CLANG_MODULE_CACHE_PATH="/tmp/mv-cache" TMPDIR="/tmp/mv-cache" "${SWIFT_BIN}" build -c "${CONFIG}" --disable-sandbox

BIN_PATH="$(CLANG_MODULE_CACHE_PATH="/tmp/mv-cache" TMPDIR="/tmp/mv-cache" "${SWIFT_BIN}" build -c "${CONFIG}" --disable-sandbox --show-bin-path)/${APP_NAME}"

echo "Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp "${ROOT_DIR}/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
if [[ -f "${ROOT_DIR}/Resources/AppIcon.icns" ]]; then
    cp "${ROOT_DIR}/Resources/AppIcon.icns" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
fi
if [[ -d "${ROOT_DIR}/Resources/Models" ]]; then
    cp -R "${ROOT_DIR}/Resources/Models" "${APP_BUNDLE}/Contents/Resources/Models"
fi
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

# Ad-hoc sign so macOS Gatekeeper/LaunchServices handles it cleanly locally
codesign --force --deep --sign - "${APP_BUNDLE}" 2>/dev/null || true

echo "Built successfully: ${APP_BUNDLE}"
