#!/system/bin/sh
# Auto-boot the phone when plugged into a charger and battery > 3%.
# Must be placed in /data/adb/post-fs-data.d/ (on charger triggers post-fs-data, not service.d).

MODE="$(getprop ro.bootmode)"
if [ "$MODE" != "charger" ] && ! grep -q "androidboot.mode=charger" /proc/cmdline; then
    exit 0
fi

(
    sleep 5
    CAP_FILE="/sys/class/power_supply/battery/capacity"
    while true; do
        CAP="$(cat "$CAP_FILE" 2>/dev/null || echo 0)"
        if [ "$CAP" -gt 3 ]; then
            /system/bin/reboot
            exit 0
        fi
        sleep 10
    done
) &
