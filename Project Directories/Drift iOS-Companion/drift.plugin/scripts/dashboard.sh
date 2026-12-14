#!/usr/bin/env bash
# Start the Drift dashboard for a project and open it.
# Usage: dashboard.sh [project-dir] [--no-open] [--stop]
set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DASH="$PLUGIN_ROOT/drift-dashboard"
STATE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/drift"
STATE="$STATE_DIR/dashboard.env"
LOG="$STATE_DIR/dashboard.log"
PORT="${DRIFT_DASHBOARD_PORT:-4747}"
URL="http://127.0.0.1:$PORT"

REPO="$PWD"; OPEN=1; STOP=0
for arg in "$@"; do
  case "$arg" in
    --no-open) OPEN=0 ;;
    --stop) STOP=1 ;;
    *) REPO="$arg" ;;
  esac
done
REPO="$(cd "$REPO" && pwd)"
mkdir -p "$STATE_DIR"

stop_running() {
  if [[ -f "$STATE" ]]; then
    # shellcheck disable=SC1090
    source "$STATE"
    if [[ -n "${DASH_PID:-}" ]] && kill -0 "$DASH_PID" 2>/dev/null; then
      kill "$DASH_PID" 2>/dev/null || true
      for _ in $(seq 1 20); do kill -0 "$DASH_PID" 2>/dev/null || break; sleep 0.2; done
    fi
    rm -f "$STATE"
  fi
}

if [[ "$STOP" == 1 ]]; then stop_running; echo "drift: dashboard stopped"; exit 0; fi

# Already serving this project? Just open it.
if [[ -f "$STATE" ]]; then
  # shellcheck disable=SC1090
  source "$STATE"
  if [[ "${DASH_REPO:-}" == "$REPO" ]] && kill -0 "${DASH_PID:-0}" 2>/dev/null; then
    echo "drift: dashboard already running for $REPO at $URL"
    [[ "$OPEN" == 1 ]] && open "$URL"
    exit 0
  fi
  stop_running
fi

if lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  echo "drift: port $PORT is taken by another program. Set DRIFT_DASHBOARD_PORT to another port." >&2
  exit 1
fi

# Install and build in a cache folder, so the plugin itself ships as source only.
APP="$STATE_DIR/dashboard-app"
mkdir -p "$APP"
CHANGES="$(rsync -a --delete --itemize-changes --exclude node_modules --exclude .next --exclude '*.tsbuildinfo' --exclude .lock-hash "$DASH/" "$APP/")"
cd "$APP"
LOCK_HASH="$(shasum package-lock.json | cut -d' ' -f1)"
if [[ ! -d node_modules ]] || [[ "$(cat .lock-hash 2>/dev/null)" != "$LOCK_HASH" ]]; then
  echo "drift: installing dashboard dependencies (first run only, about a minute)"
  npm ci --no-audit --no-fund --loglevel=error
  echo "$LOCK_HASH" > .lock-hash
  CHANGES="deps"
fi
if [[ ! -f .next/BUILD_ID ]] || [[ -n "$CHANGES" ]]; then
  echo "drift: building the dashboard"
  npm run build --silent > "$STATE_DIR/build.log" 2>&1 || { echo "drift: build failed, see $STATE_DIR/build.log" >&2; tail -20 "$STATE_DIR/build.log" >&2; exit 1; }
fi

DRIFT_REPO="$REPO" DRIFT_PLUGIN_ROOT="$PLUGIN_ROOT" nohup ./node_modules/.bin/next start -p "$PORT" -H 127.0.0.1 > "$LOG" 2>&1 &
PID=$!
printf 'DASH_PID=%q\nDASH_REPO=%q\n' "$PID" "$REPO" > "$STATE"

for _ in $(seq 1 60); do
  if curl -fsS -o /dev/null "$URL/api/runs" 2>/dev/null; then
    echo "drift: dashboard for $REPO is at $URL"
    [[ "$OPEN" == 1 ]] && open "$URL"
    exit 0
  fi
  kill -0 "$PID" 2>/dev/null || { echo "drift: dashboard exited, see $LOG" >&2; tail -20 "$LOG" >&2; exit 1; }
  sleep 0.5
done
echo "drift: dashboard did not answer within 30 s, see $LOG" >&2
exit 1
