#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_DIR="$DIR/server-scripts"
TMP="/data/local/tmp/alpine.tar"

echo "==> Waiting for ADB device..."
adb wait-for-device

echo "==> Checking device model and root access..."
DEVICE_INFO="$(adb shell "getprop ro.product.manufacturer; getprop ro.product.brand; getprop ro.product.model; getprop ro.build.display.id; getprop ro.build.fingerprint" | tr -d '\r')"
if ! grep -iqE 'meizu|flyme' <<< "$DEVICE_INFO"; then
    echo "WARNING: Connected device does not appear to be a Meizu/Flyme phone:" >&2
    echo "$DEVICE_INFO" >&2
    read -rp "Continue anyway? [y/N]: " CONTINUE_NON_MEIZU
    if [[ ! "$CONTINUE_NON_MEIZU" =~ ^[Yy]$ ]]; then
        echo "Aborted." >&2
        exit 1
    fi
fi

if ! adb shell "su -mm -c id" 2>/dev/null | grep -q "uid=0(root)"; then
    echo "Error: Device is not rooted (or root access via 'su -mm' was denied)." >&2
    echo "Please root the phone with Magisk and grant ADB shell root access first." >&2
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
    read -rsp "Enter password for meizu-user: " USER_PASS
    echo
    read -rsp "Confirm password for meizu-user: " USER_PASS2
    echo
    if [[ -z "$USER_PASS" || "$USER_PASS" != "$USER_PASS2" ]]; then
        echo "Error: Passwords are empty or do not match." >&2
        exit 1
    fi
    PASS_B64="$(printf '%s' "$USER_PASS" | base64 -w0)"
fi

echo ""
echo "Auto-boot on charger: automatically boots the phone when a charger is connected and battery > 3%."
read -rp "Install auto-boot-charger.sh to Magisk (/data/adb/post-fs-data.d/)? [y/N]: " INSTALL_CHARGER

echo ""
echo "Boot Alpine script: starts Alpine Linux and stops Android 1 minute later (unless unlocked)."
read -rp "Install boot-alpine.sh to Magisk (/data/adb/service.d/)? [y/N]: " INSTALL_BOOT

echo ""
read -rp "Reboot the phone after installation? [y/N]: " DO_REBOOT

if [[ "$INSTALL_ROOT" =~ ^[Yy]$ ]]; then

    ALPINE_VER="3.24.4"
    ALPINE_BRANCH="v3.24"
    ALPINE_TGZ="$SCRIPTS_DIR/alpine-minirootfs-${ALPINE_VER}-aarch64.tar.gz"
    ALPINE_URL="https://dl-cdn.alpinelinux.org/alpine/${ALPINE_BRANCH}/releases/aarch64/alpine-minirootfs-${ALPINE_VER}-aarch64.tar.gz"

    if [ ! -f "$ALPINE_TGZ" ]; then
        echo "==> Downloading Alpine minirootfs (${ALPINE_VER})..."
        if command -v curl >/dev/null 2>&1; then
            curl -fL --progress-bar -o "$ALPINE_TGZ" "$ALPINE_URL"
        elif command -v wget >/dev/null 2>&1; then
            wget -O "$ALPINE_TGZ" "$ALPINE_URL"
        else
            echo "Error: neither curl nor wget is installed." >&2
            exit 1
        fi
    fi

    TAR_TMP="$(mktemp)"
    SETUP_TMP="$(mktemp)"
    trap 'rm -f "$TAR_TMP" "$SETUP_TMP"' EXIT

    echo "==> Decompressing Alpine minirootfs..."
    gzip -dc "$ALPINE_TGZ" > "$TAR_TMP"

    cat > "$SETUP_TMP" <<'EOF'
#!/system/bin/sh
set -e
PASS_B64="$1"
IMG="/data/local/alpine.bin"
MNT="/data/local/alpine"
TMP="/data/local/tmp/alpine.tar"
START="/data/local/start-alpine.sh"

echo "==> Stopping existing daemons and unmounting previous mounts (if any)..."
pkill -x sshd 2>/dev/null || true
pkill -x dnsmasq 2>/dev/null || true
pkill -x udhcpc 2>/dev/null || true
sleep 1
for try in 1 2 3 4 5; do
    grep -q " $MNT" /proc/mounts || break
    for sub in "$MNT/dev/pts" "$MNT/dev" "$MNT/proc" "$MNT/sys" "$MNT/tmp" "$MNT"; do
        grep -q " $sub " /proc/mounts && { umount "$sub" 2>/dev/null || umount -l "$sub" 2>/dev/null || true; }
    done
    sleep 1
done
for i in 0 1 2 3 4 5 6 7; do
    DEV="/dev/block/loop$i"
    losetup "$DEV" 2>/dev/null | grep -q "alpine.bin" && losetup -d "$DEV" || true
done
rm -f /data/media/0/alpine.bin "$IMG"

echo "==> Calculating image size from /data free space..."
BLK_SIZE=$(stat -f /data | sed -n 's/^Block Size: \([0-9]*\).*/\1/p')
AVAIL_BLKS=$(stat -f /data | sed -n 's/.*Available: \([0-9]*\).*/\1/p')
AVAIL_MB=$((AVAIL_BLKS / 1024 * BLK_SIZE / 1024))
SIZE_MB=$((AVAIL_MB - 2048))
[ "$SIZE_MB" -lt 16384 ] && SIZE_MB=16384
echo "==> Creating ext4 image $IMG (${SIZE_MB}M, available ${AVAIL_MB}M)..."

