#!/system/bin/sh
# Network watcher daemon (runs on Android host side).
# - Synchronizes Android DNS properties (net.dns1/net.dns2) into Alpine's dnsmasq upstream resolv.conf.
# - Watches USB RNDIS link state (rndis0) and signals udhcpc on plug/unplug so DHCP leases
#   are released on disconnect and renewed immediately on reconnect.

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
PIDFILE="/data/local/tmp/net-watch.pid"
UDHCPC_PIDFILE="/data/local/alpine/run/udhcpc-rndis0.pid"

log() {
    echo "$($BB date '+%Y-%m-%d %H:%M:%S') [net-watch] $*" >> "$LOG" 2>/dev/null || true
}

# Stop any previous instance
if [ -f "$PIDFILE" ]; then
    OLD_PID="$(cat "$PIDFILE" 2>/dev/null)"
    [ -n "$OLD_PID" ] && kill "$OLD_PID" 2>/dev/null || true
fi
echo $$ > "$PIDFILE"

cleanup() {
    $BB pkill -f "ip monitor addr link" 2>/dev/null || true
    rm -f "$PIDFILE"
    exit 0
}
trap cleanup TERM INT EXIT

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
    NEW="$($BB printf '%b' "$DNS_OUT")"
    if [ "$(cat "$TARGET" 2>/dev/null)" != "$NEW" ]; then
        $BB printf '%s\n' "$NEW" > "${TARGET}.tmp" && mv "${TARGET}.tmp" "$TARGET"
    fi
}

usb_state() {
    if [ -d /sys/class/net/rndis0 ]; then
        S="$(cat /sys/class/android_usb/android0/state 2>/dev/null)"
        if [ "$S" = "CONFIGURED" ]; then
            echo "up"
            return
        fi
    fi
    echo "down"
}

handle_rndis_change() {
    CUR="$(usb_state)"
    [ "$CUR" = "$PREV_USB" ] && return
    PREV_USB="$CUR"
    UDHCPC_PID="$(cat "$UDHCPC_PIDFILE" 2>/dev/null)"

    if [ "$CUR" = "up" ]; then
        log "USB connected: renewing DHCP on rndis0"
        ip link set rndis0 up 2>/dev/null || true
        if [ -n "$UDHCPC_PID" ] && kill -0 "$UDHCPC_PID" 2>/dev/null; then
            kill -USR1 "$UDHCPC_PID" 2>/dev/null || true
        else
            /data/local/start-alpine.sh /sbin/udhcpc -i rndis0 -b -S -p /run/udhcpc-rndis0.pid >> "$LOG" 2>&1 || true
        fi
    else
        log "USB disconnected: releasing DHCP lease on rndis0"
        if [ -n "$UDHCPC_PID" ] && kill -0 "$UDHCPC_PID" 2>/dev/null; then
            kill -USR2 "$UDHCPC_PID" 2>/dev/null || true
        fi
        ip addr flush dev rndis0 2>/dev/null || true
    fi
}

sync_dns
PREV_USB="$(usb_state)"
log "started (initial usb=$PREV_USB)"

ip monitor addr link | while read -r line; do
    case "$line" in
        *rndis0*)
            handle_rndis_change
            ;;
    esac
    sync_dns
done
