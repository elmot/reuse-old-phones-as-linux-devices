#!/system/bin/sh
# Run after boot (Magisk /data/adb/service.d/ or SuperSU /system/su.d/):
# Background immediately so SuperSU's boot sequence is never blocked.
# Waits for Android to finish booting, starts daemonized Alpine/sshd,
# waits 1 minute (holding a wakelock), and if screen is still locked:
# stops Android UI, turns off backlight, enables USB RNDIS DHCP networking,
# and launches net-watch.sh + power-and-status-daemon.py.

(
    BB=""
    if [ -x /data/local/bin/busybox ]; then
        for ld in /data/local/bin/ld-musl-*.so.1; do
            if [ -x "$ld" ]; then
                BB="$ld /data/local/bin/busybox"
                break
            fi
        done
    fi

    LOG="/data/local/tmp/boot-alpine.log"
    log() {
        echo "$($BB date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null || true
    }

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
        for bl in /sys/class/leds/lcd-backlight/brightness /sys/class/backlight/psb-bl/brightness /sys/class/backlight/*/brightness; do
            if [ -w "$bl" ]; then
                echo 0 > "$bl" 2>/dev/null || true
                break
            fi
        done

        # Enable USB RNDIS gadget networking alongside ADB and obtain DHCP lease
        setprop sys.usb.config rndis,adb
        for i in 1 2 3 4 5; do
            [ -d /sys/class/net/rndis0 ] && break
            sleep 2
        done
        if [ -d /sys/class/net/rndis0 ]; then
            mkdir -p /data/local/alpine/etc/udhcpc
            $BB grep -qxF 'NO_DNS="rndis0"' /data/local/alpine/etc/udhcpc/udhcpc.conf 2>/dev/null || \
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

        MODEL="$(getprop ro.product.model 2>/dev/null)"
        AUTO_FLAG=""
        [ -x /data/adb/post-fs-data.d/auto-boot-charger.sh ] && AUTO_FLAG="--auto-on"

        release_wakelock
        log "Launching power-and-status-daemon.py $AUTO_FLAG"
        /data/local/start-alpine.sh /usr/bin/python3 /usr/local/bin/power-and-status-daemon.py --title "$MODEL" $AUTO_FLAG >> "$LOG" 2>&1
        RC=$?
        if [ "$RC" -eq 42 ]; then
            log "Shutdown requested by power-and-status-daemon.py"
            if [ -f /data/local/tmp/net-watch.pid ]; then
                kill "$(cat /data/local/tmp/net-watch.pid)" 2>/dev/null || true
            fi
            $BB pkill -f "ip monitor addr link" 2>/dev/null || true
            $BB pkill -x udhcpc 2>/dev/null || true
            $BB pkill -x dnsmasq 2>/dev/null || true
            $BB pkill -x sshd 2>/dev/null || true
            ip rule del lookup main prio 25000 2>/dev/null || true
            sync
            MNT="/data/local/alpine"
            for sub in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/tmp" "$MNT"; do
                grep -q " $sub " /proc/mounts && { umount "$sub" 2>/dev/null || $BB umount -l "$sub" 2>/dev/null || true; }
            done
            /system/bin/reboot -p
        fi
    else
        log "Screen was unlocked; keeping Android UI running"
        release_wakelock
    fi
) &
