#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/test_helper.bash"
# The real request functions replace the stub of test_helper.bash.
# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/../patrol.sh"

CAM=0123456789abcdef01234567
export UPTIME_FILE="$BATS_TEST_TMPDIR/uptime"
export WALL_FILE="$BATS_TEST_TMPDIR/wall-offset"
# The uptime of the scenario. UPTIME_FILE is different only while it is broken.
export CLOCK_FILE="$BATS_TEST_TMPDIR/clock"
TRACE="$BATS_TEST_TMPDIR/trace"
POSITION="$BATS_TEST_TMPDIR/position"
EVENTS="$BATS_TEST_TMPDIR/events"
STATE="$BATS_TEST_TMPDIR/state"
LEASE_CONFIG='{"dwell_seconds":10,"ptz_settle_seconds":2,"manual_control_hold_seconds":120}'
LEASE_LIMIT=1100

lease_setup() {
  rm -f "$BATS_TEST_TMPDIR/broken"
  set_up 1000
  builtin printf '1000000\n' > "$WALL_FILE"
  builtin printf '100\t100\t0\n' > "$POSITION"
  builtin printf '[]' > "$EVENTS"
  builtin printf '{"id":"%s","name":"Eye","state":"CONNECTED"}' "$CAM" > "$STATE"
  : > "$TRACE"
  _COOKIE_TEMP="$BATS_TEST_TMPDIR/cookie" _AUTH_HEADERS_TEMP="$BATS_TEST_TMPDIR/auth" _BODY_TEMP="$BATS_TEST_TMPDIR/body"
  _NVR_ADDRESS=https://nvr.invalid
  _LOG_LEVEL=3
}

lease_up() { local up; read -r up _ < "$CLOCK_FILE"; LEASE_UP=${up%%.*}; }
set_up() {
  builtin printf '%s.00 1.00\n' "$1" > "$CLOCK_FILE"
  if [[ -e "$BATS_TEST_TMPDIR/broken" ]]; then builtin printf 'unreadable\n' > "$UPTIME_FILE"; else command cp "$CLOCK_FILE" "$UPTIME_FILE"; fi
}
break_uptime() { : > "$BATS_TEST_TMPDIR/broken"; lease_up; set_up "$LEASE_UP"; }
repair_uptime() { rm -f "$BATS_TEST_TMPDIR/broken"; lease_up; set_up "$LEASE_UP"; }

# Run lease.sh as sshd does: the request is only in the environment.
lease_ssh() { env SSH_ORIGINAL_COMMAND="$1" BASH_ENV="$BATS_TEST_DIRNAME/fixtures/lease-clock-env" bash "$BATS_TEST_DIRNAME/../lease.sh"; }
lease_files() { (cd "$LEASE_DIR" 2>/dev/null && find . -type f ! -name '*.lock' -exec grep -H '' {} + | sort); }

printf() {
  if [[ "${1:-}" == -v && "${3:-}" == '%(%s)T' ]]; then
    lease_up
    builtin printf -v "$2" '%s' "$(( LEASE_UP + $(< "$WALL_FILE") ))"
  else
    # shellcheck disable=SC2059 # Preserve the caller's format in this time stub.
    builtin printf "$@"
  fi
}

date() {
  [[ "${1:-}" == +%s ]] || { command date "$@"; return; }
  local value; printf -v value '%(%s)T' -1
  builtin printf '%s\n' "$value"
}

log() { lease_up; builtin printf '%s [%s] %s: %s\n' "$LEASE_UP" "$1" "$2" "$3"; }
api_ensure_auth() { return 0; }
get_camera_config() { builtin printf '%s' "$LEASE_CONFIG"; }

# Each test defines this to act at a time of the scenario.
at() { :; }

sleep() {
  lease_up
  local step=$1
  while (( step > 0 )); do
    LEASE_UP=$(( LEASE_UP + 1 )); step=$(( step - 1 ))
    set_up "$LEASE_UP"
    at "$LEASE_UP"
  done
  (( LEASE_UP < LEASE_LIMIT )) || exit 0
}

curl() {
  local url="" out="" method=GET data="" code=200 body='{}'
  while (( $# )); do
    case "$1" in
      -o) out=$2; shift ;;
      -X) method=$2; shift ;;
      -d) data=$2; shift ;;
      -w|-H|-b|--header|--connect-timeout|--max-time) shift ;;
      https://*) url=$1 ;;
    esac
    shift
  done
  url=${url#*/proxy/protect/api}
  lease_up
  if [[ "$method" != GET ]]; then
    builtin printf '%s %s %s%s\n' "$LEASE_UP" "$method" "${url#/cameras/}" "${data:+ $data}" >> "$TRACE"
  fi
  case "$url" in
    /events*) body=$(< "$EVENTS") ;;
    */ptz/preset) body='[{"slot":0,"ptz":{"pan":100,"tilt":100,"zoom":0}},{"slot":1,"ptz":{"pan":5000,"tilt":100,"zoom":0}},{"slot":2,"ptz":{"pan":9000,"tilt":100,"zoom":0}}]' ;;
    */ptz/position)
      local pan tilt zoom
      read -r pan tilt zoom < "$POSITION"
      body="{\"steps\":{\"pan\":$pan,\"tilt\":$tilt,\"zoom\":$zoom}}" ;;
    */ptz/home) body='{"ptz":{"pan":30000,"tilt":100,"zoom":0}}' ;;
    */ptz/goto/0) builtin printf '100 100 0\n' > "$POSITION" ;;
    */ptz/goto/1) builtin printf '5000 100 0\n' > "$POSITION" ;;
    */ptz/goto/2) builtin printf '9000 100 0\n' > "$POSITION" ;;
    */ptz/goto/-1) builtin printf '30000 100 0\n' > "$POSITION" ;;
    "/cameras/$CAM") body=$(< "$STATE") ;;
    /cameras/*) body='{"id":"fixed1","name":"Fixed"}' ;;
  esac
  [[ -z "$out" || "$out" == /dev/null ]] || builtin printf '%s' "$body" > "$out"
  builtin printf '%s' "$code"
}

# Protect changes the move value of the camera.
move_value() {
  builtin printf '{"id":"%s","name":"Eye","state":"CONNECTED","ptz":{"recentMoveAutoTrackResumeAtTs":%s}}' "$CAM" "$1" > "$STATE"
}
# Run the scenario of at() until a hold for its move has started.
manual_reason() {
  LEASE_LIMIT=1040
  lease_patrol > "$BATS_TEST_TMPDIR/patrol-log"
}

# The tracker moves the camera without a request of patrol.
tracker_move() { builtin printf '%s 100 0\n' "$1" > "$POSITION"; }

lease_patrol() {
  patrol_camera "$CAM" Eye '{"presets":[{"slot":0},{"slot":1},{"slot":2}]}'
}

writes() { builtin printf '%s' "$(< "$TRACE")"; }
# Print the write lines from the first to the last uptime.
writes_between() {
  local at rest
  while read -r at rest; do
    if (( at >= $1 && at <= $2 )); then builtin printf '%s %s\n' "$at" "$rest"; fi
  done < "$TRACE"
}
count_lines() { grep -cF -- "$2" <<< "$1" || true; }

# An event of the fixed camera that started at this uptime.
event_at() {
  local start=$(( ($1 + $(< "$WALL_FILE")) * 1000 ))
  builtin printf '[{"id":"event-%s","camera":"fixed1","start":%s,"end":null,"smartDetectTypes":["person"],"metadata":{"zonesStatus":{"1":{"status":"moving"}}}}]' "$1" "$start" > "$EVENTS"
}
