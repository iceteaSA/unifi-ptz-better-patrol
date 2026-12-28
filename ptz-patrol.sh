#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/api.sh"
source "$SCRIPT_DIR/patrol.sh"

# ---------------------------------------------------------------------------
# Graceful shutdown
# ---------------------------------------------------------------------------

_CHILD_PIDS=()
_CAMERA_IDS=()
_DYN_TRACKING_IDS=()
declare -A _PID_TO_CAMERA=()   # Maps PID → camera_id (for pruning dead cameras)
declare -A _CAMERA_NAMES=()
_STATUS_VERSION=""
_SHUTTING_DOWN=0

# Argument: process exit status. Only a requested stop can use 0.
shutdown() {
  # Guard against re-entrancy (EXIT fires again after exit 0)
  (( _SHUTTING_DOWN )) && return
  _SHUTTING_DOWN=1
  local pid cam_id write_code exit_status=${1:-0}

  log "main" "info" "Shutdown requested — stopping all patrols"
  for pid in "${_CHILD_PIDS[@]}"; do
    kill "$pid" 2>/dev/null || true
  done
  wait 2>/dev/null || true

  if [[ ${#_CAMERA_IDS[@]} -gt 0 ]]; then
    api_ensure_auth || true

    # Disable dynamic auto-tracking on cameras that had it enabled
    if [[ ${#_DYN_TRACKING_IDS[@]} -gt 0 ]]; then
      log "main" "info" "Disabling dynamic auto-tracking..."
      for cam_id in "${_DYN_TRACKING_IDS[@]}"; do
        write_code=$(api_patch "/cameras/$cam_id" '{"smartDetectSettings":{"autoTrackingObjectTypes":[]}}') || true
        if [[ "$write_code" == leased ]]; then
          log "main" "warn" "${_CAMERA_NAMES[$cam_id]}: a lease is valid — auto-tracking stays on"
        else
          api_stop_after_tracking "$cam_id" "main" "${_CAMERA_NAMES[$cam_id]}: "
        fi
      done
    fi

    # Optionally send cameras home on shutdown
    local home_on_shutdown
    home_on_shutdown=$(cfg '.defaults.home_on_shutdown // false') || home_on_shutdown=false
    if [[ "$home_on_shutdown" == "true" ]]; then
      log "main" "info" "Sending cameras to home position..."
      for cam_id in "${_CAMERA_IDS[@]}"; do
        write_code=$(api_post "/cameras/$cam_id/ptz/goto/-1") || true
        [[ "$write_code" != leased ]] || log "main" "warn" "${_CAMERA_NAMES[$cam_id]}: a lease is valid — not sent to the home position"
      done
    fi
  fi

  if [[ -n "$_STATUS_WEBHOOK_URL" ]]; then
    local status_now
    # The builtin avoids a date process and gives all cameras one shutdown time.
    printf -v status_now '%(%s)T' -1
    local -a status_pids=()
    for cam_id in "${_CAMERA_IDS[@]}"; do
      (
        api_post_status "$cam_id" "${_CAMERA_NAMES[$cam_id]}" stopped "" "$status_now" "$status_now" "$_STATUS_VERSION" ""
        [[ -z "$_LAST_STATUS_PID" ]] || wait "$_LAST_STATUS_PID" 2>/dev/null || true
      ) &
      status_pids+=("$!")
    done
    # Parallel requests share one five-second curl limit before cleanup kills jobs.
    for pid in "${status_pids[@]}"; do
      wait "$pid" 2>/dev/null || true
    done
  fi

  log "main" "info" "Shutdown complete"
  api_cleanup
  exit "$exit_status"
}

# ---------------------------------------------------------------------------
# Main: init, discover, launch
# ---------------------------------------------------------------------------

# systemd starts this service again after each exit. The wait keeps the restart
# rate low while the configuration cannot work.
exit_slowly() {
  log "main" "error" "$1 — waiting 300s before exit"
  sleep 300
  exit 1
}

api_init || exit_slowly "Cannot initialize"
_STATUS_VERSION=$(get_install_version)
# api_cleanup removes this file.
_DISCOVER_SKIPPED_FILE="$_COOKIE_TEMP.skipped"

# The first upgrade from an older version runs the older installer, which does
# not make the config private. The file holds the NVR password and the webhook
# secret, so the daemon also removes group and other access at each start.
chmod go-rwx "$CONFIG_FILE" 2>/dev/null || true

# Set traps AFTER api_init (which sets its own EXIT trap for cleanup).
# This overrides api_cleanup on EXIT so shutdown() handles everything.
trap 'shutdown 0' SIGTERM SIGINT
# No normal path reaches the end of this script. An EXIT status of 0 means that
# all camera processes ended, so report a failure and let systemd start again.
trap 'exit_rc=$?; shutdown "$(( exit_rc > 0 ? exit_rc : 1 ))"' EXIT

# Check the local configuration before the first login. A value that stops the
# script later would cause one login for each restart.
auto_discover=$(cfg 'if .auto_discover == null then true else .auto_discover end') || auto_discover=""
if [[ "$auto_discover" != "true" ]]; then
  exit_slowly "auto_discover is disabled, enable it in config.json to use patrol"
fi
config_valid=$(cfg '
  (.defaults | type == "object")
  and ((.camera_overrides // {}) | type == "object" and all(.[]; . == null or . == false or type == "object"))
  and ((.reauth_seconds // 3600) | tostring | test("^[0-9]+$"))
  and ((.rediscovery_interval_seconds // 600) | tostring | test("^-?[0-9]+$"))
') || config_valid=false
if [[ "$config_valid" != "true" ]]; then
  exit_slowly "Invalid defaults, camera_overrides, reauth_seconds, or rediscovery_interval_seconds in config.json"
fi

_patrol_prepare_good_moves

api_auth_until_ready

log "main" "info" "ptz-patrol $_STATUS_VERSION starting"
log "main" "info" "Discovering PTZ cameras..."
discovery_attempts=0
discovery_delay=10
cameras="[]"
count=0

# No attempt limit: cameras can connect hours after the recorder starts.
while (( count == 0 )); do
  discovery_attempts=$(( discovery_attempts + 1 ))
  cameras=$(discover_ptz_cameras) || cameras="[]"
  count=$(echo "$cameras" | jq 'length' 2>/dev/null) || count=0

  if (( count == 0 )); then
    log "main" "warn" "No PTZ cameras found (attempt $discovery_attempts) — retrying in ${discovery_delay}s"
    sleep "$discovery_delay"
    discovery_delay=$(( discovery_delay * 2 > 300 ? 300 : discovery_delay * 2 ))
  fi
done

log "main" "info" "Found $count PTZ camera(s) — launching patrol loops"
duplicate_groups=$(discover_duplicate_name_groups "$cameras") || duplicate_groups='[]'
duplicate_count=$(echo "$duplicate_groups" | jq 'length' 2>/dev/null) || duplicate_count=0
for (( group_idx = 0; group_idx < duplicate_count; group_idx++ )); do
  duplicate_name=$(echo "$duplicate_groups" | jq -r ".[$group_idx][0].name" 2>/dev/null) || continue
  duplicate_ids=$(echo "$duplicate_groups" | jq -r ".[$group_idx] | map(.id) | join(", ")" 2>/dev/null) || continue
  log "main" "warn" "Cameras $duplicate_ids share the name '$duplicate_name' — logs use '$duplicate_name #<last 6 id chars>'; rename one in Protect"
done

# ---------------------------------------------------------------------------
# Per-camera setup & launch (used by initial discovery and re-discovery)
# ---------------------------------------------------------------------------

# Disable the Protect settings that conflict with patrol.
# Arguments: cam_id cam_name camera_json dynamic_tracking
# Returns 3 if a lease prevented a request. Do the setup again after the lease.
setup_camera() {
  local cam_id=$1 cam_name=$2 cam_json=$3 dyn_tracking=$4

  # Disable return-to-home if enabled (interferes with patrol positioning)
  local return_home_ms; return_home_ms=$(echo "$cam_json" | jq -r '.return_home_ms // "null"')
  if [[ "$return_home_ms" != "null" ]]; then
    local setup_code
    setup_code=$(api_patch "/cameras/$cam_id" '{"ptz":{"returnHomeAfterInactivityMs":null}}') || true
    [[ "$setup_code" != leased ]] || return 3
    if [[ "$setup_code" == "200" ]]; then
      log "main" "info" "$cam_name: disabled auto return-to-home (was ${return_home_ms}ms)"
    else
      log "main" "warn" "$cam_name: failed to disable auto return-to-home (HTTP ${setup_code:-timeout})"
    fi
  fi

  # Stop active built-in patrol if running (conflicts with our patrol)
  local active_patrol; active_patrol=$(echo "$cam_json" | jq -r '.active_patrol_slot // "null"')
  if [[ "$active_patrol" != "null" ]]; then
    local setup_code
    setup_code=$(api_post "/cameras/$cam_id/ptz/patrol/stop") || true
    [[ "$setup_code" != leased ]] || return 3
    if [[ "$setup_code" == "200" || "$setup_code" == "204" ]]; then
      log "main" "info" "$cam_name: stopped built-in patrol (was slot $active_patrol)"
    else
      log "main" "warn" "$cam_name: failed to stop built-in patrol (HTTP ${setup_code:-timeout})"
    fi
  fi

  # Disable auto-tracking on startup if dynamic tracking is configured
  # (it will be re-enabled dynamically when smart detections occur)
  if [[ "$dyn_tracking" == "true" ]]; then
    local current_types; current_types=$(echo "$cam_json" | jq -c '.auto_tracking_types // []')
    if [[ "$current_types" != "[]" ]]; then
      local setup_code
      setup_code=$(api_patch "/cameras/$cam_id" '{"smartDetectSettings":{"autoTrackingObjectTypes":[]}}') || true
      [[ "$setup_code" != leased ]] || return 3
      if [[ "$setup_code" == "200" ]]; then
        log "main" "info" "$cam_name: disabled auto-tracking for dynamic mode (was $current_types)"
      else
        log "main" "warn" "$cam_name: failed to disable auto-tracking (HTTP ${setup_code:-timeout})"
      fi
      api_stop_after_tracking "$cam_id" "main" "$cam_name: "
    fi
  fi
}

# Set up a single camera and launch its patrol subprocess.
# Skips cameras that are already being patrolled or disabled in config.
# Arguments: cameras_json index
#   cameras_json: full JSON array from discover_ptz_cameras()
#   index:        0-based index into that array
launch_patrol_for_camera() {
  local cameras_json=$1
  local idx=$2

  local cam_id; cam_id=$(echo "$cameras_json" | jq -r ".[$idx].id")
  local cam_name; cam_name=$(echo "$cameras_json" | jq -r ".[$idx].name")
  local cam_json; cam_json=$(echo "$cameras_json" | jq -c ".[$idx]")
  local id_suffix
  id_suffix=$(discover_id_suffix "$cameras_json" "$cam_id") || id_suffix=""

  # Already patrolling this camera — skip
  local existing
  for existing in "${_CAMERA_IDS[@]}"; do
    if [[ "$existing" == "$cam_id" ]]; then
      return 0
    fi
  done

  # Skip cameras disabled in config
  local cam_config; cam_config=$(get_camera_config "$cam_id")
  # jq's // treats false as missing, so `.enabled // true` cannot read false.
  local enabled; enabled=$(echo "$cam_config" | jq -r 'if .enabled == null then true else .enabled end')
  if [[ "$enabled" == "false" ]]; then
    log "main" "info" "$cam_name: disabled in config — skipping"
    return 0
  fi

  _CAMERA_IDS+=("$cam_id")
  _CAMERA_NAMES["$cam_id"]=$cam_name

  local dyn_tracking; dyn_tracking=$(echo "$cam_config" | jq -r '.dynamic_auto_tracking // false')
  if [[ "$dyn_tracking" == "true" ]]; then _DYN_TRACKING_IDS+=("$cam_id"); fi
  local setup_rc=0
  setup_camera "$cam_id" "$cam_name" "$cam_json" "$dyn_tracking" || setup_rc=$?

  # Protect limits the logins of a user, so a camera process does not log in at
  # its start. It gets a copy of the session that read the camera list.
  api_save_session

  # Each camera gets its own subshell with independent auth and temp files.
  # The restart wrapper ensures a single API error doesn't permanently kill
  # a camera's patrol — it just restarts after a delay.
  (
    # Fresh init for this subprocess (own cookie jar and auth headers)
    api_init
    api_use_session || api_auth_until_ready

    # The main process must not wait for the lease of one camera.
    while (( setup_rc == 3 )); do
      setup_rc=0
      _patrol_lease_wait || true
      setup_camera "$cam_id" "$cam_name" "$cam_json" "$dyn_tracking" || setup_rc=$?
    done

    while true; do
      rc=0
      patrol_camera "$cam_id" "$cam_name" "$cam_json" "$id_suffix" || rc=$?

      if (( rc == 2 )); then
        # Permanent condition (e.g. no presets) — retry infrequently
        log "$cam_name" "warn" "No presets — will re-check in 5 minutes"
        sleep 300
        cam_json=""  # Clear stale discovery data so next call fetches fresh presets
      else
        log "$cam_name" "warn" "Patrol loop exited — restarting in 10s"
        sleep 10
      fi
      # A failed login must not end this process. patrol_camera tries again.
      api_ensure_auth || true
    done
  ) &
  _CHILD_PIDS+=("$!")
  _PID_TO_CAMERA[$!]="$cam_id"
  log "main" "info" "$cam_name: patrol launched (PID $!)"
}

# ---------------------------------------------------------------------------
# Initial discovery & launch
# ---------------------------------------------------------------------------

for (( i = 0; i < count; i++ )); do
  launch_patrol_for_camera "$cameras" "$i"
done

# ---------------------------------------------------------------------------
# Re-discovery loop: detect new cameras without requiring a service restart
# ---------------------------------------------------------------------------

rediscovery_interval=$(cfg '.rediscovery_interval_seconds // 600')

if (( rediscovery_interval > 0 )); then
  log "main" "info" "Re-discovery enabled (every ${rediscovery_interval}s)"

  while true; do
    sleep "$rediscovery_interval"

    # Prune dead child PIDs, reap zombies, and remove their camera IDs
    # so re-discovery can relaunch them
    _LIVE_PIDS=()
    for pid in "${_CHILD_PIDS[@]}"; do
      if kill -0 "$pid" 2>/dev/null; then
        _LIVE_PIDS+=("$pid")
      else
        wait "$pid" 2>/dev/null || true  # reap zombie
        # Remove the dead camera from _CAMERA_IDS so it can be relaunched
        dead_cam="${_PID_TO_CAMERA[$pid]:-}"
        if [[ -n "$dead_cam" ]]; then
          _KEEP_CAMS=()
          for cid in "${_CAMERA_IDS[@]}"; do
            [[ "$cid" != "$dead_cam" ]] && _KEEP_CAMS+=("$cid")
          done
          _CAMERA_IDS=("${_KEEP_CAMS[@]}")
          unset "_PID_TO_CAMERA[$pid]"
          log "main" "warn" "Camera $dead_cam subprocess (PID $pid) exited — will relaunch on next discovery"
        fi
      fi
    done
    _CHILD_PIDS=("${_LIVE_PIDS[@]}")

    # Protect can still accept the old session after a failed login. Discovery
    # must also run then, because it starts dead camera processes again.
    api_ensure_auth || true

    log "main" "debug" "Re-discovering PTZ cameras..."
    new_cameras=$(discover_ptz_cameras) || continue
    new_count=$(echo "$new_cameras" | jq 'length')

    for (( i = 0; i < new_count; i++ )); do
      launch_patrol_for_camera "$new_cameras" "$i"
    done
  done
else
  if (( ${#_CHILD_PIDS[@]} == 0 )); then
    # An exit would only cause a restart and one more login each time.
    log "main" "warn" "No camera to patrol and re-discovery is off — idle until the next service restart"
    while true; do sleep 300; done
  fi
  # No re-discovery — just wait for children (shutdown trap handles SIGTERM)
  wait
  exit_slowly "All camera processes ended"
fi
