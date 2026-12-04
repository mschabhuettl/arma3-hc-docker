#!/bin/bash
# Container tests for start_client.sh and start_updater.sh with stub binaries
# instead of arma3server and steamcmd. Needs Docker; no Steam access.
#
# Usage: tests/run.sh   (builds both images as arma3-hc-docker-*:test)
# Commands for in_volume are single-quoted on purpose: they run in the container.
# shellcheck disable=SC2016
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
STUBS="$PWD/tests/stubs"
CLIENT_IMAGE=arma3-hc-docker-client:test
UPDATER_IMAGE=arma3-hc-docker-updater:test
PREFIX="arma3-hc-test-$$"
failures=0
containers=()
volumes=()

cleanup() {
  for c in "${containers[@]}"; do docker rm -f "$c" > /dev/null 2>&1; done
  for v in "${volumes[@]}"; do docker volume rm -f "$v" > /dev/null 2>&1; done
}
trap cleanup EXIT

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; failures=$((failures + 1)); }
check() {
  local name=$1
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}

# Create a fresh volume and store its name in vol.
new_volume() {
  vol="$PREFIX-vol-${#volumes[@]}"
  docker volume create "$vol" > /dev/null
  volumes+=("$vol")
}

# Wait until the container log contains PATTERN at least COUNT times.
wait_for_log() {
  local c=$1 pattern=$2 count=$3 timeout=$4 i
  for ((i = 0; i < timeout * 2; i++)); do
    if [ "$(docker logs "$c" 2>&1 | grep -c -- "$pattern")" -ge "$count" ]; then
      return 0
    fi
    sleep 0.5
  done
  docker logs "$c" 2>&1 | tail -n 20
  return 1
}

