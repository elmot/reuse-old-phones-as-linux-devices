#!/usr/bin/env bash
set -euo pipefail

read -rp "Remove Alpine Linux, all scripts, and linux filesystem, then reboot the phone? [y/N]: " CONFIRM
[[ "$CONFIRM" =~ ^[Yy]$ ]] || exit 0

adb wait-for-device
adb shell "su -mm -c '
rm -f /data/local/alpine.bin /data/media/0/alpine.bin /data/local/start-alpine.sh
rm -f /data/adb/post-fs-data.d/auto-boot-charger.sh /data/adb/service.d/auto-boot-charger.sh /data/adb/service.d/boot-alpine.sh
rm -f /data/local/tmp/alpine.tar /data/local/tmp/setup.sh /data/local/tmp/power-daemon.py
reboot
'"
