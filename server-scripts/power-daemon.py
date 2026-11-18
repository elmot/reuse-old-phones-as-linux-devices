#!/usr/bin/env python3
"""Power-button daemon for headless Alpine on Meizu U10 (after zygote stop).

- Short press (< 3s): render status to /dev/graphics/fb0 and turn backlight on for 3 minutes.
- Long press (>= 3s): vibrate and exit with code 42 so the host script shuts down gracefully.
"""

import fcntl
import glob
import os
import select
import socket
import struct
import sys
import time
from PIL import Image, ImageDraw, ImageFont

BACKLIGHT_PATH = "/sys/class/leds/lcd-backlight/brightness"
FB_BLANK_PATH = "/sys/class/graphics/fb0/blank"
FB_PAN_PATH = "/sys/class/graphics/fb0/pan"
VIBRATOR_PATH = "/sys/class/timed_output/vibrator/enable"
FB_PATH = "/dev/graphics/fb0"
FB_SIZE_PATH = "/sys/class/graphics/fb0/virtual_size"
FB_STRIDE_PATH = "/sys/class/graphics/fb0/stride"

EV_KEY = 1
KEY_POWER = 116
INPUT_EVENT_FMT = "llHHI"
INPUT_EVENT_SIZE = struct.calcsize(INPUT_EVENT_FMT)

SCREEN_TIMEOUT_SEC = 60
LONG_PRESS_SEC = 3.0
BACKLIGHT_ON_LEVEL = 160
EXIT_SHUTDOWN = 42
AUTO_ON = "--auto-on" in sys.argv


def write_sysfs(path, value):
    try:
        with open(path, "w") as f:
            f.write(str(value))
    except OSError:
        pass


def find_power_input():
    for name_path in sorted(glob.glob("/sys/class/input/event*/device/name")):
        try:
            with open(name_path, "r") as f:
                if f.read().strip() == "mtk-kpd":
                    ev_name = name_path.split("/")[4]
                    return f"/dev/input/{ev_name}"
        except OSError:
            continue
    return "/dev/input/event1"


def get_iface_ip(iface):
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        res = fcntl.ioctl(s.fileno(), 0x8915, struct.pack("256s", iface.encode()))
        s.close()
        return socket.inet_ntoa(res[20:24])
    except OSError:
        return "N/A"


def get_wifi_status():
    state = "DOWN"
    try:
        with open("/sys/class/net/wlan0/operstate", "r") as f:
            state = f.read().strip().upper()
    except OSError:
        pass

    signal = "N/A"
    try:
        with open("/proc/net/wireless", "r") as f:
            for line in f:
                if "wlan0:" in line:
                    parts = line.split()
                    if len(parts) >= 4:
                        signal = f"{parts[3].rstrip('.')} dBm"
                    break
    except OSError:
        pass

    return state, signal, get_iface_ip("wlan0"), get_iface_ip("rndis0")


def get_system_info():
    # Filesystem size / free
    fs_info = "N/A"
    try:
        st = os.statvfs("/")
        total_gb = (st.f_blocks * st.f_frsize) / (1024 ** 3)
        free_gb = (st.f_bavail * st.f_frsize) / (1024 ** 3)
        fs_info = f"{total_gb:.1f}G total / {free_gb:.1f}G free"
    except OSError:
        pass

    # CPU load average
    cpu_load = "N/A"
    try:
        with open("/proc/loadavg", "r") as f:
            parts = f.read().split()
            if len(parts) >= 3:
                cpu_load = f"{parts[0]} {parts[1]} {parts[2]}"
    except OSError:
        pass

    # CPU temperature (mtktscpu)
    cpu_temp = "N/A"
    for type_path in sorted(glob.glob("/sys/class/thermal/thermal_zone*/type")):
        try:
            with open(type_path, "r") as f:
                if f.read().strip() == "mtktscpu":
                    temp_path = os.path.join(os.path.dirname(type_path), "temp")
                    with open(temp_path, "r") as tf:
                        raw_t = int(tf.read().strip())
                        cpu_temp = f"{raw_t / 1000.0:.1f} C"
                    break
        except (OSError, ValueError):
            continue

    return fs_info, cpu_load, cpu_temp


def get_font(size):
    for p in (
        "/usr/share/fonts/dejavu/DejaVuSansMono.ttf",
        "/usr/share/fonts/ttf-dejavu/DejaVuSansMono.ttf",
        "/usr/share/fonts/dejavu/DejaVuSans.ttf",
    ):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    try:
        return ImageFont.load_default(size=size)
    except TypeError:
        return ImageFont.load_default()


