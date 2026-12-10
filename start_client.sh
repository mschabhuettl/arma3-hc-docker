#!/bin/bash
# Run an Arma 3 headless client and restart it whenever it exits, reports a
# connection problem or (optionally) stops producing output. Stops cleanly on
# SIGTERM/SIGINT, so `docker stop` finishes well within its timeout.
set -uo pipefail

export LANG=en_US.UTF-8
export LC_ALL=en_US.UTF-8

ARMA3_BIN=/arma3/arma3server
LOG_DIR=/logs
PID_FILE=/tmp/arma3server.pid
LOG_MAX_BYTES=$((10 * 1024 * 1024))
STOP_TIMEOUT=5

HC_NAME_PREFIX=${HC_NAME_PREFIX:-arma3_hc_}
HC_RESTART_DELAY=${HC_RESTART_DELAY:-10}
HC_IDLE_TIMEOUT=${HC_IDLE_TIMEOUT:-0}
ARMA_HOST=${ARMA_HOST:-127.0.0.1}
ARMA_PORT=${ARMA_PORT:-2302}
ARMA_PASS=${ARMA_PASS:-}

if [ $# -gt 0 ]; then
  echo "Note: ignoring command arguments; configuration is read from environment variables only."
fi
if ! [[ "$HC_RESTART_DELAY" =~ ^[0-9]+([.][0-9]+)?[smhd]?$ ]]; then
  echo "Warning: HC_RESTART_DELAY='$HC_RESTART_DELAY' is not a number of seconds, using 10."
  HC_RESTART_DELAY=10
fi
if ! [[ "$HC_IDLE_TIMEOUT" =~ ^[0-9]+$ ]]; then
  echo "Warning: HC_IDLE_TIMEOUT='$HC_IDLE_TIMEOUT' is not a number of seconds, using 0 (off)."
  HC_IDLE_TIMEOUT=0
fi

mkdir -p "$LOG_DIR" "$HOME/.local/share/Arma 3/MPMissionsCache"

# Generate a unique name; the logs volume may be shared by several clients
while :; do
  RANDOM_ID=$(uuidgen | cut -c1-8)
  HC_NAME="${HC_NAME_PREFIX}${RANDOM_ID}"
  if [ ! -e "$LOG_DIR/${HC_NAME}.log" ]; then
    break
  fi
  echo "Random ID $RANDOM_ID already exists, generating a new one..."
done
echo "Generated Random ID: $RANDOM_ID"
LOG_FILE="$LOG_DIR/${HC_NAME}.log"

args=(-client "-connect=$ARMA_HOST" "-port=$ARMA_PORT" "-password=$ARMA_PASS")
if [ -n "${HC_CPU_COUNT:-}" ]; then
  args+=("-cpuCount=$HC_CPU_COUNT")
fi
if [ -n "${HC_EX_THREADS:-}" ]; then
  args+=("-exThreads=$HC_EX_THREADS")
fi
read -ra extra_params <<< "${HC_ADDITIONAL_PARAMS:-}"
args+=("${extra_params[@]}")
mod_param=""
IFS=';' read -ra mods <<< "${ARMA_MODS:-}"
for mod in "${mods[@]}"; do
  mod="${mod//[[:space:]]/}"
  if [ -n "$mod" ]; then
    mod_param+="mods/@${mod};"
    if [ ! -d "/arma3/mods/@${mod}" ]; then
      echo "Warning: mod directory /arma3/mods/@${mod} not found. Run the updater and check ARMA_MODS."
    fi
  fi
done
if [ -n "$mod_param" ]; then
  args+=("-mod=${mod_param%;}")
fi
args+=("-name=$HC_NAME")

read_opts=()
if [ "$HC_IDLE_TIMEOUT" -gt 0 ]; then
  read_opts=(-t "$HC_IDLE_TIMEOUT")
fi

work_dir=$(mktemp -d)
FIFO="$work_dir/output"
mkfifo "$FIFO"
exec 4>>"$LOG_FILE"
lines_since_check=0
child=""

rotate_log_if_needed() {
  local size
  size=$(stat -c %s "$LOG_FILE" 2>/dev/null || echo 0)
  if [ "$size" -ge "$LOG_MAX_BYTES" ]; then
    exec 4>&-
    mv -f "$LOG_FILE" "$LOG_FILE.1"
    exec 4>>"$LOG_FILE"
  fi
}

log_line() {
  printf '%s\n' "$1"
  printf '%s\n' "$1" >&4
  if [ $((++lines_since_check)) -ge 1000 ]; then
    lines_since_check=0
    rotate_log_if_needed
  fi
}

# Stop the client: SIGTERM, then SIGKILL after STOP_TIMEOUT seconds.
# Reaps the process and returns its exit status.
stop_client() {
  local pid=$1 killer status
  kill -TERM "$pid" 2>/dev/null
  (sleep "$STOP_TIMEOUT" && kill -KILL "$pid" 2>/dev/null) &
  killer=$!
  wait "$pid"
  status=$?
  kill "$killer" 2>/dev/null
  wait "$killer" 2>/dev/null
  return "$status"
}

shutdown() {
  echo "Received stop signal, stopping headless client $HC_NAME..."
  if [ -n "$child" ]; then
    stop_client "$child"
    # Keep what the client printed while it shut down
    drain_until=$((SECONDS + 1))
    while [ "$SECONDS" -le "$drain_until" ] && IFS= read -r -t 0.2 -u 3 line 2> /dev/null; do
      log_line "$line"
    done
  fi
  rm -f "$PID_FILE"
  rm -rf "$work_dir"
  echo "Headless client $HC_NAME stopped."
  exit 0
}
trap shutdown TERM INT

while true; do
  if [ ! -x "$ARMA3_BIN" ]; then
    >&2 echo "Error: $ARMA3_BIN not found or not executable. Run the updater first."
    exit 1
  fi

  rotate_log_if_needed
  echo "Starting Arma 3 headless client with name: $HC_NAME, ID: $RANDOM_ID..."
  "$ARMA3_BIN" "${args[@]}" > "$FIFO" 2>&1 &
  child=$!
  echo "$child" > "$PID_FILE"
  echo "Headless client started with name: $HC_NAME, PID: $child, and ID: $RANDOM_ID"

  exec 3< "$FIFO"
  reason=""
  while true; do
    if IFS= read -r -u 3 "${read_opts[@]}" line; then
      log_line "$line"
      if [[ "$line" == *"kicked"* ]] ||
         [[ "$line" == *"authentication failed"* ]] ||
         [[ "$line" == *"Invalid ticket"* ]] ||
         [[ "$line" == *"not responding"* ]]; then
        reason="detected issue: $line"
        break
      fi
    else
      if [ $? -gt 128 ]; then
        reason="no output for ${HC_IDLE_TIMEOUT} seconds"
      elif [ -n "$line" ]; then
        log_line "$line"
      fi
      break
    fi
  done
  exec 3<&-

  stop_client "$child"
  status=$?
  child=""
  rm -f "$PID_FILE"
  echo "Client $HC_NAME (ID: $RANDOM_ID) stopped (${reason:-exited with code $status}). Restarting in ${HC_RESTART_DELAY} seconds..."
  sleep "$HC_RESTART_DELAY" &
  wait $!
done
