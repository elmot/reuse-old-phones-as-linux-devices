#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="/data/local/tmp/alpine.tar"
TAR_TMP="$(mktemp)"
SETUP_TMP="$(mktemp)"
trap 'rm -f "$TAR_TMP" "$SETUP_TMP"' EXIT

gzip -dc "$DIR"/alpine-minirootfs-*.tar.gz > "$TAR_TMP"

cat > "$SETUP_TMP" <<'EOF'
#!/system/bin/sh
set -e
IMG="/data/local/alpine.bin"
MNT="/data/local/alpine"
TMP="/data/local/tmp/alpine.tar"
START="/data/local/start-alpine.sh"

pkill -x sshd 2>/dev/null || true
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

BLK_SIZE=$(stat -f /data | sed -n 's/^Block Size: \([0-9]*\).*/\1/p')
AVAIL_BLKS=$(stat -f /data | sed -n 's/.*Available: \([0-9]*\).*/\1/p')
AVAIL_MB=$((AVAIL_BLKS / 1024 * BLK_SIZE / 1024))
SIZE_MB=$((AVAIL_MB - 2048))
[ "$SIZE_MB" -lt 16384 ] && SIZE_MB=16384
echo "Creating $IMG (${SIZE_MB}M, available ${AVAIL_MB}M)"

make_ext4fs -l "${SIZE_MB}M" "$IMG"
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

tar -xf "$TMP" -C "$MNT"
rm -f "$TMP"

echo "nameserver 8.8.8.8" > "$MNT/etc/resolv.conf"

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

chroot "$MNT" /bin/sh -c '[ -x /usr/sbin/sshd ] && { pgrep -x sshd >/dev/null || /usr/sbin/sshd; } || true'

if [ "$#" -gt 0 ]; then
    exec chroot "$MNT" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm-256color}" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin "$@"
else
    exec chroot "$MNT" /usr/bin/env -i HOME=/root TERM="${TERM:-xterm-256color}" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -l
fi
SH
chmod 755 "$START"

"$START" /bin/sh -c '
    set -e
    apk add --no-cache openssh
    ssh-keygen -A
    sed -i "s/^#\?PermitEmptyPasswords.*/PermitEmptyPasswords yes/" /etc/ssh/sshd_config
    adduser -D meizu-user
    passwd -d meizu-user
    sed -i "s/^meizu-user:[^:]*:[^:]*:/meizu-user::0:/" /etc/shadow
    pgrep -x sshd >/dev/null || /usr/sbin/sshd

    echo "Alpine version: $(cat /etc/alpine-release)"
    pgrep -a sshd
    ping -c 3 8.8.8.8
    ping -c 3 google.com
'
EOF

adb wait-for-device
adb push "$TAR_TMP" "$TMP"
adb push "$SETUP_TMP" /data/local/tmp/setup.sh
adb shell "su -mm -c 'sh /data/local/tmp/setup.sh && rm -f /data/local/tmp/setup.sh'"
