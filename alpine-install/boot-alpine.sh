#!/system/bin/sh
# Run after boot: wait for Android to finish booting, start daemonized Alpine/sshd,
# wait 1 minute, and if screen is still locked: kill Android UI, turn off backlight,
# and run the power-button status/shutdown daemon.

until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 2
done

# Mount Alpine chroot and start sshd daemon in the background
/data/local/start-alpine.sh /bin/sh -c 'exit 0'

# Give the user 1 minute to unlock the screen if interactive Android access is needed
sleep 60

if dumpsys window policy | grep -q "mShowingLockscreen=true"; then
    stop
    echo 0 > /sys/class/leds/lcd-backlight/brightness 2>/dev/null || true

    /data/local/start-alpine.sh /usr/bin/python3 /usr/local/bin/power-daemon.py
    RC=$?
    if [ "$RC" -eq 42 ]; then
        pkill -x sshd 2>/dev/null || true
        sync
        MNT="/data/local/alpine"
        for sub in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/tmp" "$MNT"; do
            grep -q " $sub " /proc/mounts && { umount "$sub" 2>/dev/null || umount -l "$sub" 2>/dev/null || true; }
        done
        /system/bin/reboot -p
    fi
fi
