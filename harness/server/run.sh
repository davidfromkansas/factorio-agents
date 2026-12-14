#!/usr/bin/env bash
# Start the headless server. NEW=1 creates a fresh map from the hands scenario; otherwise resumes the latest save.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
FACTORIO_DIR="${FACTORIO_DIR:-/home/ubuntu/fio/factorio}"
: "${RCON_PASSWORD:?set RCON_PASSWORD}"
mkdir -p "$FACTORIO_DIR/scenarios"
rm -rf "$FACTORIO_DIR/scenarios/hands"
cp -r "$HERE/../scenario/hands" "$FACTORIO_DIR/scenarios/hands"
COMMON=(--server-settings "$HERE/server-settings.json" --port "${GAME_PORT:-34197}"
        --rcon-bind "127.0.0.1:${RCON_PORT:-27015}" --rcon-password "$RCON_PASSWORD")
if [[ "${NEW:-0}" == "1" ]]; then
  SEED_ARGS=()
  [[ -n "${SEED:-}" ]] && SEED_ARGS=(--map-gen-seed "$SEED")
  exec "$FACTORIO_DIR/bin/x64/factorio" --start-server-load-scenario hands "${SEED_ARGS[@]}" "${COMMON[@]}"
else
  exec "$FACTORIO_DIR/bin/x64/factorio" --start-server-load-latest "${COMMON[@]}"
fi