# Split "opts... -- cmd..." into the arrays opts and cmd.
split_args() {
  opts=()
  cmd=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do opts+=("$1"); shift; done
  [ $# -gt 0 ] && shift
  cmd=("$@")
}

# Run a client container with the stub as /arma3/arma3server.
# Usage: start_client MODE [docker run options] [-- command]
# The container name is stored in c.
start_client() {
  local mode=$1
  shift
  split_args "$@"
  c="$PREFIX-client-${#containers[@]}"
  containers+=("$c")
  docker run -d --name "$c" \
    -v "$STUBS/arma3server:/arma3/arma3server:ro" \
    -v "$LOGS_VOLUME:/logs" \
    -e STUB_MODE="$mode" -e HC_RESTART_DELAY=1 \
    "${opts[@]}" "$CLIENT_IMAGE" "${cmd[@]}" > /dev/null
}

# Stop a container and check it exited with code 0 in under 10 seconds.
stop_cleanly() {
  local c=$1 start end code
  start=$(date +%s)
  docker stop -t 10 "$c" > /dev/null
  end=$(date +%s)
  code=$(docker inspect -f '{{.State.ExitCode}}' "$c")
  echo "  docker stop took $((end - start))s, exit code $code"
  [ $((end - start)) -lt 10 ] && [ "$code" -eq 0 ]
}

# Run the updater with the steamcmd stub against VOLUME.
# Usage: run_updater VOLUME [docker run options] [-- command]
run_updater() {
  local volume=$1
  shift
  split_args "$@"
  docker run --rm \
    -v "$STUBS/steamcmd:/usr/games/steamcmd:ro" \
    -v "$volume:/arma3" \
    -e STEAM_USER=testuser -e STEAM_PASS='secret pw' \
    "${opts[@]}" "$UPDATER_IMAGE" "${cmd[@]}"
}

# Run a shell command as root in a throwaway container with VOLUME on /arma3.
in_volume() {
  docker run --rm -v "$1:/arma3" --entrypoint /bin/bash "$UPDATER_IMAGE" -c "$2"
}

echo "Building images..."
docker build -q -t "$CLIENT_IMAGE" -f Dockerfile.client . > /dev/null || exit 1
docker build -q -t "$UPDATER_IMAGE" -f Dockerfile.updater . > /dev/null || exit 1
new_volume
LOGS_VOLUME=$vol

echo "== Client"

start_client exit
check "client restarts after arma3server exits" wait_for_log "$c" "Starting Arma 3 headless client" 3 20
check "exit code is reported" wait_for_log "$c" "exited with code 3" 1 5
check "client stops cleanly between restarts" stop_cleanly "$c"

start_client error
check "client restarts after a kicked line" wait_for_log "$c" "detected issue: Player arma3_hc was kicked" 2 20
check "client restarts again after the error" wait_for_log "$c" "Starting Arma 3 headless client" 3 20
check "client stops cleanly" stop_cleanly "$c"

start_client hang -e HC_IDLE_TIMEOUT=2
check "hung client is restarted after the idle timeout" wait_for_log "$c" "no output for 2 seconds" 1 20
check "hung client that ignores SIGTERM is killed and restarted" wait_for_log "$c" "Starting Arma 3 headless client" 2 20

start_client hang
wait_for_log "$c" "stub arma3server started" 1 10 > /dev/null
check "SIGTERM-ignoring client still stops within the timeout" stop_cleanly "$c"

start_client run --health-interval=1s --health-start-period=1s --health-start-interval=1s \
  -e ARMA_MODS=' 123 ;456;' -e HC_ADDITIONAL_PARAMS='-nosplash -world=empty' -e HC_CPU_COUNT=2 \
  -e ARMA_HOST=10.0.0.5 -e ARMA_PASS='p w'
wait_for_log "$c" "stub arma3server started" 1 10 > /dev/null
args=$(docker logs "$c" 2>&1 | grep "stub arma3server started")
echo "  $args"
check "arguments are built from the environment" \
  grep -q -- "-client -connect=10.0.0.5 -port=2302 -password=p w -cpuCount=2 -nosplash -world=empty -mod=mods/@123;mods/@456 -name=arma3_hc_" <<< "$args"
healthy() {
  local i
  for ((i = 0; i < 20; i++)); do
    [ "$(docker inspect -f '{{.State.Health.Status}}' "$1")" = healthy ] && return 0
    sleep 0.5
  done
  return 1
}
check "healthcheck reports healthy" healthy "$c"
check "arma3server runs as arma3" test "$(docker exec "$c" bash -c 'stat -c %U /proc/$(cat /tmp/arma3server.pid)')" = arma3
check "running client stops cleanly" stop_cleanly "$c"
check "shutdown is logged" wait_for_log "$c" "Headless client arma3_hc_.* stopped." 1 1

start_client run -- /bin/bash -c "source /arma3/arma3_hc_config.env && /scripts/start_client.sh"
check "legacy compose command arguments are ignored" wait_for_log "$c" "stub arma3server started" 1 10
check "legacy client stops cleanly" stop_cleanly "$c"

start_client flood
check "flooding client starts" wait_for_log "$c" "stub arma3server started" 1 10
sizes=$(docker run --rm -v "$LOGS_VOLUME:/logs" --entrypoint /bin/bash "$CLIENT_IMAGE" -c '
  shopt -s nullglob
  for ((i = 0; i < 60; i++)); do
    files=(/logs/*.log.1)
    [ ${#files[@]} -gt 0 ] && break
    sleep 1
  done
  for f in "${files[@]}"; do stat -c "%s %n" "${f%.1}" "$f"; done')
echo "$sizes"
check "log file is rotated at 10 MiB" awk '$2 ~ /\.log$/ && $1 < 10485760 {ok=1} END {exit !ok}' <<< "$sizes"
stop_cleanly "$c" > /dev/null

name="$PREFIX-client-nobin"
containers+=("$name")
docker run --name "$name" -v "$LOGS_VOLUME:/logs" "$CLIENT_IMAGE" > /dev/null 2>&1
check "client exits with an error when arma3server is missing" \
  test "$(docker inspect -f '{{.State.ExitCode}}' "$name")" -eq 1

echo "== Updater"

new_volume
run_updater "$vol" > /dev/null 2>&1
check "empty ARMA_MODS writes no workshop line" \
  in_volume "$vol" '! grep -q workshop /arma3/stub_runscript'
check "password is not on the steamcmd command line" in_volume "$vol" '! grep -q secret /arma3/stub_argv'
check "login line in the runscript" \
  in_volume "$vol" 'grep -qx "login \"testuser\" \"secret pw\"" /arma3/stub_runscript'
check "files are owned by arma3" in_volume "$vol" 'test "$(stat -c %U /arma3/arma3server)" = arma3'

new_volume
output=$(run_updater "$vol" -e ARMA_MODS='111; 222;;' 2>&1)
check "updater succeeds with several mods" grep -q "Lowercase mods updated successfully" <<< "$output"
check "one workshop line per mod" \
  in_volume "$vol" 'test "$(grep -c "^workshop_download_item 107410 [0-9]* validate$" /arma3/stub_runscript)" -eq 2'
check "lowercase tree links mixed-case files" in_volume "$vol" '
  test "$(readlink /arma3/mods/@111/addons/foo_bar.pbo)" = /arma3/steamapps/workshop/content/107410/111/Addons/Foo_Bar.PBO &&
  test -L /arma3/mods/@222/keys/mykey.bikey && test -L /arma3/mods/@222/meta.cpp &&
  ! test -e /arma3/mods/@111/Addons'
tree='find /arma3/mods -printf "%p %l %i\n" | sort'
before=$(in_volume "$vol" "$tree")
run_updater "$vol" -e ARMA_MODS='111;222' > /dev/null 2>&1
after=$(in_volume "$vol" "$tree")
check "rerun is idempotent (same paths, targets and inodes)" test "$before" = "$after"

in_volume "$vol" 'rm /arma3/steamapps/workshop/content/107410/111/Meta.CPP
  echo new > /arma3/steamapps/workshop/content/107410/111/Addons/New.PBO
  rm -r /arma3/steamapps/workshop/content/107410/222
  mkdir -p /arma3/mods/@local && echo mine > /arma3/mods/@local/Own.pbo'
run_updater "$vol" -e ARMA_MODS='111' > /dev/null 2>&1
check "rerun adds new files, drops stale links and removed mods, keeps local files" in_volume "$vol" '
  test -L /arma3/mods/@111/addons/new.pbo && ! test -L /arma3/mods/@111/meta.cpp &&
  ! test -e /arma3/mods/@222 && test -f /arma3/mods/@local/Own.pbo'

in_volume "$vol" 'cd /arma3/steamapps/workshop/content/107410/111
  rm -r Keys && echo key > Keys
  mv Addons/New.PBO /tmp/x && mkdir Addons/New.PBO && mv /tmp/x Addons/New.PBO/Inner.TXT'
run_updater "$vol" -e ARMA_MODS='111' > /dev/null 2>&1
check "rerun handles files that became directories and the other way round" in_volume "$vol" '
  test -L /arma3/mods/@111/keys &&
  test "$(readlink /arma3/mods/@111/keys)" = /arma3/steamapps/workshop/content/107410/111/Keys &&
  test -d /arma3/mods/@111/addons/new.pbo && ! test -L /arma3/mods/@111/addons/new.pbo &&
  test -L /arma3/mods/@111/addons/new.pbo/inner.txt &&
  test -f /arma3/steamapps/workshop/content/107410/111/Addons/New.PBO/Inner.TXT &&
  test "$(find /arma3/steamapps/workshop/content/107410/111 -type l | wc -l)" -eq 0'

new_volume
run_updater "$vol" -e STUB_EXIT=5 > /dev/null 2>&1
code=$?
check "steamcmd failure makes the updater fail (exit $code)" test "$code" -eq 1
output=$(run_updater "$vol" -e STUB_EXIT=5 -e STEAM_PASS= 2>&1)
check "failure without password hints at the login command" grep -q "docker compose run --rm updater login" <<< "$output"

new_volume
run_updater "$vol" -- login > /dev/null 2>&1
check "login mode runs steamcmd +login USER +quit" \
  in_volume "$vol" 'test "$(cat /arma3/stub_argv | tr "\n" " ")" = "+login testuser +quit "'

new_volume
in_volume "$vol" 'mkdir -p /arma3/steamapps && touch /arma3/steamapps/old && chown -R root:root /arma3'
run_updater "$vol" -- /bin/bash -c "source /arma3/arma3_hc_config.env && /arma3/start_updater.sh" > /dev/null 2>&1
check "legacy root-owned volume is migrated to arma3" \
  in_volume "$vol" 'test "$(stat -c %U /arma3/steamapps/old)" = arma3 && test -x /arma3/arma3server'

echo
if [ "$failures" -eq 0 ]; then
  echo "All tests passed."
else
  echo "$failures test(s) failed."
  exit 1
fi
