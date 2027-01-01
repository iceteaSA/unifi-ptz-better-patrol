#!/bin/bash
# Sourced by ptz-patrol.sh — provides the per-camera patrol loop.

SCRIPT_DIR="${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
source "$SCRIPT_DIR/api.sh"
source "$SCRIPT_DIR/discover.sh"

# One file for each camera, for a watch outside of this service.
GOOD_MOVE_DIR="${GOOD_MOVE_DIR:-/run/ptz-patrol/last-good-move}"
_GOOD_MOVE_WARNED_AT=0

# ---------------------------------------------------------------------------
# Last good move
# ---------------------------------------------------------------------------

# Make the directory and remove temp files from an interrupted write. Keep the
# camera files: their old times tell the watch how long a camera did not move.
_patrol_prepare_good_moves() {
  if ! ( umask 022; mkdir -p "$GOOD_MOVE_DIR" && chmod 0755 "$GOOD_MOVE_DIR" ) 2>/dev/null; then
    log "main" "warn" "Cannot create the last-good-move directory $GOOD_MOVE_DIR — patrol continues without it"
    return 0
  fi
  rm -f "$GOOD_MOVE_DIR"/.tmp-* 2>/dev/null || true
}

# TZ is local to this function, because log times use the zone of the recorder.
_patrol_utc_time() {
  local -x TZ=UTC0
  printf -v "$1" '%(%Y-%m-%dT%H:%M:%SZ)T' "$2"
}

