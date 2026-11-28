#!/system/bin/sh
# Run after boot: wait for Android to finish booting, start daemonized Alpine/sshd,
# wait 1 minute, and if screen is still locked: kill Android UI, turn off backlight,
# enable USB RNDIS gadget networking (DHCP client), and run power-daemon.py.

LOG="/data/local/tmp/boot-alpine.log"
log() {
    echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null || true
}

# Hold a kernel wakelock while waiting for boot and the 60s unlock window.
# Without this, when booted on battery without Wi-Fi, Android can enter deep
# sleep during `sleep 60` (pausing CLOCK_MONOTONIC) so Android UI never stops.
WAKELOCK="boot_alpine"
acquire_wakelock() {
    echo "$WAKELOCK" > /sys/power/wake_lock 2>/dev/null || true
}
release_wakelock() {
    echo "$WAKELOCK" > /sys/power/wake_unlock 2>/dev/null || true
}
trap release_wakelock EXIT

: > "$LOG" 2>/dev/null || true
log "boot-alpine.sh started"
acquire_wakelock

until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 2
done
log "sys.boot_completed=1"

# Mount Alpine chroot and start dnsmasq + sshd daemons in the background
if /data/local/start-alpine.sh /bin/sh -c 'exit 0' >> "$LOG" 2>&1; then
    log "Alpine chroot started"
else
    log "WARNING: start-alpine.sh exited with $?"
fi

# Give the user 1 minute to unlock the screen if interactive Android access is needed
sleep 60

if dumpsys window policy | grep -q "mShowingLockscreen=true"; then
    log "Screen still locked; stopping Android UI"
    stop
    echo 0 > /sys/class/leds/lcd-backlight/brightness 2>/dev/null || true

    # Enable USB RNDIS gadget networking alongside ADB and obtain DHCP lease
    setprop sys.usb.config rndis,adb
    for i in 1 2 3 4 5; do
        [ -d /sys/class/net/rndis0 ] && break
        sleep 2
    done
    if [ -d /sys/class/net/rndis0 ]; then
        mkdir -p /data/local/alpine/etc/udhcpc
        grep -qxF 'NO_DNS="rndis0"' /data/local/alpine/etc/udhcpc/udhcpc.conf 2>/dev/null || \
            echo 'NO_DNS="rndis0"' >> /data/local/alpine/etc/udhcpc/udhcpc.conf
        ip rule del lookup main prio 25000 2>/dev/null || true
        ip rule add lookup main prio 25000 2>/dev/null || true
        ip link set rndis0 up 2>/dev/null || true
        /data/local/start-alpine.sh /sbin/udhcpc -i rndis0 -b -S -p /run/udhcpc-rndis0.pid >> "$LOG" 2>&1 || true
        log "USB RNDIS gadget enabled (DHCP client started on rndis0)"
    else
        log "WARNING: rndis0 interface did not appear"
    fi

    if [ -x /data/local/net-watch.sh ]; then
        /data/local/net-watch.sh &
    fi

    AUTO_FLAG=""
    [ -x /data/adb/post-fs-data.d/auto-boot-charger.sh ] && AUTO_FLAG="--auto-on"

    release_wakelock
    log "Launching power-and-status-daemon.py $AUTO_FLAG"
    /data/local/start-alpine.sh /usr/bin/python3 /usr/local/bin/power-and-status-daemon.py $AUTO_FLAG >> "$LOG" 2>&1
    RC=$?
    if [ "$RC" -eq 42 ]; then
        log "Shutdown requested by power-and-status-daemon.py"
        if [ -f /data/local/tmp/net-watch.pid ]; then
            kill "$(cat /data/local/tmp/net-watch.pid)" 2>/dev/null || true
        fi
        pkill -f "ip monitor addr link" 2>/dev/null || true
        pkill -x udhcpc 2>/dev/null || true
        pkill -x dnsmasq 2>/dev/null || true
        pkill -x sshd 2>/dev/null || true
        ip rule del lookup main prio 25000 2>/dev/null || true
        sync
        MNT="/data/local/alpine"
        for sub in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/tmp" "$MNT"; do
            grep -q " $sub " /proc/mounts && { umount "$sub" 2>/dev/null || umount -l "$sub" 2>/dev/null || true; }
        done
        /system/bin/reboot -p
    fi
else
    log "Screen was unlocked; keeping Android UI running"
    release_wakelock
fi
