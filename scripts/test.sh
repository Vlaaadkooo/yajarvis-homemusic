#!/usr/bin/env bash
set -euo pipefail

BASE="http://192.168.0.43:8080"

curl -s -c /tmp/opencode/jarvis_home.cookies -H 'X-Jarvis: 1' \
  -H 'Content-Type: application/json' \
  -d '{"password":"JarvisMidi2026"}' \
  "$BASE/api/login" >/dev/null

echo "=== /api/music ==="
curl -s -b /tmp/opencode/jarvis_home.cookies -H 'X-Jarvis: 1' "$BASE/api/music" | python3 -c '
import sys, json
d = json.load(sys.stdin)
print("source:", d.get("source"))
print("playing:", d.get("playing"), "paused:", d.get("paused"))
print("pos:", d.get("pos"), "/", d.get("dur"))
print("track:", d.get("track", {}).get("Title") or d.get("track", {}).get("title"))
print("artist:", d.get("track", {}).get("Artist") or d.get("track", {}).get("artist"))
print("last_error:", d.get("last_error"))
print("queue:", len(d.get("queue") or []), "index:", d.get("queue_index"))
'

echo "=== plugins ==="
curl -s -b /tmp/opencode/jarvis_home.cookies -H 'X-Jarvis: 1' "$BASE/api/plugins" | python3 -c '
import sys, json
d = json.load(sys.stdin)
for p in d.get("installed", []):
    if p["id"] == "homemusic-navidrome":
        print(p["id"], p.get("version"), p.get("status"))
'