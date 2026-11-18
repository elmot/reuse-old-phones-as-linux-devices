#!/usr/bin/env bash
set -euo pipefail

read -rp "Remove auto-boot-charger.sh from Magisk? [y/N]: " RM_CHARGER
read -rp "Remove boot-alpine.sh from Magisk? [y/N]: " RM_BOOT
read -rp "Remove Alpine filesystem and start script? ALL Alpine data will be lost! [y/N]: " RM_ALPINE
read -rp "Reboot the phone after uninstall? [y/N]: " DO_REBOOT

adb wait-for-device

if [[ "$RM_CHARGER" =~ ^[Yy]$ ]]; then
    echo "==> Removing auto-boot-charger.sh..."
    adb shell "su -mm -c 'rm -f /data/adb/post-fs-data.d/auto-boot-charger.sh /data/adb/service.d/auto-boot-charger.sh'"
fi

if [[ "$RM_BOOT" =~ ^[Yy]$ ]]; then
    echo "==> Removing boot-alpine.sh..."
    adb shell "su -mm -c 'rm -f /data/adb/service.d/boot-alpine.sh'"
fi

if [[ "$RM_ALPINE" =~ ^[Yy]$ ]]; then
    echo "==> Removing Alpine Linux image and start script..."
    adb shell "su -mm -c 'rm -f /data/local/alpine.bin /data/media/0/alpine.bin /data/local/start-alpine.sh /data/local/tmp/alpine.tar /data/local/tmp/setup.sh /data/local/tmp/power-daemon.py'"
fi

if [[ "$DO_REBOOT" =~ ^[Yy]$ ]]; then
    echo "==> Rebooting phone..."
    adb reboot
fi
