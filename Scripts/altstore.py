"""Serve a short-lived Glass AltStore Classic source on one private interface."""
import argparse
import datetime
import hashlib
import http.server
import ipaddress
import json
from pathlib import Path
import plistlib
import secrets
import subprocess
import threading
import time
import urllib.request
import urllib.error
import zipfile

root = Path(__file__).resolve().parent
ipa = root / "Glass.ipa" if (root / "Glass.ipa").is_file() else root.parent / ".build/ReleaseKit/Glass.ipa"
port = 48273
networks = [ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")]


def assets(base, package=ipa):
    binary = package.read_bytes()
    with zipfile.ZipFile(package) as archive:
        prefix = "Payload/Glass.app/"
        info = plistlib.loads(archive.read(prefix + "Info.plist"))
        if (info["DTPlatformName"] != "iphoneos" or info["CFBundleIdentifier"] != "com.brianchen.glass.pad"
                or info["UIDeviceFamily"] != [2] or archive.testzip() or prefix + "Glass" not in archive.namelist()
                or any(n.endswith((".mobileprovision", ".appex", ".p12")) for n in archive.namelist())):
            raise ValueError("Expected a standalone Glass iPad device build")
        icon = archive.read(prefix + "AppIcon76x76@2x~ipad.png")
        date = datetime.date(*archive.getinfo(prefix + "Glass").date_time[:3]).isoformat()
    item = dict(version=info["CFBundleShortVersionString"], buildVersion=info["CFBundleVersion"],
                date=date, size=len(binary), minOSVersion=info["MinimumOSVersion"],
                downloadURL=base + "/Glass.ipa", sha256=hashlib.sha256(binary).hexdigest())
    if item["version"] == "0.7.0":
        item["localizedDescription"] = ("Use Glass Host 0.7.0. Local network discovery first, "
                                        "adaptive frame queues, faster catch-up after pauses, "
                                        "pointer pacing and detailed TCP and video timing.")
    if item["version"] == "0.6.0":
        item["localizedDescription"] = ("Install Glass Host 0.6.0 for write-aware video pacing. "
                                        "New Responsive mode, adaptive sharpening, single-pass Metal "
                                        "video, local drag feedback and smoother pointer delivery.")
    if item["version"] == "0.5.1":
        item["localizedDescription"] = ("Detailed local diagnostics for input response, capture queues, "
                                        "video delivery and Metal presentation. Use Glass Host 0.5.1.")
    if item["version"] == "0.5.0":
        item["localizedDescription"] = ("Install Glass Host 0.5.0 on the Mac. Updated frame pacing, "
                                        "separate input and media connections, more precise taps and "
                                        "scrolling, keyboard fixes, Sharp text and presentation timing.")
    permissions = {k: v for k, v in info.items() if k.endswith("UsageDescription")}
    entry = dict(name="Glass", bundleIdentifier=info["CFBundleIdentifier"], developerName="Glass",
                 subtitle="Your Mac on iPad", category="utilities", iconURL=base + "/icon.png",
                 localizedDescription="Connect to Glass Host on a trusted Mac. View a display or a window, use touch and Pencil, and mark up a frame.",
                 versions=[item], appPermissions=dict(entitlements=[], privacy=permissions))
    source = dict(name="Glass Personal", apps=[entry], tintColor="#2370D9", news=[])
    return {"/source.json": ("application/json", json.dumps(source).encode()),
            "/Glass.ipa": ("application/octet-stream", binary), "/icon.png": ("image/png", icon)}


def address():
    for interface in ("en0", "en1", "en2", "en3", "en4", "en5", "en6", "en7"):
        result = subprocess.run(["/usr/sbin/ipconfig", "getifaddr", interface], capture_output=True, text=True)
        if result.returncode == 0 and result.stdout.strip():
            ip = ipaddress.ip_address(result.stdout.strip())
            if any(ip in net for net in networks):
                return str(ip)
    raise SystemExit("Join a private Wi-Fi network and try again.")


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_HEAD(self):
        self.do_GET(False)

    def do_GET(self, body=True):
        peer = ipaddress.ip_address(self.client_address[0])
        if not (peer.is_loopback or any(peer in net for net in networks)):
            return self.send_error(403)
        item = self.server.files.get(self.path)
        if item is None:
            return self.send_error(404)
        media, data = item
        self.send_response(200)
        self.send_header("Content-Type", media)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if body:
            self.wfile.write(data)


def check(base):
    get = urllib.request.build_opener(urllib.request.ProxyHandler({})).open
    app = json.load(get(base + "/source.json", timeout=5))["apps"][0]
    version = app["versions"][0]
    data = get(version["downloadURL"], timeout=5).read()
    assert data == ipa.read_bytes() and len(data) == version["size"]
    assert get(app["iconURL"], timeout=5).read().startswith(b"\x89PNG")
    for path in ("/", "/source.json", "/../Glass.ipa", "/.git/config"):
        try:
            get(base.rsplit("/", 1)[0] + path, timeout=5)
            raise ValueError("Unexpected public resource")
        except urllib.error.HTTPError as error:
            assert error.code == 404
    print("Verified feed, IPA, icon and access limits for Glass", version["version"], version["buildVersion"])


def run(test):
    if test:
        host, key = "127.0.0.1", secrets.token_urlsafe(20)
    else:
        host = address()
        folder = Path.home() / "Library/Application Support/Glass"
        folder.mkdir(parents=True, exist_ok=True, mode=0o700)
        secret = folder / "source-path"
        if not secret.exists():
            secret.touch(mode=0o600, exist_ok=False)
            secret.write_text(secrets.token_urlsafe(20))
        key = secret.read_text().strip()
        if len(key) != 27 or not key.replace("_", "").replace("-", "").isalnum():
            raise SystemExit("Invalid Glass source path")
    with http.server.ThreadingHTTPServer((host, 0 if test else port), Handler) as server:
        base = "http://" + host + ":" + str(server.server_port) + "/" + key
        server.files = {"/" + key + k: v for k, v in assets(base).items()}
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            if test:
                check(base)
            else:
                print("Add this URL in AltStore Classic on your iPad on the same trusted network.\n")
                print(base + "/source.json", flush=True)
                print("\nThis local HTTP link shares only the feed, icon and IPA. Press Control-C to stop. It closes in 30 minutes.")
                time.sleep(1800)
        except KeyboardInterrupt:
            pass
        finally:
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    run(parser.parse_args().check)
