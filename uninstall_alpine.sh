#!/usr/bin/env bash
set -euo pipefail

echo "==> Waiting for ADB device..."
adb wait-for-device

echo "==> Checking device model and root access..."
DEVICE_INFO="$(adb shell "getprop ro.product.manufacturer; getprop ro.product.brand; getprop ro.product.model; getprop ro.build.display.id; getprop ro.build.fingerprint" | tr -d '\r')"
if ! grep -iqE 'meizu|flyme' <<< "$DEVICE_INFO"; then
    echo "WARNING: Connected device does not appear to be a Meizu/Flyme phone:" >&2
    echo "$DEVICE_INFO" >&2
    read -rp "Continue anyway? [y/N]: " CONTINUE_NON_MEIZU
    if [[ ! "$CONTINUE_NON_MEIZU" =~ ^[Yy]$ ]]; then
        echo "Aborted." >&2
        exit 1
    fi
fi

if ! adb shell "su -mm -c id" 2>/dev/null | grep -q "uid=0(root)"; then
    echo "Error: Device is not rooted (or root access via 'su -mm' was denied)." >&2
    exit 1
fi

echo ""
read -rp "Remove auto-boot-charger.sh from Magisk? [y/N]: " RM_CHARGER
read -rp "Remove boot-alpine.sh from Magisk? [y/N]: " RM_BOOT
read -rp "Remove Alpine filesystem and start script? ALL Alpine data will be lost! [y/N]: " RM_ALPINE
read -rp "Reboot the phone after uninstall? [y/N]: " DO_REBOOT

if [[ "$RM_CHARGER" =~ ^[Yy]$ ]]; then
    echo "==> Removing auto-boot-charger.sh..."
    adb shell "su -mm -c 'rm -f /data/adb/post-fs-data.d/auto-boot-charger.sh /data/adb/service.d/auto-boot-charger.sh'"
fi

if [[ "$RM_BOOT" =~ ^[Yy]$ ]]; then
    echo "==> Removing boot-alpine.sh and net-watch.sh..."
    adb shell "su -mm -c 'rm -f /data/adb/service.d/boot-alpine.sh /data/local/net-watch.sh /data/local/tmp/net-watch.pid /data/local/tmp/boot-alpine.log'"
fi

if [[ "$RM_ALPINE" =~ ^[Yy]$ ]]; then
    echo "==> Removing Alpine Linux image and start script..."
    adb shell "su -mm -c 'rm -f /data/local/alpine.bin /data/media/0/alpine.bin /data/local/start-alpine.sh /data/local/tmp/alpine.tar /data/local/tmp/setup.sh /data/local/tmp/power-daemon.py /data/local/tmp/power-and-status-daemon.py'"
fi

if [[ "$DO_REBOOT" =~ ^[Yy]$ ]]; then
    echo "==> Rebooting phone..."
    adb reboot
fi
