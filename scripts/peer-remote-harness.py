#!/usr/bin/env python3
"""Two Convolutions on one Mac: hand playback between them and control it from the other side.

Runs the real app in a tvOS simulator ("the Apple TV") and an iPhone simulator ("the phone"),
both signed in to the disposable dev Jellyfin (scripts/dev-jellyfin.sh, :8097), silent
(HYPNOS_SILENT=1), each serving paired devices on its own port so they can share the Mac's
network. It drives them through their debug servers (Services/PeerDebugEndpoints.swift) and
checks what the 2026-12-15 Apple TV report was about:

  1. tv -> phone: the title moves to the phone at the Apple TV's playhead, the Apple TV player
     closes (nothing left playing there), and the phone plays on.
  2. the Apple TV controls the phone: pause, play, skip, seek, each reflected on the phone.
  3. the phone's playhead never jumps backwards or ahead while it plays.
  4. phone -> tv and back the other way round, with the Apple TV's system Now Playing info
     published (title, elapsed, rate) while it plays.
  5. the transport bar: refreshes vs actual rebuilds while the Apple TV plays.

Build each app for its simulator with the harness's keychain entitlement (an app without one can't
save the pairing tokens, which live in the keychain, so no peer listener starts; a simulator reads
entitlements from the binary, so they have to be built in, not signed on afterwards):
  xcodebuild -project Hypnos/Hypnos.xcodeproj -scheme Hypnos -destination 'platform=tvOS Simulator,id=<udid>' \
      -derivedDataPath build/dd-tvsim CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= \
      CODE_SIGN_ENTITLEMENTS=$PWD/scripts/peer-harness-simulator.entitlements build
  (and the same for 'platform=iOS Simulator,id=<udid>' into build/dd-iossim, with ARCHS=arm64)

Usage:
  python3 -I scripts/peer-remote-harness.py --tv <udid> --phone <udid> \
      --tv-app build/dd-tvsim/Build/Products/Debug-appletvsimulator/Hypnos.app \
      --phone-app build/dd-iossim/Build/Products/Debug-iphonesimulator/Hypnos.app

Make the simulators with `agent-sim new`, and remove them after. Exit status 0 when every check
passed. Lines starting with PASS/FAIL are the result; nothing personal is printed.
"""

import argparse
import json
import os
import secrets
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BUNDLE = "com.illixion.hypnos.debug"
JELLYFIN = "http://127.0.0.1:8097"
KEY_FILE = os.path.expanduser("~/.local/share/hypnos-dev-jellyfin/config/dev-api-key.txt")
ITEM = "83efec4bae095eb59bc828b8eafe250a"  # "Subtitle Window", 600 s MKV in the dev seed
results = []


def check(name, ok, detail=""):
    results.append(ok)
    print(("PASS " if ok else "FAIL ") + name + (f" ({detail})" if detail else ""), flush=True)
    return ok


