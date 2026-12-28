#!/bin/bash
# Sourced by other scripts — not run directly.
# Provides auth, API calls, config reading, PTZ position queries,
# tracking/motion detection, and retry logic.

SCRIPT_DIR="${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
CONFIG_FILE="${CONFIG_FILE:-$SCRIPT_DIR/config.json}"
LOGIN_LIMIT_DIR="${LOGIN_LIMIT_DIR:-/run/ptz-patrol}"
UPTIME_FILE="${UPTIME_FILE:-/proc/uptime}"
LEASE_DIR="${LEASE_DIR:-/run/ptz-patrol/lease}"
MANUAL_DIR="${MANUAL_DIR:-/run/ptz-patrol/manual}"

# --- Private globals (per-process after fork) ---
_COOKIE_TEMP=""
_HEADERS_TEMP=""
_AUTH_HEADERS_TEMP=""
_BODY_TEMP=""
_TOKEN=""
_CSRF_TOKEN=""
_LAST_AUTH=0
_API_OWNER_PID=""
_AUTH_WAIT=0
_AUTH_NEXT=0
_AUTH_DELAY=0
_AUTH_GOOD_AT=0
_AUTH_LOG_AT=0
_AUTH_DENIED=""
_AUTH_UNSAVED=0
_LOGIN_SLOT_WAIT=0
_LOGIN_PENDING=""
_LOGIN_LIMIT_WARNED=0
_SESSION_COOKIE=""
_SESSION_HEADERS=""
_SESSION_GOOD_AT=0
_LAST_HTTP_CODE=0
_LAST_CURL_RC=0
_LAST_BODY=""
_CONSECUTIVE_FAILURES=0

# --- Cached config (populated by api_load_config) ---
_NVR_ADDRESS=""
_REAUTH_SECONDS=3600
_USERNAME=""
_PASSWORD=""
_LOG_LEVEL=2  # 0=error, 1=warn, 2=info (default), 3=debug
_STATUS_WEBHOOK_URL=""
_STATUS_WEBHOOK_LOADED=0
_LAST_STATUS_PID=""

# ---------------------------------------------------------------------------
# Init / cleanup
# ---------------------------------------------------------------------------

api_init() {
  if [[ ! -f "$CONFIG_FILE" ]]; then
    log "api" "error" "FATAL: Config file not found: $CONFIG_FILE"
    return 1
  fi
  # A child must not remove inherited parent files if it cannot initialize.
  _COOKIE_TEMP=""; _HEADERS_TEMP=""; _AUTH_HEADERS_TEMP=""; _BODY_TEMP=""
  # A camera process must not use the login delay of the main process.
  _API_OWNER_PID=$BASHPID
  _AUTH_NEXT=0; _AUTH_DELAY=0; _AUTH_GOOD_AT=0; _AUTH_LOG_AT=0; _AUTH_DENIED=""; _AUTH_UNSAVED=0
  _LOGIN_SLOT_WAIT=0; _LOGIN_PENDING=""; _LOGIN_LIMIT_WARNED=0
  trap 'api_cleanup' EXIT
  _COOKIE_TEMP=$(mktemp /tmp/ptz-patrol-cookie-XXXXXX) || return 1
  _HEADERS_TEMP=$(mktemp /tmp/ptz-patrol-headers-XXXXXX) || return 1
  _AUTH_HEADERS_TEMP=$(umask 077; mktemp /tmp/ptz-patrol-auth-XXXXXX) || return 1
  _BODY_TEMP=$(mktemp /tmp/ptz-patrol-body-XXXXXX) || return 1
  api_load_config
}

api_cleanup() {
  rm -f "$_COOKIE_TEMP" "$_HEADERS_TEMP" "$_AUTH_HEADERS_TEMP" "$_BODY_TEMP"
  # An empty base path means that api_init did not make these files.
  [[ -z "$_COOKIE_TEMP" ]] || rm -f "$_COOKIE_TEMP.new" "$_COOKIE_TEMP.wait" "$_COOKIE_TEMP.nolimit" "$_COOKIE_TEMP.skipped"
  [[ -z "$_AUTH_HEADERS_TEMP" ]] || rm -f "$_AUTH_HEADERS_TEMP.new"
  local pids
  pids=$(jobs -p)
  if [[ -n "$pids" ]]; then
    # shellcheck disable=SC2086  # Intentional word-split: $pids is space-separated PID list
    kill $pids 2>/dev/null || true
  fi
}

api_load_config() {
  _NVR_ADDRESS=$(cfg '.nvr_address')
  _REAUTH_SECONDS=$(cfg '.reauth_seconds // 3600')
  _USERNAME=$(cfg '.username')
  _PASSWORD=$(cfg '.password')

  # Log level: error=0, warn=1, info=2 (default), debug=3
  local level_name; level_name=$(cfg '.log_level // "info"')
  _LOG_LEVEL=$(_log_level_num "$level_name")
  api_load_status_webhook

  # Validate required fields (jq -r turns missing values into "null")
  if [[ -z "$_NVR_ADDRESS" || "$_NVR_ADDRESS" == "null" ]]; then
    log "api" "error" "FATAL: nvr_address not set in $CONFIG_FILE"
    return 1
  fi
  if [[ -z "$_USERNAME" || "$_USERNAME" == "null" ]]; then
    log "api" "error" "FATAL: username not set in $CONFIG_FILE"
    return 1
  fi
  if [[ -z "$_PASSWORD" || "$_PASSWORD" == "null" ]]; then
    log "api" "error" "FATAL: password not set in $CONFIG_FILE"
    return 1
  fi
}

# Child API initialization keeps this result to prevent duplicate URL warnings.
api_load_status_webhook() {
  (( _STATUS_WEBHOOK_LOADED == 0 )) || return 0
  _STATUS_WEBHOOK_LOADED=1
  local url
  url=$(cfg '
    if .status_webhook_url == null then ""
    elif (.status_webhook_url | type) != "string" then "invalid"
    elif (.status_webhook_url | test("[\u0000-\u001f\u007f]")) then "invalid"
    else .status_webhook_url end
  ')
  _STATUS_WEBHOOK_URL=""
  [[ -n "$url" ]] || return 0
  if [[ ! "$url" =~ ^https?:// || "$url" == *\"* || "$url" == *\\* || "$url" =~ [[:cntrl:][:space:]] ]]; then
    log "api" "warn" "Invalid status_webhook_url — status webhook disabled"
    return 0
  fi
  _STATUS_WEBHOOK_URL=$url
  log "api" "info" "Status webhook enabled"
  if [[ "$url" == http://* ]]; then
    log "api" "info" "Status webhook uses http:// — the webhook id is sent unencrypted"
  fi
}

# The URL contains a secret. Use stdin, not the process arguments.
api_post_status() {
  local cam_id=$1 cam_name=$2 state=$3 slot=$4 since=$5 now=$6 version=$7
  local cue_camera=${8:-}
  [[ -n "$_STATUS_WEBHOOK_URL" ]] || return 0
  local payload
  payload=$(jq -nc --arg camera_id "$cam_id" --arg camera "$cam_name" \
    --arg state "$state" --arg slot "$slot" --arg since "$since" --arg ts "$now" --arg version "$version" --arg cue_camera "$cue_camera" '
    {camera_id: $camera_id, camera: $camera, state: $state,
     slot: (if $slot == "" then null else ($slot | try tonumber catch null) end),
     since: ($since | tonumber), ts: ($ts | tonumber), version: $version,
     cue_camera: (if $state == "cued" then $cue_camera else null end)}
  ') || return 0
  curl -q -fsS --max-time 5 -H 'Content-Type: application/json' \
    --data-binary "$payload" -K - >/dev/null 2>&1 <<< "url = \"$_STATUS_WEBHOOK_URL\"" &
  _LAST_STATUS_PID=$!
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

cfg() {
  jq -r "$1" "$CONFIG_FILE"
}

# Log level constants for numeric comparison
_LOG_NUM_ERROR=0
_LOG_NUM_WARN=1
_LOG_NUM_INFO=2
_LOG_NUM_DEBUG=3

# Convert log level name to number
_log_level_num() {
  case "$1" in
    error) echo 0 ;; warn) echo 1 ;; info) echo 2 ;; debug) echo 3 ;;
    *) echo 2 ;;
  esac
}

# Usage: log <tag> <message>            → defaults to info level
#        log <tag> <level> <message>     → explicit level
# Levels: error, warn, info, debug
log() {
  local tag=$1 level msg
  if [[ $# -ge 3 ]]; then
    level=$2; msg=$3
  else
    level="info"; msg=$2
  fi

  local level_num
  case "$level" in
    error) level_num=0 ;; warn) level_num=1 ;; info) level_num=2 ;; debug) level_num=3 ;;
    *) level_num=2 ;;
  esac

  (( level_num > _LOG_LEVEL )) && return 0

  local level_tag
  level_tag=$(echo "$level" | tr '[:lower:]' '[:upper:]')

  echo "[$(date '+%Y-%m-%d %H:%M:%S')] [$level_tag] [$tag] $msg"
}

