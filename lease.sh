#!/bin/bash
# Lease command for an external tracker, through SSH. Runs one request for one camera
# and prints one line. A forced command gets the request from SSH_ORIGINAL_COMMAND.
# See "Camera Lease" in README.md for the protocol.

SCRIPT_DIR="${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
# The SSH client can set the locale, and that changes the ranges in the patterns.
LC_ALL=C
source "$SCRIPT_DIR/api.sh" || { printf 'error state\n'; exit 2; }

# Print the answer and exit. An exit also releases the lock.
_lease_answer() {
  printf '%s\n' "$2"
  exit "$1"
}

# Prevent an answer of 0 seconds for a hold that is still valid.
_lease_seconds() { _LEASE_SECONDS=$(( ($1 + 999) / 1000 )); }

_lease_refuse_manual() {
  _lease_seconds "$_MANUAL_LEFT_MS"
  _lease_answer 1 "refused manual $_LEASE_SECONDS"
}

# Keep the largest wall offset of this lease, and the bound of the earlier leases.
# Patrol then knows the latest time that an event of a lease can have, also after a step
# of the wall clock.
# Arguments: cam seq [bound]
_lease_store_offset() {
  local cam=$1 seq=$2 bound=${3:-0} offset
  _lease_wall_offset
  offset=$_LEASE_OFFSET
  _lease_read_wall "$cam"
  if [[ "$_WALL_SEQ" == "$seq" ]] && (( _WALL_OFFSET > offset )); then offset=$_WALL_OFFSET; fi
  (( _WALL_BOUND <= bound )) || bound=$_WALL_BOUND
  _lease_store "$LEASE_DIR/$cam.wall" "seq=$seq offset=$offset bound=$bound"
}

# Set _LEASE_RC to the state of the lease: 0 valid, 1 not valid. Without a readable
# record, no request can change the lease.
_lease_check() {
  _LEASE_RC=0
  lease_active "$1" || _LEASE_RC=$?
  (( _LEASE_RC != 2 )) || _lease_answer 2 'error state'
}

# Record the end before the lease goes away, because patrol reads without the lock.
_lease_end() {
  local cam=$1 ended=$_LEASE_NOW_MS
  _lease_store_offset "$cam" "$_LEASE_SEQ" || return 1
  (( _LEASE_EXPIRES >= ended )) || ended=$_LEASE_EXPIRES
  (( ended == 0 )) || _lease_store "$LEASE_DIR/$cam.end" "seq=$_LEASE_SEQ ended=$ended" || true
  rm -f "$LEASE_DIR/$cam" 2>/dev/null
}

_lease_acquire() {
  local cam=$1 ttl=$2 owner=$3 seq line=""
  lease_read_last "$cam" || _lease_answer 2 'error state'
  # A number that starts again could make an old lease valid.
  if [[ -z "$_LEASE_LAST_SEQ" && -e "$LEASE_DIR/$cam.seq" ]]; then _lease_answer 2 'error state'; fi
  if lease_manual_active "$cam"; then _lease_refuse_manual; fi
  _lease_check "$cam"
  if (( _LEASE_RC == 0 )); then
    _lease_seconds "$_LEASE_LEFT_MS"
    _lease_answer 1 "refused held $_LEASE_SECONDS"
  fi
  seq=${_LEASE_LAST_SEQ:-0}
  # The number file can be behind, if a request stopped between its two writes.
  if [[ -n "$_LEASE_SEQ" ]] && (( _LEASE_SEQ > seq )); then seq=$_LEASE_SEQ; fi
  seq=$(( seq + 1 ))
  # Patrol possibly did not see the end of the last lease, and this lease replaces it.
  lease_read_end "$cam" || _lease_answer 2 'error state'
  _lease_uptime || _lease_answer 2 'error uptime'
  line="seq=$seq expires=$(( _LEASE_NOW_MS + ttl * 1000 )) owner=$owner"
  _lease_store_offset "$cam" "$seq" "$_LEASE_EVENT_BOUND" || _lease_answer 2 'error state'
  _lease_store "$LEASE_DIR/$cam" "$line" || _lease_answer 2 'error state'
  if ! _lease_store "$LEASE_DIR/$cam.seq" "$seq"; then
    rm -f "$LEASE_DIR/$cam" 2>/dev/null
    _lease_answer 2 'error state'
  fi
  _lease_answer 0 "ok $seq $(( ttl * 1000 ))"
}

