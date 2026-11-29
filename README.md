# Android Headless Alpine Linux Server Setup

## Meizu U10 & Asus ZenFone 4

<table>
   <tr><td valign="top">
      <p><b>Intended Use:</b> Turns a rooted Android phone into a headless Wi-Fi / USB-RNDIS home server running Alpine Linux (`aarch64`, `x86`, `armhf`, `x86_64`). </p>
      <p>Verified on <b>Meizu U10</b> (Android 6.0, `aarch64`, Magisk) and <b>Asus ZenFone 4 `ASUS_T00I`</b> (Android 5.0, `x86`, SuperSU).</p>
      <p>It is not intended to use cellular networking, Bluetooth, audio, or other phone peripherals.</p>
   </td><td>
      <img src="MEIZU-U10-LINUX.jpg" alt="Meizu U10">
   </td>
   </tr>
</table>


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
2. **Download & push Magisk v30.7** (or install via ADB) and copy `boot.bin` to internal storage:
   ```bash
   ./push_magisk.sh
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

## 4. Installing Alpine Linux (Unified — Meizu U10, Asus T00I, etc.)

1. Connect any rooted phone (Magisk or SuperSU) via USB with ADB debugging enabled and Wi-Fi connected, then run:
   ```bash
   ./install_alpine.sh
   ```
   It auto-detects CPU architecture (`aarch64` / `x86` / `armhf` / `x86_64`), root manager (Magisk or SuperSU), and whether a BusyBox helper is needed on older Android, then:
   - Downloads (if not cached) `server-scripts/alpine-minirootfs-<ver>-<arch>.tar.gz`
   - Creates an ext4 image sized from `/data` free space, mounts it at `/data/local/alpine`, and unpacks Alpine
   - Installs `openssh`, `sudo`, `dnsmasq`, `python3`, `py3-pillow`, and `font-dejavu`, creates your user (default `alpine-user`, in `wheel`), and starts `sshd`
   - Optionally installs the boot scripts (`/data/adb/service.d/` on Magisk, `/system/su.d/` on SuperSU)

2. **Start Alpine chroot** (automatically elevates with `su -mm` and starts `sshd`):
   ```bash
   adb shell /data/local/start-alpine.sh
   ```

3. **SSH into the phone**:
   ```bash
   ssh alpine-user@<phone-ip>
   ```

---

## 5. Optional Boot Automation Scripts (Magisk / SuperSU)

Helper scripts in `server-scripts/` (only installed if confirmed during `./install_alpine.sh`):

- [`server-scripts/auto-boot-charger.sh`](server-scripts/auto-boot-charger.sh): *(Magisk only)* Boots the phone if a charger is connected and battery > `3%`.
- [`server-scripts/boot-alpine.sh`](server-scripts/boot-alpine.sh): Starts Alpine (`sshd`) on boot; if the screen is still locked after 1 minute, stops Android UI, enables USB RNDIS networking (DHCP), and launches two daemons:
  - [`server-scripts/net-watch.sh`](server-scripts/net-watch.sh): Watches connected networks (syncs DNS and handles USB gadget network DHCP on plug/unplug).
  - [`server-scripts/power-and-status-daemon.py`](server-scripts/power-and-status-daemon.py): Shows status on short Power press (1 min) and shuts down gracefully on 3s Power hold.

---

## 6. Uninstalling

Run `./uninstall_alpine.sh` for interactive removal of the scripts and the Alpine filesystem.