def render_fb(lines):
    try:
        with open(FB_SIZE_PATH, "r") as f:
            vw, vh = [int(x) for x in f.read().strip().split(",")]
        with open(FB_STRIDE_PATH, "r") as f:
            stride = int(f.read().strip())
    except OSError:
        vw, vh, stride = 736, 3840, 2944

    # Single frame height (triple-buffered fb0 has 3 frames vertically)
    fh = vh // 3 if vh >= 2560 else vh
    fw = stride // 4

    img = Image.new("RGBA", (fw, fh), (12, 16, 24, 255))
    draw = ImageDraw.Draw(img)
    title_font = get_font(34)
    body_font = get_font(24)

    y = 80
    for text, size_kind, color in lines:
        font = title_font if size_kind == "title" else body_font
        if text:
            draw.text((36, y), text, font=font, fill=color)
        y += 48 if size_kind == "title" else 38

    raw = img.tobytes()
    try:
        with open(FB_PATH, "r+b", buffering=0) as fb:
            v = bytearray(fcntl.ioctl(fb, 0x4600, bytes(160)))
            struct.pack_into("I", v, 20, 0)  # yoffset = 0
            fb.seek(0)
            fb.write(raw)
            fcntl.ioctl(fb, 0x4606, v)  # FBIOPAN_DISPLAY
    except OSError:
        pass


def screen_on():
    state, signal, ip_addr, usb_ip = get_wifi_status()
    fs_info, cpu_load, cpu_temp = get_system_info()
    lines = [
        ("MEIZU U10 - ALPINE SERVER", "title", (100, 210, 255, 255)),
        ("", "body", (255, 255, 255, 255)),
        ("Android UI is blocked.", "body", (255, 180, 90, 255)),
        ("Screen will turn off in 1 minute.", "body", (220, 220, 220, 255)),
        ("", "body", (255, 255, 255, 255)),
        (f"Wi-Fi status : {state}", "body", (140, 240, 140, 255)),
        (f"Signal       : {signal}", "body", (140, 240, 140, 255)),
        (f"Wi-Fi IP     : {ip_addr}", "body", (140, 240, 140, 255)),
        (f"USB IP       : {usb_ip}", "body", (140, 240, 140, 255)),
        (f"FS (/)       : {fs_info}", "body", (180, 220, 255, 255)),
        (f"CPU load     : {cpu_load}", "body", (180, 220, 255, 255)),
        (f"CPU temp     : {cpu_temp}", "body", (180, 220, 255, 255)),
        (f"Auto-boot    : {'ENABLED' if AUTO_ON else 'DISABLED'}", "body", (140, 240, 140, 255) if AUTO_ON else (255, 180, 90, 255)),
        ("", "body", (255, 255, 255, 255)),
        ("To make changes (e.g. Wi-Fi):", "body", (255, 255, 255, 255)),
        ("1. Hold Power 3s to shut down", "body", (200, 200, 200, 255)),
        ("2. Power the phone back on", "body", (200, 200, 200, 255)),
        ("3. Wait until Android is booted", "body", (200, 200, 200, 255)),
        ("4. Unlock phone within 1 min", "body", (200, 200, 200, 255)),
    ]
    write_sysfs(FB_BLANK_PATH, 0)
    render_fb(lines)
    write_sysfs(BACKLIGHT_PATH, BACKLIGHT_ON_LEVEL)


def show_shutdown_screen():
    lines = [
        ("MEIZU U10 - ALPINE SERVER", "title", (100, 210, 255, 255)),
        ("", "body", (255, 255, 255, 255)),
        ("Shutting down...", "title", (255, 140, 100, 255)),
        ("Syncing and unmounting Alpine.", "body", (220, 220, 220, 255)),
    ]
    write_sysfs(FB_BLANK_PATH, 0)
    render_fb(lines)
    write_sysfs(BACKLIGHT_PATH, BACKLIGHT_ON_LEVEL)


def screen_off():
    write_sysfs(BACKLIGHT_PATH, 0)
    write_sysfs(FB_BLANK_PATH, 4)


def main():
    screen_off()
    dev_path = find_power_input()

    try:
        fd = os.open(dev_path, os.O_RDONLY | os.O_NONBLOCK)
    except OSError as e:
        print(f"Failed to open {dev_path}: {e}", file=sys.stderr)
        sys.exit(1)

    pressed_at = None
    backlight_off_at = None

    try:
        while True:
            now = time.monotonic()
            if backlight_off_at is not None and now >= backlight_off_at:
                screen_off()
                backlight_off_at = None

            if pressed_at is not None and (now - pressed_at) >= LONG_PRESS_SEC:
                show_shutdown_screen()
                write_sysfs(VIBRATOR_PATH, 300)
                time.sleep(1.5)
                screen_off()
                sys.exit(EXIT_SHUTDOWN)

            timeout = 0.1 if (pressed_at is not None or backlight_off_at is not None) else 5.0
            r, _, _ = select.select([fd], [], [], timeout)
            if not r:
                continue

            while True:
                try:
                    data = os.read(fd, INPUT_EVENT_SIZE)
                except BlockingIOError:
                    break
                if len(data) < INPUT_EVENT_SIZE:
                    break
                _, _, ev_type, code, value = struct.unpack(INPUT_EVENT_FMT, data)
                if ev_type == EV_KEY and code == KEY_POWER:
                    if value == 1:
                        pressed_at = time.monotonic()
                    elif value == 0 and pressed_at is not None:
                        held = time.monotonic() - pressed_at
                        pressed_at = None
                        if held < LONG_PRESS_SEC:
                            screen_on()
                            backlight_off_at = time.monotonic() + SCREEN_TIMEOUT_SEC
    finally:
        os.close(fd)


if __name__ == "__main__":
    main()
