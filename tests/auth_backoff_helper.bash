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
  headers="" cookie=""
  [[ ! -f "$AUTH_AUDIT_DIR/request.headers" ]] || headers=$(< "$AUTH_AUDIT_DIR/request.headers")
  [[ ! -f "$AUTH_AUDIT_DIR/request.cookie" ]] || cookie=$(< "$AUTH_AUDIT_DIR/request.cookie")
  builtin printf '__%s logins=%s headers=%s cookie=%s\n' "$1" "$(backoff_logins)" "${headers//$'\n'/|}" "$cookie"
}

backoff_prepare() {
  BACKOFF_NOW_FILE="$BATS_TEST_TMPDIR/backoff-now"
  backoff_time 1000
  # The shared login limit uses the uptime, which must follow the virtual clock.
  export UPTIME_FILE=$BACKOFF_NOW_FILE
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

# A directory at the state path makes each write fail, also for root.
backoff_unwritable_probe() {
  local ignored
  backoff_prepare || return
  rm -f "$_COOKIE_TEMP.wait"
  mkdir "$_COOKIE_TEMP.wait"
  AUTH_MODE=rate-limited
  backoff_time 4600
  ignored=$(api_auth) || true
  builtin printf '__subshell logins=%s\n' "$(backoff_logins)"
  api_auth || true
  api_auth || true
  api_auth || true
  builtin printf '__same_second logins=%s\n' "$(backoff_logins)"
  backoff_time 4610
  ignored=$(api_auth) || true
  builtin printf '__subshell_due logins=%s\n' "$(backoff_logins)"
  api_auth || true
  builtin printf '__due logins=%s\n' "$(backoff_logins)"
  backoff_time 4629
  api_auth || true
  builtin printf '__doubled logins=%s\n' "$(backoff_logins)"
  rmdir "$_COOKIE_TEMP.wait"
  AUTH_MODE=success
  backoff_time 4630
  api_auth || return
  builtin printf '__recovered logins=%s stored=%s\n' "$(backoff_logins)" "$([[ -f "$_COOKIE_TEMP.wait" ]] && echo yes || echo no)"
  # The parent must again see a delay that a command substitution stores.
  AUTH_MODE=rate-limited
  backoff_time 5000
  ignored=$(api_auth) || true
  api_auth || true
  builtin printf '__shared_again logins=%s\n' "$(backoff_logins)"
}

# Argument: the file whose rename fails (headers or cookie).
backoff_publish_probe() {
  local fails=$1
  backoff_prepare || return
  # shellcheck disable=SC2329 # _api_login calls this stub.
  mv() {
    if [[ "$fails" == headers && "$*" == *"$_AUTH_HEADERS_TEMP.new"* ]]; then return 1; fi
    if [[ "$fails" == cookie && "$*" == *"$_COOKIE_TEMP.new"* ]]; then return 1; fi
    command mv "$@"
  }
  backoff_second_session
  backoff_time 4600
  api_ensure_auth || builtin printf '__rejected last_auth=%s\n' "$_LAST_AUTH"
  backoff_report after
  unset -f mv
  backoff_time 4609
  api_ensure_auth || true
  builtin printf '__waiting logins=%s\n' "$(backoff_logins)"
  backoff_time 4610
  api_ensure_auth || return
  backoff_report renewed
}

# Arguments: end time, then the paths that always answer HTTP 403.
# Logins always work. One poll occurs in each 5 seconds of virtual time.
backoff_denied_probe() {
  local end=$1 path url
  shift
  local denied=" $* " now position
  backoff_prepare || return
  # shellcheck disable=SC2329 # The retry wrappers call these stubs.
  sleep() { local at; at=$(< "$BACKOFF_NOW_FILE"); backoff_time "$(( at + $1 ))"; }
  # shellcheck disable=SC2329
  curl() {
    if [[ "$*" == */api/auth/login* ]]; then command curl "$@"; return; fi
    local out="" code=200
    url=${*: -1}
    while (( $# )); do
      case "$1" in -o) out=$2 ;; https://*) url=$1 ;; esac
      shift
    done
    path=${url#*/proxy/protect/api}
    [[ "$denied" != *" $path "* ]] || code=403
    [[ ! -f "$BATS_TEST_TMPDIR/session-lost" ]] || code=401
    [[ "$out" == /dev/null ]] || builtin printf '{}' > "$out"
    builtin printf '%s' "$code"
  }
  now=1000
  while (( now < end )); do
    api_get_with_retry /cameras/cam1 2 3 >/dev/null || true
    position=$(api_get_ptz_position cam1)
    builtin printf '%s' "$position" >/dev/null
    api_post_with_retry /cameras/cam1/ptz/goto/$(( now % 3 )) 2 3 >/dev/null || true
    sleep 5
    now=$(< "$BACKOFF_NOW_FILE")
  done
  builtin printf '__denied logins=%s failures=%s\n' "$(backoff_logins)" "$_CONSECUTIVE_FAILURES"
}

# After one denied endpoint, the session itself ends. The camera read must log in.
backoff_session_lost_probe() {
  backoff_denied_probe 1200 /cameras/cam1/ptz/position || return
  : > "$BATS_TEST_TMPDIR/session-lost"
  api_get_with_retry /cameras/cam1 1 3 >/dev/null || true
  builtin printf '__lost logins=%s\n' "$(backoff_logins)"
}

# The session ends two times, 100 seconds apart. Each time a login corrects it.
backoff_corrected_probe() {
  local lost="$BATS_TEST_TMPDIR/session-lost"
  # shellcheck disable=SC2329 # The retry wrapper calls these stubs.
  sleep() { local at; at=$(< "$BACKOFF_NOW_FILE"); backoff_time "$(( at + $1 ))"; }
  # shellcheck disable=SC2329
  curl() {
    if [[ "$*" == */api/auth/login* ]]; then
      rm -f "$lost"
      command curl "$@"
      return
    fi
    local out=""
    while (( $# )); do [[ "$1" != -o ]] || out=$2; shift; done
    builtin printf '{}' > "$out"
    if [[ -f "$lost" ]]; then builtin printf 401; else builtin printf 200; fi
  }
  backoff_prepare || return
  local at
  for at in 1100 1200; do
    backoff_time "$at"
    : > "$lost"
    api_get_with_retry /cameras/cam1 2 3 >/dev/null || builtin printf '__failed at=%s\n' "$at"
  done
  builtin printf '__corrected logins=%s\n' "$(backoff_logins)"
}

backoff_fresh_login_probe() {
  local at
  backoff_prepare || return
  # shellcheck disable=SC2329 # The retry wrapper calls these stubs.
  sleep() { :; }
  # shellcheck disable=SC2329
  curl() {
    if [[ "$*" == */api/auth/login* ]]; then command curl "$@"; return; fi
    builtin printf 401
  }
  for at in 1000 1059 1060; do
    backoff_time "$at"
    api_get_with_retry /cameras/cam1 1 0 || true
    builtin printf '__fresh_at=%s logins=%s\n' "$at" "$(backoff_logins)"
  done
}
