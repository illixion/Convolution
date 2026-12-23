#!/usr/bin/env python3
"""Fetches the object-audio demo clip's first segments from the disposable dev
Jellyfin (scripts/dev-jellyfin.sh) for the decode tests. The audio is the
demo's own, so it stays in an ignored folder."""
import json
import sys
import urllib.parse
import urllib.request
from pathlib import Path

# The dev instance's throwaway sign-in, as scripts/dev-jellyfin.sh creates it.
BASE = "http://127.0.0.1:8097"
USER, PASSWORD = "dev", "dev12345"
CLIENT = 'MediaBrowser Client="objaudio-test", Device="script", DeviceId="objaudio-test", Version="1"'
TITLE = "DolbyElement4K_VisionAtmos"


def call(path, token=None, body=None):
    request = urllib.request.Request(BASE + path, data=json.dumps(body).encode() if body else None)
    request.add_header("Authorization", f'MediaBrowser Token="{token}"' if token else CLIENT)
    if body:
        request.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(request, timeout=90) as response:
        return response.read()


def main(out, segments=2):
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    session = json.loads(call("/Users/AuthenticateByName", body={"Username": USER, "Pw": PASSWORD}))
    token = session["AccessToken"]
    query = urllib.parse.urlencode({"Recursive": "true", "IncludeItemTypes": "Movie", "userId": session["User"]["Id"]})
    items = json.loads(call(f"/Items?{query}", token))["Items"]
    item = next(i for i in items if i["Name"] == TITLE)["Id"]
    scene = json.loads(call(f"/AtmosObjects/{item}/Scene?startSeconds=0", token))
    (out / "scene.json").write_text(json.dumps(scene))
    for n in range(min(segments, scene["segmentCount"])):
        (out / f"{n}-events.json").write_bytes(call(f"/AtmosObjects/{item}/Segments/{n}/Events", token))
        for g in range(len(scene["groups"])):
            (out / f"{n}-{g}.flac").write_bytes(call(f"/AtmosObjects/{item}/Segments/{n}/{g}", token))
        (out / f"{n}.aob").write_bytes(call(f"/AtmosObjects/{item}/Segments/{n}/Bundle?codec=opus&bitrate=128000", token))
    print(json.dumps({k: scene[k] for k in ("sampleRate", "segmentFrames", "segmentCount", "startSeconds", "groups", "frameCount")}))
    print(json.dumps(scene["elements"]))


if __name__ == "__main__":
    main(sys.argv[1], int(sys.argv[2]) if len(sys.argv) > 2 else 2)
