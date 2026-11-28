# Asus ZenFone 4 (ASUS_T00I) — Alpine Linux Setup

Headless Alpine Linux (`x86`) server setup for a rooted Asus ZenFone 4 (`ASUS_T00I`, Android 5.0, SuperSU).

## Requirements

- Rooted `ASUS_T00I` (SuperSU) connected to Wi-Fi with USB debugging enabled
- Linux PC with `adb` and `curl` or `wget`

## 1. Install Alpine Linux

```bash
./install_alpine.sh
```

- Verifies ADB connection, `ASUS_T00I` model, `su -mm` root, and internet access.
- Downloads Alpine minirootfs (`x86`), installs a BusyBox helper to `/data/local/bin/`, creates an ext4 image (`free space - 512 MB`, min `1 GB`), and installs `openssh`, `sudo`, `dnsmasq`, `python3`, `py3-pillow`, and `font-dejavu` with user `asus-user`.
- Optionally installs the SuperSU boot script to `/system/su.d/boot-alpine.sh`.

Start manually or SSH in:
```bash
adb shell /data/local/start-alpine.sh
ssh asus-user@<phone-ip>
```

## 2. Boot Automation (SuperSU `/system/su.d/`)

- [`server-scripts/boot-alpine.sh`](server-scripts/boot-alpine.sh): Starts Alpine (`sshd`) on boot; if the screen is still locked after 1 minute, stops Android UI, enables USB RNDIS networking (DHCP), and launches two daemons:
  - [`server-scripts/net-watch.sh`](server-scripts/net-watch.sh): Watches connected networks (syncs DNS and handles USB RNDIS DHCP on plug/unplug).
  - [`server-scripts/power-and-status-daemon.py`](server-scripts/power-and-status-daemon.py): Shows status on short Power press (1 min) and shuts down gracefully on 3s Power hold.

> Note: Offline charger auto-boot is not included because `ASUS_T00I`'s `on charger` mode does not start `daemonsu` / `/system/su.d/`.

## 3. Uninstall

```bash
./uninstall_alpine.sh
```