make_ext4fs -l "${SIZE_MB}M" "$IMG"

echo "==> Mounting $IMG at $MNT..."
mkdir -p "$MNT"
for i in 0 1 2 3 4 5 6 7; do
    DEV="/dev/block/loop$i"
    if ! losetup "$DEV" >/dev/null 2>&1; then
        losetup "$DEV" "$IMG"
        mount -t ext4 -o rw,suid,dev,exec "$DEV" "$MNT"
        break
    fi
done
grep -q " $MNT " /proc/mounts || { echo "Failed to mount $IMG" >&2; exit 1; }

echo "==> Unpacking Alpine rootfs into $MNT..."
tar -xf "$TMP" -C "$MNT"
rm -f "$TMP"
if [ -f /data/local/tmp/power-and-status-daemon.py ]; then
    mv /data/local/tmp/power-and-status-daemon.py "$MNT/usr/local/bin/power-and-status-daemon.py"
    chmod 755 "$MNT/usr/local/bin/power-and-status-daemon.py"
fi

echo "==> Configuring DNS (/etc/resolv.conf & /etc/udhcpc/udhcpc.conf)..."
printf 'nameserver 8.8.8.8\nnameserver 1.1.1.1\n' > "$MNT/etc/resolv.conf"
mkdir -p "$MNT/etc/udhcpc"
echo 'NO_DNS="rndis0"' > "$MNT/etc/udhcpc/udhcpc.conf"

echo "==> Writing start script $START..."
cat > "$START" <<'SH'
#!/system/bin/sh
set -e
if [ "$(id -u)" -ne 0 ]; then
    exec su -mm -c "$0 $*"
fi

IMG="/data/local/alpine.bin"
MNT="/data/local/alpine"

if ! grep -q " $MNT " /proc/mounts; then
    for i in 0 1 2 3 4 5 6 7; do
        DEV="/dev/block/loop$i"
        if ! losetup "$DEV" >/dev/null 2>&1; then
            losetup "$DEV" "$IMG"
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
NEW_DNS="$(printf '%b' "$DNS_OUT")"
if [ "$(cat "$DNS_TARGET" 2>/dev/null)" != "$NEW_DNS" ]; then
    printf '%s\n' "$NEW_DNS" > "${DNS_TARGET}.tmp" && mv "${DNS_TARGET}.tmp" "$DNS_TARGET"
fi

chroot "$MNT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -c '[ -x /usr/sbin/dnsmasq ] && { pidof dnsmasq >/dev/null || /usr/sbin/dnsmasq; } || true'
chroot "$MNT" /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -c '[ -x /usr/sbin/sshd ] && { pgrep -x sshd >/dev/null || /usr/sbin/sshd; } || true'

if [ "$#" -gt 0 ]; then
    exec chroot "$MNT" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm-256color}" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@"
else
    exec chroot "$MNT" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm-256color}" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -l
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
    adduser -D meizu-user
    echo "meizu-user:$(printf "%s" "'"$PASS_B64"'" | base64 -d)" | chpasswd
    addgroup meizu-user wheel
    addgroup -g 3003 aid_inet
    addgroup -g 3004 aid_net_raw
    addgroup meizu-user aid_inet
    addgroup meizu-user aid_net_raw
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

    echo "==> Pushing Alpine tarball, setup script, and power-and-status-daemon.py..."
    adb push "$TAR_TMP" "$TMP"
    adb push "$SETUP_TMP" /data/local/tmp/setup.sh
    adb push "$SCRIPTS_DIR/power-and-status-daemon.py" /data/local/tmp/power-and-status-daemon.py
    echo "==> Running setup on device..."
    adb shell "su -mm -c 'sh /data/local/tmp/setup.sh \"$PASS_B64\" && rm -f /data/local/tmp/setup.sh'"
fi

if [[ "$INSTALL_CHARGER" =~ ^[Yy]$ ]]; then
    echo "==> Installing auto-boot-charger.sh to /data/adb/post-fs-data.d/..."
    adb push "$SCRIPTS_DIR/auto-boot-charger.sh" /data/local/tmp/auto-boot-charger.sh
    adb shell "su -mm -c 'mkdir -p /data/adb/post-fs-data.d && mv /data/local/tmp/auto-boot-charger.sh /data/adb/post-fs-data.d/auto-boot-charger.sh && chmod 755 /data/adb/post-fs-data.d/auto-boot-charger.sh'"
fi

if [[ "$INSTALL_BOOT" =~ ^[Yy]$ ]]; then
    echo "==> Installing boot-alpine.sh and net-watch.sh..."
    adb push "$SCRIPTS_DIR/boot-alpine.sh" /data/local/tmp/boot-alpine.sh
    adb push "$SCRIPTS_DIR/net-watch.sh" /data/local/tmp/net-watch.sh
    adb shell "su -mm -c 'mkdir -p /data/adb/service.d && mv /data/local/tmp/boot-alpine.sh /data/adb/service.d/boot-alpine.sh && chmod 755 /data/adb/service.d/boot-alpine.sh && mv /data/local/tmp/net-watch.sh /data/local/net-watch.sh && chmod 755 /data/local/net-watch.sh'"
fi

if [[ "$DO_REBOOT" =~ ^[Yy]$ ]]; then
    echo "==> Rebooting phone..."
    adb reboot
fi