# ---------------------------------------------------------------------------
# Auth
# ---------------------------------------------------------------------------

# Load the login state and set _AUTH_WAIT to the seconds before the next permitted
# login request. The file shares the state with command substitutions. The memory
# copy is the only valid one after a write failure.
_api_auth_read_state() {
  local now next="" delay="" good="" logged="" denied=""
  if (( _AUTH_UNSAVED == 0 )) && [[ -f "$_COOKIE_TEMP.wait" && -s "$_COOKIE_TEMP.wait" ]]; then
    read -r next delay good logged denied < "$_COOKIE_TEMP.wait" || true
    if [[ "$next" =~ ^[0-9]+$ && "$delay" =~ ^[0-9]+$ && "$good" =~ ^[0-9]+$ && "$logged" =~ ^[0-9]+$ ]]; then
      _AUTH_NEXT=$next; _AUTH_DELAY=$delay; _AUTH_GOOD_AT=$good; _AUTH_LOG_AT=$logged; _AUTH_DENIED=$denied
    fi
  fi
  _AUTH_WAIT=0
  printf -v now '%(%s)T' -1
  # A remainder longer than the delay means that the clock stepped back.
  if (( _AUTH_NEXT > now && _AUTH_NEXT - now <= _AUTH_DELAY )); then _AUTH_WAIT=$(( _AUTH_NEXT - now )); fi
}

# Returns 1 if only this process has the state.
_api_auth_store_state() {
  if ( umask 077; printf '%s %s %s %s %s\n' "$_AUTH_NEXT" "$_AUTH_DELAY" "$_AUTH_GOOD_AT" "$_AUTH_LOG_AT" "$_AUTH_DENIED" > "$_COOKIE_TEMP.wait" ) 2>/dev/null; then
    _AUTH_UNSAVED=0
    return 0
  fi
  _AUTH_UNSAVED=1
  return 1
}

# Protect counts the logins of each user, and it rejected the sixth login in
# 4 seconds. This limit is lower, so that other clients of the user can log in.
LOGIN_LIMIT=4
LOGIN_LIMIT_SECONDS=60
# curl stops a login request after this time.
LOGIN_MAX_SECONDS=10

# Take a slot for one login request from the limit that all processes on this
# host share. Returns 1 if no slot is free, with the seconds to the next one in
# _LOGIN_SLOT_WAIT. Returns 2 if the lock or the ledger is not usable.
_api_login_slot() { _api_login_lock reserve; }

# Write the time at which the request returned. If this fails, the reservation
# stays and blocks its slot for longer.
_api_login_finish() { _api_login_lock finish; }

_api_login_lock() {
  local lock_fd rc=0
  [[ -d "$LOGIN_LIMIT_DIR" ]] || ( umask 022; mkdir -p "$LOGIN_LIMIT_DIR" ) 2>/dev/null || return 2
  { exec {lock_fd}>>"$LOGIN_LIMIT_DIR/login.lock"; } 2>/dev/null || return 2
  # A holder needs only milliseconds. The timeout is for a holder that stopped.
  if flock -w 2 "$lock_fd" 2>/dev/null; then _api_login_ledger "$1" || rc=$?; else rc=2; fi
  exec {lock_fd}>&-
  return "$rc"
}

