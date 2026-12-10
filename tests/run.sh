#!/bin/bash
# Container tests for both images with stand-ins for arma3server and steamcmd
# (tests/stubs). Needs Docker with the Compose plugin; no Steam access.
#
# Usage: tests/run.sh
#   Builds both images as arma3-hc-docker-*:test and tests them. To test
#   images that exist already, set CLIENT_IMAGE and UPDATER_IMAGE.
#
# Commands for in_volume are single-quoted on purpose: they run in the container.
# shellcheck disable=SC2016
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
STUBS="$PWD/tests/stubs"
PREFIX="arma3-hc-test-$$"
failures=0
containers=()
volumes=()

compose() {
  docker compose -p "$PREFIX" -f docker-compose.yml -f tests/docker-compose.stubs.yml "$@"
}

cleanup() {
  compose down -v --remove-orphans > /dev/null 2>&1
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

# Wait until the container log contains PATTERN at least COUNT times. The
# timeouts are generous: they only matter when a test fails.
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

# Number of lines in the container log that contain PATTERN.
log_count() {
  docker logs "$1" 2>&1 | grep -c -- "$2"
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

# Stop a container with Docker's default timeout of 10 seconds and check that
# it ended by itself with exit code 0 well before that.
stop_cleanly() {
  local c=$1 start end code
  start=$(date +%s)
  docker stop "$c" > /dev/null
  end=$(date +%s)
  code=$(docker inspect -f '{{.State.ExitCode}}' "$c")
  echo "  docker stop took $((end - start))s, exit code $code"
  [ $((end - start)) -lt 9 ] && [ "$code" -eq 0 ]
}

healthy() {
  local i
  for ((i = 0; i < 120; i++)); do
    [ "$(docker inspect -f '{{.State.Health.Status}}' "$1")" = healthy ] && return 0
    sleep 0.5
  done
  return 1
}

# Seconds between the first "Restarting in" line and the start that follows it.
restart_gap() {
  local stopped started
  read -r stopped started < <(docker logs -t "$1" 2>&1 | awk '
    /Restarting in/ && !a { a = $1; next }
    a && /Starting Arma 3 headless client/ && !b { b = $1 }
    END { print a, b }')
  echo $(($(date -d "$started" +%s) - $(date -d "$stopped" +%s)))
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

# Like run_updater, but keeps the output in output and the exit code in code.
updater() {
  output=$(run_updater "$@" 2>&1 < /dev/null)
  code=$?
}

# Run a shell command as root in a throwaway container with VOLUME on /arma3.
in_volume() {
  docker run --rm -v "$1:/arma3" --entrypoint /bin/bash "$UPDATER_IMAGE" -c "$2"
}

if [ -z "${CLIENT_IMAGE:-}" ] || [ -z "${UPDATER_IMAGE:-}" ]; then
  echo "Building images..."
  CLIENT_IMAGE=arma3-hc-docker-client:test
  UPDATER_IMAGE=arma3-hc-docker-updater:test
  docker build -q -t "$CLIENT_IMAGE" -f Dockerfile.client . > /dev/null || exit 1
  docker build -q -t "$UPDATER_IMAGE" -f Dockerfile.updater . > /dev/null || exit 1
fi
export CLIENT_IMAGE UPDATER_IMAGE PREFIX
echo "Testing $CLIENT_IMAGE and $UPDATER_IMAGE"
new_volume
LOGS_VOLUME=$vol

echo "== Client: restarts"

start_client exit
check "client restarts after arma3server exits" wait_for_log "$c" "Starting Arma 3 headless client" 3 60
check "exit code is reported" wait_for_log "$c" "exited with code 3" 1 30
check "client stops cleanly between restarts" stop_cleanly "$c"

start_client exit -e STUB_EXIT_CODE=0
check "client restarts after arma3server exits with code 0" wait_for_log "$c" "exited with code 0" 2 60
docker rm -f "$c" > /dev/null

start_client crash
check "client restarts after arma3server crashes (SIGSEGV)" wait_for_log "$c" "exited with code 139" 2 60
docker rm -f "$c" > /dev/null

start_client error
check "client restarts after a kicked line" wait_for_log "$c" "detected issue: Player arma3_hc was kicked" 2 60
check "client restarts again after the error" wait_for_log "$c" "Starting Arma 3 headless client" 3 60
check "client stops cleanly" stop_cleanly "$c"

for line in "Steam authentication failed" "Invalid ticket" "Server is not responding"; do
  start_client error -e STUB_ERROR_LINE="$line"
  check "client restarts after '$line'" wait_for_log "$c" "detected issue: $line" 2 60
  docker rm -f "$c" > /dev/null
done

start_client hang -e HC_IDLE_TIMEOUT=2
check "hung client is restarted after HC_IDLE_TIMEOUT" wait_for_log "$c" "no output for 2 seconds" 1 60
check "hung client that ignores SIGTERM is killed and restarted" wait_for_log "$c" "Starting Arma 3 headless client" 2 60
docker rm -f "$c" > /dev/null

start_client exit -e HC_RESTART_DELAY=3
wait_for_log "$c" "Starting Arma 3 headless client" 2 60 > /dev/null
gap=$(restart_gap "$c")
check "HC_RESTART_DELAY=3 delays the restart by 3 seconds (measured: ${gap}s)" test "$gap" -ge 3 -a "$gap" -lt 10
docker rm -f "$c" > /dev/null

start_client exit -e HC_RESTART_DELAY='10   # seconds' -e HC_IDLE_TIMEOUT=never
check "invalid HC_RESTART_DELAY falls back to 10 seconds" wait_for_log "$c" "Restarting in 10 seconds" 1 60
check "invalid values are reported" test "$(log_count "$c" "^Warning: HC_.* is not a number of seconds")" -eq 2
sleep 3
check "invalid HC_RESTART_DELAY does not cause a restart loop" test "$(log_count "$c" "Starting Arma 3 headless client")" -eq 1
check "client stops cleanly during the restart delay" stop_cleanly "$c"

echo "== Client: start, stop, variables"

start_client slow --health-interval=1s --health-start-period=1s --health-start-interval=1s
check "slow client is reported healthy while it starts" healthy "$c"
check "slow client starts" wait_for_log "$c" "stub arma3server started" 1 60
check "slow client is not restarted" test "$(log_count "$c" "Starting Arma 3 headless client")" -eq 1
check "slow client stops cleanly" stop_cleanly "$c"

start_client hang
wait_for_log "$c" "stub arma3server started" 1 60 > /dev/null
check "SIGTERM-ignoring client still stops within the timeout" stop_cleanly "$c"

start_client run
wait_for_log "$c" "stub arma3server started" 1 60 > /dev/null
args=$(docker logs "$c" 2>&1 | grep "stub arma3server started")
echo "  $args"
check "defaults: 127.0.0.1, 2302, no password, name arma3_hc_<8 characters>" \
  grep -qE -- "started: -client -connect=127\.0\.0\.1 -port=2302 -password= -name=arma3_hc_[0-9a-f]{8}$" <<< "$args"
# Only the HC_ warnings count: the entrypoint rightly warns about the read-only
# stub when the checkout belongs to another user than uid 1000, as in CI
check "HC_RESTART_DELAY and HC_IDLE_TIMEOUT need no warning by default" test "$(log_count "$c" "^Warning: HC_")" -eq 0
docker rm -f "$c" > /dev/null

start_client run --health-interval=1s --health-start-period=1s --health-start-interval=1s \
  -e ARMA_MODS=' 123 ;456;' -e HC_ADDITIONAL_PARAMS='-nosplash -world=empty' -e HC_CPU_COUNT=2 -e HC_EX_THREADS=7 \
  -e ARMA_HOST=10.0.0.5 -e ARMA_PORT=2402 -e ARMA_PASS='p w' -e HC_NAME_PREFIX=myhc_
wait_for_log "$c" "stub arma3server started" 1 60 > /dev/null
args=$(docker logs "$c" 2>&1 | grep "stub arma3server started")
echo "  $args"
check "arguments are built from every client variable" \
  grep -qE -- "started: -client -connect=10\.0\.0\.5 -port=2402 -password=p w -cpuCount=2 -exThreads=7 -nosplash -world=empty -mod=mods/@123;mods/@456 -name=myhc_[0-9a-f]{8}$" <<< "$args"
check "missing mod directories are reported" test "$(log_count "$c" "Warning: mod directory /arma3/mods/@")" -eq 2
check "healthcheck reports healthy" healthy "$c"
check "arma3server runs as arma3" test "$(docker exec "$c" bash -c 'stat -c %U /proc/$(cat /tmp/arma3server.pid)')" = arma3
name=$(sed -n 's/.*-name=\(myhc_[0-9a-f]*\)$/\1/p' <<< "$args")
check "output is written to /logs/<name>.log" \
  docker exec "$c" grep -q "stub arma3server started" "/logs/$name.log"
check "running client stops cleanly" stop_cleanly "$c"
check "arma3server received SIGTERM, not SIGKILL" wait_for_log "$c" "stub arma3server received SIGTERM" 1 10
check "shutdown is logged" wait_for_log "$c" "Headless client myhc_.* stopped." 1 10

start_client run -- /bin/bash -c "source /arma3/arma3_hc_config.env && /scripts/start_client.sh"
check "legacy compose command arguments are ignored" wait_for_log "$c" "stub arma3server started" 1 60
check "legacy client stops cleanly" stop_cleanly "$c"

start_client flood
check "flooding client starts" wait_for_log "$c" "stub arma3server started" 1 60
sizes=$(docker run --rm -v "$LOGS_VOLUME:/logs" --entrypoint /bin/bash "$CLIENT_IMAGE" -c '
  shopt -s nullglob
  for ((i = 0; i < 180; i++)); do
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

echo "== Updater: install and update"

new_volume
updater "$vol"
check "first run installs the server (exit $code)" test "$code" -eq 0
check "first install is reported" grep -q "Success! App '233780' fully installed." <<< "$output"
check "empty ARMA_MODS writes no workshop line" \
  in_volume "$vol" '! grep -q workshop /arma3/stub_runscript'
check "password is not on the steamcmd command line" in_volume "$vol" '! grep -q secret /arma3/stub_argv'
check "login line in the runscript" \
  in_volume "$vol" 'grep -qx "login \"testuser\" \"secret pw\"" /arma3/stub_runscript'
check "files are owned by arma3" in_volume "$vol" 'test "$(stat -c %U /arma3/arma3server)" = arma3'
updater "$vol" -e STUB_DELAY=3
check "second run updates the existing installation, also when SteamCMD starts slowly" \
  grep -q "Success! App '233780' already up to date." <<< "$output"

new_volume
updater "$vol" -e ARMA_MODS='111; 222;;'
check "updater succeeds with several mods" grep -q "Lowercase mods updated successfully" <<< "$output"
check "one workshop line per mod" \
  in_volume "$vol" 'test "$(grep -c "^workshop_download_item 107410 [0-9]* validate$" /arma3/stub_runscript)" -eq 2'
check "lowercase tree links mixed-case files" in_volume "$vol" '
  test "$(readlink /arma3/mods/@111/addons/foo_bar.pbo)" = /arma3/steamapps/workshop/content/107410/111/Addons/Foo_Bar.PBO &&
  test -L /arma3/mods/@222/keys/mykey.bikey && test -L /arma3/mods/@222/meta.cpp &&
  ! test -e /arma3/mods/@111/Addons'
tree='find /arma3/mods -printf "%p %l %i\n" | sort'
before=$(in_volume "$vol" "$tree")
updater "$vol" -e ARMA_MODS='111;222'
after=$(in_volume "$vol" "$tree")
check "rerun is idempotent (same paths, targets and inodes)" test "$before" = "$after"

in_volume "$vol" 'rm /arma3/steamapps/workshop/content/107410/111/Meta.CPP
  echo new > /arma3/steamapps/workshop/content/107410/111/Addons/New.PBO
  rm -r /arma3/steamapps/workshop/content/107410/222
  mkdir -p /arma3/mods/@local && echo mine > /arma3/mods/@local/Own.pbo'
updater "$vol" -e ARMA_MODS='111;local'
check "rerun adds new files, drops stale links and removed mods, keeps local files" in_volume "$vol" '
  test -L /arma3/mods/@111/addons/new.pbo && ! test -L /arma3/mods/@111/meta.cpp &&
  ! test -e /arma3/mods/@222 && test -f /arma3/mods/@local/Own.pbo'
check "an ARMA_MODS entry that is not a workshop ID is reported and not downloaded (exit $code)" \
  test "$code" -eq 0 -a "$(grep -c "Warning: ARMA_MODS entry 'local' is not a numeric workshop ID" <<< "$output")" -eq 1
check "only the workshop ID is in the runscript" \
  in_volume "$vol" 'test "$(grep -c "^workshop_download_item" /arma3/stub_runscript)" -eq 1'

in_volume "$vol" 'cd /arma3/steamapps/workshop/content/107410/111
  rm -r Keys && echo key > Keys
  mv Addons/New.PBO /tmp/x && mkdir Addons/New.PBO && mv /tmp/x Addons/New.PBO/Inner.TXT'
updater "$vol" -e ARMA_MODS='111'
check "rerun handles files that became directories and the other way round" in_volume "$vol" '
  test -L /arma3/mods/@111/keys &&
  test "$(readlink /arma3/mods/@111/keys)" = /arma3/steamapps/workshop/content/107410/111/Keys &&
  test -d /arma3/mods/@111/addons/new.pbo && ! test -L /arma3/mods/@111/addons/new.pbo &&
  test -L /arma3/mods/@111/addons/new.pbo/inner.txt &&
  test -f /arma3/steamapps/workshop/content/107410/111/Addons/New.PBO/Inner.TXT &&
  test "$(find /arma3/steamapps/workshop/content/107410/111 -type l | wc -l)" -eq 0'

new_volume
updater "$vol" -e ARMA_MODS='111;222;333' -e STUB_FAIL_MODS='222'
check "a failed mod download makes the updater fail (exit $code)" test "$code" -eq 1
check "the failed mod is named" grep -q "could not download 1 mod(s): 222\." <<< "$output"
check "the other mods are still mirrored" in_volume "$vol" \
  'test -L /arma3/mods/@111/meta.cpp && test -L /arma3/mods/@333/meta.cpp && ! test -e /arma3/mods/@222'

echo "== Updater: Steam login"

new_volume
updater "$vol" -e STUB_EXIT=5
check "steamcmd failure makes the updater fail (exit $code)" test "$code" -eq 1
check "the SteamCMD exit code is reported" grep -q "SteamCMD exit code 5" <<< "$output"

updater "$vol" -e STEAM_USER=
check "missing STEAM_USER is an error (exit $code)" test "$code" -eq 1 -a "$output" = "Error: STEAM_USER is not set."
updater "$vol" -e STEAM_PASS='pass"word'
check "a password with a double quote is refused (exit $code)" \
  test "$code" -eq 1 -a "$output" = "Error: STEAM_USER and STEAM_PASS must not contain double quotes."

updater "$vol" -e STUB_PASSWORD=right
check "wrong password makes the updater fail (exit $code)" test "$code" -eq 1
check "wrong password is explained" grep -q "Steam rejected the password" <<< "$output"
check "the password is not printed" bash -c '! grep -q "secret pw" <<< "$1"' _ "$output"

updater "$vol" -e STUB_OWNED=0
check "an account without Arma 3 is explained (exit $code)" \
  test "$code" -eq 1 -a "$(grep -c "does not own Arma 3" <<< "$output")" -eq 1

# A Steam Guard prompt must not block the updater, even when its input stays open
open_input=$(mktemp -u)
mkfifo "$open_input"
sleep 120 > "$open_input" &
holder=$!
start=$(date +%s)
output=$(run_updater "$vol" -i -e STUB_GUARD=1 2>&1 < "$open_input")
code=$?
kill "$holder"
rm -f "$open_input"
check "Steam Guard prompt without cached login fails at once (exit $code, $(($(date +%s) - start))s)" \
  test "$code" -eq 1 -a $(($(date +%s) - start)) -lt 60
check "Steam Guard failure points to the login command" \
  grep -q "protected by Steam Guard.*docker compose run --rm updater login" <<< "$output"

updater "$vol" -e STEAM_PASS=
check "empty STEAM_PASS without cached login fails (exit $code)" test "$code" -eq 1
check "missing cached login is reported like SteamCMD does" grep -q "No cached credentials" <<< "$output"
check "failure without password points to the login command" grep -q "docker compose run --rm updater login" <<< "$output"

new_volume
home=$vol
output=$(printf 'wrong\n' | run_updater "$vol" -i -v "$home:/home/arma3" -e STUB_PASSWORD=right -e STUB_GUARD=1 -- login 2>&1)
check "interactive login with a wrong password fails (exit $?)" grep -q "Invalid Password" <<< "$output"
output=$(printf 'right\nABCDE\n' | run_updater "$vol" -i -v "$home:/home/arma3" -e STUB_PASSWORD=right -e STUB_GUARD=1 -- login 2>&1)
code=$?
check "interactive login with password and Steam Guard code succeeds (exit $code)" test "$code" -eq 0
check "login mode runs steamcmd +login USER +quit" \
  in_volume "$vol" 'test "$(cat /arma3/stub_argv | tr "\n" " ")" = "+login testuser +quit "'
updater "$vol" -v "$home:/home/arma3" -e STEAM_PASS= -e STUB_PASSWORD=right -e STUB_GUARD=1
check "update with the cached login needs no password and no code (exit $code)" \
  test "$code" -eq 0 -a "$(grep -c "Logging in using cached credentials" <<< "$output")" -eq 1
check "runscript logs in without a password" in_volume "$vol" 'grep -qx "login \"testuser\"" /arma3/stub_runscript'

new_volume
in_volume "$vol" 'mkdir -p /arma3/steamapps && touch /arma3/steamapps/old && chown -R root:root /arma3'
updater "$vol" -- /bin/bash -c "source /arma3/arma3_hc_config.env && /arma3/start_updater.sh"
check "legacy root-owned volume is migrated to arma3" \
  in_volume "$vol" 'test "$(stat -c %U /arma3/steamapps/old)" = arma3 && test -x /arma3/arma3server'

echo "== Compose: full run with docker-compose.yml and the example arma3_hc_config.env"

check "ARMA3_HC_TAG selects the image tag, latest is the default" test \
  "$(ARMA3_HC_TAG=2.0.0 docker compose -f docker-compose.yml config --images | sort -u | tr '\n' ' ')$(docker compose -f docker-compose.yml config --images | sort -u | tr '\n' ' ')" = \
  "mschabhuettl/arma3-hc-docker-client:2.0.0 mschabhuettl/arma3-hc-docker-updater:2.0.0 mschabhuettl/arma3-hc-docker-client:latest mschabhuettl/arma3-hc-docker-updater:latest "

# The block from the README section on more headless clients
three_clients=$(mktemp)
sed '/^volumes:/i\  arma3-client-2:\n    <<: *client\n    container_name: arma3-client-2\n' docker-compose.yml > "$three_clients"
check "a third client block as in the README is valid" test \
  "$(docker compose --project-directory . -f "$three_clients" config --services | sort | tr '\n' ' ')" = \
  "arma3-client-0 arma3-client-1 arma3-client-2 updater "
rm -f "$three_clients"

# The steps of the README quick start: login, updater, clients
output=$(compose up --exit-code-from updater updater 2>&1)
check "compose: updater without a saved login fails and names the login command (exit $?)" \
  grep -q "docker compose run --rm updater login" <<< "$output"

# The login needs a terminal, like the one a user has
printf 'right\nABCDE\n' | STUB_PASSWORD=right STUB_GUARD=1 script -q -e -c \
  "docker compose -p $PREFIX -f docker-compose.yml -f tests/docker-compose.stubs.yml run --rm updater login" \
  /dev/null > /dev/null 2>&1
check "compose: 'run --rm updater login' works on a terminal (exit $?)" test \
  "$(compose run --rm -T --entrypoint /bin/bash updater -c 'cat /home/arma3/.local/share/Steam/config/config.vdf' 2> /dev/null)" = \
  "stub session for example_user"

STUB_PASSWORD=right STUB_GUARD=1 compose up --exit-code-from updater updater > /dev/null 2>&1
code=$?
output=$(docker logs "$PREFIX-updater" 2>&1)
check "compose: the login is kept in the arma3_steam volume and used by the updater (exit $code)" \
  test "$code" -eq 0 -a "$(grep -c "Logging in using cached credentials" <<< "$output")" -eq 1
check "compose: the updater installs the server" grep -q "Success! App '233780' fully installed." <<< "$output"
check "compose: the example file has no Steam password" test \
  "$(compose run --rm -T --entrypoint /bin/bash updater -c 'grep ^login /arma3/stub_runscript' 2> /dev/null)" = \
  'login "example_user"'

compose up -d arma3-client-0 arma3-client-1 > /dev/null 2>&1
for i in 0 1; do
  check "compose: client $i runs the server binary installed by the updater" \
    wait_for_log "$PREFIX-hc-$i" "stub arma3server started" 1 60
  args=$(docker logs "$PREFIX-hc-$i" 2>&1 | grep "stub arma3server started")
  echo "  $args"
  check "compose: client $i gets the values of the example file" grep -qE -- \
    "started: -client -connect=127\.0\.0\.1 -port=2302 -password= -nosplash -world=empty -nosound -name=arma3_hc_[0-9a-f]{8}$" <<< "$args"
done
names=$(docker logs "$PREFIX-hc-0" 2>&1 | grep -o -- "-name=.*" | sort -u
  docker logs "$PREFIX-hc-1" 2>&1 | grep -o -- "-name=.*" | sort -u)
check "compose: the two clients have different names" test "$(sort -u <<< "$names" | wc -l)" -eq 2
check "compose: each client has its own log file in the shared volume" test \
  "$(docker exec "$PREFIX-hc-0" bash -c 'ls /logs/*.log | wc -l')" -eq 2

compose restart arma3-client-0 > /dev/null 2>&1
# The restart returns before the new client has printed its first line
wait_for_log "$PREFIX-hc-0" "stub arma3server started" 2 60 > /dev/null
check "compose: a restarted client starts again under a new name" test \
  "$(docker logs "$PREFIX-hc-0" 2>&1 | grep -o -- "-name=.*" | sort -u | wc -l)" -eq 2

start=$(date +%s)
compose stop arma3-client-0 arma3-client-1 > /dev/null 2>&1
end=$(date +%s)
codes=$(docker inspect -f '{{.State.ExitCode}}' "$PREFIX-hc-0" "$PREFIX-hc-1" | tr '\n' ' ')
check "compose: both clients stop within the default timeout ($((end - start))s, exit codes $codes)" \
  test $((end - start)) -lt 9 -a "$codes" = "0 0 "

echo
if [ "$failures" -eq 0 ]; then
  echo "All tests passed."
else
  echo "$failures test(s) failed."
  exit 1
fi
