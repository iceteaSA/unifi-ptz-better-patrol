#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/auth_backoff_helper.bash"

# Arguments: virtual time, then the login times in the shared ledger.
limit_prepare() {
  BACKOFF_NOW_FILE="$BATS_TEST_TMPDIR/backoff-now"
  export UPTIME_FILE=$BACKOFF_NOW_FILE
  backoff_time "$1"
  shift
  mkdir -p "$LOGIN_LIMIT_DIR"
  (( $# == 0 )) || builtin printf '%s\n' "$@" > "$LOGIN_LIMIT_DIR/logins"
}

limit_ledger() {
  local -a times=()
  [[ ! -f "$LOGIN_LIMIT_DIR/logins" ]] || builtin mapfile -t times < "$LOGIN_LIMIT_DIR/logins"
  builtin printf '%s' "${times[*]}"
}

# Argument: label. Runs one login and reports its result and side channels.
limit_login() {
  local rc=0
  api_auth || rc=$?
  builtin printf '__%s rc=%s wait=%s delay=%s logins=%s ledger=%s\n' \
    "$1" "$rc" "$_AUTH_WAIT" "$_AUTH_DELAY" "$(backoff_logins)" "$(limit_ledger)"
}

limit_full_probe() {
  limit_prepare 1030 1000 1010 1020 1030
  api_init || return
  limit_login full
  backoff_time 1060
  limit_login boundary
  backoff_time 1061
  limit_login free
}

# Each failed login comes from a different process, so no login delay applies.
limit_failed_probe() {
  local process
  limit_prepare 1000
  AUTH_MODE=rate-limited
  for process in 1 2 3 4 5; do
    ( api_init || exit; limit_login "process$process" )
  done
}

# Two processes read the ledger before one of them can write it, if there is no lock.
limit_race_probe() {
  local process
  limit_prepare 1000 990 991 992
  # shellcheck disable=SC2329 # The ledger check calls this stub.
  mapfile() { builtin mapfile "$@"; command sleep 0.5; }
  for process in 1 2; do
    ( api_init || exit; limit_login racer ) &
  done
  wait
  builtin printf '__race logins=%s ledger=%s\n' "$(backoff_logins)" "$(limit_ledger)"
}

# Argument: the item that is not usable. Directories make each write fail, also for root.
limit_fallback_probe() {
  limit_prepare 1000 997 998 999 1000
  case "$1" in
    lock) mkdir "$LOGIN_LIMIT_DIR/login.lock" ;;
    ledger) rm -f "$LOGIN_LIMIT_DIR/logins"; mkdir "$LOGIN_LIMIT_DIR/logins" ;;
    directory) rm -rf "$LOGIN_LIMIT_DIR"; : > "$LOGIN_LIMIT_DIR" ;;
    flock)
      # shellcheck disable=SC2329 # The slot check calls this stub.
      flock() { return 127; }
      ;;
    held)
      (
        exec 9> "$LOGIN_LIMIT_DIR/login.lock"
        command flock 9
        : > "$BATS_TEST_TMPDIR/held"
        exec sleep 20
      ) 3>&- &
      while [[ ! -e "$BATS_TEST_TMPDIR/held" ]]; do command sleep 0.02; done
      ;;
  esac
  api_init || return
  AUTH_MODE=rate-limited
  limit_login first
  limit_login delayed
  backoff_time 1010
  AUTH_MODE=success
  limit_login second
  api_cleanup
}

# The virtual clock moves only through the sleeps of the retry loop.
limit_ready_probe() {
  limit_prepare 1030 1000 1010 1020 1030
  api_init || return
  # shellcheck disable=SC2329 # api_auth_until_ready calls this stub.
  sleep() { local at; at=$(< "$BACKOFF_NOW_FILE"); builtin printf '__sleep %s\n' "$1"; backoff_time "$(( at + $1 ))"; }
  api_auth_until_ready
  builtin printf '__ready at=%s logins=%s\n' "$(< "$BACKOFF_NOW_FILE")" "$(backoff_logins)"
}