# The caller holds the lock. Argument: reserve or finish.
# The ledger has one line for each request, with the uptime in seconds. A step of
# the wall clock does not change the uptime, and a boot clears /run.
#   pending TIME PID  a reservation. Protect can get the request until curl stops
#                     it, so the line also counts for LOGIN_MAX_SECONDS.
#   TIME              the return of a request, which is not before Protect got it.
_api_login_ledger() {
  local ledger="$LOGIN_LIMIT_DIR/logins" now line time keep free=0
  local row='^(pending )?(0|[1-9][0-9]{0,11})( [0-9]+)?$'
  local -a lines=() used=()
  if [[ -e "$ledger" ]]; then
    [[ -f "$ledger" ]] || return 2
    { mapfile -t lines < "$ledger"; } 2>/dev/null || return 2
  fi
  { read -r now _ < "$UPTIME_FILE"; } 2>/dev/null || return 2
  now=${now%%.*}
  [[ "$now" =~ ^(0|[1-9][0-9]{0,11})$ ]] || return 2
  for line in "${lines[@]}"; do
    [[ "$line" =~ $row ]] || continue
    if [[ "$1" == finish && "$line" == "$_LOGIN_PENDING" ]]; then _LOGIN_PENDING=""; continue; fi
    time=${BASH_REMATCH[2]} keep=$LOGIN_LIMIT_SECONDS
    [[ "$line" != pending* ]] || keep=$(( LOGIN_LIMIT_SECONDS + LOGIN_MAX_SECONDS ))
    # A time later than the uptime is from a different boot.
    (( time <= now && now - time <= keep )) || continue
    used+=("$line")
    # Times are in whole seconds, so a slot is free only after the full window.
    time=$(( time + keep + 1 ))
    if (( free == 0 || time < free )); then free=$time; fi
  done
  if [[ "$1" == finish ]]; then
    used+=("$now")
  elif (( ${#used[@]} >= LOGIN_LIMIT )); then
    _LOGIN_SLOT_WAIT=$(( free - now ))
    return 1
  else
    _LOGIN_PENDING="pending $now $BASHPID"
    used+=("$_LOGIN_PENDING")
  fi
  # The rename keeps the old requests if the write fails, for example on a full disk.
  if ! { printf '%s\n' "${used[@]}" > "$ledger.tmp" && mv -f "$ledger.tmp" "$ledger"; } 2>/dev/null; then
    rm -f "$ledger.tmp" 2>/dev/null
    return 2
  fi
}

# Write the warning one time for each process. Callers can discard the output of a
# command substitution, so that only leaves the mark file. api_ensure_auth then
# writes the warning in the process itself.
_api_login_limit_warn() {
  [[ "$_LOGIN_LIMIT_WARNED" == 0 && "$BASHPID" == "$_API_OWNER_PID" ]] || return 0
  _LOGIN_LIMIT_WARNED=1
  log "api" "warn" "Cannot use the shared login limit in $LOGIN_LIMIT_DIR — only the login delay of each process applies" >&2
}

# Log in, or return 1 without a request while the delay after a failure runs or
# the shared limit has no free slot. Repeated logins can keep a rate limit
# active, and an activity hold has no other backoff.
api_auth() {
  _LOGIN_SLOT_WAIT=0
  _api_auth_read_state
  if (( _AUTH_WAIT > 0 )); then
    log "api" "debug" "Login delayed after a failure — next attempt in ${_AUTH_WAIT}s"
    return 1
  fi
  local now rc=0 old_delay=$_AUTH_DELAY old_next=$_AUTH_NEXT
  local delay=$(( _AUTH_DELAY > 0 ? _AUTH_DELAY * 2 : 10 ))
  (( delay <= 300 )) || delay=300
  printf -v now '%(%s)T' -1
  # Store the delay before the request, so that a full disk cannot remove the limit.
  _AUTH_DELAY=$delay; _AUTH_NEXT=$(( now + delay ))
  if ! _api_auth_store_state && [[ "$BASHPID" != "$_API_OWNER_PID" ]]; then
    # A command substitution loses its memory copy, so it must not log in.
    log "api" "debug" "Login not sent — cannot store the login delay"
    return 1
  fi
  _api_login || rc=$?
  if (( rc == 2 )); then
    # No login failed, so the delay after a failure must not grow.
    _AUTH_DELAY=$old_delay; _AUTH_NEXT=$old_next; _AUTH_WAIT=$_LOGIN_SLOT_WAIT
    _api_auth_store_state || true
    log "api" "debug" "Login delayed by the shared limit ($LOGIN_LIMIT in ${LOGIN_LIMIT_SECONDS}s) — next free slot in ${_LOGIN_SLOT_WAIT}s"
    return 1
  fi
  if (( rc != 0 )); then
    _LAST_AUTH=0
    printf -v now '%(%s)T' -1
    _AUTH_NEXT=$(( now + delay ))
    _api_auth_store_state || true
    return 1
  fi
  printf -v now '%(%s)T' -1
  _AUTH_NEXT=0; _AUTH_DELAY=0; _AUTH_GOOD_AT=$now
  _api_auth_store_state || true
  _LAST_AUTH=$(date +%s)
  _CONSECUTIVE_FAILURES=0
  log "api" "info" "Authenticated"
}

# Returns 0 if the jar has a cookie. curl also writes a jar without cookies.
_api_jar_has_cookie() {
  local line
  while IFS= read -r line || [[ -n "$line" ]]; do
    # curl puts this prefix before a cookie that scripts cannot read.
    [[ "$line" != '#HttpOnly_'* ]] || return 0
    [[ -z "$line" || "$line" == '#'* ]] || return 0
  done < "$1"
  return 1
}

# Write the new session to separate files. Protect can still accept the old
# session, so a failed login must not remove it. Returns 2 without a request if
# the shared limit has no free slot.
_api_login() {
  local response payload curl_rc=0 token csrf_token slot=0
  ( umask 077; : > "$_COOKIE_TEMP.new" && : > "$_AUTH_HEADERS_TEMP.new" ) || return 1
  : > "$_HEADERS_TEMP"
  payload=$(jq -nc --rawfile u <(printf '%s' "$_USERNAME") --rawfile p <(printf '%s' "$_PASSWORD") \
    '{username:$u, password:$p, rememberMe:true, token:""}') || return 1
  # Take the slot after the setup, so that a login that is not sent does not use one.
  _api_login_slot || slot=$?
  (( slot != 1 )) || return 2
  if (( slot != 0 )); then
    ( umask 077; : > "$_COOKIE_TEMP.nolimit" ) 2>/dev/null || true
    _api_login_limit_warn
  fi
  # curl can replace the cookie file, so the umask also applies to curl.
  response=$(umask 077; curl -q -k --connect-timeout 3 --max-time "$LOGIN_MAX_SECONDS" -D "$_HEADERS_TEMP" -c "$_COOKIE_TEMP.new" -s -X POST \
    -H "Content-Type: application/json" \
    --data-binary @- \
    "$_NVR_ADDRESS/api/auth/login" <<< "$payload") || curl_rc=$?
  # The lock is not held during the request, so other processes do not wait for it.
  (( slot != 0 )) || _api_login_finish || true
  if (( curl_rc != 0 )); then
    log "api" "error" "Auth failed — login request error (curl rc $curl_rc)"
    return 1
  fi

  token=$(printf '%s' "$response" | jq -r '.deviceToken // empty' 2>/dev/null) || token=""
  if [[ -z "$token" ]]; then
    local protocol header_code _ login_http="" http_info=""
    while IFS=$' \t\r' read -r protocol header_code _; do
      if [[ "$protocol" == HTTP/* && "$header_code" =~ ^[0-9]{3}$ ]]; then login_http=$header_code; fi
    done < "$_HEADERS_TEMP"
    [[ -z "$login_http" ]] || http_info=" (HTTP $login_http)"
    if [[ "$login_http" == 429 ]]; then
      log "api" "error" "Auth failed — login rate-limited (HTTP 429)"
    else
      log "api" "error" "Auth failed — no device token in login reply$http_info"
    fi
    return 1
  fi
  csrf_token=$(grep -i 'x-csrf-token:' "$_HEADERS_TEMP" | awk '{print $2}' | tr -d '\r') || true

  if [[ -z "$csrf_token" ]]; then
    log "api" "error" "Auth failed — no CSRF token in login reply"
    return 1
  fi
  if ! _api_jar_has_cookie "$_COOKIE_TEMP.new"; then
    log "api" "error" "Auth failed — no session cookie in login reply"
    return 1
  fi
  if ! printf 'TOKEN: %s\nX-CSRF-Token: %s\n' "$token" "$csrf_token" > "$_AUTH_HEADERS_TEMP.new" ||
      ! mv -f "$_AUTH_HEADERS_TEMP.new" "$_AUTH_HEADERS_TEMP"; then
    log "api" "error" "Auth failed — cannot replace the session files"
    return 1
  fi
  if ! mv -f "$_COOKIE_TEMP.new" "$_COOKIE_TEMP"; then
    # The headers are new and the cookie is old. No session is better than a mixed one.
    : > "$_AUTH_HEADERS_TEMP" || rm -f "$_AUTH_HEADERS_TEMP"
    log "api" "error" "Auth failed — cannot replace the session files"
    return 1
  fi
  _TOKEN=$token; _CSRF_TOKEN=$csrf_token
}

# Set _AUTH_KEY to the endpoint of a request, without the query and preset slot.
_api_auth_key() {
  _AUTH_KEY=${1%%\?*}
  if [[ "$_AUTH_KEY" == */ptz/goto/* ]]; then _AUTH_KEY=${_AUTH_KEY%/*}; fi
}

# Log in again after HTTP 401 or 403, if a new session can help. Returns 1 if
# there is no new session.
# Arguments: method url http_code
# A login that does not correct an endpoint shows that the session is not the
# cause. That endpoint then waits 600 seconds. Other endpoints wait 60 seconds,
# so a session that ends is replaced soon.
_api_reauth() {
  local method=$1 url=$2 code=$3 now interval=60 reason denied
  _api_auth_key "$url"
  _api_auth_read_state
  printf -v now '%(%s)T' -1
  [[ " $_AUTH_DENIED " != *" $_AUTH_KEY "* ]] || interval=600
  if (( _AUTH_WAIT > 0 )); then
    reason="last login failed, next login in ${_AUTH_WAIT}s"
  elif (( now >= _AUTH_GOOD_AT && now - _AUTH_GOOD_AT < interval )); then
    reason="last login was good $(( now - _AUTH_GOOD_AT ))s ago, no new login"
  else
    log "api" "warn" "Auth error on $method $url (HTTP $code) — re-authenticating"
    denied=$_AUTH_DENIED
    if [[ " $_AUTH_DENIED " != *" $_AUTH_KEY "* ]]; then
      _AUTH_DENIED+="${_AUTH_DENIED:+ }$_AUTH_KEY"
      _api_auth_store_state || true
    fi
    api_auth && return 0
    # Without a login request, there is no proof that a login cannot correct
    # this endpoint. The 600-second wait must not start.
    if (( _LOGIN_SLOT_WAIT > 0 )); then
      _AUTH_DENIED=$denied
      _api_auth_store_state || true
    fi
    return 1
  fi
  if (( now - _AUTH_LOG_AT >= 60 || now < _AUTH_LOG_AT )); then
    _AUTH_LOG_AT=$now
    if _api_auth_store_state || [[ "$BASHPID" == "$_API_OWNER_PID" ]]; then
      log "api" "warn" "Auth error on $method $url (HTTP $code) — $reason"
    fi
  fi
  return 1
}

# A good reply shows that the last login corrected this endpoint.
_api_auth_accepted() {
  _api_auth_read_state
  [[ -n "$_AUTH_DENIED" ]] || return 0
  _api_auth_key "$1"
  [[ " $_AUTH_DENIED " == *" $_AUTH_KEY "* ]] || return 0
  local denied=" $_AUTH_DENIED "
  denied=${denied/" $_AUTH_KEY "/ }
  denied=${denied# }
  _AUTH_DENIED=${denied% }
  _api_auth_store_state || true
}

# Wait for a good login. There is no attempt limit: after a power cut, Protect
# can start much later than this service.
api_auth_until_ready() {
  local attempt=0 delay
  until api_auth; do
    # Sleep for the wait itself, so that the next attempt can send a request.
    _api_auth_read_state
    delay=$(( _AUTH_WAIT > 0 ? _AUTH_WAIT : _LOGIN_SLOT_WAIT > 0 ? _LOGIN_SLOT_WAIT : 10 ))
    if (( _LOGIN_SLOT_WAIT > 0 )); then
      # No request was sent, so this is not a failed login.
      log "api" "warn" "The shared login limit has no free slot — retrying in ${delay}s"
    else
      attempt=$(( attempt + 1 ))
      log "api" "warn" "Auth attempt $attempt failed — retrying in ${delay}s"
    fi
    sleep "$delay"
  done
}

# Keep the session of this process in memory for a camera process that starts
# next. Files could change while the camera process copies them.
# Side-effect: sets _LAST_AUTH of this process to the time of the last good login,
# but not after a failed login. This changes the time of the next renewal.
api_save_session() {
  _api_auth_read_state
  _SESSION_GOOD_AT=$_AUTH_GOOD_AT
  # A login in a command substitution cannot set _LAST_AUTH in this process.
  # After a failed login, _LAST_AUTH must stay 0, so that this process tries again.
  (( _AUTH_DELAY > 0 )) || _LAST_AUTH=$_AUTH_GOOD_AT
  _api_read_file _SESSION_COOKIE "$_COOKIE_TEMP"
  _api_read_file _SESSION_HEADERS "$_AUTH_HEADERS_TEMP"
}

# Set a variable to the content of a file, or to empty if the file is not readable.
# With "set -e", Bash 5.2.37 exits for $(< file) on a missing file, also before "||".
# The main process would then stop for a lost session file.
# Arguments: variable file
_api_read_file() {
  local content=""
  { IFS= read -r -d '' content < "$2"; } 2>/dev/null || true
  while [[ "$content" == *$'\n' ]]; do content=${content%$'\n'}; done
  printf -v "$1" '%s' "$content"
}

# Start this process with the saved session, in its own files from api_init.
# Returns 1 if the session is not complete, and then this process must log in.
# The renewal time and the 60-second limit apply to the age of the session.
api_use_session() {
  local headers=$'^TOKEN: [^[:space:]]+\nX-CSRF-Token: [^[:space:]]+$'
  if [[ "$_SESSION_HEADERS" =~ $headers ]] &&
      { printf '%s\n' "$_SESSION_COOKIE" > "$_COOKIE_TEMP"; } 2>/dev/null &&
      _api_jar_has_cookie "$_COOKIE_TEMP" &&
      { printf '%s\n' "$_SESSION_HEADERS" > "$_AUTH_HEADERS_TEMP"; } 2>/dev/null; then
    _AUTH_GOOD_AT=$_SESSION_GOOD_AT; _LAST_AUTH=$_SESSION_GOOD_AT
    log "api" "info" "Started with a copy of the main session"
    return 0
  fi
  # A session with only one of its parts must not stay.
  { : > "$_COOKIE_TEMP"; : > "$_AUTH_HEADERS_TEMP"; } 2>/dev/null || true
  log "api" "warn" "No usable copy of the main session — this process logs in"
  return 1
}

api_ensure_auth() {
  [[ ! -e "$_COOKIE_TEMP.nolimit" ]] || _api_login_limit_warn
  local now; now=$(date +%s)
  if (( now - _LAST_AUTH >= _REAUTH_SECONDS )); then
    api_auth
  fi
}

# ---------------------------------------------------------------------------
# Camera lease
# ---------------------------------------------------------------------------

# lease.sh gives the camera to an external tracker for some seconds. These
# functions are here and not in lease.sh, because an installer of an older version
# does not install lease.sh, and patrol must also start then.
#
# LEASE_DIR has these files for each camera:
#   ID       seq=N expires=UPTIME_MS owner=NAME
#   ID.seq   the last sequence number
#   ID.end   seq=N ended=UPTIME_MS, when a lease ended before its expiry
#   ID.wall  seq=N offset=MS bound=WALL_MS. The offset is the largest wall time minus
#            uptime in lease N. The bound is the latest wall time that an event of an
#            earlier lease can have. It never goes down.
#   ID.lock  the lock for each write to the camera and to these files
# A new lease writes ID before ID.seq. Thus a reader without the lock must read
# ID.seq first, or it can see a new number with no lease.
LEASE_MAX_MS=15000
_LEASE_FD=""
_LEASE_NOW_MS=0
_LEASE_SEQ=""
_LEASE_EXPIRES=0
_LEASE_OWNER=""
_LEASE_LEFT_MS=0
_LEASE_LAST_SEQ=""
_LEASE_ENDED_MS=0
_LEASE_OFFSET=0
_LEASE_EVENT_BOUND=0
_WALL_SEQ=""
_WALL_OFFSET=0
_WALL_BOUND=0
_MANUAL_UNTIL=0
_MANUAL_LEFT_MS=0
_MANUAL_WARNED=0
# Protect changes ptz.recentMoveAutoTrackResumeAtTs when a person moves the camera.
# The times are uptimes in ms. An empty value is not known.
_LAST_GET_AT=0
_LAST_COMMAND_AT=0
_MOVE_READ_AT=0
_MOVE_VALUE=""
_MOVE_BASELINE=""
# The last lease that the patrol of this process knows. Empty in the main process.
_LEASE_SEEN=""

# Set _LEASE_NOW_MS. Uptime does not change with a step of the wall clock.
_lease_uptime() {
  local up=""
  _LEASE_NOW_MS=0
  { read -r up _ < "$UPTIME_FILE"; } 2>/dev/null || true
  [[ "$up" =~ ^([0-9]{1,11})(\.([0-9]+))?$ ]] || return 1
  local fraction="${BASH_REMATCH[3]}000"
  _LEASE_NOW_MS=$(( 10#${BASH_REMATCH[1]} * 1000 + 10#${fraction:0:3} ))
}

# Set _LEASE_OFFSET to wall time minus uptime, in ms. Call _lease_uptime first. The
# wall time has whole seconds, so the added second makes this an upper bound.
_lease_wall_offset() {
  local wall
  printf -v wall '%(%s)T' -1
  _LEASE_OFFSET=$(( (wall + 1) * 1000 - _LEASE_NOW_MS ))
}

# Make a private directory. Other users read a different directory in its parent,
# so the parent must not be private. A different process can make the directory first.
_lease_make_dir() (
  umask 022
  mkdir -p "${1%/*}" || exit 1
  umask 077
  mkdir "$1" || [[ -d "$1" ]]
) 2>/dev/null

# lease.sh gives no lease for an id of a different form.
_lease_eligible() { [[ "$1" =~ ^[0-9a-f]{24}$ ]]; }

# Returns 1 if a different process keeps the lock. Returns 2 for an id that cannot
# have a lease. Returns 3 for all other errors. An error in this process is no proof
# that lease.sh cannot make the directory or get the lock.
lease_lock() {
  local cam_id=$1 wait_s=$2 rc=0
  _LEASE_FD=""
  # The id becomes a file name.
  [[ "$cam_id" =~ ^[A-Za-z0-9_-]+$ ]] || return 2
  [[ -d "$LEASE_DIR" ]] || _lease_make_dir "$LEASE_DIR" || return 3
  [[ -e "$LEASE_DIR/$cam_id.lock" ]] || ( umask 077; : >> "$LEASE_DIR/$cam_id.lock" ) 2>/dev/null || return 3
  { exec {_LEASE_FD}>>"$LEASE_DIR/$cam_id.lock"; } 2>/dev/null || { _LEASE_FD=""; return 3; }
  flock -w "$wait_s" "$_LEASE_FD" 2>/dev/null || rc=$?
  (( rc != 0 )) || return 0
  lease_unlock
  (( rc == 1 )) || return 3
  return 1
}

lease_unlock() {
  [[ -n "$_LEASE_FD" ]] || return 0
  exec {_LEASE_FD}>&-
  _LEASE_FD=""
}

# Set _LEASE_LAST_SEQ to the last sequence number, or empty if there is none.
# Returns 1 if the file has content that this process cannot read.
lease_read_last() {
  local line=""
  _LEASE_LAST_SEQ=""
  { read -r line < "$LEASE_DIR/$1.seq"; } 2>/dev/null || true
  [[ -n "$line" || ! -s "$LEASE_DIR/$1.seq" ]] || return 1
  [[ ! "$line" =~ ^[1-9][0-9]{0,14}$ ]] || _LEASE_LAST_SEQ=$line
}

# Returns 0 if the lease of the camera is valid, and 1 if there is no record or the
# lease expired. Returns 2 if this process cannot know that: the record is there but it
# is not readable or not exactly one line of lease.sh, or the uptime is not readable.
# The other _LEASE_ values are also set for a lease that expired. An empty _LEASE_SEQ
# with the result 2 means a damaged record.
lease_active() {
  local record="" form=$'^seq=([1-9][0-9]{0,14}) expires=([1-9][0-9]{0,14}) owner=([A-Za-z0-9._-]{1,32})\n$'
  _LEASE_SEQ=""; _LEASE_EXPIRES=0; _LEASE_OWNER=""; _LEASE_LEFT_MS=0
  # Read the full file. The read is successful only if it finds a NUL byte.
  if { IFS= read -r -d '' record < "$LEASE_DIR/$1"; } 2>/dev/null; then return 2; fi
  if [[ ! "$record" =~ $form ]]; then
    [[ -z "$record" && ! -e "$LEASE_DIR/$1" && ! -L "$LEASE_DIR/$1" ]] || return 2
    return 1
  fi
  _LEASE_SEQ=${BASH_REMATCH[1]}; _LEASE_EXPIRES=${BASH_REMATCH[2]}; _LEASE_OWNER=${BASH_REMATCH[3]}
  _lease_uptime || return 2
  _LEASE_LEFT_MS=$(( _LEASE_EXPIRES - _LEASE_NOW_MS ))
  # lease.sh does not write a longer lease, so this record is damaged.
  if (( _LEASE_LEFT_MS > LEASE_MAX_MS )); then
    _LEASE_SEQ=""
    return 2
  fi
  (( _LEASE_LEFT_MS > 0 )) || return 1
}

# Returns 0 if patrol must wait: the lease is valid, or it can be valid. A lease that
# this patrol saw at its end cannot become valid again.
lease_held() {
  local rc=0
  lease_active "$1" || rc=$?
  (( rc != 0 )) || return 0
  (( rc == 2 )) && [[ -z "$_LEASE_SEQ" || "$_LEASE_SEQ" != "$_LEASE_SEEN" ]]
}

# Returns 0 if patrol must not write: a lease is or can be valid, or a lease came
# after the last one that this patrol knows. In the last case the reason for the write
# is older than the moves of the tracker.
lease_blocks_patrol() {
  lease_read_last "$1" || return 0
  lease_held "$1" && return 0
  [[ -n "$_LEASE_SEEN" && -n "$_LEASE_LAST_SEQ" && "$_LEASE_LAST_SEQ" != "$_LEASE_SEEN" ]]
}

# Set the end of the last lease: _LEASE_ENDED_MS in uptime, and _LEASE_EVENT_BOUND in
# wall time. The two are 0 if there was no lease. An event of the lease can have a time
# from before a step of the wall clock, so the bound uses the largest offset. It is also
# not less than the bound of the earlier leases.
# Returns 1 if the lease is or can be valid, or if the uptime is not readable.
lease_read_end() {
  local line="" rc=0 seq
  _LEASE_ENDED_MS=0; _LEASE_EVENT_BOUND=0
  lease_read_last "$1" || return 1
  lease_active "$1" || rc=$?
  (( rc == 1 )) || return 1
  _lease_read_wall "$1"
  _LEASE_EVENT_BOUND=$_WALL_BOUND
  seq=${_LEASE_SEQ:-$_LEASE_LAST_SEQ}
  [[ -n "$seq" ]] || return 0
  _lease_uptime || return 1
  { read -r line < "$LEASE_DIR/$1.end"; } 2>/dev/null || true
  if [[ -n "$_LEASE_SEQ" ]]; then
    _LEASE_ENDED_MS=$_LEASE_EXPIRES
  elif [[ "$line" =~ ^seq=${seq}\ ended=([1-9][0-9]{0,14})$ ]]; then
    _LEASE_ENDED_MS=${BASH_REMATCH[1]}
  fi
  if (( _LEASE_ENDED_MS == 0 || _LEASE_ENDED_MS > _LEASE_NOW_MS )); then _LEASE_ENDED_MS=$_LEASE_NOW_MS; fi
  _lease_wall_offset
  if [[ "$_WALL_SEQ" != "$seq" ]] || (( _LEASE_OFFSET > _WALL_OFFSET )); then _WALL_OFFSET=$_LEASE_OFFSET; fi
  _WALL_SEQ=$seq
  if (( _LEASE_ENDED_MS + _WALL_OFFSET > _LEASE_EVENT_BOUND )); then _LEASE_EVENT_BOUND=$(( _LEASE_ENDED_MS + _WALL_OFFSET )); fi
}

# Set _WALL_SEQ, _WALL_OFFSET and _WALL_BOUND from the file, or to no value.
_lease_read_wall() {
  local line=""
  _WALL_SEQ=""; _WALL_OFFSET=0; _WALL_BOUND=0
  { read -r line < "$LEASE_DIR/$1.wall"; } 2>/dev/null || true
  [[ "$line" =~ ^seq=([1-9][0-9]{0,14})\ offset=(-?[0-9]{1,15})\ bound=([0-9]{1,16})$ ]] || return 0
  _WALL_SEQ=${BASH_REMATCH[1]}; _WALL_OFFSET=${BASH_REMATCH[2]}; _WALL_BOUND=${BASH_REMATCH[3]}
}

# Mark the last lease as known, with its end. The caller must hold the lock, or a new
# lease can start between the reads. Returns 1, with no change, if patrol must wait.
lease_commit_end() {
  lease_read_end "$1" || return 1
  _LEASE_SEEN=${_LEASE_LAST_SEQ:-${_LEASE_SEQ:-0}}
  # The next patrol process must not calculate a smaller bound after a clock step.
  if (( _LEASE_EVENT_BOUND > _WALL_BOUND )); then
    _lease_store "$LEASE_DIR/$1.wall" "seq=$_WALL_SEQ offset=$_WALL_OFFSET bound=$_LEASE_EVENT_BOUND" || true
  fi
}

# Replace one state file. The rename hides partial content from other readers.
_lease_store() {
  local file=$1 line=$2
  if ( umask 077; printf '%s\n' "$line" > "$file.tmp" && exec mv -f "$file.tmp" "$file" ) 2>/dev/null; then return 0; fi
  rm -f "$file.tmp" 2>/dev/null
  return 1
}

# A command of patrol can also change the move value, up to 3 seconds later.
# Thus the value before the command is not a baseline after it.
_lease_note_command() {
  # Without a time, there is no baseline before the next command.
  if _lease_uptime; then _LAST_COMMAND_AT=$_LEASE_NOW_MS; else _LAST_COMMAND_AT=999999999999999; fi
  _MOVE_BASELINE=""
}

# Use the first value that patrol did not cause as the baseline. A reply without a
# number is no proof, and it is also no baseline.
_lease_note_move() {
  _MOVE_VALUE=""
  [[ "$1" =~ ^[0-9]{1,15}$ ]] || return 0
  _MOVE_VALUE=$1
  if [[ -z "$_MOVE_BASELINE" ]] && (( _MOVE_READ_AT - _LAST_COMMAND_AT >= 3000 )); then _MOVE_BASELINE=$_MOVE_VALUE; fi
}

# The only rule that finds a person behind a manual hold. Without this proof, the
# camera can also have moved by its own tracking, and a lease must then be possible.
lease_person_moved() {
  [[ -n "$_MOVE_BASELINE" && -n "$_MOVE_VALUE" ]] && (( 10#$_MOVE_VALUE > 10#$_MOVE_BASELINE ))
}

# Returns 0 if there is proof that a person controls the camera. A hold with the
# reason drift, or with no reason, is not such a proof. Sets _MANUAL_LEFT_MS.
lease_manual_active() {
  local line=""
  _MANUAL_LEFT_MS=0
  { read -r line < "$MANUAL_DIR/$1"; } 2>/dev/null || true
  [[ "$line" =~ ^expires=([1-9][0-9]{0,14})\ reason=moved$ ]] || return 1
  local expires=${BASH_REMATCH[1]}
  _lease_uptime || return 1
  _MANUAL_LEFT_MS=$(( expires - _LEASE_NOW_MS ))
  (( _MANUAL_LEFT_MS > 0 ))
}

# Tell lease.sh that a manual hold starts or continues. Returns 1 if a lease came
# first: the move was then possibly from the tracker, not from a person. The lock
# makes sure that only one of the two starts. Returns 2 if it cannot write the file.
# The hold then starts or continues, and the caller must try again with the same end.
# Sets _MANUAL_UNTIL to the end of the hold in seconds of uptime. The file has the same
# time. It is -1 if the uptime is not readable, and the caller must then try again.
# Arguments: cam_id cam_name seconds reason (moved|drift) [until]
#   until: keep this end of the hold, and change only the reason
lease_manual_store() {
  local cam_id=$1 rc=0
  _MANUAL_UNTIL=-1
  # Without the lock, the file is still better than none: it stops the tracker.
  lease_lock "$cam_id" 3 || true
  if lease_blocks_patrol "$cam_id"; then
    lease_unlock
    return 1
  fi
  if [[ -n "${5:-}" ]]; then _MANUAL_UNTIL=$5; elif _lease_uptime; then _MANUAL_UNTIL=$(( (_LEASE_NOW_MS + 999) / 1000 + $3 )); fi
  { [[ -d "$MANUAL_DIR" ]] || _lease_make_dir "$MANUAL_DIR"; } &&
    [[ "$cam_id" =~ ^[A-Za-z0-9_-]+$ ]] && (( _MANUAL_UNTIL > 0 )) &&
    _lease_store "$MANUAL_DIR/$cam_id" "expires=$(( _MANUAL_UNTIL * 1000 )) reason=$4" || rc=1
  lease_unlock
  if (( rc != 0 && _MANUAL_WARNED == 0 )); then
    _MANUAL_WARNED=1
    log "$2" "warn" "Cannot write the manual hold to $MANUAL_DIR — a lease can start during this hold"
  fi
  (( rc == 0 )) || return 2
}

lease_manual_clear() { rm -f "$MANUAL_DIR/$1" 2>/dev/null || true; }

# Each write to a camera goes through this function. It keeps the lock of the
# camera during the lease check and the request, and at no other time.
# Arguments: url command...
# Prints the HTTP code, or "leased" if the lease prevented the write.
_api_camera_write() {
  local url=$1 cam_id rc=0 lock_rc=0
  shift
  cam_id=${url#/cameras/}; cam_id=${cam_id%%/*}
  # A request of a different process ends in 10 seconds.
  lease_lock "$cam_id" 12 || lock_rc=$?
  if (( lock_rc == 1 )); then
    printf '000'
    return 1
  fi
  if (( lock_rc == 3 )) && _lease_eligible "$cam_id"; then
    # The caller captures stdout.
    log "$cam_id" "warn" "Cannot lock the camera in $LEASE_DIR — write not sent" >&2
    printf '000'
    return 1
  fi
  # Without the lock, this is an id that lease.sh does not accept.
  if lease_blocks_patrol "$cam_id"; then
    printf 'leased'
  else
    "$@" || rc=$?
  fi
  lease_unlock
  return "$rc"
}

# ---------------------------------------------------------------------------
# HTTP with retry
# ---------------------------------------------------------------------------

# Sets _LAST_HTTP_CODE and _LAST_BODY as side-effects.
# Reuses a persistent temp file (_BODY_TEMP) for the response body — no
# mktemp/rm per call, no leak risk if interrupted.
api_get() {
  # -o writes response body to file; -w prints HTTP code to stdout
  # curl can leave the previous body intact if no response bytes arrive.
  : > "$_BODY_TEMP"
  _LAST_CURL_RC=0
  # An unreadable uptime gives 0, and then this reply is not a baseline.
  _lease_uptime || true
  _LAST_GET_AT=$_LEASE_NOW_MS
  _LAST_HTTP_CODE=$(curl -k --connect-timeout 3 --max-time 10 -s -b "$_COOKIE_TEMP" \
    -H "@$_AUTH_HEADERS_TEMP" \
    -w '%{http_code}' -o "$_BODY_TEMP" \
    "$_NVR_ADDRESS/proxy/protect/api$1") || _LAST_CURL_RC=$?

  if (( _LAST_CURL_RC != 0 )); then
    _LAST_HTTP_CODE=000
    _LAST_BODY=""
    return 0
  fi
  _LAST_HTTP_CODE="${_LAST_HTTP_CODE:-000}"
  _LAST_BODY=$(<"$_BODY_TEMP")
}

api_post() {
  _api_camera_write "$1" curl -k --connect-timeout 3 --max-time 10 -s -o /dev/null -w "%{http_code}" -X POST \
    "$_NVR_ADDRESS/proxy/protect/api$1" \
    -H "@$_AUTH_HEADERS_TEMP" \
    -b "$_COOKIE_TEMP"
}

api_patch() {
  local url=$1 data=$2
  _api_camera_write "$url" curl -k --connect-timeout 3 --max-time 10 -s -o /dev/null -w "%{http_code}" -X PATCH \
    "$_NVR_ADDRESS/proxy/protect/api$url" \
    -H "@$_AUTH_HEADERS_TEMP" \
    --header "Content-Type: application/json" \
    -b "$_COOKIE_TEMP" \
    -d "$data"
}

# Stop a continuous move. A camera that does not move stays where it is.
api_ptz_stop() {
  local url="/cameras/$1/move"
  _api_camera_write "$url" curl -k --connect-timeout 3 --max-time 10 -s -o /dev/null -w "%{http_code}" -X POST \
    "$_NVR_ADDRESS/proxy/protect/api$url" \
    -H "@$_AUTH_HEADERS_TEMP" \
    --header "Content-Type: application/json" \
    -b "$_COOKIE_TEMP" \
    -d '{"type":"continuous","payload":{"x":0,"y":0,"z":0}}'
}

# Call this after each request that turns off auto-tracking, also after one that
# failed: the tracker can be off then. Without a stop, the camera keeps the last speed
# of its tracker for 20 seconds or more. There is no retry, because systemd ends a
# shutdown that takes too long, and the next cameras would then keep their tracking.
# Arguments: cam_id log_tag [log_prefix]
api_stop_after_tracking() {
  local cam_id=$1 tag=$2 prefix=${3:-} code
  code=$(api_ptz_stop "$cam_id") || true
  if [[ "$code" == leased ]]; then
    log "$tag" "info" "${prefix}a lease is valid — camera stop not sent"
    return 0
  fi
  _lease_note_command
  if [[ "$code" == 2?? ]]; then
    log "$tag" "info" "${prefix}Camera stop sent after auto-tracking was turned off (HTTP $code)"
  else
    log "$tag" "warn" "${prefix}Camera stop failed after auto-tracking was turned off (HTTP ${code:-timeout})"
  fi
}

# GET with retry: echoes body on success and returns 0; returns 1 on failure.
# Detects 401/403 and re-authenticates automatically.
# Uses _LAST_BODY / _LAST_HTTP_CODE globals set by api_get() — no subshell.
# Callers capture stdout, so log lines go to stderr. The journal gets the two streams.
api_get_with_retry() {
  local url=$1
  local max_retries=${2:-3}
  local delay=${3:-5}
  local attempt

  for (( attempt = 1; attempt <= max_retries; attempt++ )); do
    api_get "$url"

    case "$_LAST_HTTP_CODE" in
      200)
        # Validate we got valid JSON
        if printf '%s' "$_LAST_BODY" | jq -e '.' >/dev/null 2>&1; then
          _CONSECUTIVE_FAILURES=0
          _api_auth_accepted "$url"
          printf '%s' "$_LAST_BODY"
          return 0
        fi
        log "api" "warn" "GET $url returned 200 but invalid JSON (attempt $attempt/$max_retries)" >&2
        ;;
      401|403)
        _api_reauth GET "$url" "$_LAST_HTTP_CODE" >&2 || break
        ;;
      *)
        log "api" "debug" "GET $url returned HTTP $_LAST_HTTP_CODE curl rc=$_LAST_CURL_RC (attempt $attempt/$max_retries)" >&2
        api_ensure_auth >&2
        ;;
    esac
    sleep "$delay"
  done

  _CONSECUTIVE_FAILURES=$(( _CONSECUTIVE_FAILURES + 1 ))
  return 1
}

# POST with retry: echoes the HTTP status code. Log lines go to stderr.
api_post_with_retry() {
  local url=$1
  local max_retries=${2:-3}
  local delay=${3:-5}
  local attempt code

  for (( attempt = 1; attempt <= max_retries; attempt++ )); do
    code=$(api_post "$url")
    _LAST_HTTP_CODE="$code"
    # Protect can also do a command whose reply did not come.
    [[ "$code" == leased ]] || _lease_note_command
    case "$code" in
      200|204)
        _CONSECUTIVE_FAILURES=0
        _api_auth_accepted "$url"
        echo "$code"
        return 0
        ;;
      leased)
        # The lease is not a failure of Protect, so there is no retry and no backoff.
        echo "$code"
        return 1
        ;;
      401|403)
        _api_reauth POST "$url" "$code" >&2 || break
        ;;
      *)
        log "api" "debug" "POST $url returned HTTP $code (attempt $attempt/$max_retries)" >&2
        ;;
    esac
    sleep "$delay"
  done

  _CONSECUTIVE_FAILURES=$(( _CONSECUTIVE_FAILURES + 1 ))
  echo "$code"
  return 1
}

# Compute backoff delay based on consecutive failure count
api_backoff_delay() {
  local base=${1:-5}
  local max=${2:-120}
  local delay=$(( base * (2 ** (_CONSECUTIVE_FAILURES < 6 ? _CONSECUTIVE_FAILURES : 6)) ))
  (( delay > max )) && delay=$max
  echo "$delay"
}

# ---------------------------------------------------------------------------
# Camera state fetch (shared between tracking and zoom checks)
# ---------------------------------------------------------------------------

# Fetch full camera state JSON once per poll cycle.  Returns 0 on success,
# 1 on failure.  The raw JSON is stored in the global _CACHED_CAM_STATE so
# parse_* helpers and is_tracking can consume it without a second
# HTTP round-trip.
_CACHED_CAM_STATE=""

api_get_camera_state() {
  local cam_id=$1
  _CACHED_CAM_STATE=""
  if ! api_get_with_retry "/cameras/$cam_id" 2 3 >/dev/null; then
    return 1
  fi
  _CACHED_CAM_STATE="$_LAST_BODY"
  _MOVE_READ_AT=$_LAST_GET_AT
  return 0
}

# ---------------------------------------------------------------------------
# Tracking / motion detection
# ---------------------------------------------------------------------------

# Sets _LAST_SMART_EVENT_TYPES to the event types, or empty if no event matches.
api_poll_smart_event() {
  local cam_id=$1 now=$2 start=$3 recent=$4 after=${5:-0}
  _LAST_SMART_EVENT_TYPES=""
  api_get "/events?start=$(( start * 1000 ))&end=$(( now * 1000 ))&types=smartDetectZone&cameras=$cam_id" || return 1
  [[ "$_LAST_HTTP_CODE" == 200 && "$_LAST_CURL_RC" == 0 ]] || return 1
  [[ "$_LAST_BODY" != '[]' ]] || return 0

  _LAST_SMART_EVENT_TYPES=$(jq -rs --arg self "$cam_id" --argjson now "$(( now * 1000 ))" \
    --argjson recent "$(( recent * 1000 ))" --argjson after "$(( after * 1000 ))" '
      if length != 1 then error("invalid events") else .[0] end
      | if type != "array" then error("invalid events") else . end
      | map(select(type == "object" and .camera == $self and has("end"))
        | select(.end == null or ((.end | type) == "number" and .end >= $now - $recent and .end <= $now))
        | select($after == 0 or ((.start | type) == "number" and .start > $after and .start <= $now)))
      | if length == 0 then empty else
          [.[].smartDetectTypes[]? | select(type == "string" and length > 0)] | unique
          | if length == 0 then "unknown" else join(",") end
        end
    ' <<< "$_LAST_BODY" 2>/dev/null)
}

# Returns 0 (true) if camera appears to be tracking or has recent activity.
# Extracts all needed fields in a single jq call to minimise process spawning
# on resource-constrained UniFi hardware.
#
# Arguments:
#   $1  cam_id
#   $2  motion_hold          — seconds to extend detection after lastMotion
#   $3  last_goto_ts         — (optional) epoch when we last sent a goto command
#   $4  settle_seconds       — (optional) settle window after goto
#   $5  pre_fetched_state    — (optional) JSON from api_get_camera_state()
#
# When last_goto_ts and settle_seconds are provided, lastMotion timestamps
# that fall within the settle window after our goto are ignored — the motor
# movement itself triggers the motion sensor, which is not real activity.
#
# Side-effect: sets _LAST_SMART_ACTIVE=1 if smart detection (AI) is active,
#              0 otherwise. Used by dynamic auto-tracking to avoid a second API call.
#              Sets _LAST_TRACKING_ACTIVE to the live auto-tracking state, or 1
#              when the response is unknown so callers preserve the fail-safe.
#              Sets _LAST_ACTIVITY_KNOWN=1 only for a valid CONNECTED response.
_LAST_SMART_ACTIVE=0
_LAST_TRACKING_ACTIVE=1
_LAST_SMART_INFERRED=0
_LAST_ACTIVITY_KNOWN=0
_LAST_CAM_NAME=""

# The last state that Protect gave for the camera of this process, and the uptime
# of its last change and of its last log line. An empty time is not known.
_CAM_STATE=CONNECTED
_CAM_STATE_SINCE=""
_CAM_STATE_LOG_AT=""

# An offline camera gets a poll each few seconds, possibly for days. Log each
# change of state, and then one line each 300 seconds. The times are uptimes,
# because a step of the wall clock could stop the lines for days.
_api_log_camera_state() {
  local tag=$1 state=$2 now="" lasted=""
  [[ "$state" != CONNECTED || "$_CAM_STATE" != CONNECTED ]] || return 0
  { read -r now _ < "$UPTIME_FILE"; } 2>/dev/null || now=""
  now=${now%%.*}
  [[ "$now" =~ ^(0|[1-9][0-9]{0,11})$ ]] || now=""
  [[ -z "$now" || -z "$_CAM_STATE_SINCE" ]] || lasted=" for $(( now - _CAM_STATE_SINCE ))s"
  if [[ "$state" == CONNECTED ]]; then
    log "$tag" "info" "Camera state=CONNECTED again — was $_CAM_STATE$lasted"
  elif [[ "$state" != "$_CAM_STATE" ]]; then
    log "$tag" "warn" "Camera state=$state — treating as active"
  elif [[ -n "$lasted" ]] && (( now - _CAM_STATE_LOG_AT >= 300 )); then
    log "$tag" "warn" "Camera state=$state$lasted — treating as active"
  elif [[ -n "$_CAM_STATE_SINCE" ]]; then
    return 0
  fi
  # If the change had no readable uptime, count from the first one after it.
  [[ "$state" == "$_CAM_STATE" && -n "$_CAM_STATE_SINCE" ]] || _CAM_STATE_SINCE=$now
  _CAM_STATE=$state
  _CAM_STATE_LOG_AT=$now
}

is_tracking() {
  local cam_id=$1 motion_hold=$2
  local last_goto_ts=${3:-0}
  local settle_seconds=${4:-0}
  local state=${5:-}
  local now_s=""
  _LAST_SMART_ACTIVE=0
  _LAST_TRACKING_ACTIVE=1
  _LAST_SMART_INFERRED=0
  _LAST_ACTIVITY_KNOWN=0
  _LAST_CAM_NAME=""
  _MOVE_VALUE=""

  if [[ -z "$state" ]]; then
    if ! api_get_with_retry "/cameras/$cam_id" 2 3 >/dev/null; then
      log "$cam_id" "warn" "Failed to fetch camera state — assuming active (fail-safe)"
      return 0
    fi
    state="$_LAST_BODY"
    _MOVE_READ_AT=$_LAST_GET_AT
  fi

  # Extract all needed fields in one jq invocation (6→1 process spawn)
  local fields
  fields=$(echo "$state" | jq -r '[
    (if (.id // "") == "" then "0" else "1" end),
    (.state // "UNKNOWN"),
    (.isAutoTracking // .isPtzAutoTracking // .isTracking // false),
    (.isSmartDetected // false),
    (if ([.smartDetectSettings.autoTrackingObjectTypes[]?] | length) > 0 then "1" else "0" end),
    (.isMotionDetected // false),
    (.lastMotion // 0),
    (.ptz | if type == "object" then .recentMoveAutoTrackResumeAtTs else null end
      | if type == "number" then floor else "-" end),
    (.name // "")
  ] | @tsv' 2>/dev/null) || {
    log "$cam_id" "warn" "Invalid camera state response — assuming active (fail-safe)"
    return 0
  }

  local response_id_present cam_state tracking smart_detected tracking_capable motion_detected last_motion move_value camera_name
  IFS=$'\t' read -r response_id_present cam_state tracking smart_detected tracking_capable motion_detected last_motion move_value camera_name <<< "$fields"

  # An absent id makes the response unusable even when jq supplied defaults.
  if [[ "$response_id_present" != "1" ]]; then
    log "$cam_id" "warn" "Invalid camera state response — assuming active (fail-safe)"
    return 0
  fi
  _LAST_CAM_NAME=$camera_name
  _lease_note_move "$move_value"

  # Check camera is still connected
  _api_log_camera_state "$cam_id" "$cam_state"
  if [[ "$cam_state" != "CONNECTED" ]]; then
    return 0
  fi
  _LAST_ACTIVITY_KNOWN=1

  # Explicit tracking flag (firmware-dependent, may not exist)
  if [[ "$tracking" == "true" ]]; then
    _LAST_TRACKING_ACTIVE=1
    _LAST_SMART_ACTIVE=1
    return 0
  fi
  _LAST_TRACKING_ACTIVE=0

  if (( ${smart_flag_stale_since:-0} > 0 )); then
    if [[ "$smart_detected" == false ]]; then
      smart_flag_stale_since=0
      smart_latch_poll_failed=0
      log "${camera_name:-$cam_id}" "info" "Protect smart flag cleared"
    elif [[ "$smart_detected" == true ]]; then
      printf -v now_s '%(%s)T' -1
      if (( now_s - smart_latch_check_at >= 10 )); then
        smart_latch_check_at=$now_s
        if api_poll_smart_event "$cam_id" "$now_s" "$smart_flag_stale_since" 30 "$smart_flag_stale_since"; then
          smart_latch_poll_failed=0
          if [[ -n "$_LAST_SMART_EVENT_TYPES" ]]; then
            smart_flag_stale_since=0
            log "${camera_name:-$cam_id}" "info" "New smart event — trusting the smart flag again"
          fi
        else
          if (( smart_latch_poll_failed == 0 )); then
            log "${camera_name:-$cam_id}" "warn" "Smart flag event check failed (HTTP $_LAST_HTTP_CODE, curl rc $_LAST_CURL_RC) — keeping stale flag ignored"
          fi
          smart_latch_poll_failed=1
        fi
      fi
      if (( smart_flag_stale_since > 0 )); then smart_detected=false; fi
    fi
  fi

  # Real-time smart detection boolean (person/vehicle/animal detected now)
  if [[ "$smart_detected" == "true" ]]; then
    _LAST_SMART_ACTIVE=1
    _LAST_SMART_INFERRED=1
    if [[ "$tracking_capable" == "1" ]]; then
      _LAST_TRACKING_ACTIVE=1
    fi
    return 0
  fi

  # Capture time once for both motion checks below (avoid redundant date spawns).
  [[ -n "$now_s" ]] || now_s=$(date +%s)

  # Real-time motion boolean — but ignore if we're still within the settle
  # window after our own goto (motor movement triggers the sensor).
  if [[ "$motion_detected" == "true" ]]; then
    if (( last_goto_ts > 0 && now_s - last_goto_ts < settle_seconds )); then
      log "$cam_id" "debug" "Ignoring isMotionDetected during settle window (motor-induced)"
    else
      return 0
    fi
  fi

  # Fallback: lastMotion timestamp for hold window tail.
  # Skip if lastMotion falls within the settle window after our last goto —
  # the motor physically moving to a preset triggers the motion sensor and
  # updates lastMotion. Without this filter, motion_hold > dwell causes a
  # permanent hold loop because every goto refreshes lastMotion.
  local now_ms=$(( now_s * 1000 ))
  local hold_ms=$(( motion_hold * 1000 ))
  if (( now_ms - last_motion < hold_ms )); then
    # Check if this lastMotion event is just our own motor movement
    if (( last_goto_ts > 0 )); then
      local goto_ms=$(( last_goto_ts * 1000 ))
      local settle_ms=$(( settle_seconds * 1000 ))
      if (( last_motion >= goto_ms && last_motion <= goto_ms + settle_ms )); then
        # lastMotion is within [goto, goto+settle] — motor-induced, ignore
        return 1
      fi
    fi
    return 0
  fi

  return 1
}

# ---------------------------------------------------------------------------
# PTZ position queries (for manual control detection)
# ---------------------------------------------------------------------------

# Get preset positions: returns JSON array [{slot, pan, tilt, zoom}, ...]
api_get_preset_positions() {
  local cam_id=$1
  local raw
  if ! api_get_with_retry "/cameras/$cam_id/ptz/preset" 2 3 >/dev/null; then
    echo "[]"
    return
  fi
  raw="$_LAST_BODY"
  echo "$raw" | jq '[.[] | {slot: .slot, name: .name, pan: .ptz.pan, tilt: .ptz.tilt, zoom: .ptz.zoom}]' 2>/dev/null || echo "[]"
}

# Get live PTZ position (pan/tilt/zoom in steps) from the /ptz/position endpoint.
# Echoes a tab-separated line: pan_steps tilt_steps zoom_steps
# Echoes "-1 -1 -1" on failure.
api_get_ptz_position() {
  local cam_id=$1
  local raw
  if ! api_get_with_retry "/cameras/$cam_id/ptz/position" 2 3 >/dev/null; then
    printf '%s\t%s\t%s\n' -1 -1 -1
    return
  fi
  raw="$_LAST_BODY"
  local fields
  fields=$(echo "$raw" | jq -r '[.steps.pan // -1, .steps.tilt // -1, .steps.zoom // -1] | @tsv' 2>/dev/null) || { echo "-1	-1	-1"; return; }
  echo "$fields"
}

# If the HomeView read has an error, keep the manual-control hold rules.
api_get_ptz_home() {
  local cam_id=$1 fields
  api_get "/cameras/$cam_id/ptz/home" >/dev/null || true
  [[ "$_LAST_HTTP_CODE" == "200" ]] || return 1
  fields=$(printf '%s' "$_LAST_BODY" | jq -r '
    [.ptz.pan // -1, .ptz.tilt // -1, .ptz.zoom // -1] | @tsv
  ' 2>/dev/null) || return 1
  printf '%s\n' "$fields"
}

# Get the expected pan/tilt/zoom (in steps) for a preset slot from cached preset JSON.
# Echoes tab-separated: pan tilt zoom.  Echoes "-1 -1 -1" if slot not found.
get_preset_ptz() {
  local preset_json=$1
  local slot=$2
  local fields
  fields=$(echo "$preset_json" | jq -r --argjson s "$slot" \
    '.[] | select(.slot == $s) | [(.pan // -1), (.tilt // -1), (.zoom // -1)] | @tsv' 2>/dev/null)
  echo "${fields:--1	-1	-1}"
}


