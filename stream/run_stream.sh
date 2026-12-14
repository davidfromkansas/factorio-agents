#!/usr/bin/env bash
# Runs the whole stream on one machine: Xvfb display, overlay page in Chrome,
# Factorio spectator client on top of it, ffmpeg pushing the screen to Twitch
# (and recording locally). Each part is restarted if it dies.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
FACTORIO_DIR="${FACTORIO_DIR:-/home/ubuntu/factorio}"
GAME_ADDR="${GAME_ADDR:-127.0.0.1:34197}"
OVERLAY_URL="${OVERLAY_URL:-http://127.0.0.1:8080/}"
STATE_URL="${STATE_URL:-http://127.0.0.1:8080/api/state}"
OUT_W="${OUT_W:-1280}"; OUT_H=$((OUT_W * 9 / 16))
GAME_W=$((OUT_W * 3 / 4)); GAME_H=$((OUT_H * 3 / 4))
FPS="${FPS:-30}"
BITRATE="${BITRATE:-3500k}"
DISPLAY_NUM="${DISPLAY_NUM:-99}"
WORK="${WORK:-$HOME/stream-work}"
RECORD_DIR="${RECORD_DIR:-$WORK/recordings}"
RTMP_URL_SET="${RTMP_URL:-}"
RTMP_URL="${RTMP_URL:-rtmps://live.twitch.tv:443/app/${TWITCH_STREAM_KEY:-}${TWITCH_TEST:+?bandwidthtest=true}}"
export DISPLAY=":$DISPLAY_NUM"
mkdir -p "$WORK/client" "$RECORD_DIR" "$WORK/logs"
L="$WORK/logs"

log() { echo "$(date '+%H:%M:%S') $*" | tee -a "$L/run.log"; }

cat > "$WORK/client-config.ini" <<CFG
[path]
read-data=$FACTORIO_DIR/data
write-data=$WORK/client
[graphics]
graphics-quality=low
full-screen=false
CFG
mkdir -p "$WORK/client/mods"
cat > "$WORK/client/mods/mod-list.json" <<'MODS'
{"mods":[{"name":"base","enabled":true},{"name":"elevated-rails","enabled":false},{"name":"quality","enabled":false},{"name":"recycler","enabled":false},{"name":"space-age","enabled":false}]}
MODS
echo '{"service-username":"'"${SPECTATOR_NAME:-spectator}"'"}' > "$WORK/client/player-data.json"

keep_xvfb() {
  while true; do
    Xvfb ":$DISPLAY_NUM" -screen 0 "${OUT_W}x${OUT_H}x24" -nolisten tcp >> "$L/xvfb.log" 2>&1
    log "Xvfb exited, restarting"; sleep 2
  done
}

keep_chrome() {
  while true; do
    google-chrome --no-first-run --no-default-browser-check --disable-infobars --kiosk \
      --app="$OVERLAY_URL" --window-position=0,0 --window-size="$OUT_W,$OUT_H" \
      --user-data-dir="$WORK/chrome" --disable-gpu --disable-features=Translate \
      --autoplay-policy=no-user-gesture-required >> "$L/chrome.log" 2>&1
    log "Chrome exited, restarting"; sleep 3
  done
}

place_game_window() {  # $1: seconds to wait for the window (default 60)
  local w
  for _ in $(seq 1 "${1:-60}"); do
    w=$(xdotool search --name '^Factorio [0-9]' 2>/dev/null | head -1)
    [ -n "$w" ] && break; sleep 1
  done
  [ -z "$w" ] && return
  xdotool windowsize "$w" "$GAME_W" "$GAME_H" windowmove "$w" 0 0 windowraise "$w" 2>/dev/null
  xdotool mousemove "$((OUT_W - 1))" "$((OUT_H - 1))" 2>/dev/null
}

spectator_connected() {
  curl -s -m 5 "$STATE_URL" | python3 -c 'import json,sys; sys.exit(0 if json.load(sys.stdin).get("state",{}).get("spectator") else 1)' 2>/dev/null
}

keep_tunnel() {  # the game's UDP port, carried over the harness's wss tunnel to $GAME_ADDR
  while true; do
    log "starting wstunnel -> $WSTUNNEL_URL"
    wstunnel client -L "udp://$GAME_ADDR:127.0.0.1:34197?timeout_sec=0" "$WSTUNNEL_URL" >> "$L/tunnel.log" 2>&1
    log "wstunnel exited, restarting"; sleep 3
  done
}

