# Meizu U10 Root, CA Certificates & Alpine Linux Setup

> **Intended Use:** This setup turns the Meizu U10 into a headless Wi-Fi home server (e.g., hosting websites, running Home Assistant). It is not intended to use cellular networking, Bluetooth, audio, or other phone peripherals.

## Requirements

- Meizu U10 phone running the latest official Android (6.0)
- Linux PC (Ubuntu or Debian recommended)
- Python
- **mtkclient**: https://github.com/bkerler/mtkclient
- Android platform tools (`adb`)
- **Magisk APK** downloaded: https://github.com/topjohnwu/Magisk (`v30.7` is verified and working on Android 6.0; Magisk root is required)

---

## 1. Initial Phone Setup (Wi-Fi & ADB)

1. Connect the phone to your Wi-Fi network (ideally with a static IP / DHCP reservation on your router so SSH and hosted services keep a stable address).
2. Enable **Developer options** and **USB debugging**:
   - Open **Settings -> About phone** and tap **Build number** 7 times until developer mode is enabled.
   - Open **Settings -> Accessibility -> Developer options** and enable **USB debugging**.
   - Connect the phone to your PC via USB, accept the **Allow USB debugging?** prompt on the phone, and verify with `adb devices`.

---

## 2. Rooting Meizu U10 (MT6750) with mtkclient & Magisk

1. **Dump the stock `boot` partition** via `mtkclient` (power off the phone, hold **Vol+** / **Vol-** while plugging in USB to enter BROM mode):
   ```bash
   python mtkclient/mtk.py r boot dump/boot.bin
   ```
2. **Install Magisk** on the phone and copy `boot.bin` to internal storage:
   ```bash
   adb install Magisk-v30.7.apk
   adb push dump/boot.bin /sdcard/Download/boot.bin
   ```
3. **Patch `boot.bin`** in the Magisk app:
   - Open **Magisk** -> **Install** -> **Select and Patch a File** -> choose `/sdcard/Download/boot.bin`.
   - Pull the patched image back to your PC:
     ```bash
     adb pull /sdcard/Download/magisk_patched-*.img ./
     ```
4. **Flash the patched boot image** via `mtkclient` in BROM mode:
   ```bash
   python mtkclient/mtk.py w boot magisk_patched-*.img
   ```
5. Reboot and verify root:
   ```bash
   adb shell "su -c id"
   ```

---

## 3. Updating Android Root CA Certificates from AOSP

Android 6.0 ships outdated root CA certificates. It's better to replace them with current AOSP certificates.

1. **Download** the CA certificates archive from Google's AOSP Git and **gunzip** it on your PC:
   ```bash
   curl -LO https://android.googlesource.com/platform/system/ca-certificates/+archive/refs/heads/main/files.tar.gz
   gunzip files.tar.gz
   ```
2. **Push** `files.tar` to the phone:
   ```bash
   adb push files.tar /data/local/tmp/files.tar
   ```
3. **Open a root shell** and **remount `/system` as read-write**:
   ```bash
   adb shell
   su -mm
   mount -o rw,remount /system
   ```
4. **Backup, replace, and untar** into `/system/etc/security/cacerts` on the device:
   ```sh
   cp -a /system/etc/security/cacerts /system/etc/security/cacerts.bak
   rm -f /system/etc/security/cacerts/*
   tar -xf /data/local/tmp/files.tar -C /system/etc/security/cacerts
   chmod 755 /system/etc/security/cacerts
   chmod 644 /system/etc/security/cacerts/*
   chown -R root:root /system/etc/security/cacerts
   rm -f /data/local/tmp/files.tar
   mount -o ro,remount /system
   reboot
   ```

---

## 4. Installing Alpine Linux (16+ GB ext4 Chroot + OpenSSH)

1. Connect the rooted phone via USB with ADB debugging enabled and run:
   ```bash
   ./install_alpine.sh
   ```
   It will prompt you for the `meizu-user` password and whether to install the optional Magisk boot scripts (`auto-boot-charger.sh` and `boot-alpine.sh`), then:
   - Push `server-scripts/alpine-minirootfs-*.tar.gz`
   - Create an ext4 image at `/data/local/alpine.bin` sized to `free space - 2 GB` (minimum `16 GB`)
   - Mount it at `/data/local/alpine` and unpack the rootfs
   - Verify Alpine version and network (`ping 8.8.8.8`, `ping google.com`)
   - Install `openssh` and `sudo`, generate SSH host keys, and create `meizu-user` (in `wheel` group, able to run `sudo` / `sudo su`) with the password you entered
   - Write `/data/local/start-alpine.sh` and start `sshd`

2. **Start Alpine chroot** (automatically elevates with `su -mm` and starts `sshd`):
   ```bash
   adb shell /data/local/start-alpine.sh
   ```

3. **SSH into the phone**:
   ```bash
   ssh meizu-user@<phone-ip>
   ```

---

## 5. Optional Boot Automation Scripts (Magisk)

Two helper scripts are prepared in `server-scripts/` (they are **not** installed into Magisk automatically unless you confirm during `./install_alpine.sh`):

- [`server-scripts/auto-boot-charger.sh`](server-scripts/auto-boot-charger.sh): When the phone powers on into offline charger mode (`ro.bootmode=charger`), waits until battery capacity is over `3%` and reboots into Android.
- [`server-scripts/boot-alpine.sh`](server-scripts/boot-alpine.sh): Waits until Android finishes booting (`sys.boot_completed=1`), starts the daemonized Alpine chroot (`sshd`), waits 1 minute, and if the screen is still locked: stops Android UI (`stop`), turns off the backlight, and launches [`server-scripts/power-daemon.py`](server-scripts/power-daemon.py) (installed to `/usr/local/bin/power-daemon.py` inside Alpine; short Power press shows Wi-Fi/IP/instructions on `/dev/graphics/fb0` for 1 minute, 3s Power hold vibrates and shuts down gracefully).

To install them manually into Magisk (`post-fs-data.d` / `service.d`), run:
```bash
adb push server-scripts/auto-boot-charger.sh /data/local/tmp/
adb push server-scripts/boot-alpine.sh /data/local/tmp/
adb shell "su -mm -c 'mkdir -p /data/adb/post-fs-data.d /data/adb/service.d && mv /data/local/tmp/auto-boot-charger.sh /data/adb/post-fs-data.d/ && mv /data/local/tmp/boot-alpine.sh /data/adb/service.d/ && chmod 755 /data/adb/post-fs-data.d/auto-boot-charger.sh /data/adb/service.d/boot-alpine.sh'"
```

---

## 6. Uninstalling

To remove all installed scripts and `/data/local/alpine.bin`, and reboot the phone:
```bash
./uninstall_alpine.sh
```
