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
        ip link set rndis0 up
        /data/local/start-alpine.sh /sbin/udhcpc -i rndis0 -b -S -p /run/udhcpc-rndis0.pid
    fi

    sync_dns() {
        DNS_OUT=""
        for prop in net.dns1 net.dns2; do
            ip="$(getprop "$prop" 2>/dev/null)"
            case "$ip" in
                ""|fe80:*) ;;
                *) DNS_OUT="${DNS_OUT}nameserver ${ip}\n" ;;
            esac
        done
        DNS_OUT="${DNS_OUT}nameserver 8.8.8.8\nnameserver 1.1.1.1\n"
        if [ -x /data/local/alpine/usr/sbin/dnsmasq ]; then
            TARGET="/data/local/alpine/run/upstream-resolv.conf"
        else
            TARGET="/data/local/alpine/etc/resolv.conf"
        fi
        NEW="$(printf '%b' "$DNS_OUT")"
        if [ "$(cat "$TARGET" 2>/dev/null)" != "$NEW" ]; then
            printf '%s\n' "$NEW" > "${TARGET}.tmp" && mv "${TARGET}.tmp" "$TARGET"
        fi
    }

    sync_dns
    (
        ip monitor addr | while read -r _; do
            sleep 1
            sync_dns
        done
    ) &
    DNS_WATCH_PID=$!

    AUTO_FLAG=""
    [ -x /data/adb/post-fs-data.d/auto-boot-charger.sh ] && AUTO_FLAG="--auto-on"

    /data/local/start-alpine.sh /usr/bin/python3 /usr/local/bin/power-daemon.py $AUTO_FLAG
    RC=$?
    if [ "$RC" -eq 42 ]; then
        kill "$DNS_WATCH_PID" 2>/dev/null || true
        pkill -f "ip monitor addr" 2>/dev/null || true
        pkill -x udhcpc 2>/dev/null || true
        pkill -x dnsmasq 2>/dev/null || true
        pkill -x sshd 2>/dev/null || true
        sync
        MNT="/data/local/alpine"
        for sub in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/tmp" "$MNT"; do
            grep -q " $sub " /proc/mounts && { umount "$sub" 2>/dev/null || umount -l "$sub" 2>/dev/null || true; }
        done
        /system/bin/reboot -p
    fi
fi