client_state() {  # last multiplayer state in the client's own log, e.g. InGame
  grep -o 'changing state from([A-Za-z]*) to([A-Za-z]*)' "$WORK/client/factorio-current.log" 2>/dev/null | tail -1 | sed 's/.*to(\(.*\))/\1/'
}

keep_client() {
  local bridge_py="${UDP_WS:-$HERE/../harness/tunnel/udp_ws.py}"
  [ -f "$bridge_py" ] || bridge_py="$WORK/udp_ws.py"
  while true; do
    local bpid=""
    if [ -n "${GAME_BRIDGE_URL:-}" ]; then  # fresh tunnel per client launch, or the server sees the old player's address
      python3 "$bridge_py" client --url "$GAME_BRIDGE_URL" --listen "$GAME_ADDR" >> "$L/bridge.log" 2>&1 &
      bpid=$!; sleep 2
    fi
    log "starting Factorio spectator -> $GAME_ADDR"
    "$FACTORIO_DIR/bin/x64/factorio" -c "$WORK/client-config.ini" --mp-connect "$GAME_ADDR" \
      --window-size "${GAME_W}x${GAME_H}" --disable-audio >> "$L/client.log" 2>&1 &
    local pid=$! missing=0
    sleep 5; place_game_window
    while kill -0 "$pid" 2>/dev/null; do
      sleep 5
      place_game_window 1 >/dev/null 2>&1  # don't block the watchdog once the client is gone
      case "$(client_state)" in
        InGame) missing=0 ;;
        *ServerLeft|Disconnected) log "server left, rejoining"; missing=45 ;;  # map restart: don't sit on the menu
        *) missing=$((missing + 5)) ;;
      esac
      if [ "$missing" -ge 45 ]; then log "spectator not in game, restarting client"; kill "$pid"; sleep 3; kill -9 "$pid" 2>/dev/null; fi
    done
    [ -n "$bpid" ] && kill "$bpid" 2>/dev/null
    log "Factorio client exited, restarting"; sleep 3
  done
}

encode() {  # encode <output args...>
  ffmpeg -hide_banner -loglevel warning -nostdin \
    -thread_queue_size 512 -f x11grab -draw_mouse 0 -framerate "$FPS" -video_size "${OUT_W}x${OUT_H}" -i ":$DISPLAY_NUM" \
    -f lavfi -i anullsrc=r=44100:cl=stereo \
    -map 0:v -map 1:a -c:v libx264 -preset veryfast -tune zerolatency -pix_fmt yuv420p \
    -b:v "$BITRATE" -maxrate "$BITRATE" -bufsize "$BITRATE" -g $((FPS * 2)) -keyint_min $((FPS * 2)) \
    -c:a aac -b:a 96k -ar 44100 "$@"
}

keep_push() {
  [ -z "${TWITCH_STREAM_KEY:-}" ] && [ -z "${RTMP_URL_SET:-}" ] && { log "no TWITCH_STREAM_KEY, not pushing"; return; }
  while true; do
    log "pushing to Twitch (${OUT_W}x${OUT_H}@${FPS}, ${BITRATE})"
    encode -f flv "$RTMP_URL" >> "$L/push.log" 2>&1
    log "push ffmpeg exited ($?), reconnecting"; sleep 3
  done
}

keep_record() {
  [ -n "${NO_RECORD:-}" ] && return
  while true; do
    encode -f segment -segment_time 900 -segment_format matroska -reset_timestamps 1 \
      "$RECORD_DIR/rec_$(date +%m%d_%H%M%S)_%03d.mkv" >> "$L/record.log" 2>&1
    log "record ffmpeg exited ($?), restarting"; sleep 3
  done
}

trap 'kill 0' EXIT INT TERM
keep_xvfb & sleep 2
keep_chrome & sleep 4
[ -n "${WSTUNNEL_URL:-}" ] && [ -z "${GAME_BRIDGE_URL:-}" ] && { keep_tunnel & sleep 3; }
keep_client & sleep 15
keep_push &
keep_record &
wait
