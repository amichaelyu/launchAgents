#!/bin/bash
# Runs the real wifi-portal (bin/wifi-portal --force) against fake sign-in
# pages served by portal_server.py and prints, for each page, the agent's log
# and what reached the fake portal (ticked fields, pressed button, /decline, /pay).
#   test/run.sh                 all pages in test/pages
#   test/run.sh paid-free ...   just these
# It sends real notifications, and uses /tmp/wifi-portal.failed like the agent.
cd "$(dirname "$0")/.." || exit 1

pages=("$@")
[ ${#pages[@]} -gt 0 ] || for f in test/pages/*.html; do pages+=("$(basename "$f" .html)"); done

# The ad video the ad pages play: 8 s with sound.
[ -f test/pages/parts/ad.mp4 ] || ffmpeg -loglevel error -f lavfi -i testsrc2=size=320x180:rate=15:duration=8 \
  -f lavfi -i sine=frequency=440:duration=8 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest \
  -movflags +faststart test/pages/parts/ad.mp4

port=18765
for page in "${pages[@]}"; do
  port=$((port + 1))
  echo "=== $page"
  uv run --no-project -q test/portal_server.py "$page" "$port" &
  server=$!
  for _ in $(seq 50); do curl -s -o /dev/null "http://127.0.0.1:$port/events" && break; sleep 0.1; done

  start=$(date +%s)
  WIFI_PORTAL_PROBE="http://127.0.0.1:$port/hotspot-detect.html" bin/wifi-portal --force
  echo "--- took $(( $(date +%s) - start )) s; the fake portal saw:"
  curl -s "http://127.0.0.1:$port/events" | python3 -c '
import json, sys
s = json.load(sys.stdin)
for e in s["events"]:
    print("   ", e["method"], e["path"], json.dumps(e["params"]) if e["params"] else "")
print("    authorized:", s["authorized"])'
  kill "$server" 2>/dev/null
  wait "$server" 2>/dev/null
done
rm -f /tmp/wifi-portal.failed