limit_reauth_probe() {
  limit_prepare 1000
  api_init || return
  api_auth || return
  # shellcheck disable=SC2329 # The retry wrapper calls these stubs.
  sleep() { :; }
  # shellcheck disable=SC2329
  curl() {
    if [[ "$*" == */api/auth/login* ]]; then command curl "$@"; return; fi
    builtin printf 401
  }
  limit_prepare 1100 1070 1080 1090 1100
  api_get_with_retry /cameras/cam1 1 0 || true
  builtin printf '__denied logins=%s endpoints=%s\n' "$(backoff_logins)" "$_AUTH_DENIED"
  backoff_time 1131
  api_get_with_retry /cameras/cam1 1 0 || true
  builtin printf '__free logins=%s\n' "$(backoff_logins)"
}

limit_old_boot_probe() {
  limit_prepare 1000 5000 5001 5002 5003
  api_init || return
  limit_login old_boot
}

# Six processes have the same session age, so their hourly renewals start together.
limit_renewal_probe() {
  local at process
  limit_prepare 1000
  auth_init || return
  api_auth || return
  api_save_session
  for at in 4600 4660 4661; do
    backoff_time "$at"
    for process in 1 2 3 4 5 6; do
      [[ ! -e "$BATS_TEST_TMPDIR/renewed-$process" ]] || continue
      ( api_init && api_use_session >/dev/null || exit
        api_ensure_auth >/dev/null && : > "$BATS_TEST_TMPDIR/renewed-$process" ) || true
    done
    builtin printf '__renewal at=%s logins=%s\n' "$at" "$(backoff_logins)"
  done
}

# A camera process starts with the copy, gets 401, and renews only its own session.
limit_copy_probe() {
  local main_cookie main_headers
  limit_prepare 1000
  auth_init || return
  api_auth || return
  main_cookie=$_COOKIE_TEMP main_headers=$_AUTH_HEADERS_TEMP
  api_save_session
  (
    umask 000
    api_init && api_use_session || exit
    [[ "$_COOKIE_TEMP" != "$main_cookie" && "$_AUTH_HEADERS_TEMP" != "$main_headers" ]] || exit
    builtin printf '__modes=%s\n' "$(stat -c %a "$_COOKIE_TEMP" "$_AUTH_HEADERS_TEMP" | paste -sd,)"
    backoff_report copy
    # shellcheck disable=SC2329 # The retry wrapper calls this stub.
    sleep() { :; }
    # shellcheck disable=SC2329
    curl() {
      if [[ "$*" == */api/auth/login* ]]; then command curl "$@"; return; fi
      builtin printf 401
    }
    backoff_second_session
    backoff_time 1059
    api_get_with_retry /cameras/cam1 1 0 || true
    builtin printf '__fresh logins=%s\n' "$(backoff_logins)"
    backoff_time 1060
    api_get_with_retry /cameras/cam1 1 0 || true
    unset -f curl
    backoff_report renewed
  )
  backoff_report main
}

# Argument: the fault in the session of the main process.
limit_bad_copy_probe() {
  limit_prepare 1000
  auth_init || return
  api_auth || return
  case "$1" in
    no-cookie-file) rm -f "$_COOKIE_TEMP" ;;
    no-header-file) rm -f "$_AUTH_HEADERS_TEMP" ;;
    no-cookie) builtin printf '# Netscape HTTP Cookie File\n\n' > "$_COOKIE_TEMP" ;;
    half-headers) builtin printf 'TOKEN: sample-session-one\n' > "$_AUTH_HEADERS_TEMP" ;;
  esac
  api_save_session
  ( api_init || exit
    api_use_session && exit
    backoff_report "unused"
    api_auth_until_ready
    backoff_report "$1" )
}

limit_discover_probe() {
  local now
  read -r now _ < /proc/uptime
  now=${now%.*}
  mkdir -p "$LOGIN_LIMIT_DIR"
  builtin printf '%s\n' "$now" "$now" "$now" "$now" > "$LOGIN_LIMIT_DIR/logins"
  "$AUTH_REAL_JQ" -n '{nvr_address:"https://example.invalid",username:"u",password:"p"}' > "$CONFIG_FILE"
  CONFIG_FILE="$CONFIG_FILE" bash "$BATS_TEST_DIRNAME/../discover.sh"
}

