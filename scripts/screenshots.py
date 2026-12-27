#!/usr/bin/env python3
"""Take the app's screenshots on a running iOS simulator or Android emulator:
into img/, or for Android where the Play Store and F-Droid take them from.

    scripts/screenshots.py <device id> [folder [display]]

With a folder, the pictures go there instead, numbered in the stores' order and
without transparency, as the App Store wants them. The display is for a
simulator with more than one: 1 is the iPhone Duo's outer one, 3 its inner one.

Runs integration_test/screenshots_test.dart there, which clears the app's data
on that device. The test gets its photos from here and asks for each picture.
"""

import http.server
import pathlib
import re
import subprocess
import sys
import threading
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
PHOTOS = ROOT / "scripts" / "screenshots" / "photos"
# In the order the stores show them, which is that of their names
ORDER = ["frames", "photos", "frame", "edit", "create"]
STORE = ROOT / "fastlane/metadata/android/en-US/images/phoneScreenshots"


def run(*args):
    return subprocess.run(args, check=True, capture_output=True).stdout


class Phone:
    """What takes the pictures: an iOS simulator, else an Android emulator."""

    def __init__(self, device, folder=None, display=None):
        self.device = device
        self.folder = folder and pathlib.Path(folder).resolve()
        self.display = display
        self.android = device.startswith("emulator-")
        # Where the Mac is, seen from there
        self.host = "10.0.2.2" if self.android else "127.0.0.1"

    def tidy(self):
        if self.android:
            shell = ("adb", "-s", self.device, "shell")
            run(*shell, "settings", "put", "global", "sysui_demo_allowed", "1")
            demo = (*shell, "am", "broadcast", "-a", "com.android.systemui.demo")
            for extras in (
                "enter",
                "clock -e hhmm 0941",
                "battery -e level 100 -e plugged false",
                "network -e wifi show -e level 4 -e fully true",
                "network -e mobile hide",
                "notifications -e visible false",
            ):
                run(*demo, "-e", "command", *extras.split())
        else:
            run(
                *("xcrun", "simctl", "status_bar", self.device, "override"),
                *("--time", "9:41", "--batteryState", "discharging"),
                *("--batteryLevel", "100", "--wifiBars", "3"),
                *("--cellularMode", "active", "--cellularBars", "4"),
            )

    def shoot(self, name):
        numbered = f"{ORDER.index(name) + 1}_{name}.png"
        if self.folder:
            self.folder.mkdir(parents=True, exist_ok=True)
        if self.android:
            path = (self.folder or STORE) / numbered
            path.write_bytes(
                run("adb", "-s", self.device, "exec-out", "screencap", "-p")
            )
        else:
            path = (
                self.folder / numbered if self.folder else ROOT / "img" / f"{name}.png"
            )
            run(
                *("xcrun", "simctl", "io", self.device, "screenshot"),
                *(("--mask=ignored",) if self.folder else ()),
                *((f"--display={self.display}",) if self.display else ()),
                str(path),
            )
        if self.folder:
            from PIL import Image

            picture = Image.open(path).convert("RGB")
            # The simulator leaves a black dot in a corner, the right one if turned
            for x in (0, picture.width - 8):
                picture.paste(picture.getpixel((x, 8)), (x, 0, x + 8, 8))
            picture.save(path)


def studio(phone):
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            url = urllib.parse.urlparse(self.path)
            name = re.sub(r"\W", "", pathlib.PurePosixPath(url.path).stem)
            try:
                if url.path == "/shoot":
                    name = urllib.parse.parse_qs(url.query)["name"][0]
                    phone.shoot(re.sub(r"\W", "", name))
                    print("took", name, flush=True)
                    body = b"ok"
                else:
                    body = (PHOTOS / f"{name}.jpg").read_bytes()
                self.send_response(200)
            except Exception as e:
                body = str(e).encode()
                self.send_response(500)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, *_):
            pass

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return f"http://{phone.host}:{server.server_port}"


def main():
    if len(sys.argv) not in (2, 3, 4):
        sys.exit(__doc__)
    phone = Phone(*sys.argv[1:])
    phone.tidy()
    return subprocess.call(
        [
            *("flutter", "test", "integration_test/screenshots_test.dart"),
            *("-d", phone.device, f"--dart-define=STUDIO={studio(phone)}"),
        ],
        cwd=ROOT,
    )


if __name__ == "__main__":
    raise SystemExit(main())
