#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/auth_security_helper.bash"
# The auth helper replaces log. These tests use the function from api.sh, with its format.
# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/../discover.sh"
api_load_config() { :; }

# Arguments: the replies to Protect requests, in order, each as "<code> <body>".
body_prepare() {
  auth_prepare
  _LOG_LEVEL=3
  BODY_REPLIES="$BATS_TEST_TMPDIR/replies"
  builtin printf '%s\n' "$@" > "$BODY_REPLIES"
  # Bats must not get the EXIT trap of api_init.
  # shellcheck disable=SC2329 # api_init calls this stub.
  trap() { :; }
  auth_init
  unset -f trap
  # shellcheck disable=SC2034 # api_ensure_auth reads this global.
  _LAST_AUTH=$(date +%s)
}

sleep() { :; }

# The reply queue is a file, because the requests run in a command substitution.
curl() {
  local argument previous="" file=""
  local -a replies=()
  if [[ "$*" == */api/auth/login* ]]; then command curl "$@"; return; fi
  for argument in "$@"; do
    [[ "$previous" != -o ]] || file=$argument
    previous=$argument
  done
  mapfile -t replies < "$BODY_REPLIES"
  builtin printf '%s\n' "${replies[@]:1}" > "$BODY_REPLIES"
  [[ "$file" == /dev/null ]] || builtin printf '%s' "${replies[0]#* }" > "$file"
  builtin printf '%s' "${replies[0]%% *}"
}

# Run a command as its callers do. Sets CAPTURED, CAPTURED_RC and JOURNAL (stderr).
body_capture() {
  CAPTURED_RC=0
  CAPTURED=$("$@" 2> "$BATS_TEST_TMPDIR/stderr") || CAPTURED_RC=$?
  JOURNAL=$(< "$BATS_TEST_TMPDIR/stderr")
  builtin printf 'rc=%s\ncaptured=%s\njournal=%s\n' "$CAPTURED_RC" "$CAPTURED" "$JOURNAL"
}