# The setup of the first login takes 2 seconds, so its request leaves at 1002.
limit_send_time_probe() {
  local process
  limit_prepare 1000
  # shellcheck disable=SC2329 # _api_login calls this stub.
  jq() {
    if [[ "$1" == -nc && ! -e "$BATS_TEST_TMPDIR/slow" ]]; then
      : > "$BATS_TEST_TMPDIR/slow"
      backoff_time 1002
    fi
    command jq "$@"
  }
  for process in 1 2 3 4; do ( api_init || exit; limit_login "process$process" ); done
  api_init || return
  backoff_time 1062
  limit_login boundary
  backoff_time 1063
  limit_login free
}

# The wall clock steps back 4000 seconds. The uptime does not.
limit_wall_step_probe() {
  local process
  limit_prepare 5000
  UPTIME_FILE="$BATS_TEST_TMPDIR/uptime"
  builtin printf '500.42 900.10\n' > "$UPTIME_FILE"
  for process in 1 2 3 4; do ( api_init || exit; limit_login "process$process" ); done
  api_init || return
  backoff_time 1000
  builtin printf '560.99 990.10\n' > "$UPTIME_FILE"
  limit_login stepped
  builtin printf '561.00 990.20\n' > "$UPTIME_FILE"
  limit_login free
}

# The only login of the main process runs in a command substitution.
limit_subshell_session_probe() {
  local ignored process
  limit_prepare 1000
  auth_init || return
  ignored=$(api_auth) || return
  [[ "$ignored" == *Authenticated* ]] || return
  api_save_session
  for process in 1 2 3 4 5; do
    ( api_init && api_use_session >/dev/null || exit
      backoff_time 1000
      api_ensure_auth
      backoff_time 4599
      api_ensure_auth )
  done
  api_ensure_auth
  builtin printf '__period logins=%s\n' "$(backoff_logins)"
  ( api_init && api_use_session >/dev/null || exit
    backoff_time 4600
    api_ensure_auth )
  builtin printf '__due logins=%s\n' "$(backoff_logins)"
}

# The first fallback occurs in a command substitution, the second in the process.
limit_quiet_fallback_probe() {
  local captured
  limit_prepare 1000
  api_init || return
  api_auth || return
  rm -f "$LOGIN_LIMIT_DIR/login.lock"
  mkdir "$LOGIN_LIMIT_DIR/login.lock"
  # shellcheck disable=SC2329 # The retry wrapper calls these stubs.
  sleep() { :; }
  # shellcheck disable=SC2329
  curl() {
    if [[ "$*" == */api/auth/login* ]]; then command curl "$@"; return; fi
    builtin printf 401
  }
  backoff_time 1100
  # Some callers discard stderr, and the warning must not be lost there.
  captured=$(api_get_with_retry /cameras/cam1 1 0 2>/dev/null) || true
  [[ "$captured" == *Authenticated* && "$captured" != *'Cannot use the shared login limit'* ]] ||
    builtin printf '__captured %s\n' "$captured"
  api_ensure_auth
  builtin printf '__next_poll\n'
  backoff_time 5000
  api_auth || return
  builtin printf '__quiet logins=%s\n' "$(backoff_logins)"
  api_cleanup
  [[ ! -e "$_COOKIE_TEMP.nolimit" ]] || builtin printf '__left\n'
}

# Argument: the step that fails (write or move). Then a healthy process logs in.
limit_failed_write_probe() {
  local fails=$1
  limit_prepare 1000 990 991 992
  api_init || return
  (
    local rc=0
    if [[ "$fails" == write ]]; then
      # With this limit, each write to a file fails, also for root.
      trap '' XFSZ
      ulimit -f 0
    else
      # shellcheck disable=SC2329 # The ledger write calls this stub.
      mv() { return 1; }
    fi
    _api_login_slot || rc=$?
    builtin printf '__failed rc=%s ledger=%s\n' "$rc" "$(limit_ledger)"
  )
  limit_login healthy
  ( api_init || exit; limit_login fifth )
  builtin printf '__files=%s|\n' "$(cd "$LOGIN_LIMIT_DIR" && builtin printf '%s ' .[!.]* *)"
}

# Wait for a file, but not longer than 10 seconds.
limit_wait_for() {
  local try
  for (( try = 0; try < 500; try++ )); do
    [[ ! -e "$1" ]] || return 0
    command sleep 0.02
  done
  builtin printf '__timeout %s\n' "$1" >&2
  return 1
}

