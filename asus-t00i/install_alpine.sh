#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$DIR/server-scripts"
TMP="/data/local/tmp/alpine.tar"

echo "==> Waiting for ADB device..."
adb wait-for-device

echo "==> Checking device model and root access..."
DEVICE_INFO="$(adb shell "getprop ro.product.manufacturer; getprop ro.product.brand; getprop ro.product.model; getprop ro.product.cpu.abi; getprop ro.build.fingerprint" | tr -d '\r')"
if ! grep -iqE 'asus|t00i' <<< "$DEVICE_INFO"; then
    echo "WARNING: Connected device does not appear to be an Asus ZenFone 4 (ASUS_T00I):" >&2
    echo "$DEVICE_INFO" >&2
    read -rp "Continue anyway? [y/N]: " CONTINUE_NON_ASUS
    if [[ ! "$CONTINUE_NON_ASUS" =~ ^[Yy]$ ]]; then
        echo "Aborted." >&2
        exit 1
    fi
fi

if ! adb shell "su -mm -c id" 2>/dev/null | grep -q "uid=0(root)"; then
    echo "Error: Device is not rooted (or root access via 'su -mm' was denied)." >&2
    echo "Please root the phone with SuperSU and grant ADB shell root access first." >&2
    exit 1
fi

echo "==> Checking internet connectivity on device..."
if ! adb shell "ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1 && echo NET_OK" | grep -q "NET_OK"; then
    echo "Error: Device has no internet connection (ping 8.8.8.8 failed)." >&2
    echo "Connect the phone to Wi-Fi before running this script." >&2
    exit 1
fi

echo ""
echo "WARNING: Installing a fresh Alpine Linux root will overwrite any existing Alpine filesystem and ALL data inside it will be lost."
read -rp "Install fresh Alpine Linux root? [y/N]: " INSTALL_ROOT

if [[ "$INSTALL_ROOT" =~ ^[Yy]$ ]]; then
    read -rsp "Enter password for asus-user: " USER_PASS
    echo
    read -rsp "Confirm password for asus-user: " USER_PASS2
    echo
    if [[ -z "$USER_PASS" || "$USER_PASS" != "$USER_PASS2" ]]; then
        echo "Error: Passwords are empty or do not match." >&2
        exit 1
    fi
    PASS_B64="$(printf '%s' "$USER_PASS" | base64 -w0)"
fi

echo ""
echo "Boot Alpine script: starts Alpine Linux and stops Android 1 minute later (unless unlocked)."
read -rp "Install boot-alpine.sh to SuperSU (/system/su.d/)? [y/N]: " INSTALL_BOOT

echo ""
read -rp "Reboot the phone after installation? [y/N]: " DO_REBOOT

if [[ "$INSTALL_ROOT" =~ ^[Yy]$ ]]; then
    ALPINE_VER="3.24.4"
    ALPINE_BRANCH="v3.24"
    ALPINE_TGZ="$SCRIPTS_DIR/alpine-minirootfs-${ALPINE_VER}-x86.tar.gz"
    ALPINE_URL="https://dl-cdn.alpinelinux.org/alpine/${ALPINE_BRANCH}/releases/x86/alpine-minirootfs-${ALPINE_VER}-x86.tar.gz"

    if [ ! -f "$ALPINE_TGZ" ]; then
        echo "==> Downloading Alpine minirootfs (${ALPINE_VER} x86)..."
        TMP_TGZ="$(mktemp)"
        if command -v curl >/dev/null 2>&1; then
            curl -fL --progress-bar -o "$TMP_TGZ" "$ALPINE_URL"
        elif command -v wget >/dev/null 2>&1; then
            wget -O "$TMP_TGZ" "$ALPINE_URL"
        else
            rm -f "$TMP_TGZ"
            echo "Error: neither curl nor wget is installed." >&2
            exit 1
        fi
        mv "$TMP_TGZ" "$ALPINE_TGZ"
    fi

    TAR_TMP="$(mktemp)"
    SETUP_TMP="$(mktemp)"
    BB_DIR="$(mktemp -d)"
    trap 'rm -rf "$TAR_TMP" "$SETUP_TMP" "$BB_DIR"' EXIT

    echo "==> Decompressing Alpine minirootfs and extracting busybox helper..."
    gzip -dc "$ALPINE_TGZ" > "$TAR_TMP"
    tar -xf "$TAR_TMP" -C "$BB_DIR" ./bin/busybox ./lib/ld-musl-i386.so.1 2>/dev/null || \
        tar -xf "$TAR_TMP" -C "$BB_DIR" bin/busybox lib/ld-musl-i386.so.1

    cat > "$SETUP_TMP" <<'EOF'
