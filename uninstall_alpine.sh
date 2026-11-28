#!/usr/bin/env bash
set -euo pipefail

echo "==> Waiting for ADB device..."
adb wait-for-device

echo "==> Detecting device and root access..."
MANUFACTURER="$(adb shell "getprop ro.product.manufacturer" </dev/null | tr -d '\r\n')"
MODEL="$(adb shell "getprop ro.product.model" </dev/null | tr -d '\r\n')"
echo "    Device: ${MANUFACTURER} ${MODEL}"

if ! adb shell "su -mm -c id" </dev/null 2>/dev/null | grep -q "uid=0(root)"; then
    echo "Error: Device is not rooted (or root access via 'su -mm' was denied)." >&2
    exit 1
fi

ROOT_MGR="$(adb shell "su -mm -c '[ -d /data/adb ] && echo MAGISK || { [ -x /system/xbin/daemonsu ] && echo SUPERSU || echo UNKNOWN; }'" </dev/null | tr -d '\r\n')"

echo ""
RM_CHARGER="n"
if [ "$ROOT_MGR" = "MAGISK" ]; then
    read -rp "Remove auto-boot-charger.sh from Magisk? [y/N]: " RM_CHARGER
fi
read -rp "Remove boot-alpine.sh and net-watch.sh? [y/N]: " RM_BOOT
read -rp "Remove Alpine filesystem, start script, and BusyBox helper? ALL Alpine data will be lost! [y/N]: " RM_ALPINE
read -rp "Reboot the phone after uninstall? [y/N]: " DO_REBOOT

if [[ "$RM_CHARGER" =~ ^[Yy]$ ]]; then
    echo "==> Removing auto-boot-charger.sh..."
    adb shell "su -mm -c 'rm -f /data/adb/post-fs-data.d/auto-boot-charger.sh /data/adb/service.d/auto-boot-charger.sh'"
fi

if [[ "$RM_BOOT" =~ ^[Yy]$ ]]; then
    echo "==> Removing boot-alpine.sh and net-watch.sh..."
    if [ "$ROOT_MGR" = "MAGISK" ]; then
        adb shell "su -mm -c 'rm -f /data/adb/service.d/boot-alpine.sh /data/local/net-watch.sh /data/local/tmp/net-watch.pid /data/local/tmp/boot-alpine.log'"
    elif [ "$ROOT_MGR" = "SUPERSU" ]; then
        adb shell "su -mm -c 'mount -o rw,remount /system && rm -f /system/su.d/boot-alpine.sh && mount -o ro,remount /system; rm -f /data/local/net-watch.sh /data/local/tmp/net-watch.pid /data/local/tmp/boot-alpine.log'"
    else
        adb shell "su -mm -c 'rm -f /data/local/net-watch.sh /data/local/tmp/net-watch.pid /data/local/tmp/boot-alpine.log'"
    fi
fi

if [[ "$RM_ALPINE" =~ ^[Yy]$ ]]; then
    echo "==> Removing Alpine Linux image, start script, and BusyBox helper..."
    adb shell "su -mm -c 'rm -rf /data/local/bin /data/local/alpine.bin /data/media/0/alpine.bin /data/local/start-alpine.sh /data/local/tmp/alpine.tar /data/local/tmp/setup.sh /data/local/tmp/power-daemon.py /data/local/tmp/power-and-status-daemon.py'"
fi

if [[ "$DO_REBOOT" =~ ^[Yy]$ ]]; then
    echo "==> Rebooting phone..."
    adb reboot
fi