# The fifth login, at the two times next to the end of the window.
limit_edges() {
  api_init || return
  backoff_time "$1"
  limit_login refused
  backoff_time "$(( $1 + 1 ))"
  limit_login free
}

# Four processes reserve at 1000, and their requests all return at 1003.
limit_two_wave_probe() {
  local process
  limit_prepare 1000
  # shellcheck disable=SC2329 # _api_login calls this stub.
  curl() {
    command curl "$@"
    : > "$BATS_TEST_TMPDIR/sent-$process"
    limit_wait_for "$BATS_TEST_TMPDIR/return"
  }
  for process in 1 2 3 4; do ( api_init || exit; limit_login "process$process" ) & done
  for process in 1 2 3 4; do limit_wait_for "$BATS_TEST_TMPDIR/sent-$process"; done
  builtin printf '__in_flight ledger=%s\n' "$(limit_ledger)"
  backoff_time 1003
  : > "$BATS_TEST_TMPDIR/return"
  wait
  unset -f curl
  builtin printf '__returned ledger=%s\n' "$(limit_ledger)"
  limit_edges 1063
}

# The requests return at 1003, but no process can write that to the ledger.
limit_not_finished_probe() {
  local process
  limit_prepare 1000
  # shellcheck disable=SC2329 # _api_login calls these stubs.
  curl() { command curl "$@"; backoff_time 1003; : > "$BATS_TEST_TMPDIR/returned"; }
  # shellcheck disable=SC2329
  mv() {
    [[ "$*" != *"$LOGIN_LIMIT_DIR/"* || ! -e "$BATS_TEST_TMPDIR/returned" ]] || return 1
    command mv "$@"
  }
  for process in 1 2 3 4; do
    rm -f "$BATS_TEST_TMPDIR/returned"
    backoff_time 1000
    ( api_init || exit; limit_login "process$process" )
  done
  unset -f curl mv
  limit_edges 1070
}

# Each process stops while its request runs.
limit_stopped_probe() {
  local process
  limit_prepare 1000
  # A stopped process cannot remove its temp files. Keep them in the test directory.
  # shellcheck disable=SC2329 # api_init calls this stub.
  mktemp() { command mktemp "$BATS_TEST_TMPDIR/${1##*/}"; }
  # shellcheck disable=SC2329 # _api_login calls this stub.
  curl() { command curl "$@"; kill -KILL "$_API_OWNER_PID"; }
  for process in 1 2 3 4; do ( api_init || exit; limit_login "process$process" ) || true; done
  unset -f curl
  limit_edges 1070
}

limit_failed_setup_probe() {
  limit_prepare 1000
  api_init || return
  # shellcheck disable=SC2329 # _api_login calls this stub.
  jq() { return 5; }
  limit_login setup
}

# Argument: the content of the uptime file, or missing.
limit_bad_uptime_probe() {
  limit_prepare 1000 997 998 999 1000
  UPTIME_FILE="$BATS_TEST_TMPDIR/uptime"
  rm -f "$UPTIME_FILE"
  [[ "$1" == missing ]] || builtin printf '%s' "$1" > "$UPTIME_FILE"
  api_init || return
  local rc=0
  _api_login_slot || rc=$?
  builtin printf '__slot rc=%s ledger=%s\n' "$rc" "$(limit_ledger)"
  limit_login first
  limit_login second
}

limit_directory_probe() {
  LOGIN_LIMIT_DIR="$BATS_TEST_TMPDIR/new-run/ptz-patrol"
  local mask
  for mask in 000 077; do
    rm -rf "$BATS_TEST_TMPDIR/new-run"
    ( umask "$mask"; _api_login_slot )
    builtin printf '__umask=%s modes=%s\n' "$mask" \
      "$(stat -c %a "${LOGIN_LIMIT_DIR%/*}" "$LOGIN_LIMIT_DIR" | paste -sd,)"
  done
}

# The main process writes its warning before the camera process starts.
limit_child_warning_probe() {
  limit_prepare 1000
  mkdir "$LOGIN_LIMIT_DIR/login.lock"
  api_init || return
  limit_login main
  (
    api_init || exit
    builtin printf '__camera\n'
    limit_login first
    limit_login second
  )
}