#!/system/bin/sh
set -e
PASS_B64="$1"
IMG="/data/local/alpine.bin"
MNT="/data/local/alpine"
TMP="/data/local/tmp/alpine.tar"
START="/data/local/start-alpine.sh"
BB="/data/local/bin/ld-musl-i386.so.1 /data/local/bin/busybox"

echo "==> Stopping existing daemons and unmounting previous mounts (if any)..."
$BB pkill -x sshd 2>/dev/null || true
$BB pkill -x dnsmasq 2>/dev/null || true
$BB pkill -x udhcpc 2>/dev/null || true
sleep 1
for try in 1 2 3 4 5; do
    grep -q " $MNT" /proc/mounts || break
    for sub in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/tmp" "$MNT"; do
        grep -q " $sub " /proc/mounts && { umount "$sub" 2>/dev/null || $BB umount -l "$sub" 2>/dev/null || true; }
    done
    sleep 1
done
for i in 0 1 2 3 4 5 6 7; do
    DEV="/dev/block/loop$i"
    $BB losetup "$DEV" 2>/dev/null | grep -q "alpine.bin" && $BB losetup -d "$DEV" || true
done
rm -f "$IMG"

echo "==> Calculating image size from /data free space..."
AVAIL_MB="$($BB df -Pm /data | $BB awk 'NR==2 {print $4}')"
SIZE_MB=$((AVAIL_MB - 512))
[ "$SIZE_MB" -lt 1024 ] && SIZE_MB=1024
echo "==> Creating ext4 image $IMG (${SIZE_MB}M, available ${AVAIL_MB}M)..."

/system/bin/make_ext4fs -l "${SIZE_MB}M" "$IMG"

echo "==> Mounting $IMG at $MNT..."
mkdir -p "$MNT"
for i in 0 1 2 3 4 5 6 7; do
    DEV="/dev/block/loop$i"
    if ! $BB losetup "$DEV" >/dev/null 2>&1; then
        $BB losetup "$DEV" "$IMG"
        mount -t ext4 -o rw,suid,dev,exec "$DEV" "$MNT"
        break
    fi
done
grep -q " $MNT " /proc/mounts || { echo "Failed to mount $IMG" >&2; exit 1; }

echo "==> Unpacking Alpine rootfs into $MNT..."
$BB tar -xf "$TMP" -C "$MNT"
rm -f "$TMP"
if [ -f /data/local/tmp/power-and-status-daemon.py ]; then
    mkdir -p "$MNT/usr/local/bin"
    mv /data/local/tmp/power-and-status-daemon.py "$MNT/usr/local/bin/power-and-status-daemon.py"
    chmod 755 "$MNT/usr/local/bin/power-and-status-daemon.py"
fi

echo "==> Configuring DNS (/etc/resolv.conf & /etc/udhcpc/udhcpc.conf)..."
$BB printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > "$MNT/etc/resolv.conf"
mkdir -p "$MNT/etc/udhcpc"
echo 'NO_DNS="rndis0"' > "$MNT/etc/udhcpc/udhcpc.conf"

echo "==> Writing start script $START..."
cat > "$START" <<'SH'
#!/system/bin/sh
set -e
BB="/data/local/bin/ld-musl-i386.so.1 /data/local/bin/busybox"
if [ "$($BB id -u)" -ne 0 ]; then
    exec su -mm -c "$0 $*"
fi

IMG="/data/local/alpine.bin"
MNT="/data/local/alpine"

if ! grep -q " $MNT " /proc/mounts; then
    for i in 0 1 2 3 4 5 6 7; do
        DEV="/dev/block/loop$i"
        if ! $BB losetup "$DEV" >/dev/null 2>&1; then
            $BB losetup "$DEV" "$IMG"
            mount -t ext4 -o rw,suid,dev,exec "$DEV" "$MNT"
            break
        fi
    done
fi

grep -q " $MNT/dev " /proc/mounts || mount -o bind /dev "$MNT/dev"
grep -q " $MNT/dev/pts " /proc/mounts || mount -t devpts devpts "$MNT/dev/pts"
grep -q " $MNT/proc " /proc/mounts || mount -t proc proc "$MNT/proc"
grep -q " $MNT/sys " /proc/mounts || mount -t sysfs sysfs "$MNT/sys"
grep -q " $MNT/tmp " /proc/mounts || mount -t tmpfs tmpfs "$MNT/tmp"

DNS_OUT=""
for prop in net.dns1 net.dns2; do
    ip="$(getprop "$prop" 2>/dev/null)"
    case "$ip" in
        ""|fe80:*) ;;
        *) DNS_OUT="${DNS_OUT}nameserver ${ip}\n" ;;
    esac