def jellyfin(path, method="GET", body=None):
    with open(KEY_FILE) as f:
        key = f.read().strip()
    req = urllib.request.Request(JELLYFIN + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": f'MediaBrowser Token="{key}"',
                                          "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        raw = r.read()
        return json.loads(raw) if raw else None


def reset_resume():
    users = jellyfin("/Users")
    uid = next(u["Id"] for u in users if u["Name"] == "dev")
    jellyfin(f"/UserItems/{ITEM}/UserData?userId={uid}", "POST",
             {"PlaybackPositionTicks": 0, "Played": False})


class App:
    def __init__(self, name, udid, app_path, peer_port, platform):
        self.name, self.udid, self.app_path = name, udid, app_path
        self.peer_port, self.platform = peer_port, platform
        self.token = secrets.token_hex(16)
        self.port = None

    def installable(self):
        """The app as the harness installs it. The iOS app embeds the Watch app, whose companion id is the
        shipping bundle's, so a Debug build is refused; the harness installs a copy without it."""
        if not os.path.isdir(os.path.join(self.app_path, "Watch")):
            return self.app_path
        copy = os.path.join(os.path.dirname(os.path.abspath(self.app_path)), "harness-copy", "Hypnos.app")
        if os.path.isdir(copy):
            shutil.rmtree(copy)
        shutil.copytree(self.app_path, copy, symlinks=True)
        shutil.rmtree(os.path.join(copy, "Watch"))
        subprocess.run(["codesign", "-f", "-s", "-", "--preserve-metadata=entitlements", copy],
                       check=True, capture_output=True)
        return copy

    def launch(self, autoplay, extra=()):
        subprocess.run(["xcrun", "simctl", "terminate", self.udid, BUNDLE], capture_output=True)
        if not getattr(self, "installed", None):
            self.installed = self.installable()
        subprocess.run(["xcrun", "simctl", "install", self.udid, self.installed], check=True)
        env = dict(os.environ)
        for k, v in {
            "DEBUGTRACE_SERVER": "1", "DEBUGTRACE_TOKEN": self.token, "HYPNOS_SILENT": "1",
            "HYPNOS_DEV_JELLYFIN_SIGNIN_USER": "dev", "HYPNOS_DEV_JELLYFIN_SIGNIN_PASS": "dev12345",
        }.items():
            env["SIMCTL_CHILD_" + k] = v
        args = ["-UITest", "-UITestDefault", f"filmPlayer.jellyfinServer={JELLYFIN}",
                "-UITestDefault", f"hypnosPeer.apiPort={self.peer_port}",
                "-UITestDefault", "hasCompletedWelcome=1",
                "-UITestDefault", "rave.support.welcomeShown.com.illixion.hypnos=1",
                # -UITestDefault values persist: every launch states the ones another step set.
                "-UITestDefault", "musicAutoPlay=0", "-UITestDefault", "musicShowMusic=0",
                "-UITestDefault", "app.lastTab=Pictures"]
        if self.platform == "tvOS":
            args += ["-UITestDefault", "tvInitialTab=Library"]
            args += ["-UITestDefault", f"tvLibraryAutoOpenItemId={ITEM if autoplay else ''}",
                     "-UITestDefault", f"tvLibraryAutoPlay={1 if autoplay else 0}"]
        else:
            args += ["-UITestDefault", f"libraryAutoOpenItemId={ITEM if autoplay else ''}",
                     "-UITestDefault", f"libraryAutoPlay={1 if autoplay else 0}"]
        args += list(extra)
        subprocess.run(["xcrun", "simctl", "launch", self.udid, BUNDLE] + args, check=True, env=env,
                       capture_output=True)
        self.port = None
        deadline = time.time() + 60
        while time.time() < deadline and self.port is None:
            for port in range(8642, 8692):
                try:
                    info = self.get("_info", port=port, timeout=0.5)
                    if info.get("ok"):
                        self.port = port
                        break
                except Exception:
                    pass
            time.sleep(1)
        if self.port is None:
            raise SystemExit(f"{self.name}: debug server never answered")

    def request(self, endpoint, method="GET", args=None, port=None, timeout=20):
        url = f"http://127.0.0.1:{port or self.port}/{endpoint}"
        data = None
        if method == "GET" and args:
            url += "?" + urllib.parse.urlencode(args)
        elif method == "POST":
            data = json.dumps(args or {}).encode()
        req = urllib.request.Request(url, data=data, method=method,
                                     headers={"Authorization": f"Bearer {self.token}",
                                              "Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.loads(r.read())

    def get(self, endpoint, args=None, port=None, timeout=20):
        try:
            return self.request(endpoint, "GET", args, port, timeout)
        except urllib.error.HTTPError as e:
            return json.loads(e.read() or b"{}")

    def post(self, endpoint, args=None):
        try:
            return self.request(endpoint, "POST", args)["data"]
        except urllib.error.HTTPError as e:
            raise SystemExit(f"{self.name} {endpoint}: HTTP {e.code} {e.read()[:300]!r}")

    def show_logs(self, contains):
        logs = self.get("_logs", {"contains": contains, "limit": 10}).get("data", {})
        for line in logs.get("entries", []):
            print("  " + self.name + " log: " + line[:200])

    def state(self):
        return self.get("peerState")["data"]

    def wait(self, what, predicate, timeout=60, interval=1):
        deadline = time.time() + timeout
        last = None
        while time.time() < deadline:
            last = self.state()
            if predicate(last):
                return last
            time.sleep(interval)
        print(f"  {self.name}: timed out waiting for {what}; last state: {json.dumps(last)[:600]}")
        return None


def playing(state):
    cur = state.get("current")
    return cur is not None and not cur["isPaused"] and cur["position"] > 1


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tv", required=True)
    ap.add_argument("--phone", required=True)
    ap.add_argument("--tv-app", required=True)
    ap.add_argument("--phone-app", required=True)
    o = ap.parse_args()

    tv = App("tv", o.tv, o.tv_app, 8480, "tvOS")
    phone = App("phone", o.phone, o.phone_app, 8481, "iOS")

    # Launch both idle first so each can learn the other's device id, then trust each other.
    tv.launch(autoplay=False)
    phone.launch(autoplay=False)
    tv_id, phone_id = tv.state()["deviceID"], phone.state()["deviceID"]
    a_to_b, b_to_a = secrets.token_hex(32), secrets.token_hex(32)
    tv.post("peerSeed", {"id": phone_id, "name": "Harness Phone", "platform": "iOS", "port": phone.peer_port,
                         "address": "127.0.0.1", "inToken": b_to_a, "outToken": a_to_b})
    phone.post("peerSeed", {"id": tv_id, "name": "Harness TV", "platform": "tvOS", "port": tv.peer_port,
                            "address": "127.0.0.1", "inToken": a_to_b, "outToken": b_to_a})
    check("both devices trust each other",
          any(p["id"] == phone_id[:8] for p in tv.post("peerRefresh")["peers"])
          and any(p["id"] == tv_id[:8] for p in phone.post("peerRefresh")["peers"]))

    # 1. Apple TV plays the title from the start, then sends it to the phone.
    reset_resume()
    tv.launch(autoplay=True)
    s = tv.wait("the Apple TV playing past 12 s", lambda st: playing(st) and st["current"]["position"] > 12, timeout=120)
    if not check("Apple TV plays the title", s is not None):
        return finish(tv, phone)
    np = s["nowPlaying"]
    check("Apple TV publishes system Now Playing", np["hasInfo"] and np["titleLength"] > 0 and (np["rate"] or 0) > 0,
          f"elapsed {np['elapsed']}, rate {np['rate']}")
    tv_pos = s["current"]["position"]
    sent = tv.post("peerSend", {"peer": phone_id[:8]})
    if not check("Apple TV delivered the title", sent.get("result") == "delivered", sent.get("result", "")):
        tv.show_logs("Handoff")
    s = tv.wait("the Apple TV player closed", lambda st: not st["localPlayers"], timeout=10)
    check("Apple TV stops playing after sending", s is not None)
    p = phone.wait("the phone playing", playing, timeout=90)
    if not check("phone plays the title", p is not None):
        return finish(tv, phone)
    start = p["current"]["position"]
    check("phone starts where the Apple TV was", abs(start - tv_pos) < 5, f"tv {tv_pos:.1f} s, phone {start:.1f} s")

    # 2. The playhead never jumps while it plays (sampled each second).
    samples = []
    for _ in range(10):
        cur = phone.state()["current"]
        samples.append((time.time(), cur["position"] if cur else None))
        time.sleep(1)
    steps = [(b[1] - a[1]) - (b[0] - a[0]) for a, b in zip(samples, samples[1:]) if a[1] is not None and b[1] is not None]
    check("phone playhead moves steadily", steps and max(abs(x) for x in steps) < 1.5,
          "max deviation %.2f s" % (max(abs(x) for x in steps) if steps else -1))

    # 3. The Apple TV controls the phone.
    tv.post("peerVideo", {"peer": phone_id[:8], "command": "pause"})
    s = phone.wait("paused by the Apple TV", lambda st: st["current"] and st["current"]["isPaused"], timeout=10)
    check("Apple TV pauses the phone", s is not None)
    before = phone.state()["current"]["position"]
    tv.post("peerVideo", {"peer": phone_id[:8], "command": "skip", "seconds": 30})
    s = phone.wait("skipped 30 s", lambda st: st["current"] and st["current"]["position"] > before + 25, timeout=15)
    check("Apple TV skips the phone ahead", s is not None)
    tv.post("peerVideo", {"peer": phone_id[:8], "command": "seek", "seconds": 200})
    s = phone.wait("seek to 200 s", lambda st: st["current"] and abs(st["current"]["position"] - 200) < 5, timeout=15)
    check("Apple TV seeks the phone", s is not None)
    tv.post("peerVideo", {"peer": phone_id[:8], "command": "play"})
    s = phone.wait("playing again", playing, timeout=15)
    check("Apple TV resumes the phone", s is not None)
    tv_view = tv.post("peerRefresh")
    remote = next((x for x in tv_view["peers"] if x["id"] == phone_id[:8]), {})
    check("Apple TV's Now Playing lists the phone's video", remote.get("video") is not None)

    # 4. The phone sends it back; the phone's player closes, the Apple TV plays at its playhead.
    phone_pos = phone.state()["current"]["position"]
    sent = phone.post("peerSend", {"peer": tv_id[:8]})
    check("phone delivered the title", sent.get("result") == "delivered", sent.get("result", ""))
    s = phone.wait("the phone player closed", lambda st: not st["localPlayers"], timeout=10)
    check("phone stops playing after sending", s is not None)
    t = tv.wait("the Apple TV playing", playing, timeout=90)
    if check("Apple TV plays what the phone sent", t is not None):
        check("Apple TV starts where the phone was", abs(t["current"]["position"] - phone_pos) < 5,
              f"phone {phone_pos:.1f} s, tv {t['current']['position']:.1f} s")
        phone.post("peerVideo", {"peer": tv_id[:8], "command": "pause"})
        s = tv.wait("paused by the phone", lambda st: st["current"] and st["current"]["isPaused"], timeout=10)
        check("phone pauses the Apple TV", s is not None)
        np = tv.state()["nowPlaying"]
        check("Apple TV Now Playing shows paused", np["hasInfo"] and (np["rate"] or 0) == 0, f"rate {np['rate']}")
        phone.post("peerVideo", {"peer": tv_id[:8], "command": "play"})
        tv.wait("playing", playing, timeout=10)
        # 5. Transport bar: what was asked of it and what it rebuilt over 20 s of play.
        bar0 = tv.state()["transportBar"]
        time.sleep(20)
        bar1 = tv.state()["transportBar"]
        refreshes = bar1["refreshes"] - bar0["refreshes"]
        rebuilds = bar1["rebuilds"] - bar0["rebuilds"]
        check("transport bar is not rebuilt while it plays", rebuilds <= 1,
              f"{refreshes} refreshes, {rebuilds} rebuilds in 20 s")
        phone.post("peerVideo", {"peer": tv_id[:8], "command": "stop"})
        s = tv.wait("the Apple TV player closed by the phone", lambda st: not st["localPlayers"], timeout=10)
        check("phone stops the Apple TV", s is not None)
    music_check(tv, phone, tv_id)
    return finish(tv, phone)


def music_check(tv, phone, tv_id):
    """6. Music: the phone plays (muted), then its output goes to the Apple TV. The phone's own music must
    stop, and its clock must be the Apple TV's (nothing plays there, so it stays put), not its own engine's."""
    phone.launch(autoplay=False, extra=["-UITestDefault", "app.lastTab=Library", "-UITestDefault", "musicShowMusic=1",
                                        "-UITestDefault", "musicAutoPlay=3"])
    s = phone.wait("phone music playing", lambda st: st["music"]["hasSong"] and st["music"]["isPlaying"]
                   and st["music"]["currentTime"] > 1, timeout=60)
    if not check("phone plays music", s is not None):
        return
    phone.post("peerMusicTarget", {"peer": tv_id[:8]})
    s = phone.wait("controlling the Apple TV", lambda st: st["music"]["isRemote"], timeout=10)
    check("phone controls the Apple TV's music", s is not None)
    times = []
    for _ in range(6):
        st = phone.state()["music"]
        times.append((st["currentTime"], st["localPlaying"]))
        time.sleep(1)
    check("phone's own music stops when it controls the Apple TV", not any(p for _, p in times),
          f"local playing samples {[p for _, p in times]}")
    spread = max(t for t, _ in times) - min(t for t, _ in times)
    check("phone's music clock doesn't jump while controlling", spread < 1.5, f"spread {spread:.1f} s")
    phone.post("peerMusicTarget", {"peer": "local"})


def finish(tv, phone):
    for app in (tv, phone):
        subprocess.run(["xcrun", "simctl", "terminate", app.udid, BUNDLE], capture_output=True)
    passed = sum(1 for r in results if r)
    print(f"RESULT {passed}/{len(results)} passed")
    return 0 if results and all(results) else 1


if __name__ == "__main__":
    sys.exit(main())
