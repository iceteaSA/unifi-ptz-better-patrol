#!/usr/bin/env bash

# patrol.sh sources api.sh, which resets the API globals and stubs. Load it first.
# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/../patrol.sh"
# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/auth_security_helper.bash"

BACKOFF_NOW_FILE=""

# The clock is a file because some logins run in command substitutions.
backoff_time() { builtin printf '%s\n' "$1" > "$BACKOFF_NOW_FILE"; }

printf() {
  if [[ "${1:-}" == -v && "${3:-}" == '%(%s)T' ]]; then
    builtin printf -v "$2" '%s' "$(< "$BACKOFF_NOW_FILE")"
  else
    # shellcheck disable=SC2059 # Preserve the caller's format in this time stub.
    builtin printf "$@"
  fi
}

date() {
  if [[ "${1:-}" == +%s ]]; then builtin printf '%s\n' "$(< "$BACKOFF_NOW_FILE")"; else command date "$@"; fi
}

backoff_logins() {
  local -a lines=()
  [[ ! -f "$AUTH_AUDIT_DIR/logins" ]] || mapfile -t lines < "$AUTH_AUDIT_DIR/logins"
  builtin printf '%s' "${#lines[@]}"
}

# Reports the login count and the session that the next GET sends.
backoff_report() {
  local headers cookie
  rm -f "$AUTH_AUDIT_DIR"/request.*
  api_get /cameras
  headers=$(< "$AUTH_AUDIT_DIR/request.headers")
  cookie=$(< "$AUTH_AUDIT_DIR/request.cookie")
  builtin printf '__%s logins=%s headers=%s cookie=%s\n' "$1" "$(backoff_logins)" "${headers//$'\n'/|}" "$cookie"
}

backoff_prepare() {
  BACKOFF_NOW_FILE="$BATS_TEST_TMPDIR/backoff-now"
  backoff_time 1000
  auth_init || return
  api_auth || return
}

backoff_second_session() {
  printf -v AUTH_TOKEN '%s' sample-session-two
  printf -v AUTH_CSRF '%s' sample-csrf-two
}

backoff_session_probe() {
  backoff_prepare || return
  backoff_report first
  AUTH_MODE=$1
  backoff_time 4600
  api_ensure_auth || builtin printf '__rejected\n'
  backoff_report rejected
  backoff_time 4609
  api_ensure_auth || true
  api_auth || true
  backoff_report waiting
  AUTH_MODE=success
  backoff_second_session
  backoff_time 4610
  api_ensure_auth || return
  backoff_report renewed
}

backoff_delay_probe() {
  local at
  backoff_prepare || return
  AUTH_MODE=rate-limited
  for at in 2000 2009 2010 2029 2030 2069 2070 2149 2150 2309 2310 2609 2610 2909 2910; do
    backoff_time "$at"
    api_auth || true
    builtin printf '__at=%s logins=%s\n' "$at" "$(backoff_logins)"
  done
  AUTH_MODE=success
  backoff_time 3210
  api_auth || return
  AUTH_MODE=rate-limited
  for at in 3300 3309 3310; do
    backoff_time "$at"
    api_auth || true
    builtin printf '__reset_at=%s logins=%s\n' "$at" "$(backoff_logins)"
  done
}

backoff_subshell_probe() {
  local ignored
  backoff_prepare || return
  AUTH_MODE=rate-limited
  backoff_time 2000
  ignored=$(api_auth) || true
  [[ "$ignored" == *'HTTP 429'* ]] || return 1
  api_auth || true
  builtin printf '__subshell logins=%s\n' "$(backoff_logins)"
}

backoff_clock_back_probe() {
  backoff_prepare || return
  AUTH_MODE=rate-limited
  backoff_time 9000
  api_auth || true
  backoff_time 1800
  api_auth || true
  builtin printf '__clock_back logins=%s\n' "$(backoff_logins)"
}

backoff_cleanup_probe() {
  local mode
  local -a files=()
  shopt -s nullglob
  # Keep the temp files of this probe apart from those of other test processes.
  # shellcheck disable=SC2329 # api_init calls this stub.
  mktemp() { command mktemp "$BATS_TEST_TMPDIR/${1##*/}"; }
  for mode in success rate-limited no-csrf; do
    AUTH_MODE=success
    backoff_prepare || return
    AUTH_MODE=$mode
    api_auth || true
    files=("$BATS_TEST_TMPDIR"/ptz-patrol-*)
    builtin printf '__%s modes=%s\n' "$mode" "$(stat -c %a "${files[@]}" | sort -u | paste -sd,)"
    api_cleanup
    files=("$BATS_TEST_TMPDIR"/ptz-patrol-*)
    builtin printf '__%s left=%s\n' "$mode" "${#files[@]}"
  done
}

# The session ends at 1100 while smart detection holds the patrol.
backoff_hold_probe() {
  backoff_prepare || return
  # shellcheck disable=SC2329 # patrol_camera calls these stubs.
  get_camera_config() { builtin printf '{"max_smart_wait":0}'; }
  # shellcheck disable=SC2329
  sleep() {
    local now
    now=$(< "$BACKOFF_NOW_FILE")
    backoff_time "$(( now + $1 ))"
    if (( now + $1 >= 4700 )); then
      # The caller can discard stdout of the retry that reaches the limit.
      builtin printf '\n__hour logins=%s\n' "$(backoff_logins)" >&2
      exit 0
    fi
  }
  # shellcheck disable=SC2329
  curl() {
    local out="" headers="" now code=200 body='{"id":"cam1","name":"Cam","state":"CONNECTED","isSmartDetected":true}'
    now=$(< "$BACKOFF_NOW_FILE")
    if [[ " $* " == */api/auth/login* ]]; then
      builtin printf 'login\n' >> "$AUTH_AUDIT_DIR/logins"
      while (( $# )); do [[ "$1" != -D ]] || headers=$2; shift; done
      builtin printf 'HTTP/1.1 429 X\r\n' > "$headers"
      builtin printf '{}'
      return 0
    fi
    if [[ "$*" == */events* ]]; then body='[{"camera":"cam1","start":1,"end":null,"smartDetectTypes":["person"]}]'; fi
    (( now < 1100 )) || { code=401; body='{}'; }
    while (( $# )); do [[ "$1" != -o ]] || out=$2; shift; done
    [[ "$out" == /dev/null ]] || builtin printf '%s' "$body" > "$out"
    builtin printf '%s' "$code"
  }
  patrol_camera cam1 Cam '{"presets":[{"slot":0},{"slot":1}]}'
}