# Arguments: slot confirmed (position|http). Reads cam_id and cam_name from the
# caller. Always returns 0: a write failure must not change the patrol.
_patrol_record_good_move() {
  local slot=$1 confirmed=$2 now utc name temp
  printf -v now '%(%s)T' -1
  _patrol_utc_time utc "$now"
  name=${cam_name//[[:cntrl:]]/ }
  # The id comes from Protect and becomes a file name.
  if [[ "$cam_id" =~ ^[A-Za-z0-9_-]+$ ]] && (
    umask 022
    temp="$GOOD_MOVE_DIR/.tmp-$cam_id"
    # exec keeps this to one new process. The rename hides partial content.
    printf '%s %s slot=%s confirmed=%s camera=%s\n' "$now" "$utc" "$slot" "$confirmed" "$name" > "$temp" &&
      exec mv -f "$temp" "$GOOD_MOVE_DIR/$cam_id"
  ) 2>/dev/null; then
    return 0
  fi
  if (( _GOOD_MOVE_WARNED_AT == 0 || now - _GOOD_MOVE_WARNED_AT >= 3600 || now < _GOOD_MOVE_WARNED_AT )); then
    _GOOD_MOVE_WARNED_AT=$now
    log "$cam_name" "warn" "Cannot write the last good move to $GOOD_MOVE_DIR — patrol continues"
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Camera lease
# ---------------------------------------------------------------------------

# Returns 0 if a lease is valid or came after the last one that this patrol knows.
# It does not wait. The caller must go to the top of the main loop, for the gate.
_patrol_lease_changed() { lease_blocks_patrol "$cam_id"; }

# Remember the last lease of an earlier patrol process. A lease that is or can be
# valid now must stay visible to the gate, also if it ends before the first check.
_patrol_lease_init() {
  _LEASE_SEEN=unknown
  # Without the lock, the gate does this before the first write.
  if lease_lock "$cam_id" 3 || ! _lease_eligible "$cam_id"; then
    if lease_commit_end "$cam_id"; then
      lease_ended_at=$_LEASE_ENDED_MS
      lease_event_bound=$_LEASE_EVENT_BOUND
    fi
    lease_unlock
  fi
}

# Wait until no lease is valid. Returns 1 immediately if there was no lease.
# Reads cam_id, cam_name and poll_interval_s from the caller. Sends nothing to the
# camera. Changes _LEASE_SEEN, so the next write is permitted.
_patrol_lease_wait() {
  local logged="" problem warn_in=0 commit_rc lock_rc interval=${poll_interval_s:-5}
  lease_blocks_patrol "$cam_id" || return 1
  while true; do
    problem="Cannot read the lease files"
    if ! lease_held "$cam_id"; then
      lock_rc=0
      lease_lock "$cam_id" 3 || lock_rc=$?
      if (( lock_rc == 0 )) || ! _lease_eligible "$cam_id"; then
        commit_rc=0
        lease_commit_end "$cam_id" || commit_rc=$?
        lease_unlock
        if (( commit_rc == 0 )); then break; fi
      else
        problem="Cannot lock the camera"
      fi
    fi
    if lease_held "$cam_id" && [[ -n "$_LEASE_SEQ" ]]; then
      if [[ "$_LEASE_SEQ" != "$logged" ]]; then
        logged=$_LEASE_SEQ
        log "$cam_name" "info" "lease $_LEASE_SEQ held by $_LEASE_OWNER — patrol paused"
      fi
    elif (( warn_in <= 0 )); then
      # This can continue until a person removes a damaged file.
      warn_in=300
      log "$cam_name" "warn" "$problem in $LEASE_DIR — patrol stays paused"
    fi
    # A camera process can wait before patrol_camera makes the status variables.
    [[ -z "${status_state+x}" ]] || _patrol_status_tick holding_activity
    sleep "$interval"
    warn_in=$(( warn_in - interval ))
    api_ensure_auth || true
  done
  log "$cam_name" "info" "lease $_LEASE_SEEN ended — patrol resumes"
}

# Pause for a lease, and then forget all that patrol knew about the camera before
# it. Returns 0 if there was a lease. The caller must then go to the top of the main
# loop, so that the usual activity check comes before the next goto.
# Writes these variables of patrol_camera through Bash dynamic scope: the target,
# acquisition, cue, nadir, manual-hold and drift state, lease_ended_at and
# lease_event_bound.
_patrol_lease_gate() {
  _patrol_lease_wait || return 1
  # The tracker can have changed the move value.
  _MOVE_BASELINE=""; _MOVE_VALUE=""
  lease_ended_at=$_LEASE_ENDED_MS
  if (( _LEASE_EVENT_BOUND > ${lease_event_bound:-0} )); then lease_event_bound=$_LEASE_EVENT_BOUND; fi
  _LAST_LIVE_POSITION=""; goto_start=""
  expected_pan=-1; expected_tilt=-1; expected_zoom=-1
  last_commanded_slot=-1; step_goto_idx=-1
  status_slot=""
  acquisition_state="none"; acquisition_streak=0
  goto_retry_count=0
  own_event_since=0; own_event_capped=0
  top_drift_attempts=0; top_drift_streak=0; top_previous_drift=0
  cue_pending=-1; cue_in_progress=0; cue_resume=0; cue_no_goto=0; cue_slot=-1
  nadir_event_cutoff=0
  # The cooldown was for a cue that the lease replaced. The event bound rejects the
  # events that cue_seen had.
  local cue_entry
  for cue_entry in "${!cue_until[@]}"; do cue_until[cue_entry]=0; done
  cue_seen=()
  status_idle_state=patrolling; status_cue_camera=""
  if (( external_control_until != 0 )); then lease_manual_clear "$cam_id"; fi
  external_control_until=0; hold_started_at=0; hold_extended=0; manual_pending=0
  hold_home_pan=-1; hold_home_tilt=-1; hold_home_zoom=-1; hold_home_streak=0
  hold_previous_position=()
  # The lease can have prevented the enable request.
  tracking_attempt_at=0
  # The tracker moved the camera away from home, so the pause must start again.
  if [[ "$sched_home" == "true" ]]; then schedule_paused=0; fi
  return 0
}

# ---------------------------------------------------------------------------
# Manual control detection
# ---------------------------------------------------------------------------

# Detect if someone else is controlling the camera (not us).
#
# Require two consecutive reads at the target before treating ordinary drift as
# external control. A position outside the goto's tilt or zoom range is an exception.
#
# Arguments:
#   $1  cam_id
#   $2  cam_name
#   $3  settle_seconds
#   $4  last_goto_ts
#   $5  expected_pan   (steps, -1 = unknown)
#   $6  expected_tilt  (steps, -1 = unknown)
#   $7  expected_zoom  (steps, -1 = unknown)
#   $8  acquisition_state  (acquiring|acquired|none)
#   $9  acquisition_streak (consecutive samples at target)
#   $10 goto_start (pan/tilt/zoom in steps, empty if unknown)
#
# Updates _LAST_LIVE_POSITION and _LAST_LIVE_POSITION_TS in the caller's scope.
# Returns 0 (true) if external control is detected.
is_externally_controlled() {
  local cam_id=$1
  local cam_name=$2
  local settle_seconds=$3
  local last_goto_ts=$4
  local expected_pan=$5
  local expected_tilt=$6
  local expected_zoom=$7
  local acquisition_state=${8:-none}
  local acquisition_streak=${9:-0}
  local goto_start=${10:-}
  _LAST_DRIFT_MAGNITUDE=0
  _LAST_GOTO_FAILED=0
  _LAST_AT_HOMEVIEW=0
  _LAST_HOME_PAN=-1; _LAST_HOME_TILT=-1; _LAST_HOME_ZOOM=-1
  _LAST_ACQUISITION_STATE=$acquisition_state
  _LAST_ACQUISITION_STREAK=$acquisition_streak

  local now; now=$(date +%s)

  # Still in settle window after our last goto — not external
  if (( now - last_goto_ts < settle_seconds )); then
    return 1
  fi

  # Skip if we have no expected position to compare against
  if (( expected_pan < 0 && expected_tilt < 0 && expected_zoom < 0 )); then
    return 1
  fi

  # Fetch live PTZ position (separate lightweight endpoint, not full camera state)
  local live_pan live_tilt live_zoom
  IFS=$'\t' read -r live_pan live_tilt live_zoom <<< "$(api_get_ptz_position "$cam_id")"

  if [[ ! "$live_pan" =~ ^[0-9]+$ || ! "$live_tilt" =~ ^[0-9]+$ || ! "$live_zoom" =~ ^[0-9]+$ ]]; then
    _LAST_LIVE_POSITION=""
    # Failed to read — fail-safe, don't flag as external
    return 1
  fi
  _LAST_LIVE_POSITION="$live_pan/$live_tilt/$live_zoom"
  _LAST_LIVE_POSITION_TS=$now

  # Compare each axis.  Thresholds in motor steps:
  #   pan:  200 steps (~1-2 degrees, depends on model)
  #   tilt: 200 steps
  #   zoom: 30  steps (~3% of 0-1000 range)
  local pan_thresh=200 tilt_thresh=200 zoom_thresh=30
  local pan_diff=0 tilt_diff=0 zoom_diff=0
  local drift_magnitude=0
  local drifted=""
  local target_axes=0
  local at_target=1

  if (( expected_pan >= 0 )); then
    target_axes=$(( target_axes + 1 ))
    pan_diff=$(( live_pan - expected_pan ))
    pan_diff=${pan_diff#-}
    (( pan_diff > drift_magnitude )) && drift_magnitude=$pan_diff
    (( pan_diff > pan_thresh )) && drifted+="pan(${expected_pan}→${live_pan}) "
    (( pan_diff > pan_thresh )) && at_target=0
  fi
  if (( expected_tilt >= 0 )); then
    target_axes=$(( target_axes + 1 ))
    tilt_diff=$(( live_tilt - expected_tilt ))
    tilt_diff=${tilt_diff#-}
    (( tilt_diff > drift_magnitude )) && drift_magnitude=$tilt_diff
    (( tilt_diff > tilt_thresh )) && drifted+="tilt(${expected_tilt}→${live_tilt}) "
    (( tilt_diff > tilt_thresh )) && at_target=0
  fi
  if (( expected_zoom >= 0 )); then
    target_axes=$(( target_axes + 1 ))
    zoom_diff=$(( live_zoom - expected_zoom ))
    zoom_diff=${zoom_diff#-}
    (( zoom_diff > drift_magnitude )) && drift_magnitude=$zoom_diff
    (( zoom_diff > zoom_thresh )) && drifted+="zoom(${expected_zoom}→${live_zoom}) "
    (( zoom_diff > zoom_thresh )) && at_target=0
  fi

  _LAST_DRIFT_MAGNITUDE=$drift_magnitude

  log "$cam_name" "debug" "PTZ check: pan=${live_pan}/${expected_pan} tilt=${live_tilt}/${expected_tilt} zoom=${live_zoom}/${expected_zoom}"

  local at_homeview=0
  if [[ -n "$drifted" ]]; then
    local home_fields home_pan home_tilt home_zoom
    if home_fields=$(api_get_ptz_home "$cam_id"); then
      IFS=$'\t' read -r home_pan home_tilt home_zoom <<< "$home_fields"
      if [[ "$home_pan" =~ ^[0-9]+$ && "$home_tilt" =~ ^[0-9]+$ && "$home_zoom" =~ ^[0-9]+$ ]]; then
        _LAST_HOME_PAN=$home_pan; _LAST_HOME_TILT=$home_tilt; _LAST_HOME_ZOOM=$home_zoom
        pan_diff=$(( live_pan - home_pan )); pan_diff=${pan_diff#-}
        tilt_diff=$(( live_tilt - home_tilt )); tilt_diff=${tilt_diff#-}
        zoom_diff=$(( live_zoom - home_zoom )); zoom_diff=${zoom_diff#-}
        if (( pan_diff <= pan_thresh && tilt_diff <= tilt_thresh && zoom_diff <= zoom_thresh )); then
          at_homeview=1
        fi
      fi
    fi
  fi

  if [[ "$acquisition_state" == "acquiring" ]]; then
    if (( target_axes > 0 && at_target == 1 )); then
      acquisition_streak=$(( acquisition_streak + 1 ))
      if (( acquisition_streak >= 2 )); then
        acquisition_state="acquired"
        log "$cam_name" "debug" "Goto target acquired after ${acquisition_streak} consecutive position reads"
      fi
      _LAST_ACQUISITION_STATE=$acquisition_state
      _LAST_ACQUISITION_STREAK=$acquisition_streak
      return 1
    fi

    _LAST_ACQUISITION_STREAK=0
    local outside_envelope=0 start_pan start_tilt start_zoom
    if (( at_homeview == 0 )) && [[ -n "$goto_start" ]]; then
      IFS=/ read -r start_pan start_tilt start_zoom <<< "$goto_start"
      # Gotos take the direct path. If start and target are more than half a
      # turn (18000 pan steps) apart, the direct path crosses the pan seam, so
      # the linear pan range is not the path and only tilt and zoom are checked.
      if (( (expected_pan >= 0 &&
              start_pan - expected_pan <= 18000 && expected_pan - start_pan <= 18000 &&
              ((live_pan + pan_thresh < start_pan && live_pan + pan_thresh < expected_pan) ||
               (live_pan - pan_thresh > start_pan && live_pan - pan_thresh > expected_pan))) ||
            (expected_tilt >= 0 &&
              ((live_tilt + tilt_thresh < start_tilt && live_tilt + tilt_thresh < expected_tilt) ||
               (live_tilt - tilt_thresh > start_tilt && live_tilt - tilt_thresh > expected_tilt))) ||
            (expected_zoom >= 0 &&
              ((live_zoom + zoom_thresh < start_zoom && live_zoom + zoom_thresh < expected_zoom) ||
               (live_zoom - zoom_thresh > start_zoom && live_zoom - zoom_thresh > expected_zoom))) )); then
        outside_envelope=1
      fi
    fi
    if (( outside_envelope == 0 )); then
      _LAST_GOTO_FAILED=1
      log "$cam_name" "warn" "Goto target not acquired — live pan=$live_pan tilt=$live_tilt zoom=$live_zoom, target pan=$expected_pan tilt=$expected_tilt zoom=$expected_zoom"
      return 1
    fi
    if (( ${_LAST_GOTO_ENVELOPE_WARNED:-0} == 0 )); then
      log "$cam_name" "warn" "Outside goto envelope — live pan=$live_pan tilt=$live_tilt zoom=$live_zoom, start pan=$start_pan tilt=$start_tilt zoom=$start_zoom, target pan=$expected_pan tilt=$expected_tilt zoom=$expected_zoom; patrol will not re-issue"
      _LAST_GOTO_ENVELOPE_WARNED=1
    fi
  fi

  if [[ -n "$drifted" ]]; then
    log "$cam_name" "info" "PTZ drift detected: ${drifted}"
    if (( at_homeview )); then
      log "$cam_name" "info" "Camera returned to its HomeView — not manual control"
      _LAST_AT_HOMEVIEW=1
      return 1
    fi
    return 0
  fi

  return 1
}

# Keep the sample fixed for this goto. Do not use it again after the camera moves.
_patrol_record_goto_start() {
  local age=$(( last_goto_ts - ${_LAST_LIVE_POSITION_TS:-0} ))
  goto_start=""
  if (( age >= 0 && age <= 30 )); then
    goto_start=${_LAST_LIVE_POSITION:-}
  fi
  _LAST_LIVE_POSITION=""
  _LAST_GOTO_ENVELOPE_WARNED=0
}

# Wait for the camera to finish a prior movement before the first patrol goto.
# A bounded startup wait prevents a restart's home command from being mistaken
# for manual control, while the expiry path keeps an unresponsive camera moving.
_patrol_wait_for_camera_settle() {
  local cam_id=$1
  local cam_name=$2
  local max_wait_s=${3:-30}
  local start_ts
  start_ts=$(date +%s)
  local now elapsed
  local previous_pan=-1 previous_tilt=-1 previous_zoom=-1
  local previous_valid=0
  local reason="no successful position reads"
  local pan_thresh=200 tilt_thresh=200 zoom_thresh=30

  while true; do
    if _patrol_lease_changed; then return 1; fi
    local live_pan live_tilt live_zoom
    local had_previous=$previous_valid
    IFS=$'\t' read -r live_pan live_tilt live_zoom <<< "$(api_get_ptz_position "$cam_id")"

    if [[ "$live_pan" == "-1" && "$live_tilt" == "-1" && "$live_zoom" == "-1" ]]; then
      previous_valid=0
      reason="position read failed"
    elif [[ ! "$live_pan" =~ ^[0-9]+$ || ! "$live_tilt" =~ ^[0-9]+$ || ! "$live_zoom" =~ ^[0-9]+$ ]]; then
      previous_valid=0
      reason="malformed position response"
    else
      if (( previous_valid == 1 )); then
        local pan_diff=$(( live_pan - previous_pan ))
        local tilt_diff=$(( live_tilt - previous_tilt ))
        local zoom_diff=$(( live_zoom - previous_zoom ))
        pan_diff=${pan_diff#-}
        tilt_diff=${tilt_diff#-}
        zoom_diff=${zoom_diff#-}
        if (( pan_diff <= pan_thresh && tilt_diff <= tilt_thresh && zoom_diff <= zoom_thresh )); then
          now=$(date +%s)
          elapsed=$(( now - start_ts ))
          _LAST_LIVE_POSITION="$live_pan/$live_tilt/$live_zoom"
          _LAST_LIVE_POSITION_TS=$now
          log "$cam_name" "info" "Camera settled before patrol start after ${elapsed}s"
          return 0
        fi
        reason="position remained in motion"
      fi
      previous_pan=$live_pan
      previous_tilt=$live_tilt
      previous_zoom=$live_zoom
      previous_valid=1
    fi

    now=$(date +%s)
    elapsed=$(( now - start_ts ))
    if (( elapsed >= max_wait_s )); then
      log "$cam_name" "warn" "Camera did not settle within ${max_wait_s}s (${reason}) — starting patrol anyway"
      return 1
    fi

    # The second read is immediate so an already-stationary camera adds no
    # meaningful delay; later movement checks are spaced to bound API load.
    if (( had_previous == 1 || previous_valid == 0 )); then
      sleep 1
    fi
  done
}

# Some firmware omits tracking flags for the PTZ's own smart events.
# Wait here so neither failed-goto caller can advance during that activity.
# Episode state uses caller scope and survives retries until an empty poll.
# Returns 1 after a hold: the position is stale, so the caller checks it again
# before any retry.
_patrol_hold_own_smart_event() {
  local poll_iv=${1:-5} now held=0
  while true; do
    printf -v now '%(%s)T' -1
    if ! api_poll_smart_event "$cam_id" "$now" "$(( now - 120 ))" 10; then
      if (( own_event_poll_failed == 0 )); then
        log "$cam_name" "warn" "Own smart event check failed (HTTP $_LAST_HTTP_CODE, curl rc $_LAST_CURL_RC) — keeping goto retry behaviour"
      fi
      own_event_poll_failed=1
      return "$held"
    fi
    own_event_poll_failed=0
    if [[ -z "$_LAST_SMART_EVENT_TYPES" ]]; then
      own_event_since=0
      own_event_capped=0
      return "$held"
    fi
    printf -v now '%(%s)T' -1
    if (( own_event_since == 0 )); then
      own_event_since=$now
      log "$cam_name" "info" "Goto target not acquired — own smart event ($_LAST_SMART_EVENT_TYPES) open; holding instead of re-issuing"
    fi
    if (( max_smart_wait > 0 && now - own_event_since >= max_smart_wait )); then
      if (( own_event_capped == 0 )); then
        log "$cam_name" "warn" "Max smart wait (${max_smart_wait}s) hit on own smart event — resuming goto retries"
      fi
      own_event_capped=1
      return "$held"
    fi
    held=1
    _patrol_status_tick holding_activity "$now"
    sleep "$poll_iv"
    # The caller checks the position only after the lease gate.
    if _patrol_lease_changed; then return 1; fi
    api_ensure_auth
  done
}

# Re-issue a goto whose target has not been acquired. The retry count is
# caller-scoped so the patrol can advance after the bounded limit instead of
# entering a hold loop.
_patrol_reissue_failed_goto() {
  local cam_id=$1
  local cam_name=$2
  local slot=$3
  local retry_limit=$4

  if (( goto_retry_count >= retry_limit )); then
    log "$cam_name" "warn" "Goto slot $slot still has not taken effect after ${retry_limit} retries — advancing patrol"
    expected_pan=-1; expected_tilt=-1; expected_zoom=-1
    last_commanded_slot=-1
    status_slot=""
    acquisition_state="none"
    acquisition_streak=0
    goto_retry_count=0
    return 1
  fi

  goto_retry_count=$(( goto_retry_count + 1 ))
  local code
  api_post_with_retry "/cameras/$cam_id/ptz/goto/$slot" 2 3 >/dev/null || true
  code="$_LAST_HTTP_CODE"
  case "$code" in
    leased) goto_retry_count=$(( goto_retry_count - 1 )) ;;
    200|204)
      last_goto_ts=$(date +%s)
      _patrol_record_goto_start
      acquisition_state="acquiring"
      acquisition_streak=0
      log "$cam_name" "warn" "Re-issued goto for slot $slot after failed execution (attempt ${goto_retry_count}/${retry_limit}, HTTP $code)"
      ;;
    *)
      log "$cam_name" "warn" "Retry ${goto_retry_count}/${retry_limit} for slot $slot was not accepted (HTTP ${code:-timeout})"
      ;;
  esac
  return 0
}

# ---------------------------------------------------------------------------
# Preset list
# ---------------------------------------------------------------------------

# Read the preset list again. Reads/writes these caller-scope variables directly:
#   cam_id cam_name preset_positions preset_read_at
# Returns 0 only if a position changed. A slot keeps its old position if the reply
# omits it or has no usable coordinates. Without a target, patrol would not find a
# missed goto. A failed read gives an empty list, so it changes nothing.
_patrol_refresh_presets() {
  local fresh merged
  printf -v preset_read_at '%(%s)T' -1
  fresh=$(api_get_preset_positions "$cam_id")
  if [[ "$fresh" != \[* || "$fresh" == '[]' || "$fresh" == "$preset_positions" ]]; then
    return 1
  fi
  merged=$(jq -nc --slurpfile old <(printf '%s' "$preset_positions") --slurpfile new <(printf '%s' "$fresh") '
    def usable: [.pan, .tilt, .zoom] | all(.[]; type == "number" and . >= 0);
    $old[0] as $old | $new[0] as $new
    | [$old[] as $o | first($new[] | select(.slot == $o.slot and usable)) // $o]
      + [$new[] | select(.slot as $slot | all($old[]; .slot != $slot))]
    | if . == $old then empty else . end
  ' 2>/dev/null) || return 1
  [[ -n "$merged" ]] || return 1
  preset_positions=$merged
  log "$cam_name" "info" "Preset list changed in Protect — using the new positions"
}

# Use the cached position of the last goto, if it is not the current target.
# Reads/writes the caller-scope variables of _patrol_refresh_missed_target.
# Returns 0 only if the target changed.
_patrol_adopt_cached_target() {
  local new_pan new_tilt new_zoom
  IFS=$'\t' read -r new_pan new_tilt new_zoom <<< "$(get_preset_ptz "$preset_positions" "$last_commanded_slot")"
  if [[ "$new_pan/$new_tilt/$new_zoom" == "$expected_pan/$expected_tilt/$expected_zoom" ]]; then
    return 1
  fi
  expected_pan=$new_pan; expected_tilt=$new_tilt; expected_zoom=$new_zoom
}

# A missed target can mean that a person saved the preset at a different view.
# Permit one such read in an hour, because most missed gotos have other causes.
# Also reads/writes these caller-scope variables directly:
#   last_commanded_slot expected_pan expected_tilt expected_zoom preset_extra_at
# Returns 0 only if the target of the last goto changed.
_patrol_refresh_missed_target() {
  local now
  (( last_commanded_slot >= 0 )) || return 1
  # The hourly read can occur between a goto and its first position check.
  if _patrol_adopt_cached_target; then return 0; fi
  printf -v now '%(%s)T' -1
  (( now - preset_extra_at >= 3600 )) || return 1
  preset_extra_at=$now
  _patrol_refresh_presets || return 1
  _patrol_adopt_cached_target
}

# ---------------------------------------------------------------------------
# Schedule
# ---------------------------------------------------------------------------

# Parse the optional minute constraint.
# Arguments: camera_config camera_name schedule_set
#   camera_config: Effective camera configuration as JSON.
#   camera_name: Camera name for log messages.
#   schedule_set: 1 when both schedule start and end are set; otherwise 0.
# Sets _PATROL_CONSTRAIN_START, _PATROL_CONSTRAIN_END, and _PATROL_CONSTRAIN_ACTIVE.
# Returns 0 after parsing, including when the constraint is disabled.
_patrol_parse_constrain() {
  local cam_config=$1 cam_name=$2 fields start_token end_token
  local supplied_start supplied_end start_field end_field
  local jq_status=0 schedule_set=${3:-1}
  _PATROL_CONSTRAIN_START=""
  _PATROL_CONSTRAIN_END=""
  _PATROL_CONSTRAIN_ACTIVE=0
  fields=$(printf '%s' "$cam_config" | jq -r '
    def field($name):
      if ((.schedule // {}) | has($name)) then
        (.schedule // {})[$name] as $value
        | if (($value | type) == "number" or ($value | type) == "string")
             and ($value | try tonumber catch null) != null
             and (($value | tonumber) >= 0 and ($value | tonumber) <= 59)
             and (($value | tonumber) == (($value | tonumber) | floor))
          then "V:" + (($value | tonumber | floor) | tostring) + ":" + ($value | tojson)
          else "I:" + ($value | tojson)
          end
      else "A"
      end;
    [field("constrain_start_minute"), field("constrain_end_minute")] | @tsv
  ' 2>/dev/null) || jq_status=$?
  if (( jq_status != 0 )) || [[ -z "$fields" ]]; then
    log "$cam_name" "warn" "Could not read the constrained patrol window from the camera config — constraint disabled"
    return 0
  fi
  IFS=$'\t' read -r start_token end_token <<< "$fields"

  if [[ "$start_token" == "A" && "$end_token" == "A" ]]; then
    return 0
  fi
  if [[ "$schedule_set" != "1" ]]; then
    log "$cam_name" "warn" "Constrained patrol minutes require schedule.start and schedule.end — constraint disabled"
    return 0
  fi

  if [[ "$start_token" == "A" ]]; then
    supplied_start="absent"
  elif [[ "${start_token:0:2}" == "V:" ]]; then
    supplied_start=${start_token#*:*:}
  else
    supplied_start=${start_token#*:}
  fi
  if [[ "$end_token" == "A" ]]; then
    supplied_end="absent"
  elif [[ "${end_token:0:2}" == "V:" ]]; then
    supplied_end=${end_token#*:*:}
  else
    supplied_end=${end_token#*:}
  fi
  start_field=${start_token:0:2}
  end_field=${end_token:0:2}
  if [[ "$start_field" == "V:" && "$end_field" == "V:" ]]; then
    local start_value=${start_token#V:} end_value=${end_token#V:}
    _PATROL_CONSTRAIN_START=${start_value%%:*}
    _PATROL_CONSTRAIN_END=${end_value%%:*}
    if [[ "$_PATROL_CONSTRAIN_START" == "$_PATROL_CONSTRAIN_END" ]]; then
      log "$cam_name" "warn" "Invalid constrained patrol window: start and end values are equal (${supplied_start}, ${supplied_end}) — constraint disabled"
      _PATROL_CONSTRAIN_START=""
      _PATROL_CONSTRAIN_END=""
      return 0
    fi
    _PATROL_CONSTRAIN_ACTIVE=1
    log "$cam_name" "info" "Active constrained patrol period window: ${_PATROL_CONSTRAIN_START} through ${_PATROL_CONSTRAIN_END} minutes past the hour."
    return 0
  fi

  if [[ "$start_field" != "V:" && "$end_field" != "V:" ]]; then
    log "$cam_name" "warn" "Invalid constrained patrol window (${supplied_start}, ${supplied_end}) — both values must be integers from 0 to 59 — constraint disabled"
  elif [[ "$start_field" != "V:" ]]; then
    log "$cam_name" "warn" "Invalid constrained patrol start value (${supplied_start}) — expected an integer from 0 to 59 — constraint disabled"
  else
    log "$cam_name" "warn" "Invalid constrained patrol end value (${supplied_end}) — expected an integer from 0 to 59 — constraint disabled"
  fi
}

_patrol_window_matches_time() {
  local start=$1 end=$2 current=$3
  if [[ "$start" > "$end" ]]; then
    [[ ! "$current" < "$start" || "$current" < "$end" ]]
  else
    [[ ! "$current" < "$start" && "$current" < "$end" ]]
  fi
}

_patrol_window_uses_previous_day() {
  [[ "$1" > "$2" && "$3" < "$2" ]]
}

# Check if the current time falls within a patrol schedule window.
# Arguments: schedule_start schedule_end schedule_days_json schedule_constrain_start_minute schedule_constrain_end_minute
#   schedule_start/end: "HH:MM" strings (24h). Empty = no schedule (always active).
#   schedule_days_json: JSON array of 3-letter day names, e.g. '["mon","tue","wed"]'
#                       Empty or "null" = all days.
#   schedule_constrain_start_minute: Start minute (0-59) for the active patrol sub-window. Empty = no sub-window.
#   schedule_constrain_end_minute: End minute (0-59) for the active patrol sub-window. Empty = no sub-window.
# Returns 0 if patrol should be active, 1 if outside the schedule window.
#
# Day-of-week handling for overnight windows:
#   For "22:00-06:00" on ["mon","tue","wed","thu","fri"]:
#   - Friday 23:00 → check Friday (today) → in list → active
#   - Saturday 01:00 → in early-morning tail, check Friday (yesterday) → in list → active
#   - Saturday 23:00 → check Saturday (today) → not in list → inactive
is_within_schedule() {
  local sched_start=$1 sched_end=$2 sched_days=$3 sched_constrain_start_minute=${4:-} sched_constrain_end_minute=${5:-}

  # No schedule configured — always active
  if [[ -z "$sched_start" || -z "$sched_end" ]]; then
    return 0
  fi

  local now_hhmm; now_hhmm=$(date +%H:%M)
  _patrol_window_matches_time "$sched_start" "$sched_end" "$now_hhmm" || return 1

  # Base-10 parsing keeps minutes 08 and 09 out of octal notation.
  local now_minute; now_minute="$((10#${now_hhmm##*:}))"
  local in_constrain_window=0

  if [[ -n "$sched_constrain_start_minute" && -n "$sched_constrain_end_minute" && "$sched_constrain_start_minute" -ne "$sched_constrain_end_minute" ]]; then
    if (( sched_constrain_start_minute < sched_constrain_end_minute )); then
      if (( now_minute >= sched_constrain_start_minute && now_minute < sched_constrain_end_minute )); then
        in_constrain_window=1
      fi
    else
      # sched_constrain_start_minute > sched_constrain_end_minute indicates a cross-hour sub-window (e.g., 45-15)
      if (( now_minute >= sched_constrain_start_minute || now_minute < sched_constrain_end_minute )); then
        in_constrain_window=1
      fi
    fi
  else
    # No valid sub-window configured, so the entire schedule window is active
    in_constrain_window=1
  fi

  if (( ! in_constrain_window )); then
    return 1
  fi

  # Check day-of-week if days are specified
  if [[ -n "$sched_days" && "$sched_days" != "null" ]]; then
    local check_day
    if _patrol_window_uses_previous_day "$sched_start" "$sched_end" "$now_hhmm"; then
      # Early-morning tail of an overnight window — check yesterday's day
      # because the window started the previous calendar day
      check_day=$(LC_ALL=C date -d "yesterday" +%a 2>/dev/null \
               || LC_ALL=C date -v-1d +%a 2>/dev/null)
    else
      check_day=$(LC_ALL=C date +%a)
    fi
    check_day=$(echo "$check_day" | tr '[:upper:]' '[:lower:]')

    local match; match=$(echo "$sched_days" | jq -r --arg d "$check_day" '[.[] | ascii_downcase] | index($d)')
    if [[ "$match" == "null" ]]; then
      return 1
    fi
  fi

  return 0
}

# The caller keeps only valid orders so that slot boundaries need no JSON reads.
_patrol_parse_orders() {
  local rows row number reason
  if ! rows=$(jq -r --arg camera_path "$path_mode" \
      --slurpfile positions <(printf '%s' "${preset_positions:-[]}") \
      --slurpfile discovery <(printf '%s' "${cam_discovery_json:-\{\}}") '
    def clock: type == "string" and length == 5 and test("^([01][0-9]|2[0-3]):[0-5][0-9]$");
    def integer: type == "number" and floor == .;
    def seconds:
      (if type == "string" then test("^[0-9]+$") else integer end)
      and (tonumber | . >= 1 and . <= 9007199254740991);
    def days:
      type == "array" and all(.[]; type == "string" and length == 3 and
        (ascii_downcase | test("^(mon|tue|wed|thu|fri|sat|sun)$")));
    def invalid($number; $reason): ["invalid", $number, $reason];
    ([$positions[0][].slot, $discovery[0].presets[]?.slot]) as $known
    | if type != "array" then ["invalid-list"] else
      to_entries[] | (.key + 1) as $number | .value
      | if type != "object" then invalid($number; "expected an object")
        elif ((.start | clock) and (.end | clock)) | not then
          invalid($number; "expected start and end in HH:MM")
        elif .start == .end then invalid($number; "start and end are the same")
        elif (.preset_slots | type == "array" and length > 0) | not then
          invalid($number; "preset_slots must be a non-empty array")
        else
          (.preset_slots | map(if integer then floor else . end)) as $slots
          | [$slots[] as $slot | select(($slot | integer and . >= 0 | not) or ($known | index($slot)) == null) | $slot] as $unknown
          | (.path_mode // $camera_path) as $path
          | (if .preset_dwell_seconds == null then {} else .preset_dwell_seconds end) as $dwells
          | if ($unknown | length) > 0 then invalid($number; "unknown preset slot \($unknown[0] | tojson)")
            elif .days != null and (.days | days | not) then invalid($number; "invalid days")
            elif (.path_mode != null and .path_mode != "loop" and .path_mode != "pingpong") then
              invalid($number; "invalid path_mode")
            elif .dwell_seconds != null and (.dwell_seconds | seconds | not) then
              invalid($number; "invalid dwell_seconds")
            elif ($dwells | type == "object" and all(to_entries[];
                .key as $key | (($slots | map(tostring) | index($key)) != null) and (.value | seconds))) | not then
              invalid($number; "invalid preset_dwell_seconds")
            else
              (if (.name | type) == "string" and .name != "" then (.name | gsub("[[:cntrl:]]"; " "))
               else "\(.start)-\(.end)" end) as $order_name
              | (if $path == "pingpong" then $slots + ($slots[1:-1] | reverse) else $slots end) as $route
              | [$number, .start, .end, (if .days == null then "*" else (.days | map(ascii_downcase) | join(",")) end),
                 $order_name, ($route | join(" ")), (.dwell_seconds // "" | if . == "" then . else tonumber | floor end),
                 ($dwells | to_entries | map("\(.key):\(.value | tonumber | floor)") | join(" "))]
            end
        end
      end | map(tostring) | join("\u001f")
  ' <<< "$orders_config"); then
    log "$cam_name" "warn" "Invalid preset_orders: cannot read windows; ignoring"
    return 0
  fi
  while IFS= read -r row; do
    case "$row" in
      invalid-list) log "$cam_name" "warn" "Invalid preset_orders: expected an array; ignoring" ;;
      invalid$'\x1f'*)
        IFS=$'\x1f' read -r _ number reason <<< "$row"
        log "$cam_name" "warn" "Invalid preset_orders window $number: $reason; ignoring" ;;
      ?*) order_rows+=("$row") ;;
    esac
  done <<< "$rows"
}

# Apply a new order only when the next normal goto can run.
_patrol_apply_order() {
  local clock hhmm weekday day row number start end days label route window_dwell dwells
  local selected=0 pair slot_list
  local -a weekdays=(sun mon tue wed thu fri sat sun) dwell_pairs=()
  LC_ALL=C printf -v clock '%(%H:%M %u)T' -1
  read -r hhmm weekday <<< "$clock"
  for row in "${order_rows[@]}"; do
    IFS=$'\x1f' read -r number start end days label route window_dwell dwells <<< "$row"
    _patrol_window_matches_time "$start" "$end" "$hhmm" || continue
    if [[ "$days" != '*' ]]; then
      day=${weekdays[weekday]}
      if _patrol_window_uses_previous_day "$start" "$end" "$hhmm"; then
        day=${weekdays[weekday-1]}
      fi
      [[ ",$days," == *",$day,"* ]] || continue
    fi
    selected=$number
    break
  done
  (( order_current != selected )) || return 0

  # A hold can outlast the schedule window checked at the start of the loop.
  is_within_schedule "$sched_start" "$sched_end" "$sched_days" "$sched_constrain_start_minute" "$sched_constrain_end_minute" || return 1
  order_current=$selected
  order_dwells=()
  order_dwell=""
  if (( selected )); then
    IFS=' ' read -r -a presets <<< "$route"
    order_dwell=$window_dwell
    IFS=' ' read -r -a dwell_pairs <<< "$dwells"
    for pair in "${dwell_pairs[@]}"; do
      order_dwells["${pair%%:*}"]=${pair#*:}
    done
  else
    label=normal
    presets=("${normal_presets[@]}")
  fi
  idx=0
  step_repeated=0
  slot=${presets[0]}
  printf -v slot_list '%s,' "${presets[@]}"
  log "$cam_name" "info" "Patrol order changed to $label (${slot_list%,})"
}

# ---------------------------------------------------------------------------
# Dynamic auto-tracking
# ---------------------------------------------------------------------------

# Enable or disable auto-tracking on a camera via API PATCH.
# Arguments: cam_id cam_name types_json action_label [zoom]
#   types_json: validated object types to enable, '[]' to disable
#   action_label: "enabled" or "disabled" (for logging)
#   zoom: "true", "false" or "null" — sent only when enabling
# A disable request also stops the camera, unless a lease prevented the request.
# Returns 3 without a log line if a lease prevented the request.
set_auto_tracking() {
  local cam_id=$1 cam_name=$2 types_json=$3 action_label=$4
  local zoom=${5:-null} zoom_field=""
  if [[ "$types_json" != "[]" && ( "$zoom" == "true" || "$zoom" == "false" ) ]]; then
    zoom_field=",\"autoTrackingWithZoom\":$zoom"
  fi
  api_ensure_auth
  local code rc=0
  code=$(api_patch "/cameras/$cam_id" \
    "{\"smartDetectSettings\":{\"autoTrackingObjectTypes\":$types_json$zoom_field}}") || true
  if [[ "$code" == "200" ]]; then
    _lease_note_command
    log "$cam_name" "info" "Auto-tracking $action_label ($types_json)"
  elif [[ "$code" == leased ]]; then
    return 3
  else
    log "$cam_name" "warn" "Failed to set auto-tracking (HTTP ${code:-timeout})"
    rc=1
  fi
  [[ "$types_json" != "[]" ]] || api_stop_after_tracking "$cam_id" "$cam_name"
  return "$rc"
}

# Try a failed enable request again, at most once in 60 seconds.
# Argument: current time. Reads/writes these caller-scope variables directly:
#   dyn_tracking tracking_enabled tracking_attempt_at tracking_types_json
#   tracking_with_zoom cam_id cam_name and the sched_* window
_patrol_retry_auto_tracking() {
  local now=$1
  [[ "$dyn_tracking" == "true" ]] || return 0
  # An attempt time in the future means that the clock stepped back.
  (( tracking_enabled == 0 && (now - tracking_attempt_at >= 60 || now < tracking_attempt_at) )) || return 0
  tracking_attempt_at=$now
  # A hold can continue after its schedule window ends.
  is_within_schedule "$sched_start" "$sched_end" "$sched_days" "$sched_constrain_start_minute" "$sched_constrain_end_minute" || return 0
  if set_auto_tracking "$cam_id" "$cam_name" "$tracking_types_json" "enabled" "$tracking_with_zoom"; then
    tracking_enabled=1
  fi
}

# These values use caller scope to prevent poll-time parsing.
# Reads/writes these caller-scope variables directly (not local to this
# function, shared through Bash dynamic scoping):
#   tracking_types_json tracking_types_label tracking_with_zoom
_patrol_parse_tracking_config() {
  local cam_config=$1 cam_discovery_json=$2 cam_name=$3
  local requested vehicle_capable type separator=""
  local -A seen_types=()
  requested=$(jq -c 'if .auto_tracking_object_types == null then ["person"] else .auto_tracking_object_types end' <<< "$cam_config")
  vehicle_capable=$(jq -r '.feature_vehicle_tracking == true' <<< "${cam_discovery_json:-\{\}}")
  tracking_types_json="["
  tracking_types_label=""
  if jq -e 'type == "array"' <<< "$requested" >/dev/null; then
    while IFS= read -r type; do
      case "$type" in
        '"person"') ;;
        '"vehicle"')
          if [[ "$vehicle_capable" != "true" ]]; then
            log "$cam_name" "warn" "Unsupported auto-tracking type $type — ignoring"
            continue
          fi
          ;;
        *)
          log "$cam_name" "warn" "Unknown auto-tracking type $type — ignoring"
          continue
          ;;
      esac
      [[ -z "${seen_types[$type]+x}" ]] || continue
      seen_types["$type"]=1
      tracking_types_json+="$separator$type"
      type=${type#\"}; type=${type%\"}
      tracking_types_label+="$separator$type"
      separator=","
    done < <(jq -c '.[]' <<< "$requested")
  fi
  tracking_types_json+="]"
  if [[ "$tracking_types_json" == "[]" ]]; then
    log "$cam_name" "warn" 'Invalid or empty auto_tracking_object_types — using ["person"]'
    tracking_types_json='["person"]'
    tracking_types_label="person"
  fi
  tracking_with_zoom=$(jq -r 'if .auto_tracking_with_zoom == null then null else .auto_tracking_with_zoom end' <<< "$cam_config")
  case "$tracking_with_zoom" in
    true|false|null) ;;
    *)
      log "$cam_name" "warn" "Invalid auto_tracking_with_zoom — keeping camera setting"
      tracking_with_zoom=null
      ;;
  esac
}

# Cue arrays and the query use caller scope. Parse one time, not at each poll.
# Writes cue_camera_ids, cue_slots, cue_types, cue_holds, cue_cooldowns,
# cue_names, cue_zones, cue_zone_labels, cue_until and cue_query. Reads cam_config and the preset lists.
_patrol_parse_cues() {
  local src slot hold cooldown types name zone zone_id zone_name zone_label zones invalid_zone info=""
  local discovery=${cam_discovery_json:-}
  [[ -n "$discovery" ]] || discovery='{}'
  local -A names=() zone_names=() zone_ids=() zone_labels=() source_ok=()
  local -a requested_zones=()
  while IFS=$'\t' read -r src slot hold cooldown types; do
    case "$src" in
      nadir-invalid)
        log "$cam_name" "warn" "Invalid nadir_handoff — disabling nadir hand-off"
        continue ;;
      nadir)
        nadir_enabled=1; nadir_tilt_min=$slot; nadir_hold=$hold
        continue ;;
      nadir-sector)
        nadir_pan_mins+=("$slot"); nadir_pan_maxs+=("$hold"); nadir_slots+=("$cooldown")
        continue ;;
    esac
    if [[ "$src" == zone ]]; then
      requested_zones+=("$slot")
      continue
    fi
    if [[ "$src" == invalid ]]; then
      log "$cam_name" "warn" "Invalid cues entry $slot — ignoring"
      continue
    fi
    src=${src#camera:}
    if [[ -z "${names[$src]+x}" ]]; then
      name=""
      source_ok["$src"]=0
      api_get "/cameras/$src"
      if [[ "$_LAST_HTTP_CODE" == 200 ]]; then
        # NUL separates records because camera names can contain tabs or newlines.
        {
          if IFS= read -r -d '' name; then source_ok["$src"]=1; fi
          while IFS= read -r -d '' zone_id && IFS= read -r -d '' zone_name && IFS= read -r -d '' zone_label; do
            [[ "$zone_name" == '""' ]] || zone_names["$src:$zone_name"]=$zone_id
            zone_ids["$src:$zone_id"]=$zone_id
            zone_labels["$src:$zone_id"]=$zone_label
          done
        } < <(jq -j '
          (if (.name | type) == "string" then .name else "" end) + "\u0000",
          (.smartDetectZones[]? | select(.id != null)
            | (if (.name | type) == "string" then .name else "" end) as $name
            | (.id | tostring) + "\u0000" + ($name | tojson) + "\u0000" + $name + "\u0000")
        ' <<< "$_LAST_BODY" 2>/dev/null)
      fi
      if [[ -z "$name" ]]; then
        name=$src
        log "$cam_name" "warn" "Cannot resolve cue camera $src — using id"
      fi
      names["$src"]=$name
      cue_query+="&cameras=$src"
    fi
    zones=""; invalid_zone=0
    for zone in "${requested_zones[@]}"; do
      zone_id=${zone_names["$src:$zone"]:-}
      if [[ -z "$zone_id" ]]; then
        zone_name=${zone#\"}; zone_name=${zone_name%\"}
        if [[ "$zone_name" =~ ^[0-9]+$ ]]; then
          zone_id=${zone_ids["$src:$zone_name"]:-}
          if [[ "${source_ok[$src]}" == 0 ]]; then zone_id=$zone_name; fi
        fi
      fi
      if [[ -z "$zone_id" ]]; then
        [[ "$zone" == \"* ]] || zone="\"$zone\""
        log "$cam_name" "warn" "Cue zone $zone not found on ${names[$src]} — ignoring this cue entry"
        invalid_zone=1
        break
      fi
      [[ -n "$zones" ]] || zones=$'\t'
      zones+="$zone_id"$'\t'
      cue_zone_labels["${#cue_slots[@]}:$zone_id"]=${zone_labels["$src:$zone_id"]:-$zone_id}
    done
    requested_zones=()
    (( invalid_zone == 0 )) || continue
    cue_camera_ids+=("$src")
    cue_slots+=("$slot")
    cue_holds+=("$hold")
    cue_cooldowns+=("$cooldown")
    cue_types+=($'\t'"$types"$'\t')
    cue_names+=("${names[$src]}")
    cue_zones+=("$zones")
    cue_until+=(0)
    info+="${info:+, }${names[$src]}→$slot"
  done < <(jq -r --arg self "$cam_id" \
    --slurpfile positions <(printf '%s' "${preset_positions:-[]}") --slurpfile discovery <(printf '%s' "$discovery") '
    def integer: type == "number" and floor == .;
    ([$positions[0][].slot | tostring] + [$discovery[0].presets[]?.slot | tostring]) as $slots
    | (if has("nadir_handoff") then .nadir_handoff
        | if type != "object" then "nadir-invalid" else
          (if has("hold_seconds") then .hold_seconds else 20 end) as $hold
          | if (.tilt_min | integer and . >= 0) and ($hold | integer and . >= 5)
            and (.sectors | if type == "array" then all(.[];
              if type == "object" then
                (.pan_min | integer and . >= 0) and (.pan_max | integer and . >= 0)
                and (.slot | integer) and (.slot as $slot | $slots | index($slot | tostring)) != null
              else false end) else false end)
            then (["nadir", .tilt_min, $hold] | @tsv),
              (.sectors[] | ["nadir-sector", .pan_min, .pan_max, .slot] | @tsv)
            else "nadir-invalid" end
        end else empty end),
      (if .cues == null then [] else .cues end
    | if type != "array" then "invalid\t<array>" else
      to_entries[] | .key as $index | .value
      | if type != "object" then "invalid\t\($index)" else
        (if .types == null then ["person"] else .types end) as $types
        | (if .hold_seconds == null then 30 else .hold_seconds end) as $hold
        | (if .cooldown_seconds == null then 120 else .cooldown_seconds end) as $cooldown
        | . as $cue
        | if ((.camera_id | type) == "string" and (.camera_id | test("^[A-Za-z0-9]{1,64}$")) and .camera_id != $self
            and (.slot | integer) and ($slots | index($cue.slot | tostring)) != null)
          and ($types | type == "array" and length > 0 and all(.[]; type == "string" and length > 0))
          and ($hold | integer and . >= 5) and ($cooldown | integer and . >= 0)
          and (if has("zones") then (.zones | type == "array" and length > 0
            and all(.[]; type == "string" or (integer and . >= 0))) else true end)
          then (.zones[]? | ["zone", tojson] | join("\t")),
            (([("camera:" + .camera_id), (.slot | tostring), ($hold | tostring), ($cooldown | tostring)]
            + ($types | reduce .[] as $t ([]; if index($t) == null then . + [$t] else . end) | map(tojson))) | join("\t"))
          else "invalid\t\($index)" end
      end
    end)
  ' <<< "$cam_config")
  [[ -z "$info" ]] || log "$cam_name" "info" "Cues: $info"
  if (( ${nadir_enabled:-0} )); then
    local nadir_info=""
    (( ${#nadir_slots[@]} > 0 )) || nadir_info=" (logging only)"
    log "$cam_name" "info" "Nadir hand-off: tilt_min=$nadir_tilt_min sectors=${#nadir_slots[@]}$nadir_info"
    if (( ${#nadir_slots[@]} > 0 )); then
      # An internal entry uses the cue goto and resume path, but never polls events.
      nadir_cue_index=${#cue_slots[@]}
      cue_camera_ids+=(""); cue_slots+=(0); cue_types+=(""); cue_zones+=("")
      cue_holds+=("$nadir_hold"); cue_cooldowns+=(0); cue_until+=(0)
      cue_names+=("Nadir hand-off")
    fi
  fi
  return 0
}

# These samples use caller scope and expire with the activity hold. A lease stops the
# samples, and the caller must then call the lease gate.
_patrol_nadir_wait() {
  local fields pan tilt zoom round dp dt dz
  for (( round=0; round<5; round++ )); do
    if _patrol_lease_changed; then return 1; fi
    if (( nadir_home_known == 0 )) && fields=$(api_get_ptz_home "$cam_id"); then
      IFS=$'\t' read -r nadir_home_pan nadir_home_tilt nadir_home_zoom <<< "$fields"
      if [[ "$nadir_home_pan" =~ ^[0-9]+$ && "$nadir_home_tilt" =~ ^[0-9]+$ && "$nadir_home_zoom" =~ ^[0-9]+$ ]]; then
        nadir_home_known=1
      fi
    fi
    sleep 1
    if _patrol_lease_changed; then return 1; fi
    api_get "/cameras/$cam_id/ptz/position" || continue
    [[ "$_LAST_HTTP_CODE" == 200 ]] || continue
    fields=$(jq -ers '
      if length == 1 then .[0].steps else null end
      | [.pan, .tilt, .zoom]
      | if all(.[]; type == "number" and floor == . and . >= 0)
        then @tsv else empty end
    ' <<< "$_LAST_BODY" 2>/dev/null) || continue
    IFS=$'\t' read -r pan tilt zoom <<< "$fields"
    if (( nadir_home_known )); then
      dp=$(( pan - nadir_home_pan )); dt=$(( tilt - nadir_home_tilt )); dz=$(( zoom - nadir_home_zoom ))
      dp=${dp#-}; dt=${dt#-}; dz=${dz#-}
      if (( dp <= 200 && dt <= 200 && dz <= 30 )); then continue; fi
    fi
    nadir_pan=$pan; nadir_tilt=$tilt; nadir_zoom=$zoom
    printf -v nadir_sample_at '%(%s)T' -1
    nadir_ring+=("$nadir_sample_at:$pan/$tilt/$zoom")
    if (( ${#nadir_ring[@]} > 5 )); then nadir_ring=("${nadir_ring[@]:1}"); fi
  done
}

_patrol_nadir_decide() {
  (( nadir_decided == 0 )) || return 1
  nadir_decided=1
  local decision_now age sector lo hi sample sample_at sample_age pan tilt zoom
  local steepest_pan steepest_tilt=-1 steepest_zoom
  printf -v decision_now '%(%s)T' -1
  age=$(( decision_now - nadir_sample_at ))
  if (( _LOG_LEVEL >= 3 )); then log "$cam_name" "debug" "Nadir samples: ${nadir_ring[*]}"; fi
  for sample in "${nadir_ring[@]}"; do
    IFS=':/' read -r sample_at pan tilt zoom <<< "$sample"
    sample_age=$(( decision_now - sample_at ))
    if (( sample_age < 0 || sample_age > 15 )); then continue; fi
    if (( tilt > steepest_tilt || (tilt == steepest_tilt && sample_age <= age) )); then
      steepest_pan=$pan; steepest_tilt=$tilt; steepest_zoom=$zoom; age=$sample_age
    fi
  done
  if (( steepest_tilt < 0 )); then
    log "$cam_name" "debug" "Nadir hand-off skipped: no recent sample (age=${age}s)"
    return 1
  fi
  if (( steepest_tilt < nadir_tilt_min )); then
    log "$cam_name" "debug" "Nadir hand-off skipped: tilt $steepest_tilt below $nadir_tilt_min"
    return 1
  fi
  for (( sector=0; sector<${#nadir_slots[@]}; sector++ )); do
    lo=${nadir_pan_mins[$sector]}; hi=${nadir_pan_maxs[$sector]}
    if (( (lo <= hi && steepest_pan >= lo && steepest_pan <= hi) ||
          (lo > hi && (steepest_pan >= lo || steepest_pan <= hi)) )); then
      cue_pending=$nadir_cue_index
      cue_slots[nadir_cue_index]=${nadir_slots[$sector]}
      cue_matched_at=$decision_now
      cue_no_goto=0
      # Exclude the whole decision second; event starts use milliseconds.
      nadir_event_cutoff=$(( (decision_now + 1) * 1000 ))
      log "$cam_name" "info" "Nadir hand-off: steepest pan $steepest_pan tilt $steepest_tilt zoom $steepest_zoom (${age}s ago) → slot ${nadir_slots[$sector]}"
      return 0
    fi
  done
  log "$cam_name" "info" "Nadir crossing: steepest pan $steepest_pan tilt $steepest_tilt zoom $steepest_zoom (${age}s ago) — no sector; using cues"
  return 1
}

# Cue completion and pending-cue expiry must clear the same caller-scope state.
_patrol_end_cue_hold() {
  cue_in_progress=0
  nadir_event_cutoff=0
  status_idle_state=patrolling
  status_cue_camera=""
  log "$cam_name" "info" "Cue hold ended"
  if [[ "${presets[$idx]}" == "$cue_slot" ]]; then
    log "$cam_name" "debug" "Skipping slot $cue_slot — the cue just held it"
    idx=$(( (idx + 1) % ${#presets[@]} ))
    step_repeated=0
  fi
}

# The two priority passes can reject a pair before the other pass accepts it.
# Emit only the final reason, not an intermediate priority rejection.
_patrol_log_cue_skips() {
  (( _LOG_LEVEL >= 3 )) || return 0
  local key i j
  for key in "${!cue_skip_reasons[@]}"; do
    i=${key%%:*}; j=${key#*:}
    log "$cam_name" "debug" "Cue skip entry=$i (${cue_names[$i]}) reason=${cue_skip_reasons[$key]} ${event_debug[$j]}"
  done
}

# Reads the caller's cue arrays and last_commanded_slot. Writes cue_seen,
# cue_pending, cue_match, cue_matched_at, cue_until and cue_poll_failed.
# A poll error must not hold patrol.
_patrol_poll_cues() {
  local reacquire=${1:-0}
  local now cutoff recent_cutoff id src start zones now_zones types rows i j etype zone_id zone_match priority matched_zone key snapshot
  local debug=$(( _LOG_LEVEL >= 3 ))
  local poll_error=0 lease_cutoff=0
  local -a event_cameras=() event_types=() event_ids=() event_starts=() event_zones=() event_now_zones=() tokens=() zone_tokens=() event_debug=()
  local -A cue_skip_reasons=()
  cue_no_goto=0
  (( reacquire )) || cue_pending=-1
  [[ -n "${cue_query:-}" ]] || return 1
  printf -v now '%(%s)T' -1
  cutoff=$(( (now - 120) * 1000 ))
  for id in "${!cue_seen[@]}"; do
    start=${cue_seen[$id]}
    if (( start < cutoff )); then unset 'cue_seen[$id]'; fi
  done
  api_get "/events?start=$cutoff&end=$(( now * 1000 ))&types=smartDetectZone$cue_query"
  if [[ "$_LAST_HTTP_CODE" != 200 ]]; then
    poll_error=1
  elif [[ "$_LAST_BODY" != '[]' ]]; then
    rows=$(jq -rs --argjson debug "$debug" '
      if length != 1 then error("invalid events") else .[0] end
      | if type != "array" then error("invalid events") else .[] end
      | select(type == "object")
      | select((.id | type) == "string" and (.id | length) > 0
        and (.camera | type) == "string" and (.start | type) == "number"
        and (.start | floor) == .start and (.smartDetectTypes | type) == "array")
      | (.metadata.zonesStatus | if type == "object" then to_entries else [] end) as $zones
      | [(.id | tojson), (.camera | tojson), (.start | tostring),
          (if $debug == 1 then "event=\(.id[0:8]) types=\(.smartDetectTypes | tojson) zonesStatus=\($zones | map(.key + ":" + (.value.status | tostring)) | join(",") | tojson)" else "-" end),
          ($zones | map(select((.value | type) == "object" and .value.status != "none") | .key) | tojson),
          ($zones | map(select((.value | type) == "object"
            and (.value.status == "enter" or .value.status == "moving")) | .key) | tojson)]
        + [.smartDetectTypes[] | select(type == "string" and length > 0) | tojson]
      | join("\t")
    ' <<< "$_LAST_BODY" 2>/dev/null) || poll_error=1
  fi
  if (( poll_error )); then
    if (( cue_poll_failed == 0 )); then
      log "$cam_name" "warn" "Cue poll failed (HTTP $_LAST_HTTP_CODE, curl rc $_LAST_CURL_RC) — cues paused until the events request succeeds"
    fi
    cue_poll_failed=1
    return 1
  fi
  if (( cue_poll_failed )); then
    log "$cam_name" "info" "Cue poll recovered"
    cue_poll_failed=0
  fi
  [[ "$_LAST_BODY" != '[]' ]] || return 1
  printf -v now '%(%s)T' -1
  recent_cutoff=$(( (now - 15) * 1000 ))
  cutoff=$(( (now - 120) * 1000 ))
  while IFS=$'\t' read -r id src start snapshot zones now_zones types; do
    [[ -n "$id" && -n "$types" ]] || continue
    [[ "$start" =~ ^[0-9]+$ ]] || continue
    event_cameras+=("$src")
    event_types+=("$types")
    event_ids+=("$id")
    event_starts+=("$start")
    event_zones+=("$zones")
    event_now_zones+=("$now_zones")
    event_debug+=("$snapshot")
  done <<< "$rows"
  # The tracker followed the group of an older event. A late cue from that event
  # would move the camera back to the side that the group left.
  if (( ${lease_ended_at:-0} > 0 )); then
    if ! _lease_uptime; then
      lease_cutoff=$(( (now + 1) * 1000 ))
    else
      _lease_wall_offset
      lease_cutoff=$(( lease_ended_at + _LEASE_OFFSET ))
    fi
  fi
  # The wall clock can step back after the lease. The old events keep their times and can
  # come into the 120-second query again at any time later, so this filter has no end.
  if (( ${lease_event_bound:-0} > lease_cutoff )); then lease_cutoff=$lease_event_bound; fi
  # Current zone presence has priority over a recent event with another status.
  for (( priority=1; priority>=0; priority-- )); do
  for (( i=0; i<${#cue_slots[@]}; i++ )); do
    (( i != ${nadir_cue_index:--1} )) || continue
    for (( j=0; j<${#event_cameras[@]}; j++ )); do
      if (( event_starts[j] < lease_cutoff )); then
        (( debug == 0 )) || cue_skip_reasons["$i:$j"]=before-lease-end
        continue
      fi
      if (( ${nadir_event_cutoff:-0} > 0 && event_starts[j] < nadir_event_cutoff )); then
        (( debug == 0 )) || cue_skip_reasons["$i:$j"]=before-nadir
        continue
      fi
      if (( now < cue_until[i] )); then
        (( debug == 0 )) || cue_skip_reasons["$i:$j"]=cooldown
        continue
      fi
      if [[ "${event_cameras[$j]}" != "\"${cue_camera_ids[$i]}\"" ]]; then
        (( debug == 0 )) || cue_skip_reasons["$i:$j"]=camera
        continue
      fi
      key="$i:${event_ids[$j]}"
      if [[ -n "${cue_seen[$key]+x}" ]]; then
        (( debug == 0 )) || cue_skip_reasons["$i:$j"]=seen
        continue
      fi
      if (( event_starts[j] < cutoff || event_starts[j] > now * 1000 )); then
        (( debug == 0 )) || cue_skip_reasons["$i:$j"]=window
        continue
      fi
      zones=${event_zones[$j]}
      if (( priority )); then
        zones=${event_now_zones[$j]}
        if [[ "$zones" == '[]' ]]; then
          if (( debug && event_starts[j] < recent_cutoff )); then cue_skip_reasons["$i:$j"]=window; fi
          continue
        fi
      else
        if (( event_starts[j] < recent_cutoff )); then
          if (( debug )) && [[ "${cue_skip_reasons["$i:$j"]:-}" != type ]]; then cue_skip_reasons["$i:$j"]=window; fi
          continue
        fi
      fi
      matched_zone=""
      if [[ -n "${cue_zones[$i]:-}" ]]; then
        zone_match=0
        IFS=$'\t' read -r -a zone_tokens <<< "${cue_zones[$i]}"
        for zone_id in "${zone_tokens[@]}"; do
          if [[ "$zones" == *\""$zone_id"\"* ]]; then
            zone_match=1
            matched_zone=" (${cue_zone_labels["$i:$zone_id"]:-$zone_id})"
            break
          fi
        done
        if (( zone_match == 0 )); then
          if (( debug && (priority == 0 || event_starts[j] < recent_cutoff) )); then cue_skip_reasons["$i:$j"]=zone; fi
          continue
        fi
      fi
      IFS=$'\t' read -r -a tokens <<< "${event_types[$j]}"
      for etype in "${tokens[@]}"; do
        if [[ "${cue_types[$i]}" == *$'\t'"$etype"$'\t'* ]]; then
          cue_seen["$key"]=${event_starts[$j]}
          cue_pending=$i
          cue_match=${etype:1:${#etype}-2}
          cue_matched_at=$now
          cue_until[i]=$(( now + cue_cooldowns[i] ))
          if (( reacquire == 0 )) && [[ "${cue_slots[$i]}" == "$last_commanded_slot" ]]; then
            cue_no_goto=1
          fi
          local prefix=""
          (( reacquire == 0 )) || prefix="Tracking lost — "
          local suffix=""
          if (( cue_no_goto )); then
            suffix=" (already there)"
          elif (( ${cue_in_progress:-0} )) && [[ "${cue_slots[$i]}" != "${cue_slot:--1}" ]]; then
            suffix=" (pre-empts $status_cue_camera)"
          fi
          log "$cam_name" "info" "${prefix}Cue: ${cue_names[$i]} $cue_match$matched_zone → slot ${cue_slots[$i]}$suffix"
          if (( debug )); then
            unset 'cue_skip_reasons[$i:$j]'
            _patrol_log_cue_skips
            log "$cam_name" "debug" "Cue fired entry=$i ${event_debug[$j]}"
          fi
          return 0
        fi
      done
      (( debug == 0 )) || cue_skip_reasons["$i:$j"]="type"
    done
  done
  done
  (( debug == 0 )) || _patrol_log_cue_skips
  return 1
}

# ---------------------------------------------------------------------------
# Status and camera-name updates
# ---------------------------------------------------------------------------

# The state fields use caller scope so home dwell reports the same camera state.
# Reads/writes these caller-scope variables directly (not local to this
# function, shared through Bash dynamic scoping):
#   cam_id cam_name status_state status_since status_last_post status_slot
#   status_heartbeat_seconds status_version status_cue_camera
_patrol_status_tick() {
  local next_state=$1 now=${2:-}
  [[ -n "$_STATUS_WEBHOOK_URL" ]] || return 0
  if [[ -z "$now" ]]; then
    # The Bash builtin gets current time without a date process on each status poll.
    printf -v now '%(%s)T' -1
  fi
  if [[ "$next_state" != "$status_state" ]]; then
    status_state=$next_state
    status_since=$now
  elif [[ "$next_state" != cued || "${status_cue_changed:-0}" == 0 ]] && (( status_heartbeat_seconds == 0 || now - status_last_post < status_heartbeat_seconds )); then
    return 0
  fi
  local cue_camera=""
  [[ "$status_state" != cued ]] || cue_camera=${status_cue_camera:-}
  api_post_status "$cam_id" "$cam_name" "$status_state" "$status_slot" "$status_since" "$now" "$status_version" "$cue_camera"
  status_cue_changed=0
  status_last_post=$now
}

# Reads/writes these caller-scope variables directly (not local to this
# function, shared through Bash dynamic scoping):
#   status_state status_idle_state
# Nested status updates share the caller's other status fields.
_patrol_status_activity() {
  local active=$1 known=$2 now=${3:-}
  [[ -n "$_STATUS_WEBHOOK_URL" ]] || return 0
  if [[ "$known" == "0" && "$status_state" == "unreadable" ]]; then
    _patrol_status_tick unreadable "$now"
  elif [[ "$active" == "1" ]]; then
    _patrol_status_tick holding_activity "$now"
  else
    _patrol_status_tick "${status_idle_state:-patrolling}" "$now"
  fi
}

# Dynamic scoping lets this helper update the caller's cam_name and protect_name.
_patrol_refresh_camera_name() {
  [[ -z "${protect_name+x}" ]] && return 0
  if [[ -n "$_LAST_CAM_NAME" && "$_LAST_CAM_NAME" != "$protect_name" ]]; then
    log "$cam_name" "info" "Camera renamed in Protect: '$protect_name' → '$_LAST_CAM_NAME'"
    protect_name=$_LAST_CAM_NAME
    cam_name="${protect_name}${id_suffix:+ #$id_suffix}"
  fi
}

# Read the move value in a hold without proof of a person. One attempt is sufficient,
# because each poll of the hold calls this. Protect can change the value some seconds
# after the move.
_patrol_refresh_move_proof() {
  local value
  api_get "/cameras/$cam_id"
  _MOVE_READ_AT=$_LAST_GET_AT
  [[ "$_LAST_HTTP_CODE" == 200 ]] || return 0
  value=$(jq -r '.ptz | if type == "object" then .recentMoveAutoTrackResumeAtTs else null end
    | if type == "number" then floor else "-" end' <<< "$_LAST_BODY" 2>/dev/null) || return 0
  _lease_note_move "$value"
  if lease_person_moved; then manual_reason=moved; manual_pending=1; fi
}

# Write the file of the manual hold, and use its end for the hold. manual_pending stays
# 1 until the file has the current reason. Returns 1 only if a lease came first.
# Argument: the end of the hold to keep, or nothing for a new end.
_patrol_publish_manual_hold() {
  local rc=0
  lease_manual_store "$cam_id" "$cam_name" "$manual_hold" "$manual_reason" "${1:-}" || rc=$?
  (( rc != 1 )) || return 1
  manual_pending=$(( rc != 0 ))
  external_control_until=$_MANUAL_UNTIL
}

# Returns 0 while the manual hold continues, and sets hold_left to its seconds. The
# hold uses the uptime, as lease.sh does, so that the two end at the same time. A step
# of the wall clock must not give the camera of a person to the tracker.
_patrol_manual_hold_active() {
  hold_left=0
  (( external_control_until != 0 )) || return 1
  if ! _lease_uptime; then
    hold_left=$manual_hold
    return 0
  fi
  if (( external_control_until < 0 )); then
    # The uptime was not readable at the start of this hold.
    _patrol_publish_manual_hold || return 1
    hold_started_at=$(( _LEASE_NOW_MS / 1000 ))
  fi
  hold_left=$(( external_control_until - _LEASE_NOW_MS / 1000 ))
  (( _LEASE_NOW_MS < external_control_until * 1000 ))
}

# Use caller scope so all three detection paths initialize the same hold state.
# Returns 1 without a hold if a lease came first.
_patrol_start_manual_hold() {
  manual_reason=drift
  if lease_person_moved; then manual_reason=moved; fi
  _patrol_publish_manual_hold || return 1
  hold_started_at=$(( _LEASE_NOW_MS / 1000 ))
  _LAST_LIVE_POSITION=""
  hold_home_pan=${_LAST_HOME_PAN:--1}; hold_home_tilt=${_LAST_HOME_TILT:--1}; hold_home_zoom=${_LAST_HOME_ZOOM:--1}
  hold_home_streak=0
  hold_previous_position=()
  hold_extended=0
  acquisition_state="acquiring"
  acquisition_streak=0
}

_patrol_hold_position_matches() {
  local pan_diff=$(( $1 - $4 )) tilt_diff=$(( $2 - $5 )) zoom_diff=$(( $3 - $6 ))
  (( pan_diff >= -200 && pan_diff <= 200 && tilt_diff >= -200 && tilt_diff <= 200 && zoom_diff >= -30 && zoom_diff <= 30 ))
}

# ---------------------------------------------------------------------------
# Home-between-cycles dwell
# ---------------------------------------------------------------------------

# Send the camera to its home position and dwell there for the configured
# dwell time, polling for motion/tracking and external control exactly like
# a normal preset dwell.
#
# Arguments: cam_id cam_name dwell motion_hold settle_seconds manual_hold
#            dyn_tracking poll_interval_s
#
# Reads/writes these caller-scope variables directly (not local to this
# function, shared via bash dynamic scoping):
#   last_goto_ts expected_pan expected_tilt expected_zoom
#   acquisition_state acquisition_streak goto_start
#   tracking_enabled external_control_until cam_name protect_name cue_pending
#   Manual hold state via _patrol_start_manual_hold.
#
# Returns 0 if dwell completed normally, 1 if interrupted (caller should
# continue back to the top of the main patrol loop).
_patrol_home_dwell() {
  local cam_id=$1 dwell=$3 motion_hold=$4 settle_seconds=$5
  cam_name=$2
  local manual_hold=$6 dyn_tracking=$7 poll_iv_s=${8:-5}

  local hbc_code
  api_post_with_retry "/cameras/$cam_id/ptz/goto/-1" 2 3 >/dev/null || true
  hbc_code="$_LAST_HTTP_CODE"

  if [[ "$hbc_code" == leased ]]; then return 1; fi
  if [[ "$hbc_code" != "200" && "$hbc_code" != "204" ]]; then
    log "$cam_name" "warn" "Failed to go home between cycles (HTTP ${hbc_code:-timeout})"
    return 0  # Not interrupted — just skip the home dwell
  fi

  log "$cam_name" "info" "→ Home (between cycles) [HTTP $hbc_code]"
  last_goto_ts=$(date +%s)
  goto_start=""
  _LAST_LIVE_POSITION=""
  # Home position has no preset data — establish a stable live baseline after settle.
  expected_pan=-1; expected_tilt=-1; expected_zoom=-1
  last_commanded_slot=-1
  status_slot=-1
  acquisition_state="acquiring"
  acquisition_streak=0
  goto_retry_count=0
  local home_sampled=0
  local home_sample_valid=0
  local home_sample_pan=-1 home_sample_tilt=-1 home_sample_zoom=-1
  local home_baseline_ready=0
  local home_drift_attempts=0 home_drift_streak=0 home_previous_drift=0
  local home_drift_attempt_limit=3
  local home_activity_checked=0
  local home_unknown_seconds=0
  local home_pan_stable_thresh=200 home_tilt_stable_thresh=200 home_zoom_stable_thresh=30

  local hbc_remaining=$dwell
  while (( hbc_remaining > 0 )); do
    local hbc_poll
    hbc_poll=$(( hbc_remaining < poll_iv_s ? hbc_remaining : poll_iv_s ))
    sleep "$hbc_poll"
    hbc_remaining=$(( hbc_remaining - hbc_poll ))
    if _patrol_lease_gate; then return 1; fi

    # Single API fetch per poll cycle (for tracking check).
    # On failure, skip this poll cycle (fail-safe: hold position).
    local cam_state=""
    if api_get_camera_state "$cam_id"; then
      cam_state="$_CACHED_CAM_STATE"
    else
      home_drift_attempts=0
      home_drift_streak=0
      home_previous_drift=0
      home_unknown_seconds=$(( home_unknown_seconds + hbc_poll ))
      if (( home_unknown_seconds >= 300 )); then
        log "$cam_name" "warn" "Camera unreadable for $(( home_unknown_seconds / 60 ))m during home dwell — holding position (no activity check succeeded)"
        _patrol_status_tick unreadable
        home_unknown_seconds=0
      fi
      _patrol_status_activity 1 0
      continue
    fi

    # Keep sampling after settle until two consecutive reads are materially
    # unchanged. A first read can still be mid-transit to home.
    local now
    now=$(date +%s)
    home_baseline_ready=0
    if (( home_sampled == 0 && now - last_goto_ts >= settle_seconds )); then
      local sample_pan sample_tilt sample_zoom
      IFS=$'\t' read -r sample_pan sample_tilt sample_zoom <<< "$(api_get_ptz_position "$cam_id")"
      if [[ "$sample_pan" =~ ^[0-9]+$ && "$sample_tilt" =~ ^[0-9]+$ && "$sample_zoom" =~ ^[0-9]+$ ]]; then
        _LAST_LIVE_POSITION="$sample_pan/$sample_tilt/$sample_zoom"
        _LAST_LIVE_POSITION_TS=$now
        if (( home_sample_valid == 1 )); then
          local sample_pan_diff=$(( sample_pan - home_sample_pan ))
          local sample_tilt_diff=$(( sample_tilt - home_sample_tilt ))
          local sample_zoom_diff=$(( sample_zoom - home_sample_zoom ))
          sample_pan_diff=${sample_pan_diff#-}
          sample_tilt_diff=${sample_tilt_diff#-}
          sample_zoom_diff=${sample_zoom_diff#-}
          if (( sample_pan_diff <= home_pan_stable_thresh &&
                sample_tilt_diff <= home_tilt_stable_thresh &&
                sample_zoom_diff <= home_zoom_stable_thresh )); then
            expected_pan=$sample_pan
            expected_tilt=$sample_tilt
            expected_zoom=$sample_zoom
            home_sampled=1
            home_baseline_ready=1
            # The baseline is acquired by observation, not by a goto target.
            acquisition_state="acquired"
            acquisition_streak=2
            log "$cam_name" "debug" "Home baseline accepted after stable position reads"
          fi
        fi
        home_sample_pan=$sample_pan
        home_sample_tilt=$sample_tilt
        home_sample_zoom=$sample_zoom
        home_sample_valid=1
      else
        home_sample_valid=0
        _LAST_LIVE_POSITION=""
      fi
    fi

    # Classify activity before the external-control check so the freshest live
    # tracking state can suppress drift detection without changing priority.
    local activity_active=0
    if is_tracking "$cam_id" "$motion_hold" "$last_goto_ts" "$settle_seconds" "$cam_state"; then
      activity_active=1
    fi
    _patrol_refresh_camera_name
    if (( _LAST_TRACKING_ACTIVE == 1 )); then
      _LAST_LIVE_POSITION=""
      expected_pan=-1; expected_tilt=-1; expected_zoom=-1
      acquisition_state="acquiring"
      acquisition_streak=0
    fi
    if (( _LAST_ACTIVITY_KNOWN == 1 )); then
      home_activity_checked=1
      home_unknown_seconds=0
    else
      home_unknown_seconds=$(( home_unknown_seconds + hbc_poll ))
      if (( home_unknown_seconds >= 300 )); then
        log "$cam_name" "warn" "Camera unreadable for $(( home_unknown_seconds / 60 ))m during home dwell — holding position (no activity check succeeded)"
        _patrol_status_tick unreadable "$now"
        home_unknown_seconds=0
      fi
    fi
    _patrol_status_activity "$activity_active" "$_LAST_ACTIVITY_KNOWN" "$now"

    # The requests of this poll can take many seconds.
    if _patrol_lease_changed; then return 1; fi

    # Check for external control (pan/tilt/zoom drift).
    # Skip when live auto-tracking is enabled — the camera may have moved to track.
    if (( home_sampled == 1 && home_baseline_ready == 0 && _LAST_TRACKING_ACTIVE == 0 )); then
      local external_controlled=0
      is_externally_controlled "$cam_id" "$cam_name" "$settle_seconds" "$last_goto_ts" "$expected_pan" "$expected_tilt" "$expected_zoom" "$acquisition_state" "$acquisition_streak" "$goto_start"
      external_controlled=$?
      acquisition_state="$_LAST_ACQUISITION_STATE"
      acquisition_streak=$_LAST_ACQUISITION_STREAK
      if (( _LAST_AT_HOMEVIEW == 1 )); then
        expected_pan=-1; expected_tilt=-1; expected_zoom=-1
        acquisition_state="none"
        acquisition_streak=0
      fi
      if (( external_controlled == 0 )); then
        # Retain at least 75% of the previous drift. A ratio handles pan/tilt
        # and zoom's different motor-step scales while rejecting convergence.
        if (( home_drift_streak > 0 && _LAST_DRIFT_MAGNITUDE * 4 >= home_previous_drift * 3 )); then
          _patrol_start_manual_hold || return 1
          log "$cam_name" "info" "External control detected during home dwell — holding patrol for ${manual_hold}s"
          _patrol_status_tick holding_manual "$now"
          home_drift_attempts=0
          home_drift_streak=0
          home_previous_drift=0
          return 1
        fi
        home_drift_attempts=$(( home_drift_attempts + 1 ))
        if (( home_drift_attempts >= home_drift_attempt_limit )); then
          log "$cam_name" "debug" "PTZ drift did not persist during home dwell — continuing"
          home_drift_attempts=0
          home_drift_streak=0
          home_previous_drift=0
        elif (( home_drift_streak > 0 )); then
          home_drift_streak=0
          home_previous_drift=0
        else
          home_drift_streak=1
          home_previous_drift=$_LAST_DRIFT_MAGNITUDE
        fi
      elif (( _LAST_GOTO_FAILED == 1 )); then
        # Home has no commanded preset coordinates, so this path is defensive
        # and must never convert a home baseline anomaly into a manual hold.
        home_drift_attempts=0
        home_drift_streak=0
        home_previous_drift=0
      else
        home_drift_attempts=0
        home_drift_streak=0
        home_previous_drift=0
      fi
    else
      home_drift_attempts=0
      home_drift_streak=0
      home_previous_drift=0
    fi

    # Check for motion/tracking (with motor-induced motion filtering)
    if (( activity_active )); then
      _LAST_LIVE_POSITION=""
      log "$cam_name" "info" "Activity during home dwell — holding"
      return 1
    fi
    if [[ -n "${cue_query:-}" ]] && (( _LAST_ACTIVITY_KNOWN == 1 && _LAST_TRACKING_ACTIVE == 0 && home_drift_attempts == 0 )); then
      if _patrol_poll_cues; then return 1; fi
    fi
  done

  if (( home_activity_checked == 0 )); then
    log "$cam_name" "warn" "No successful activity checks during home dwell — holding patrol"
    return 1
  fi

  return 0
}

# ---------------------------------------------------------------------------
# Patrol loop
# ---------------------------------------------------------------------------

# Resolve settings and preset list, then loop forever
# Arguments: cam_id cam_name cam_discovery_json [id_suffix]
patrol_camera() {
  local cam_id=$1 cam_name=$2
  local protect_name=$cam_name id_suffix=${4:-}
  cam_name="${protect_name}${id_suffix:+ #$id_suffix}"
  # Optional: pre-fetched camera JSON from discovery (3rd arg)
  local cam_discovery_json=${3:-}

  local cam_config
  cam_config=$(get_camera_config "$cam_id")

  # jq's // treats false as missing, so `.enabled // true` cannot read false.
  local enabled
  enabled=$(echo "$cam_config" | jq -r 'if .enabled == null then true else .enabled end')
  if [[ "$enabled" == "false" ]]; then
    log "$cam_name" "info" "Disabled — skipping"
    return
  fi

  local status_state="" status_since=0 status_last_post=0 status_slot=""
  local status_idle_state=patrolling status_cue_camera="" status_cue_changed=0
  local status_heartbeat_seconds=300 status_version=""
  if [[ -n "$_STATUS_WEBHOOK_URL" ]]; then
    status_heartbeat_seconds=$(jq -r '
      (if .status_heartbeat_seconds == null then 300 else .status_heartbeat_seconds end) as $v
      | if ($v | type) == "number" and ($v == 0 or $v >= 30) and ($v | floor) == $v
        then $v else "invalid" end
    ' <<< "$cam_config")
    if [[ "$status_heartbeat_seconds" == "invalid" ]]; then
      log "$cam_name" "warn" "Invalid status_heartbeat_seconds — using 300"
      status_heartbeat_seconds=300
    fi
    status_version=$(get_install_version)
  fi

  local dwell motion_hold max_wait max_smart_wait manual_hold settle_seconds
  dwell=$(echo "$cam_config" | jq -r '.dwell_seconds // 30')
  motion_hold=$(echo "$cam_config" | jq -r '.motion_hold_seconds // 15')
  IFS=$'\t' read -r max_wait max_smart_wait <<< "$(jq -r '
    (if .max_smart_wait == null then 1800 else .max_smart_wait end) as $v
    | [.max_tracking_wait // 300,
       (if ($v | type) == "number" and $v >= 0 and ($v | floor) == $v
        then $v else "invalid" end)] | @tsv
  ' <<< "$cam_config")"
  if [[ "$max_smart_wait" == invalid ]]; then
    log "$cam_name" "warn" "Invalid max_smart_wait — using 1800"
    max_smart_wait=1800
  fi
  manual_hold=$(echo "$cam_config" | jq -r '.manual_control_hold_seconds // 120')
  settle_seconds=$(echo "$cam_config" | jq -r '.ptz_settle_seconds // 10')
  local configured_settle_seconds=$settle_seconds

  # --- Sanity-clamp timing relationships ---
  # Settle must be less than dwell so there are detection windows during dwell.
  # Clamp to at most dwell/2 (minimum 1s) to guarantee at least 1-2 polls
  # where external-control and motion detection are actually active.
  local max_settle=$(( dwell / 2 ))
  (( max_settle < 1 )) && max_settle=1
  if (( settle_seconds >= dwell )); then
    log "$cam_name" "warn" "ptz_settle_seconds ($settle_seconds) >= dwell_seconds ($dwell) — clamping to ${max_settle}s"
    settle_seconds=$max_settle
  elif (( settle_seconds > max_settle )); then
    log "$cam_name" "info" "ptz_settle_seconds ($settle_seconds) > dwell/2 — clamping to ${max_settle}s for better detection"
    settle_seconds=$max_settle
  fi

  # Compute adaptive poll interval: min(5, dwell/3) with a 2s floor.
  # Short dwells need faster polling to get enough detection windows.
  local poll_interval_s=$(( dwell / 3 ))
  (( poll_interval_s > 5 )) && poll_interval_s=5
  (( poll_interval_s < 2 )) && poll_interval_s=2
  local camera_settle_seconds=$settle_seconds camera_poll_interval_s=$poll_interval_s
  local slot_dwell=$dwell
  local path_mode path_info="" path_config orders_config
  path_config=$(jq -r '
    (if .path_mode == null then "loop" else .path_mode end),
    (if .preset_orders == null then [] else .preset_orders end | tojson)
  ' <<< "$cam_config")
  path_mode=${path_config%$'\n'*}
  while [[ "$path_mode" == *$'\n' ]]; do path_mode=${path_mode%$'\n'}; done
  orders_config=${path_config##*$'\n'}
  case "$path_mode" in
    loop) ;;
    pingpong) path_info=" path=pingpong" ;;
    *)
      log "$cam_name" "warn" "Invalid path_mode '$path_mode' — using loop"
      path_mode="loop"
      ;;
  esac

  # Schedule: optional time window for when patrol should be active
  local sched_start sched_end sched_days sched_constrain_start_minute sched_constrain_end_minute sched_home
  sched_start=$(echo "$cam_config" | jq -r '.schedule.start // empty')
  sched_end=$(echo "$cam_config" | jq -r '.schedule.end // empty')
  sched_days=$(echo "$cam_config" | jq -c '.schedule.days // null')
  local schedule_set=0
  if [[ -n "$sched_start" && -n "$sched_end" ]]; then
    schedule_set=1
  fi
  _patrol_parse_constrain "$cam_config" "$cam_name" "$schedule_set"
  local constrain_active=$_PATROL_CONSTRAIN_ACTIVE
  sched_constrain_start_minute=$_PATROL_CONSTRAIN_START
  sched_constrain_end_minute=$_PATROL_CONSTRAIN_END
  sched_home=$(echo "$cam_config" | jq -r '.schedule.home_on_pause // false')

  if [[ -n "$sched_start" && -n "$sched_end" && "$sched_start" == "$sched_end" ]]; then
    log "$cam_name" "warn" "Schedule start and end are the same ($sched_start) — patrol will never run. Remove schedule or fix times."
  fi

  # Home between cycles: go to home position after cycling through all presets
  local home_between_cycles
  home_between_cycles=$(echo "$cam_config" | jq -r '.home_between_cycles // false')

  # Dynamic auto-tracking: enable tracking on smart detection, disable when clear
  local dyn_tracking
  dyn_tracking=$(echo "$cam_config" | jq -r '.dynamic_auto_tracking // false')
  local tracking_types_json='["person"]' tracking_types_label=person tracking_with_zoom=null
  if [[ "$dyn_tracking" == "true" ]]; then
    _patrol_parse_tracking_config "$cam_config" "$cam_discovery_json" "$cam_name"
  fi

  # Presets: explicit override or auto-discovered
  local -a presets
  local override_slots
  override_slots=$(echo "$cam_config" | jq -r '.preset_slots // empty')

  if [[ -n "$override_slots" ]]; then
    mapfile -t presets < <(echo "$override_slots" | jq -r '.[]')
  elif [[ -n "$cam_discovery_json" ]]; then
    # Use presets from discovery data (avoids extra API call)
    mapfile -t presets < <(echo "$cam_discovery_json" | jq -r '.presets[].slot')
  else
    # Fetch from the per-camera preset endpoint (ptzPresetPositions on the
    # camera object is empty on many firmware versions)
    local preset_response
    if api_get_with_retry "/cameras/$cam_id/ptz/preset" 3 5 >/dev/null; then
      preset_response="$_LAST_BODY"
    else
      preset_response="[]"
    fi
    mapfile -t presets < <(printf '%s' "$preset_response" | jq -r '
      [. // [] | sort_by(.slot) | .[].slot] | .[]
    ')
  fi

  local -A preset_dwells=()
  local preset_dwell_info="" dwell_key dwell_value dwell_valid dwell_normalized patrol_slot slot_found
  while IFS=$'\t' read -r dwell_key dwell_value dwell_valid dwell_normalized; do
    dwell_key=${dwell_key#K:}
    if [[ "$dwell_valid" != "1" ]]; then
      log "$cam_name" "warn" "Invalid preset_dwell_seconds entry ${dwell_key}=${dwell_value} — ignoring"
      continue
    fi
    slot_found=0
    for patrol_slot in "${presets[@]}"; do
      [[ "$dwell_key" == "$patrol_slot" ]] && slot_found=1
    done
    if (( slot_found == 0 )); then
      log "$cam_name" "warn" "Unknown patrol slot in preset_dwell_seconds: ${dwell_key}=${dwell_value} — ignoring"
      continue
    fi
    preset_dwells["$dwell_key"]=$dwell_normalized
    if [[ -z "$preset_dwell_info" ]]; then
      preset_dwell_info=" preset_dwell=${dwell_key}:${dwell_normalized}"
    else
      preset_dwell_info+=",${dwell_key}:${dwell_normalized}"
    fi
  done < <(printf '%s' "$cam_config" | jq -r '
    (.preset_dwell_seconds // {}) | if type == "object" then
      to_entries[] | .value as $v
      | (if (.key | test("^[0-9]+$")) and
          (($v | type) == "number" or ($v | type) == "string") and
          ($v | tostring | test("^[0-9]+$")) and
          ($v | tonumber) >= 1
         then "1" else "0" end) as $valid
      | [("K:" + .key), ($v | tojson), $valid,
         (if $valid == "1" then ($v | tostring | sub("^0+"; "")) else "-" end)] | @tsv
    else ["K:<map>", tojson, "0", "-"] | @tsv end
  ')

  if [[ "$path_mode" == "pingpong" ]] && (( ${#presets[@]} >= 3 )); then
    local reverse_idx
    for (( reverse_idx = ${#presets[@]} - 2; reverse_idx >= 1; reverse_idx-- )); do
      presets+=("${presets[$reverse_idx]}")
    done
  fi

  if (( ${#presets[@]} < 2 )); then
    log "$cam_name" "warn" "Only ${#presets[@]} preset(s) — need 2+. Skipping."
    return 2  # Permanent condition — caller should not retry frequently
  fi

  # Cache preset positions (pan/tilt/zoom in motor steps) for drift detection.
  # This JSON array is used by get_preset_ptz() to look up expected positions.
  local preset_positions preset_read_at preset_extra_at=-3600
  printf -v preset_read_at '%(%s)T' -1
  preset_positions=$(api_get_preset_positions "$cam_id")

  local -a order_rows=() normal_presets=()
  local -A order_dwells=()
  local order_current=0 order_dwell=""
  if [[ "$orders_config" != '[]' ]]; then
    _patrol_parse_orders
    normal_presets=("${presets[@]}")
  fi

  local -a cue_camera_ids=() cue_slots=() cue_types=() cue_holds=() cue_cooldowns=() cue_names=() cue_until=() cue_zones=()
  local -A cue_zone_labels=()
  local -A cue_seen=()
  local cue_query="" cue_pending=-1 cue_match="" cue_in_progress=0 cue_resume=0 cue_hold=0
  local cue_matched_at=0 cue_poll_failed=0 cue_no_goto=0
  # Failed-goto exhaustion clears last_commanded_slot. Retain the cue target.
  local cue_slot=-1
  local nadir_enabled=0 nadir_tilt_min=0
  local nadir_hold=20 nadir_cue_index=-1 nadir_event_cutoff=0
  local -a nadir_pan_mins=() nadir_pan_maxs=() nadir_slots=()
  _patrol_parse_cues

  local constrain_info=""
  if (( constrain_active )); then
    constrain_info=", constrained to minutes ${sched_constrain_start_minute} through ${sched_constrain_end_minute} after the hour"
  fi
  local sched_info=""
  if [[ -n "$sched_start" && -n "$sched_end" ]]; then
    sched_info=" schedule=${sched_start}-${sched_end}"
    if (( constrain_active )); then
      sched_info+=" constrain_patrol_minutes=${sched_constrain_start_minute}-${sched_constrain_end_minute}"
    fi
    if [[ -n "$sched_days" && "$sched_days" != "null" ]]; then
      local days_str; days_str=$(echo "$sched_days" | jq -r 'join(",")')
      sched_info+=" days=${days_str}"
    fi
    sched_info+=" home_on_pause=${sched_home}"
  fi
  local dyn_info=""
  if [[ "$dyn_tracking" == "true" ]]; then
    dyn_info=" dynamic_tracking=on types=$tracking_types_label"
    case "$tracking_with_zoom" in
      true) dyn_info+=" zoom=on" ;;
      false) dyn_info+=" zoom=off" ;;
    esac
  fi
  local home_cycle_info=""
  if [[ "$home_between_cycles" == "true" ]]; then
    home_cycle_info=" home_between_cycles=on"
  fi
  log "$cam_name" "info" "Patrol: presets=[${presets[*]}] dwell=${dwell}s settle=${settle_seconds}s poll=${poll_interval_s}s hold=${motion_hold}s max_wait=${max_wait}s max_smart_wait=${max_smart_wait}s manual_hold=${manual_hold}s${sched_info}${dyn_info}${home_cycle_info}${preset_dwell_info}${path_info}"

  local idx=0
  # Fresh zero-cooldown events must not keep a path step in a repeat loop.
  local step_repeated=0
  # Path index of the last normal goto. It differs from idx when the camera is
  # not at the current step yet, for example at home between cycles.
  local step_goto_idx=-1
  local last_goto_ts=0
  local expected_pan=-1
  local expected_tilt=-1
  local expected_zoom=-1
  local last_commanded_slot=-1
  local acquisition_state="none"
  local acquisition_streak=0
  local goto_start="" _LAST_LIVE_POSITION="" _LAST_LIVE_POSITION_TS=0 _LAST_GOTO_ENVELOPE_WARNED=0
  local goto_retry_count=0
  local goto_retry_limit=2
  local own_event_since=0 own_event_poll_failed=0 own_event_capped=0
  local smart_flag_stale_since=0 smart_latch_check_at=0 smart_latch_poll_failed=0 smart_hold_poll_failed=0
  local external_control_until=0 hold_started_at=0 hold_extended=0 manual_reason=drift manual_pending=0
  local hold_home_pan=-1 hold_home_tilt=-1 hold_home_zoom=-1 hold_home_streak=0
  local -a hold_previous_position=()
  local schedule_paused=0
  local tracking_enabled=0 tracking_attempt_at=0
  local unknown_hold_seconds=0
  local top_drift_attempts=0 top_drift_streak=0 top_previous_drift=0
  local top_drift_attempt_limit=3
  local startup_settle_pending=1
  # Uptime in ms. Cues ignore the events that started before this time.
  local lease_ended_at=0
  # The latest wall time that an event of a lease can have. It never goes down.
  local lease_event_bound=0
  _patrol_lease_init

  # Enable auto-tracking once at patrol start (stays on permanently).
  # Only disabled on schedule pause and shutdown. The main loop retries a failure.
  if [[ "$dyn_tracking" == "true" ]]; then
    printf -v tracking_attempt_at '%(%s)T' -1
    if set_auto_tracking "$cam_id" "$cam_name" "$tracking_types_json" "enabled" "$tracking_with_zoom"; then
      tracking_enabled=1
    fi
  fi

  while true; do
    _patrol_lease_gate || true
    if (( cue_in_progress && cue_pending < 0 )); then
      _patrol_end_cue_hold
    fi
    api_ensure_auth

    # --- Schedule check ---
    if ! is_within_schedule "$sched_start" "$sched_end" "$sched_days" "$sched_constrain_start_minute" "$sched_constrain_end_minute"; then
      if (( schedule_paused == 0 )); then
        log "$cam_name" "info" "Outside schedule window (${sched_start}-${sched_end}${constrain_info}) — pausing patrol"
        # Disable dynamic auto-tracking while paused. This includes a camera stop, which
        # would also stop a home goto that came before it.
        if [[ "$dyn_tracking" == "true" ]] && (( tracking_enabled == 1 )); then
          local disable_rc=0
          set_auto_tracking "$cam_id" "$cam_name" "[]" "disabled" || disable_rc=$?
          if (( disable_rc == 3 )); then continue; fi
          tracking_enabled=0
        fi
        if [[ "$sched_home" == "true" ]]; then
          local home_code
          api_post_with_retry "/cameras/$cam_id/ptz/goto/-1" 2 3 >/dev/null || true
          home_code="$_LAST_HTTP_CODE"
          if [[ "$home_code" == leased ]]; then continue; fi
          if [[ "$home_code" == "200" || "$home_code" == "204" ]]; then
            status_slot=-1
            log "$cam_name" "info" "Sent to home position"
          else
            log "$cam_name" "warn" "Failed to send to home position (HTTP ${home_code:-timeout})"
          fi
        fi
        schedule_paused=1
        cue_no_goto=0
        _LAST_LIVE_POSITION=""
        expected_pan=-1; expected_tilt=-1; expected_zoom=-1
        acquisition_state="acquiring"
        acquisition_streak=0
      fi
      _patrol_status_tick paused_schedule
      sleep 60
      continue
    fi
    if (( schedule_paused == 1 )); then
      log "$cam_name" "info" "Schedule window active (${sched_start}-${sched_end}${constrain_info}) — resuming patrol"
      schedule_paused=0
      expected_pan=-1; expected_tilt=-1; expected_zoom=-1
      acquisition_state="acquiring"
      acquisition_streak=0
      # Re-enable auto-tracking after schedule pause
      if [[ "$dyn_tracking" == "true" ]] && (( tracking_enabled == 0 )); then
        printf -v tracking_attempt_at '%(%s)T' -1
        if set_auto_tracking "$cam_id" "$cam_name" "$tracking_types_json" "enabled" "$tracking_with_zoom"; then
          tracking_enabled=1
        fi
      fi
    fi

    # --- Backoff if too many consecutive API failures ---
    if (( _CONSECUTIVE_FAILURES >= 3 )); then
      local backoff
      backoff=$(api_backoff_delay 10 120)
      log "$cam_name" "warn" "$_CONSECUTIVE_FAILURES consecutive failures — backing off ${backoff}s"
      sleep "$backoff"
      if _patrol_lease_changed; then continue; fi
      api_ensure_auth
    fi

    local now; now=$(date +%s)

    _patrol_retry_auto_tracking "$now"

    # Without positions, patrol cannot find a missed goto or manual control.
    local preset_max_age=3600
    [[ "$preset_positions" != '[]' ]] || preset_max_age=60
    if (( now - preset_read_at >= preset_max_age || now < preset_read_at )); then
      _patrol_refresh_presets || true
    fi

    # --- Check for external control (manual PTZ use) ---
    local hold_returned=0 hold_left=0
    if _patrol_manual_hold_active; then
      local hold_position
      if [[ "$manual_reason" == drift ]]; then _patrol_refresh_move_proof; fi
      # A new proof or a write that failed does not make the hold longer. Only a new
      # move does that.
      if (( manual_pending && external_control_until > 0 )); then
        if ! _patrol_publish_manual_hold "$external_control_until"; then continue; fi
      fi
      if hold_position=$(api_get_ptz_position "$cam_id") && [[ "$hold_position" =~ ^([0-9]+)$'\t'([0-9]+)$'\t'([0-9]+)$ ]]; then
        local hold_live_pan=$(( 10#${BASH_REMATCH[1]} ))
        local hold_live_tilt=$(( 10#${BASH_REMATCH[2]} ))
        local hold_live_zoom=$(( 10#${BASH_REMATCH[3]} ))
        if (( hold_home_pan >= 0 && hold_home_tilt >= 0 && hold_home_zoom >= 0 )) &&
            _patrol_hold_position_matches "$hold_live_pan" "$hold_live_tilt" "$hold_live_zoom" "$hold_home_pan" "$hold_home_tilt" "$hold_home_zoom"; then
          hold_home_streak=$(( hold_home_streak + 1 ))
        else
          hold_home_streak=0
        fi
        if (( hold_home_streak < 2 )) && [[ -n "${hold_previous_position[0]:-}" ]] &&
            ! _patrol_hold_position_matches "$hold_live_pan" "$hold_live_tilt" "$hold_live_zoom" "${hold_previous_position[@]}"; then
          if ! _patrol_publish_manual_hold; then continue; fi
          hold_left=$manual_hold
          if (( hold_extended == 0 )); then
            log "$cam_name" "info" "Manual control continues — extending hold"
            hold_extended=1
          fi
        fi
        hold_previous_position=("$hold_live_pan" "$hold_live_tilt" "$hold_live_zoom")
      else
        hold_home_streak=0
      fi
      if (( hold_home_streak >= 2 )); then
        hold_returned=1
        log "$cam_name" "info" "Camera returned to its HomeView — ending manual hold"
      else
        log "$cam_name" "debug" "Manual control hold — ${hold_left}s remaining"
        _patrol_status_tick holding_manual "$now"
        sleep 5
        continue
      fi
    fi
    if (( external_control_until != 0 )); then
      # Either hold exit must clear stale targets before drift checks resume.
      expected_pan=-1; expected_tilt=-1; expected_zoom=-1
      acquisition_state="acquiring"
      acquisition_streak=0
      external_control_until=0
      manual_pending=0
      lease_manual_clear "$cam_id"
      cue_no_goto=0
      top_drift_attempts=0
      top_drift_streak=0
      top_previous_drift=0
      hold_home_pan=-1; hold_home_tilt=-1; hold_home_zoom=-1
      hold_home_streak=0
      hold_previous_position=()
      hold_extended=0
      if (( hold_returned == 0 )); then
        log "$cam_name" "info" "Manual control hold expired after $(( _LEASE_NOW_MS / 1000 - hold_started_at ))s — resuming patrol"
      fi
      hold_started_at=0
    fi

    # Single API fetch for top-of-loop tracking check.
    # On failure, sleep and retry next iteration (fail-safe: hold position).
    local top_state=""
    if api_get_camera_state "$cam_id"; then
      top_state="$_CACHED_CAM_STATE"
    else
      top_drift_attempts=0
      top_drift_streak=0
      top_previous_drift=0
      unknown_hold_seconds=$(( unknown_hold_seconds + 5 ))
      if (( unknown_hold_seconds >= 300 )); then
        log "$cam_name" "warn" "Camera unreadable for $(( unknown_hold_seconds / 60 ))m — holding position (no activity check succeeded)"
        _patrol_status_tick unreadable "$now"
        unknown_hold_seconds=0
      fi
      _patrol_status_activity 1 0 "$now"
      sleep 5
      continue
    fi

    # Classify activity before the external-control check so the freshest live
    # tracking state can suppress drift detection without changing priority.
    local activity_active=0
    if is_tracking "$cam_id" "$motion_hold" "$last_goto_ts" "$settle_seconds" "$top_state"; then
      activity_active=1
    fi
    _patrol_refresh_camera_name
    if (( _LAST_TRACKING_ACTIVE == 1 )); then
      cue_no_goto=0
      _LAST_LIVE_POSITION=""
      expected_pan=-1; expected_tilt=-1; expected_zoom=-1
      acquisition_state="acquiring"
      acquisition_streak=0
    fi
    if (( _LAST_ACTIVITY_KNOWN == 1 )); then
      unknown_hold_seconds=0
    fi

    # The requests of this poll can take many seconds.
    if _patrol_lease_changed; then continue; fi

    if (( _LAST_TRACKING_ACTIVE == 0 )); then
      local external_controlled=0
      is_externally_controlled "$cam_id" "$cam_name" "$settle_seconds" "$last_goto_ts" "$expected_pan" "$expected_tilt" "$expected_zoom" "$acquisition_state" "$acquisition_streak" "$goto_start"
      external_controlled=$?
      if [[ "$acquisition_state" == acquiring && "$_LAST_ACQUISITION_STATE" == acquired ]]; then
        _patrol_record_good_move "$last_commanded_slot" position
      fi
      acquisition_state="$_LAST_ACQUISITION_STATE"
      acquisition_streak=$_LAST_ACQUISITION_STREAK
      if (( _LAST_AT_HOMEVIEW == 1 )); then
        expected_pan=-1; expected_tilt=-1; expected_zoom=-1
        acquisition_state="none"
        acquisition_streak=0
      fi
      if [[ "$acquisition_state" == acquiring ]] && (( external_controlled == 0 || _LAST_GOTO_FAILED == 1 )) && _patrol_refresh_missed_target; then
        # The result used the old target. The next poll compares the new one.
        external_controlled=1
        _LAST_GOTO_FAILED=0
      fi
      if (( external_controlled == 0 )); then
        if (( top_drift_streak > 0 && _LAST_DRIFT_MAGNITUDE * 4 >= top_previous_drift * 3 )); then
          if ! _patrol_start_manual_hold; then continue; fi
          log "$cam_name" "info" "External control detected — holding patrol for ${manual_hold}s"
          _patrol_status_tick holding_manual "$now"
          top_drift_attempts=0
          top_drift_streak=0
          top_previous_drift=0
          sleep 5
          continue
        fi
        top_drift_attempts=$(( top_drift_attempts + 1 ))
        if (( top_drift_attempts >= top_drift_attempt_limit )); then
          log "$cam_name" "debug" "PTZ drift did not persist — continuing patrol"
          top_drift_attempts=0
          top_drift_streak=0
          top_previous_drift=0
        elif (( top_drift_streak > 0 )); then
          top_drift_streak=0
          top_previous_drift=0
          sleep 5
          continue
        else
          top_drift_streak=1
          top_previous_drift=$_LAST_DRIFT_MAGNITUDE
          # Keep the current target while waiting for the confirming poll.
          sleep 5
          continue
        fi
      elif (( _LAST_GOTO_FAILED == 1 )); then
        top_drift_attempts=0
        top_drift_streak=0
        top_previous_drift=0
        # A pending cue replaces the old target. A completed cue must not restart.
        if (( last_commanded_slot >= 0 && cue_pending < 0 && cue_resume == 0 )); then
          # After a hold, check the position again before any retry.
          if ! _patrol_hold_own_smart_event 5; then
            continue
          fi
          if _patrol_reissue_failed_goto "$cam_id" "$cam_name" "$last_commanded_slot" "$goto_retry_limit"; then
            sleep 5
            continue
          fi
        fi
      else
        top_drift_attempts=0
        top_drift_streak=0
        top_previous_drift=0
      fi
    else
      top_drift_attempts=0
      top_drift_streak=0
      top_previous_drift=0
    fi

    # --- Hold while tracking/motion is active ---
    local slot="${presets[$idx]}"
    local waited=0 hold_capped=0
    local hold_reason motion_only_seconds=0 hold_had_tracking=0
    local smart_misses=0 smart_check_at=0 smart_now smart_start activity_hold_started_at=0 unknown_info=""
    local nadir_home_known=0 nadir_decided=0 nadir_sample_at=0 nadir_pan=0 nadir_tilt=0 nadir_zoom=0
    local nadir_home_pan="" nadir_home_tilt="" nadir_home_zoom=""
    local -a nadir_ring=()
    local tracking_seconds=0 smart_seconds=0 motion_seconds=0 unknown_seconds=0
    # First iteration uses the already-fetched top_state; subsequent iterations
    # fetch fresh state since the camera may have moved during the sleep.
    if (( activity_active )); then
      printf -v activity_hold_started_at '%(%s)T' -1
      _LAST_LIVE_POSITION=""
      _patrol_status_activity 1 "$_LAST_ACTIVITY_KNOWN" "$now"
    fi
    while (( activity_active )); do
      top_state=""  # Clear so subsequent iterations fetch fresh state
      if (( _LAST_ACTIVITY_KNOWN == 0 )); then
        hold_reason=unknown
      elif (( _LAST_SMART_ACTIVE == 1 )); then
        motion_only_seconds=0
        if (( _LAST_TRACKING_ACTIVE == 1 )); then hold_reason=tracking; else hold_reason=smart; fi
      else
        hold_reason=motion
      fi
      if [[ "$hold_reason" == tracking ]]; then
        hold_had_tracking=1
        nadir_decided=0
      fi
      if (( waited == 0 )); then
        log "$cam_name" "info" "Tracking/motion active — holding ($hold_reason)"
      elif [[ "$hold_reason" == motion ]] && (( motion_only_seconds >= max_wait )); then
        log "$cam_name" "warn" "Max wait (${max_wait}s) hit on motion only — advancing anyway"
        hold_capped=1
        break
      elif [[ "$hold_reason" == tracking || "$hold_reason" == smart ]] && (( max_smart_wait > 0 && waited >= max_smart_wait )); then
        log "$cam_name" "warn" "Max smart wait (${max_smart_wait}s) hit while $hold_reason active — advancing anyway"
        hold_capped=1
        break
      fi
      if (( waited > 0 && waited % 300 == 0 )); then
        (( unknown_seconds == 0 )) || unknown_info=", unknown ${unknown_seconds}s"
        log "$cam_name" "info" "Still holding ($hold_reason) after $(( waited / 60 ))m — tracking ${tracking_seconds}s, smart ${smart_seconds}s, motion ${motion_seconds}s${unknown_info}"
      fi
      if (( _LAST_SMART_INFERRED && waited >= 60 )); then
        printf -v smart_now '%(%s)T' -1
        if (( smart_now - smart_check_at >= 60 )); then
          smart_check_at=$smart_now
          smart_start=$(( smart_now - 3600 ))
          (( smart_start <= activity_hold_started_at - 120 )) || smart_start=$(( activity_hold_started_at - 120 ))
          if api_poll_smart_event "$cam_id" "$smart_now" "$smart_start" 30; then
            smart_hold_poll_failed=0
            if [[ -n "$_LAST_SMART_EVENT_TYPES" ]]; then
              smart_misses=0
            else
              smart_misses=$(( smart_misses + 1 ))
              if (( smart_misses >= 2 )); then
                printf -v smart_flag_stale_since '%(%s)T' -1
                smart_misses=0
                log "$cam_name" "warn" "Protect reports smart detection with no open smart event for ${waited}s — treating the flag as stale until it clears or a new smart event starts"
              fi
            fi
          else
            smart_misses=0
            if (( smart_hold_poll_failed == 0 )); then
              log "$cam_name" "warn" "Smart flag event check failed (HTTP $_LAST_HTTP_CODE, curl rc $_LAST_CURL_RC) — keeping activity hold"
            fi
            smart_hold_poll_failed=1
          fi
        fi
      fi
      # Charge each sleep to the last known reason, not the next response.
      # Unknown time pauses motion-only seconds; only smart activity resets them.
      case "$hold_reason" in
        tracking) tracking_seconds=$(( tracking_seconds + 5 )) ;;
        smart) smart_seconds=$(( smart_seconds + 5 )) ;;
        motion) motion_seconds=$(( motion_seconds + 5 )); motion_only_seconds=$(( motion_only_seconds + 5 )) ;;
        unknown) unknown_seconds=$(( unknown_seconds + 5 )) ;;
      esac
      if (( nadir_enabled && hold_had_tracking )); then
        _patrol_nadir_wait || true
      else
        sleep 5
      fi
      waited=$((waited + 5))
      if _patrol_lease_gate; then continue 2; fi
      api_ensure_auth
      # An uncapped hold can last for hours, so the main loop is not sufficient.
      local tracking_now
      printf -v tracking_now '%(%s)T' -1
      _patrol_retry_auto_tracking "$tracking_now"
      if is_tracking "$cam_id" "$motion_hold" "$last_goto_ts" "$settle_seconds" "$top_state"; then
        activity_active=1
      else
        activity_active=0
      fi
      if [[ "$hold_reason" == tracking ]] && (( _LAST_ACTIVITY_KNOWN == 0 || _LAST_SMART_ACTIVE == 0 || _LAST_TRACKING_ACTIVE == 0 )); then
        local end_position end_pan end_tilt end_zoom
        end_position=$(api_get_ptz_position "$cam_id") || end_position=""
        IFS=$'\t' read -r end_pan end_tilt end_zoom <<< "$end_position"
        local tracked_info="" ended_now
        if (( nadir_enabled && nadir_sample_at > 0 )); then
          printf -v ended_now '%(%s)T' -1
          tracked_info=" (last tracked pan $nadir_pan tilt $nadir_tilt zoom $nadir_zoom $(( ended_now - nadir_sample_at ))s earlier)"
        fi
        if [[ "$end_pan" =~ ^[0-9]+$ && "$end_tilt" =~ ^[0-9]+$ && "$end_zoom" =~ ^[0-9]+$ ]]; then
          log "$cam_name" "info" "Tracking ended at pan $end_pan tilt $end_tilt zoom $end_zoom$tracked_info"
        else
          log "$cam_name" "info" "Tracking ended (position unreadable)"
        fi
      fi
      _patrol_refresh_camera_name
      if (( _LAST_ACTIVITY_KNOWN == 0 )); then
        unknown_hold_seconds=$(( unknown_hold_seconds + 5 ))
        if (( unknown_hold_seconds >= 300 )); then
          log "$cam_name" "warn" "Camera unreadable for $(( unknown_hold_seconds / 60 ))m — holding position (no activity check succeeded)"
          _patrol_status_tick unreadable
          unknown_hold_seconds=0
        fi
      else
        unknown_hold_seconds=0
      fi
      _patrol_status_activity "$activity_active" "$_LAST_ACTIVITY_KNOWN"
      if (( hold_had_tracking && _LAST_ACTIVITY_KNOWN == 1 && _LAST_SMART_ACTIVE == 0 && _LAST_TRACKING_ACTIVE == 0 )); then
        if (( nadir_enabled )) && _patrol_nadir_decide; then break; fi
        if [[ -n "$cue_query" ]] && _patrol_poll_cues 1; then break; fi
      fi
    done
    if (( waited > 0 )); then
      (( unknown_seconds == 0 )) || unknown_info=", unknown ${unknown_seconds}s"
      log "$cam_name" "info" "Activity hold ended after ${waited}s (tracking ${tracking_seconds}s, smart ${smart_seconds}s, motion ${motion_seconds}s${unknown_info})"
    fi
    if (( activity_active == 0 && cue_in_progress == 0 )); then
      _patrol_status_tick patrolling
    fi
    if (( cue_pending >= 0 )); then
      printf -v now '%(%s)T' -1
      local cue_age=$(( now - cue_matched_at ))
      if (( cue_age > 15 )); then
        cue_pending=-1
        nadir_event_cutoff=0
        cue_resume=1
        log "$cam_name" "info" "Cue dropped — ${cue_age}s old"
        if (( cue_in_progress )); then
          _patrol_end_cue_hold
          slot=${presets[$idx]}
        fi
      fi
    fi
    # Dynamic auto-tracking: tracking may have moved the camera, so reset
    # expected position and advance to next preset (don't snap back).
    # A capped hold also advances, or continuous activity keeps one slot forever.
    local hold_advances=0
    if [[ "$dyn_tracking" == "true" ]] && (( tracking_enabled == 1 )); then
      hold_advances=1
    elif (( hold_capped && step_goto_idx == idx )); then
      hold_advances=1
    fi
    if (( hold_advances && waited > 0 && cue_resume == 0 && cue_pending < 0 )); then
      expected_pan=-1; expected_tilt=-1; expected_zoom=-1
      acquisition_state="acquiring"
      acquisition_streak=0
      # Advance to next preset — tracking served as the dwell for this one,
      # so don't snap back to the same position the camera just tracked away from
      idx=$(( (idx + 1) % ${#presets[@]} ))
      step_repeated=0
      # Home between cycles: visit home position when cycle wraps
      if [[ "$home_between_cycles" == "true" ]] && (( idx == 0 )); then
        settle_seconds=$camera_settle_seconds
        poll_interval_s=$camera_poll_interval_s
        if ! _patrol_home_dwell "$cam_id" "$cam_name" "$dwell" "$motion_hold" \
             "$settle_seconds" "$manual_hold" "$dyn_tracking" "$poll_interval_s"; then
          continue  # Interrupted — back to top for hold/tracking checks
        fi
      fi
      slot="${presets[$idx]}"
    fi
    if (( cue_pending >= 0 )); then
      if (( cue_pending != nadir_cue_index )); then nadir_event_cutoff=0; fi
      slot=${cue_slots[$cue_pending]}
      cue_slot=$slot
      cue_hold=${cue_holds[$cue_pending]}
      status_cue_camera=${cue_names[$cue_pending]}
      status_cue_changed=1
      status_idle_state=cued
      cue_in_progress=1
      cue_resume=1
      cue_pending=-1
    else
      cue_resume=0
    fi

    # --- Move to next preset ---
    if (( startup_settle_pending == 1 )); then
      _patrol_wait_for_camera_settle "$cam_id" "$cam_name" 30 || true
      if _patrol_lease_changed; then continue; fi
      startup_settle_pending=0
    fi
    # A cue for the current slot sends no goto, so no write finds the lease.
    if _patrol_lease_changed; then continue; fi
    if (( cue_in_progress == 0 && ${#order_rows[@]} )); then
      _patrol_apply_order || continue
    fi
    local code goto_skipped=0
    # The skip flag must not outlive its cue, or a real goto loses its target state.
    if (( cue_in_progress && cue_no_goto )); then
      code=200
      goto_skipped=1
    else
      cue_no_goto=0
      # Set this also for a rejected goto, so that a capped hold tries the next slot.
      (( cue_in_progress )) || step_goto_idx=$idx
      api_post_with_retry "/cameras/$cam_id/ptz/goto/$slot" 2 3 >/dev/null || true
      code="$_LAST_HTTP_CODE"
    fi

    case "$code" in
      leased) continue ;;
      200|204)
        slot_dwell=$dwell
        if [[ -n "$slot" ]]; then
          slot_dwell=${preset_dwells[$slot]:-$dwell}
          if (( order_current )); then
            slot_dwell=${order_dwells[$slot]:-${order_dwell:-$slot_dwell}}
          fi
        fi
        (( cue_in_progress == 0 )) || slot_dwell=$cue_hold
        local slot_max_settle=$(( slot_dwell / 2 ))
        (( slot_max_settle < 1 )) && slot_max_settle=1
        settle_seconds=$configured_settle_seconds
        (( settle_seconds > slot_max_settle )) && settle_seconds=$slot_max_settle
        poll_interval_s=$(( slot_dwell / 3 ))
        (( poll_interval_s > 5 )) && poll_interval_s=5
        (( poll_interval_s < 2 )) && poll_interval_s=2
        if (( goto_skipped == 0 )); then
          last_goto_ts=$(date +%s)
          _patrol_record_goto_start
          acquisition_state="acquiring"
          acquisition_streak=0
        fi
        top_drift_attempts=0
        top_drift_streak=0
        top_previous_drift=0
        # Set expected position from preset data.  is_externally_controlled()
        # compares these against the live /ptz/position (motor steps), so the
        # coordinate system matches directly — no ISP zoom scaling needed.
        if (( goto_skipped == 0 )); then
          IFS=$'\t' read -r expected_pan expected_tilt expected_zoom <<< "$(get_preset_ptz "$preset_positions" "$slot")"
          goto_retry_count=0
          own_event_since=0
          own_event_capped=0
          log "$cam_name" "info" "→ Slot $slot [HTTP $code]"
          # Without a position target, acquisition is not possible.
          if (( expected_pan < 0 && expected_tilt < 0 && expected_zoom < 0 )); then
            _patrol_record_good_move "$slot" http
          fi
        fi
        last_commanded_slot=$slot
        status_slot=$slot
        cue_no_goto=0
        (( cue_in_progress == 0 )) || _patrol_status_tick cued
        ;;
      404)
        status_slot=""
        log "$cam_name" "error" "Preset slot $slot not found (HTTP 404) — advancing"
        if (( cue_in_progress == 0 )); then
          idx=$(( (idx + 1) % ${#presets[@]} ))
          step_repeated=0
        fi
        continue
        ;;
      "")
        status_slot=""
        log "$cam_name" "error" "No response from goto command — advancing"
        if (( cue_in_progress == 0 )); then
          idx=$(( (idx + 1) % ${#presets[@]} ))
          step_repeated=0
        fi
        continue
        ;;
      *)
        status_slot=""
        log "$cam_name" "warn" "Unexpected HTTP $code on goto slot $slot"
        (( cue_in_progress == 0 )) || continue
        ;;
    esac

    # Dwell at current preset, polling for PTZ drift and motion.
    # Uses adaptive poll_interval_s and the /ptz/position endpoint to detect
    # pan/tilt/zoom changes (manual control via the Protect app).
    local dwell_remaining=$slot_dwell
    local dwell_interrupted=0
    local dwell_activity_checked=0
    local dwell_unknown_seconds=0
    local dwell_drift_attempts=0 dwell_drift_streak=0 dwell_previous_drift=0
    local dwell_drift_attempt_limit=3
    while (( dwell_remaining > 0 )); do
      local poll_iv=$(( dwell_remaining < poll_interval_s ? dwell_remaining : poll_interval_s ))
      sleep "$poll_iv"
      dwell_remaining=$(( dwell_remaining - poll_iv ))
      if _patrol_lease_gate; then continue 2; fi

      # Single camera state fetch for tracking check (fail-safe: hold position).
      local cam_state=""
      if api_get_camera_state "$cam_id"; then
        cam_state="$_CACHED_CAM_STATE"
      else
        dwell_drift_attempts=0
        dwell_drift_streak=0
        dwell_previous_drift=0
        dwell_unknown_seconds=$(( dwell_unknown_seconds + poll_iv ))
        if (( dwell_unknown_seconds >= 300 )); then
          log "$cam_name" "warn" "Camera unreadable for $(( dwell_unknown_seconds / 60 ))m during dwell — holding position (no activity check succeeded)"
          _patrol_status_tick unreadable
          dwell_unknown_seconds=0
        fi
        _patrol_status_activity 1 0
        continue
      fi

      # Classify activity before the external-control check so the freshest live
      # tracking state can suppress drift detection without changing priority.
      local activity_active=0
      if is_tracking "$cam_id" "$motion_hold" "$last_goto_ts" "$settle_seconds" "$cam_state"; then
        activity_active=1
      fi
      _patrol_refresh_camera_name
      if (( _LAST_TRACKING_ACTIVE == 1 )); then
        _LAST_LIVE_POSITION=""
        expected_pan=-1; expected_tilt=-1; expected_zoom=-1
        acquisition_state="acquiring"
        acquisition_streak=0
      fi
      if (( _LAST_ACTIVITY_KNOWN == 1 )); then
        dwell_activity_checked=1
        dwell_unknown_seconds=0
      else
        dwell_unknown_seconds=$(( dwell_unknown_seconds + poll_iv ))
        if (( dwell_unknown_seconds >= 300 )); then
          log "$cam_name" "warn" "Camera unreadable for $(( dwell_unknown_seconds / 60 ))m during dwell — holding position (no activity check succeeded)"
          _patrol_status_tick unreadable
          dwell_unknown_seconds=0
        fi
      fi
      _patrol_status_activity "$activity_active" "$_LAST_ACTIVITY_KNOWN"

      # The requests of this poll can take many seconds.
      if _patrol_lease_changed; then continue 2; fi

      # Check for external control during dwell (pan/tilt/zoom drift via /ptz/position).
      # Skip when live auto-tracking is enabled — the camera may have moved to track a
      # target, which is not external control.
      if (( _LAST_TRACKING_ACTIVE == 0 )); then
        local external_controlled=0
        is_externally_controlled "$cam_id" "$cam_name" "$settle_seconds" "$last_goto_ts" "$expected_pan" "$expected_tilt" "$expected_zoom" "$acquisition_state" "$acquisition_streak" "$goto_start"
        external_controlled=$?
        if [[ "$acquisition_state" == acquiring && "$_LAST_ACQUISITION_STATE" == acquired ]]; then
          _patrol_record_good_move "$last_commanded_slot" position
        fi
        acquisition_state="$_LAST_ACQUISITION_STATE"
        acquisition_streak=$_LAST_ACQUISITION_STREAK
        if (( _LAST_AT_HOMEVIEW == 1 )); then
          expected_pan=-1; expected_tilt=-1; expected_zoom=-1
          acquisition_state="none"
          acquisition_streak=0
        fi
        if [[ "$acquisition_state" == acquiring ]] && (( external_controlled == 0 || _LAST_GOTO_FAILED == 1 )) && _patrol_refresh_missed_target; then
          external_controlled=1
          _LAST_GOTO_FAILED=0
        fi
        if (( external_controlled == 0 )); then
          if (( dwell_drift_streak > 0 && _LAST_DRIFT_MAGNITUDE * 4 >= dwell_previous_drift * 3 )); then
            if ! _patrol_start_manual_hold; then continue 2; fi
            log "$cam_name" "info" "External control detected — holding patrol for ${manual_hold}s"
            _patrol_status_tick holding_manual
            dwell_drift_attempts=0
            dwell_drift_streak=0
            dwell_previous_drift=0
            dwell_interrupted=1
            break
          fi
          dwell_drift_attempts=$(( dwell_drift_attempts + 1 ))
          if (( dwell_drift_attempts >= dwell_drift_attempt_limit )); then
            log "$cam_name" "debug" "PTZ drift did not persist during dwell — continuing"
            dwell_drift_attempts=0
            dwell_drift_streak=0
            dwell_previous_drift=0
          elif (( dwell_drift_streak > 0 )); then
            dwell_drift_streak=0
            dwell_previous_drift=0
          else
            dwell_drift_streak=1
            dwell_previous_drift=$_LAST_DRIFT_MAGNITUDE
          fi
        elif (( _LAST_GOTO_FAILED == 1 )); then
          dwell_drift_attempts=0
          dwell_drift_streak=0
          dwell_previous_drift=0
          # After a hold, check the position again before any retry.
          if ! _patrol_hold_own_smart_event "$poll_interval_s"; then
            continue
          fi
          if _patrol_reissue_failed_goto "$cam_id" "$cam_name" "$slot" "$goto_retry_limit"; then
            continue
          fi
          break
        else
          dwell_drift_attempts=0
          dwell_drift_streak=0
          dwell_previous_drift=0
        fi
      else
        dwell_drift_attempts=0
        dwell_drift_streak=0
        dwell_previous_drift=0
      fi

      # Check for new motion/tracking during dwell (catches pan/tilt manual
      # control since motor movement triggers the motion sensor).
      # Pass last_goto_ts + settle_seconds so motor-induced motion is filtered.
      if (( activity_active )); then
        _LAST_LIVE_POSITION=""
        log "$cam_name" "info" "Activity during dwell — holding"
        dwell_interrupted=1
        break
      fi
      if (( _LAST_ACTIVITY_KNOWN == 1 && _LAST_TRACKING_ACTIVE == 0 && dwell_drift_attempts == 0 )) && [[ -n "$cue_query" ]]; then
        if _patrol_poll_cues; then break; fi
      fi
    done

    if (( dwell_activity_checked == 0 )); then
      log "$cam_name" "warn" "No successful activity checks during dwell — holding patrol"
      dwell_interrupted=1
    fi

    if (( dwell_interrupted || cue_in_progress )); then
      continue  # Skip advancing — go back to top of loop (hold/tracking checks)
    fi

    if (( cue_pending < 0 || step_repeated || (slot_dwell - dwell_remaining) * 2 >= slot_dwell )); then
      idx=$(( (idx + 1) % ${#presets[@]} ))
      step_repeated=0
    else
      step_repeated=1
    fi
    (( cue_pending < 0 )) || continue

    # Home between cycles: visit home position when cycle wraps back to first preset
    if [[ "$home_between_cycles" == "true" ]] && (( idx == 0 )); then
      settle_seconds=$camera_settle_seconds
      poll_interval_s=$camera_poll_interval_s
      if ! _patrol_home_dwell "$cam_id" "$cam_name" "$dwell" "$motion_hold" \
           "$settle_seconds" "$manual_hold" "$dyn_tracking" "$poll_interval_s"; then
        continue  # Interrupted — back to top for hold/tracking checks
      fi
    fi
  done
}
