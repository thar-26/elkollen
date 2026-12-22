#!/usr/bin/env bash
# Start the MCP server (127.0.0.1 only) and the public API in one container.
# If either process stops, the container exits so the platform restarts it.
set -euo pipefail

elkollen-mcp &

# Wait up to 30 s for the MCP server before taking traffic.
for _ in $(seq 1 30); do
  if python -c "import socket; socket.create_connection(('127.0.0.1', ${ELKOLLEN_MCP_PORT:-8001}), 1)" 2>/dev/null; then
    break
  fi
  sleep 1
done

# Trust the platform's proxy headers. Passed as an environment variable: a literal *
# argument gets expanded into file names by some launchers (seen on Windows).
export FORWARDED_ALLOW_IPS="${FORWARDED_ALLOW_IPS:-*}"
uvicorn elkollen_api.app:create_app --factory \
  --host 0.0.0.0 --port "${PORT:-10000}" --proxy-headers &

# Warm the forecast cache for tomorrow in all four areas, so no visitor waits for the
# (CPU-heavy) first forecast. Detached on purpose: `wait -n` below must only see the two
# servers, or this step finishing would look like a crash.
python - "${PORT:-10000}" <<'PY' &
import sys, time, urllib.request
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo

base = f"http://127.0.0.1:{sys.argv[1]}"
for _ in range(60):
    try:
        urllib.request.urlopen(f"{base}/health", timeout=5).read()
        break
    except OSError:
        time.sleep(1)
tomorrow = datetime.now(ZoneInfo("Europe/Stockholm")).date() + timedelta(days=1)
for area in ("SE1", "SE2", "SE3", "SE4"):
    try:
        urllib.request.urlopen(f"{base}/forecast?area={area}&day={tomorrow}", timeout=180).read()
    except OSError as exc:
        print(f"forecast warm-up {area}: {exc}", file=sys.stderr)
print("forecast cache warmed", file=sys.stderr)
PY
disown $!

wait -n
echo "a backend process stopped; exiting so the platform restarts the container" >&2
exit 1
