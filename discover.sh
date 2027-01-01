#!/bin/bash
# Can be sourced for functions or run directly for discovery output.

SCRIPT_DIR="${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"
source "$SCRIPT_DIR/api.sh"

_DISCOVER_PTZ_FILTER='
  def is_ptz_camera:
    (.featureFlags.isPtz // false) or
    (.featureFlags.canPtz // false) or
    ((.type // "") | test("PTZ"; "i"));
'

# The daemon sets this path. Discovery runs in a command substitution there, so a
# file must keep the set of skipped cameras. If the path is empty, no file is made.
_DISCOVER_SKIPPED_FILE=""

# Log the PTZ cameras that discovery skips, if their set is not the same as in the
# file. The log lines go to stderr, because callers capture stdout.
_discover_log_skipped() {
  local rows id state name ids="" last=""
  # Bash joins adjacent tabs when it reads a row, so no field can be empty.
  rows=$(printf '%s' "$1" | jq -r "$_DISCOVER_PTZ_FILTER"'
    def text($default): (. // "") | tostring | if test("\\S") then . else $default end;
    map(select(.state != "CONNECTED" and is_ptz_camera)) | sort_by(.id) | .[]
    | [(.id | text("no id")), (.state | text("UNKNOWN")), (.name | text("(unnamed)"))] | @tsv
  ' 2>/dev/null) || return 0
  if [[ -n "$rows" ]]; then
    while IFS=$'\t' read -r id state name; do ids+="$id "; done <<< "$rows"
  fi
  if [[ -n "$_DISCOVER_SKIPPED_FILE" ]]; then
    if [[ -f "$_DISCOVER_SKIPPED_FILE" ]]; then last=$(< "$_DISCOVER_SKIPPED_FILE"); fi
    [[ "$ids" != "$last" ]] || return 0
    ( umask 077; printf '%s' "$ids" > "$_DISCOVER_SKIPPED_FILE" ) 2>/dev/null || true
  fi
  [[ -n "$rows" ]] || return 0
  while IFS=$'\t' read -r id state name; do
    log "main" "warn" "$name ($id): state $state — skipped by discovery" >&2
  done <<< "$rows"
}

# Returns JSON array of PTZ cameras with their presets and position data.
# Presets are fetched from the per-camera /ptz/preset endpoint because
# ptzPresetPositions on the camera object is empty on many firmware versions.
discover_ptz_cameras() {
  local all_cameras
  all_cameras=$(api_get_with_retry "/cameras" 3 5) || { echo "[]"; return 1; }

  _discover_log_skipped "$all_cameras"

  # First pass: extract connected PTZ cameras (no presets yet)
  local ptz_cameras
  ptz_cameras=$(printf '%s' "$all_cameras" | jq "$_DISCOVER_PTZ_FILTER"'
    [.[] | select(.state == "CONNECTED" and is_ptz_camera) | {
      id,
      name,
      type,
      state,
      is_ptz: (.featureFlags.isPtz // false),
      zoom_position: (.ispSettings.zoomPosition // -1),
      is_person_tracking: (
        .smartDetectSettings.autoTrackingObjectTypes // [] | map(select(. == "person")) | length > 0
      ),
      auto_tracking_types: (.smartDetectSettings.autoTrackingObjectTypes // []),
      auto_tracking_with_zoom: .smartDetectSettings.autoTrackingWithZoom,
      feature_ptz: .featureFlags.isPtz,
      feature_liveview_tracking: .featureFlags.hasLiveviewTracking,
      feature_vehicle_tracking: .featureFlags.supportPtzVehicleTracking,
      active_patrol_slot: (.activePatrolSlot // null),
      return_home_ms: (.ptz.returnHomeAfterInactivityMs // null)
    }]
  ')

  local count
  count=$(printf '%s' "$ptz_cameras" | jq 'length')

  # Second pass: fetch presets per camera via the /ptz/preset endpoint
  local i cam_id presets result="[]"
  for (( i = 0; i < count; i++ )); do
    cam_id=$(printf '%s' "$ptz_cameras" | jq -r ".[$i].id")
    presets=$(api_get_with_retry "/cameras/$cam_id/ptz/preset" 2 3 2>/dev/null) || presets="[]"
    # Normalize preset fields
    presets=$(printf '%s' "$presets" | jq '[. // [] | sort_by(.slot) | .[] | {slot, name, ptz: {pan: .ptz.pan, tilt: .ptz.tilt, zoom: .ptz.zoom}}]' 2>/dev/null) || presets="[]"

    # Merge presets into the camera object
    result=$(printf '%s' "$result" | jq --slurpfile cam <(printf '%s' "$ptz_cameras" | jq ".[$i]") \
      --slurpfile presets <(printf '%s' "$presets") \
      '. + [$cam[0] + {presets: $presets[0], preset_count: ($presets[0] | length)}]')
  done

  printf '%s' "$result"
}

# Print ids of discovered PTZ cameras whose names are shared by another PTZ camera.
discover_duplicate_names() {
  local groups
  groups=$(discover_duplicate_name_groups "$1") || return 1
  jq -r --slurpfile groups <(printf '%s' "$groups") '[$groups[0][][].id] as $ids | .[] | select(.id as $id | $ids | index($id)) | .id' <<< "$1"
}

# Print duplicate-name groups for one warning per shared name.
discover_duplicate_name_groups() {
  jq -c '[.[] | select(.is_ptz == true or ((.type // "") | test("PTZ"; "i"))) | {name, id}] | group_by(.name) | map(select(length > 1))' <<< "$1"
}

# Return a short id suffix only when this camera has a duplicate PTZ name.
discover_id_suffix() {
  local cameras_json=$1
  local cam_id=$2
  local duplicate_ids
  duplicate_ids=$(discover_duplicate_names "$cameras_json") || return 1
  if [[ $'\n'"$duplicate_ids"$'\n' == *$'\n'"$cam_id"$'\n'* ]]; then
    printf '%s\n' "${cam_id: -6}"
  fi
}

# Format complete per-camera discovery blocks, including tracking state.
discover_camera_lines() {
  jq -r '.[] |
    "\n  \(.name)",
    "  Model:            \(.type)",
    "  ID:               \(.id)",
    "  PTZ (firmware):   \(.is_ptz // .featureFlags.isPtz // false)",
    "  Auto-tracking now: \(if (((.auto_tracking_types // .smartDetectSettings.autoTrackingObjectTypes) // []) | length) == 0 then "off" else ((.auto_tracking_types // .smartDetectSettings.autoTrackingObjectTypes) | join(", ")) end)",
    "  Tracking support: \(if (if .feature_ptz == null then .featureFlags.isPtz else .feature_ptz end) == null or (if .feature_liveview_tracking == null then .featureFlags.hasLiveviewTracking else .feature_liveview_tracking end) == null then "unknown" elif (if .feature_ptz == null then .featureFlags.isPtz else .feature_ptz end) and (if .feature_liveview_tracking == null then .featureFlags.hasLiveviewTracking else .feature_liveview_tracking end) then (["person"] + (if (.feature_vehicle_tracking // .featureFlags.supportPtzVehicleTracking) then ["vehicle"] else [] end) | join(", ")) else "unknown" end)",
    "  Tracking with zoom: \(if (if .auto_tracking_with_zoom == null then .smartDetectSettings.autoTrackingWithZoom else .auto_tracking_with_zoom end) == null then "unknown" elif (if .auto_tracking_with_zoom == null then .smartDetectSettings.autoTrackingWithZoom else .auto_tracking_with_zoom end) then "on" else "off" end)",
    "  Current zoom:     \(.zoom_position // -1)%",
    "  Presets:          \(.preset_count // 0)",
    ((.presets // [])[] | "    Slot \(.slot): \(.name // "(unnamed)")  [pan=\(.ptz.pan // "?") tilt=\(.ptz.tilt // "?") zoom=\(.ptz.zoom // "?")]")
  ' <<< "$1"
}

# Fixed cameras are missing from the PTZ discovery result. Use the full camera list.
discover_cue_lines() {
  jq -r --slurpfile cameras <(printf '%s' "$2") '
    def zone($source; $requested):
      ([$source.smartDetectZones[]? | select(($requested | type) == "string" and .name == $requested)][0]
        // [$source.smartDetectZones[]? | select((.id | tostring) == ($requested | tostring))][0]);
    (if has("nadir_handoff") then "    nadir_handoff:              \(.nadir_handoff | tojson)" else empty end),
    ((if .cues == null then [] else .cues end)
    | if type != "array" then "    cues:                       invalid (expected array)"
      elif length == 0 then "    cues:                       none"
      else .[] | if type != "object" then "    cue:                        invalid entry" else
        . as $cue
        | ([$cameras[0][] | select(.id == $cue.camera_id)][0]) as $source
        | "    cue:                        \($source.name // .camera_id)→\(.slot)\(if $source == null then " [unknown camera id]" else "" end) types=\((if .types == null then ["person"] else .types end) | tojson) hold=\(if .hold_seconds == null then 30 else .hold_seconds end)s cooldown=\(if .cooldown_seconds == null then 120 else .cooldown_seconds end)s"
          + (if has("zones") then " zones=" + (if (.zones | type) != "array" then "invalid" else
              [.zones[] | . as $requested | zone($source; $requested) as $zone
                | if $zone == null then "\($requested) [unknown zone]" else ($zone.name // ($zone.id | tostring)) end]
              | join(", ") end) else "" end)
      end end)
  ' <<< "$1"
}

# Resolve per-camera settings: override > defaults
get_camera_config() {
  local cam_id=$1
  local overrides
  overrides=$(cfg ".camera_overrides[\"$cam_id\"] // {}")

  local defaults
  defaults=$(cfg '.defaults')

  # Merge: overrides win over defaults
  printf '%s' "$defaults" | jq --slurpfile o <(printf '%s' "$overrides") '
    del(.nadir_handoff) * $o[0]
  '
}

# Read installed version metadata without spawning external processes.
PTZ_PATROL_VERSION="1.12.0" # x-release-please-version
get_install_version() {
  local version=$PTZ_PATROL_VERSION ref=unknown commit=unknown dirty=false key value
  if [[ -r "$SCRIPT_DIR/VERSION" ]]; then
    IFS= read -r version < "$SCRIPT_DIR/VERSION" || true
    version=${version%$'\r'}
    [[ -n "$version" ]] || version=$PTZ_PATROL_VERSION
  fi
  if [[ -r "$SCRIPT_DIR/install-info" ]]; then
    while IFS='=' read -r key value; do
      value=${value%$'\r'}
      case "$key" in
        ref) [[ -n "$value" ]] && ref=$value ;;
        commit) [[ -n "$value" ]] && commit=$value ;;
        dirty) dirty=$value ;;
      esac
    done < "$SCRIPT_DIR/install-info"
  fi
  local short_commit=unknown
  if [[ "$commit" =~ ^[0-9a-f]{7,40}$ ]]; then
    short_commit=${commit:0:7}
    [[ "${dirty:-false}" != true ]] || short_commit+="-dirty"
  fi
  printf '%s (%s@%s)\n' "$version" "$ref" "$short_commit"
}

# === Main (only when run directly, not sourced) ===
[[ "${BASH_SOURCE[0]}" != "$0" ]] && return 0

set -euo pipefail
api_init
if ! api_auth; then
  # The debug line of the shared limit is not visible at the default log level.
  (( _LOGIN_SLOT_WAIT == 0 )) ||
    log "api" "error" "The shared login limit has no free slot — run this command again in ${_LOGIN_SLOT_WAIT}s"
  exit 1
fi

echo "=== Discovering PTZ cameras — ptz-patrol $(get_install_version) ==="
cameras=$(discover_ptz_cameras)
count=$(echo "$cameras" | jq 'length')

if (( count == 0 )); then
  echo "No PTZ cameras found."
  exit 0
fi

echo "Found $count PTZ camera(s):"
discover_camera_lines "$cameras"

echo ""
echo "=== Effective config per camera ==="
webhook_status=off
[[ -z "$_STATUS_WEBHOOK_URL" ]] || webhook_status=on
cue_cameras=""
for (( i = 0; i < count; i++ )); do
  cam_id=$(echo "$cameras" | jq -r ".[$i].id")
  cam_name=$(echo "$cameras" | jq -r ".[$i].name")
  cam_config=$(get_camera_config "$cam_id")
  # jq's // treats false as missing, so `.enabled // true` cannot read false.
  enabled=$(echo "$cam_config" | jq -r 'if .enabled == null then true else .enabled end')

  echo ""
  echo "  $cam_name ($cam_id)"
  echo "    enabled:                    $enabled"
  echo "    dwell_seconds:              $(echo "$cam_config" | jq -r '.dwell_seconds // 30')"
  preset_dwell=$(echo "$cam_config" | jq -c 'if .preset_dwell_seconds == null then null else .preset_dwell_seconds end')
  [[ "$preset_dwell" != "null" ]] || preset_dwell=none
  echo "    preset_dwell_seconds:       $preset_dwell"
  echo "    path_mode:                  $(echo "$cam_config" | jq -r '.path_mode // "loop"')"
  order_config=$(jq -c 'select(.preset_orders != null and .preset_orders != []) | .preset_orders' <<< "$cam_config")
  if [[ -n "$order_config" ]]; then
    echo "    preset_orders:              $order_config"
  fi
  cue_config=$(jq -c '.cues // []' <<< "$cam_config")
  if [[ "$cue_config" != '[]' && -z "$cue_cameras" ]]; then
    cue_cameras=$(api_get_with_retry /cameras 2 3) || cue_cameras='[]'
  fi
  discover_cue_lines "$cam_config" "${cue_cameras:-[]}"
  echo "    auto_tracking_object_types: $(echo "$cam_config" | jq -c 'if .auto_tracking_object_types == null then ["person"] else .auto_tracking_object_types end')"
  echo "    auto_tracking_with_zoom:    $(echo "$cam_config" | jq -r 'if .auto_tracking_with_zoom == null then "camera setting" else .auto_tracking_with_zoom end')"
  echo "    status_webhook_url:         $webhook_status"
  echo "    status_heartbeat_seconds:   $(echo "$cam_config" | jq -r 'if .status_heartbeat_seconds == null then 300 else .status_heartbeat_seconds end')"
  echo "    motion_hold:                $(echo "$cam_config" | jq -r '.motion_hold_seconds // 15')s"
  echo "    max_tracking_wait:          $(echo "$cam_config" | jq -r '.max_tracking_wait // 300')s"
  echo "    max_smart_wait:             $(jq -r '(if .max_smart_wait == null then 1800 else .max_smart_wait end) as $v | if ($v | type) == "number" and $v >= 0 and ($v | floor) == $v then $v else 1800 end' <<< "$cam_config")s"
  echo "    manual_control_hold:        $(echo "$cam_config" | jq -r '.manual_control_hold_seconds // 120')s"
  echo "    ptz_settle:                 $(echo "$cam_config" | jq -r '.ptz_settle_seconds // 10')s"
  override_slots=$(echo "$cam_config" | jq -r '.preset_slots // empty')
  if [[ -n "$override_slots" ]]; then
    echo "    preset_slots:               $override_slots (override)"
  else
    echo "    preset_slots:               all discovered"
  fi
done

echo ""
echo "=== Full camera dump (for debugging tracking fields) ==="
echo "Run this to inspect raw fields on a specific camera:"
echo ""
echo "  source $SCRIPT_DIR/api.sh && api_init && api_auth"
echo "  api_get_with_retry /cameras/YOUR_CAM_ID | jq 'keys'"
echo "  api_get_with_retry /cameras/YOUR_CAM_ID | jq '{isAutoTracking, isPtzAutoTracking, isTracking, lastMotion, lastSmartDetect, ispSettings: {zoomPosition: .ispSettings.zoomPosition}, featureFlags: {isPtz: .featureFlags.isPtz}}'"
