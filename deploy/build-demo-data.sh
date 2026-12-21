#!/usr/bin/env bash
# Builds the public demo's DuckDB warehouse: public spot prices, ENTSO-E grid forecasts
# (when ENTSOE_API_TOKEN is set), invented demo users, then `dbt build` with all tests.
# Runs while Render builds the Docker image, so the data stays inside the image and is
# never published as a file. Any failed fetch or failed test fails the build, and Render
# keeps serving the previous, good image.
#
#   DUCKDB_PATH=data/demo.duckdb DEMO_HISTORY_DAYS=120 bash deploy/build-demo-data.sh
set -euo pipefail

export DUCKDB_PATH="${DUCKDB_PATH:-data/elkollen.duckdb}"
export DBT_TARGET=local
DAYS="${DEMO_HISTORY_DAYS:-120}"

read -r START TODAY END < <(python - "$DAYS" <<'PY' | tr -d '\r'
import sys
from datetime import datetime, timedelta
from zoneinfo import ZoneInfo
today = datetime.now(ZoneInfo("Europe/Stockholm")).date()
days = int(sys.argv[1])
print(today - timedelta(days=days), today, today + timedelta(days=1))
PY
)
echo "demo data: $START to $END (Stockholm dates) into $DUCKDB_PATH"
rm -f "$DUCKDB_PATH" "$DUCKDB_PATH.wal"

elkollen-ingest prices --start "$START" --end "$END"

# Grid forecasts: the last 60 days are enough for the 30-day comparisons and the
# forecast. They are optional, so a slow or failing ENTSO-E API does not block a deploy;
# the forecast and explain_spike then say they used prices only.
GRID_START=$(python -c "from datetime import date, timedelta; print(date.fromisoformat('$TODAY') - timedelta(days=${DEMO_GRID_DAYS:-60}))" | tr -d '\r')
if [ -n "${ENTSOE_API_TOKEN:-}" ]; then
  elkollen-ingest entsoe --start "$GRID_START" --end "$END" \
    || echo "WARNING: some ENTSO-E periods failed; the demo continues with what was loaded"
else
  echo "ENTSOE_API_TOKEN not set: grid forecasts skipped (forecast uses prices only)"
fi

elkollen-ingest synthetic-consumption --start "$START" --end "$TODAY"

dbt build --project-dir dbt --profiles-dir dbt --exclude tag:live \
  --vars "{price_continuity_start: '$START', price_continuity_end: '$TODAY'}"

echo "demo data ready: $(du -h "$DUCKDB_PATH" | cut -f1)"
