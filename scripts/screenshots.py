#!/usr/bin/env python3
"""Take the app's screenshots on a running iOS simulator or Android emulator:
into img/, or for Android where the Play Store and F-Droid take them from.

    scripts/screenshots.py <device id>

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

    def __init__(self, device):
        self.device = device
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
        if self.android:
            path = STORE / f"{ORDER.index(name) + 1}_{name}.png"
            path.write_bytes(run("adb", "-s", self.device, "exec-out", "screencap", "-p"))
        else:
            path = ROOT / "img" / f"{name}.png"
            run("xcrun", "simctl", "io", self.device, "screenshot", str(path))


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
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    phone = Phone(sys.argv[1])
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