_lease_renew() {
  local cam=$1 seq=$2 ttl=$3
  _lease_check "$cam"
  if (( _LEASE_RC != 0 )) || [[ "$_LEASE_SEQ" != "$seq" ]]; then _lease_answer 1 lost; fi
  if lease_manual_active "$cam"; then
    _lease_end "$cam" || _lease_answer 2 'error state'
    _lease_refuse_manual
  fi
  _lease_store_offset "$cam" "$seq" || _lease_answer 2 'error state'
  _lease_store "$LEASE_DIR/$cam" "seq=$seq expires=$(( _LEASE_NOW_MS + ttl * 1000 )) owner=$_LEASE_OWNER" ||
    _lease_answer 2 'error state'
  _lease_answer 0 "ok $seq $(( ttl * 1000 ))"
}

_lease_release() {
  local cam=$1 seq=$2
  _lease_check "$cam"
  [[ "$_LEASE_SEQ" == "$seq" ]] || _lease_answer 1 lost
  _lease_end "$cam" || _lease_answer 2 'error state'
  _lease_answer 0 "ok $seq 0"
}

_lease_status() {
  local cam=$1
  if lease_manual_active "$cam"; then
    _lease_seconds "$_MANUAL_LEFT_MS"
    _lease_answer 0 "manual $_LEASE_SECONDS"
  fi
  _lease_check "$cam"
  if (( _LEASE_RC == 0 )); then _lease_answer 0 "held $_LEASE_SEQ $_LEASE_LEFT_MS $_LEASE_OWNER"; fi
  _lease_answer 0 free
}

# The tracker stops its request after 1 second, and the SSH round trip is a part of
# that time. After a longer wait, a lease could start that the tracker does not know.
# Patrol would then pause for nothing. A late release has no such effect.
_lease_lock_or_exit() {
  local rc=0
  lease_lock "$1" "$2" || rc=$?
  (( rc != 1 )) || _lease_answer 2 'error busy'
  (( rc == 0 )) || _lease_answer 2 'error state'
  # Without the uptime, no lease can start or continue.
  _lease_uptime || _lease_answer 2 'error uptime'
}

_LEASE_CAM='([0-9a-f]{24})' _LEASE_TTL='([1-9]|1[0-5])' _LEASE_NUMBER='([1-9][0-9]{0,14}|0)' _LEASE_NAME='([A-Za-z0-9._-]{1,32})'

# Each argument is one word of the request. Check the number of words and each word.
_lease_run() {
  local request=$1 count=$#
  shift
  case "$request:$count" in
    acquire:4)
      if [[ "$1" =~ ^$_LEASE_CAM$ && "$2" =~ ^$_LEASE_TTL$ && "$3" =~ ^$_LEASE_NAME$ ]]; then
        _lease_lock_or_exit "$1" 0.5
        _lease_acquire "$@"
      fi ;;
    renew:4)
      if [[ "$1" =~ ^$_LEASE_CAM$ && "$2" =~ ^$_LEASE_NUMBER$ && "$3" =~ ^$_LEASE_TTL$ ]]; then
        _lease_lock_or_exit "$1" 0.5
        _lease_renew "$@"
      fi ;;
    release:3)
      if [[ "$1" =~ ^$_LEASE_CAM$ && "$2" =~ ^$_LEASE_NUMBER$ ]]; then
        _lease_lock_or_exit "$1" 3
        _lease_release "$@"
      fi ;;
    status:2)
      if [[ "$1" =~ ^$_LEASE_CAM$ ]]; then
        _lease_uptime || _lease_answer 2 'error uptime'
        _lease_status "$1"
      fi ;;
  esac
  _lease_answer 2 'error bad request'
}

# The SSH request is one string. A pattern must match all of it, so that no other text
# gets through, and only then can the string become words.
_lease_split() {
  local request=$1
  if [[ "$request" =~ ^(acquire)\ $_LEASE_CAM\ $_LEASE_TTL\ $_LEASE_NAME$ ||
        "$request" =~ ^(renew)\ $_LEASE_CAM\ $_LEASE_NUMBER\ $_LEASE_TTL$ ||
        "$request" =~ ^(release)\ $_LEASE_CAM\ $_LEASE_NUMBER$ ||
        "$request" =~ ^(status)\ $_LEASE_CAM$ ]]; then
    _lease_run "${BASH_REMATCH[@]:1}"
  fi
  _lease_answer 2 'error bad request'
}

if (( $# > 0 )); then _lease_run "$@"; fi
_lease_split "${SSH_ORIGINAL_COMMAND:-}"
