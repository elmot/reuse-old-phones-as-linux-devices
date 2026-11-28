#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MAGISK_VER="30.7"
MAGISK_APK="$DIR/Magisk-v${MAGISK_VER}.apk"
MAGISK_URL="https://github.com/topjohnwu/Magisk/releases/download/v${MAGISK_VER}/Magisk-v${MAGISK_VER}.apk"
DEVICE_DEST="/sdcard/Download/Magisk-v${MAGISK_VER}.apk"

if [ ! -f "$MAGISK_APK" ]; then
    TMP_APK="$(mktemp)"
    trap 'rm -f "$TMP_APK"' EXIT
    echo "==> Downloading Magisk v${MAGISK_VER}..."
    if command -v curl >/dev/null 2>&1; then
        curl -fL --progress-bar -o "$TMP_APK" "$MAGISK_URL"
    elif command -v wget >/dev/null 2>&1; then
        wget -O "$TMP_APK" "$MAGISK_URL"
    else
        echo "Error: neither curl nor wget is installed." >&2
        exit 1
    fi
    mv "$TMP_APK" "$MAGISK_APK"
else
    echo "==> Using cached $MAGISK_APK"
fi

echo "==> Waiting for ADB device..."
adb wait-for-device

echo "==> Pushing Magisk-v${MAGISK_VER}.apk to ${DEVICE_DEST}..."
adb push "$MAGISK_APK" "$DEVICE_DEST"
echo "==> Done. Open File Manager / Downloads on the phone to install Magisk v${MAGISK_VER}."