done
DNS_OUT="${DNS_OUT}nameserver 8.8.8.8\nnameserver 1.1.1.1\n"
if [ -x "$MNT/usr/sbin/dnsmasq" ]; then
    DNS_TARGET="$MNT/run/upstream-resolv.conf"
else
    DNS_TARGET="$MNT/etc/resolv.conf"
fi
NEW_DNS="$($BB printf '%b' "$DNS_OUT")"
if [ "$(cat "$DNS_TARGET" 2>/dev/null)" != "$NEW_DNS" ]; then
    $BB printf '%s\n' "$NEW_DNS" > "${DNS_TARGET}.tmp" && mv "${DNS_TARGET}.tmp" "$DNS_TARGET"
fi

$BB chroot "$MNT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -c '[ -x /usr/sbin/dnsmasq ] && { pidof dnsmasq >/dev/null || /usr/sbin/dnsmasq; } || true'
$BB chroot "$MNT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -c '[ -x /usr/sbin/sshd ] && { pgrep -x sshd >/dev/null || /usr/sbin/sshd; } || true'

if [ "$#" -gt 0 ]; then
    exec $BB chroot "$MNT" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm-256color}" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@"
else
    exec $BB chroot "$MNT" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm-256color}" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -l
fi
SH
chmod 755 "$START"

echo "==> Verifying Alpine & network, then installing OpenSSH, sudo, and display packages..."
"$START" /bin/sh -c '
    set -e
    echo "Alpine version: $(cat /etc/alpine-release)"
    ping -c 3 8.8.8.8
    ping -c 3 google.com

    apk add --no-cache openssh sudo dnsmasq python3 py3-pillow font-dejavu
    ssh-keygen -A
    adduser -D asus-user
    echo "asus-user:$(printf "%s" "'"$PASS_B64"'" | base64 -d)" | chpasswd
    addgroup asus-user wheel
    addgroup -g 3003 aid_inet
    addgroup -g 3004 aid_net_raw
    addgroup asus-user aid_inet
    addgroup asus-user aid_net_raw
    printf "listen-address=127.0.0.1\nbind-interfaces\ngroup=aid_inet\nresolv-file=/run/upstream-resolv.conf\n" > /etc/dnsmasq.conf
    cp /etc/resolv.conf /run/upstream-resolv.conf
    pidof dnsmasq >/dev/null || /usr/sbin/dnsmasq
    echo "nameserver 127.0.0.1" > /etc/resolv.conf
    echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel
    chmod 440 /etc/sudoers.d/wheel
    chmod 4755 /usr/bin/sudo /bin/busybox
    pgrep -x sshd >/dev/null || /usr/sbin/sshd
    pgrep -a sshd
'
EOF

    echo "==> Pushing Alpine tarball, busybox helper, setup script, and power-and-status-daemon.py..."
    adb push "$TAR_TMP" "$TMP"
    adb push "$BB_DIR/bin/busybox" /data/local/tmp/busybox
    adb push "$BB_DIR/lib/ld-musl-i386.so.1" /data/local/tmp/ld-musl-i386.so.1
    adb push "$SETUP_TMP" /data/local/tmp/setup.sh
    adb push "$SCRIPTS_DIR/power-and-status-daemon.py" /data/local/tmp/power-and-status-daemon.py
    echo "==> Installing busybox helper and running setup on device..."
    adb shell "su -mm -c 'mkdir -p /data/local/bin && mv /data/local/tmp/busybox /data/local/bin/busybox && mv /data/local/tmp/ld-musl-i386.so.1 /data/local/bin/ld-musl-i386.so.1 && chmod 755 /data/local/bin/busybox /data/local/bin/ld-musl-i386.so.1 && sh /data/local/tmp/setup.sh \"$PASS_B64\" && rm -f /data/local/tmp/setup.sh'"
fi

if [[ "$INSTALL_BOOT" =~ ^[Yy]$ ]]; then
    echo "==> Installing boot-alpine.sh (/system/su.d/) and net-watch.sh (/data/local/)..."
    adb push "$SCRIPTS_DIR/boot-alpine.sh" /data/local/tmp/boot-alpine.sh
    adb push "$SCRIPTS_DIR/net-watch.sh" /data/local/tmp/net-watch.sh
    adb shell "su -mm -c 'mount -o rw,remount /system && mkdir -p /system/su.d && mv /data/local/tmp/boot-alpine.sh /system/su.d/boot-alpine.sh && chown 0:0 /system/su.d/boot-alpine.sh && chmod 700 /system/su.d/boot-alpine.sh && mount -o ro,remount /system && mv /data/local/tmp/net-watch.sh /data/local/net-watch.sh && chmod 755 /data/local/net-watch.sh'"
fi

if [[ "$DO_REBOOT" =~ ^[Yy]$ ]]; then
    echo "==> Rebooting phone..."
    adb reboot
fi
