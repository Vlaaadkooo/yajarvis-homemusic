#!/usr/bin/env bash
set -euo pipefail

BASE="http://192.168.0.43:8080"
ZIP="/var/home/admin/Projects/homemusic-plugin-jarvis/homemusic-navidrome.zip"

curl -s -c /tmp/opencode/jarvis_home.cookies -H 'X-Jarvis: 1' \
  -H 'Content-Type: application/json' \
  -d '{"password":"JarvisMidi2026"}' \
  "$BASE/api/login" >/dev/null

curl -s -m 60 -b /tmp/opencode/jarvis_home.cookies -H 'X-Jarvis: 1' \
  -H 'Content-Type: application/octet-stream' \
  --data-binary @"$ZIP" \
  "$BASE/api/plugins/upload"

echo
echo "Restarting jarvisd..."
ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
  -o PreferredAuthentications=none -o ConnectTimeout=5 -p 2222 \
  root@192.168.0.43 'sh /data/opt/jarvisd/jarvisd.sh restart'
