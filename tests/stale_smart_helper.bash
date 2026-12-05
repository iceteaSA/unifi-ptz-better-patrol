#!/usr/bin/env bash

source "$BATS_TEST_DIRNAME/activity_hold_helper.bash"

STALE_EVENTS=()
STALE_REQUESTS=""
STALE_FIELD_START=1796382997
STALE_FIELD=0
STALE_LONG=0
STALE_JQ_COUNTS=""

jq() {
  if [[ -n "$STALE_JQ_COUNTS" && "$1" == -rs ]]; then printf 'event jq\n' >> "$STALE_JQ_COUNTS"; fi
  command jq "$@"
}

printf() {
  if [[ "$#" == 4 && "$1" == -v && "$3" == '%(%s)T' && "$4" == -1 ]]; then
    builtin printf -v "$2" '%s' "$FIELD_NOW"
  else
    # shellcheck disable=SC2059
    builtin printf "$@"
  fi
}

api_get() {
  [[ "$1" == /events\?* ]] || return 99
  local -a requests=()
  mapfile -t requests < "$STALE_REQUESTS"
  local response=${STALE_EVENTS[${#requests[@]}]:-none}
  printf '__events now=%s url=%s\n' "$FIELD_NOW" "$1" >> "$STALE_REQUESTS"
  printf '__events now=%s url=%s\n' "$FIELD_NOW" "$1"
  _LAST_HTTP_CODE=200 _LAST_CURL_RC=0 _LAST_BODY='[]'
  if (( STALE_LONG )); then
    local event_start=1000000 request_start
    if (( FIELD_NOW >= 2800 )); then event_start=2800000; fi
    [[ "$1" =~ start=(-?[0-9]+)\& ]] || return 98
    request_start=${BASH_REMATCH[1]}
    if (( request_start <= event_start )); then
      _LAST_BODY="[{\"camera\":\"cam-1\",\"start\":$event_start,\"end\":null}]"
    fi
    return 0
  fi
  if (( STALE_FIELD )); then
    [[ "$1" == *'&types=smartDetectZone&cameras=cam-1' ]] || return 98
    local elapsed=$(( FIELD_NOW - STALE_FIELD_START )) first_end=null second_end=null
    if (( elapsed >= 1729 )); then first_end=$(( (STALE_FIELD_START + 1729) * 1000 )); fi
    if (( elapsed >= 1779 )); then second_end=$(( (STALE_FIELD_START + 1779) * 1000 )); fi
    if (( elapsed >= 1727 )); then
      _LAST_BODY="[{\"camera\":\"cam-1\",\"start\":$(( (STALE_FIELD_START + 1719) * 1000 )),\"end\":$first_end,\"smartDetectTypes\":[\"person\"]},{\"camera\":\"cam-1\",\"start\":$(( (STALE_FIELD_START + 1727) * 1000 )),\"end\":$second_end,\"smartDetectTypes\":[\"face\",\"person\"]}]"
    elif (( elapsed >= 1719 )); then
      _LAST_BODY="[{\"camera\":\"cam-1\",\"start\":$(( (STALE_FIELD_START + 1719) * 1000 )),\"end\":null,\"smartDetectTypes\":[\"person\"]}]"
    fi
    return 0
  fi
  case "$response" in
    open) _LAST_BODY='[{"camera":"cam-1","start":500000,"end":null}]' ;;
    recent) _LAST_BODY="[{\"camera\":\"cam-1\",\"start\":500000,\"end\":$(( (FIELD_NOW - 30) * 1000 ))}]" ;;
    expired) _LAST_BODY="[{\"camera\":\"cam-1\",\"start\":500000,\"end\":$(( (FIELD_NOW - 31) * 1000 ))}]" ;;
    other) _LAST_BODY='[{"camera":"other","start":500000,"end":null}]' ;;
    at-latch) _LAST_BODY='[{"camera":"cam-1","start":1120000,"end":null}]' ;;
    new) _LAST_BODY='[{"camera":"cam-1","start":1120001,"end":null}]' ;;
    http) _LAST_HTTP_CODE=503 ;;
    curl) _LAST_HTTP_CODE=000 _LAST_CURL_RC=28 ;;
    empty) _LAST_BODY='' ;;
    documents) _LAST_BODY=$'[]\n[]' ;;
    none) ;;
    *) return 98 ;;
  esac
}

sleep() {
  FIELD_NOW=$(( FIELD_NOW + $1 ))
  if (( STALE_FIELD )); then
    if (( FIELD_GOTOS == 1 && FIELD_NOW < STALE_FIELD_START + 1719 )); then
      FIELD_NOW=$(( STALE_FIELD_START + 1719 ))
    fi
    (( FIELD_NOW <= STALE_FIELD_START + 2000 )) || exit 99
    return
  fi
  if (( STALE_LONG )); then
    (( FIELD_NOW <= 10100 )) || exit 99
  else
    (( FIELD_NOW <= 1700 )) || exit 99
  fi
}

api_get_ptz_position() { printf '8500\t10200\t250\n'; }

stale_poll() {
  local rc=0
  is_tracking cam-1 60 0 0 "$1" || rc=$?
  printf '__poll now=%s rc=%s known=%s smart=%s tracking=%s\n' \
    "$FIELD_NOW" "$rc" "$_LAST_ACTIVITY_KNOWN" "$_LAST_SMART_ACTIVE" "$_LAST_TRACKING_ACTIVE" >&2
}

api_post_with_retry() {
  local -a requests=()
  mapfile -t requests < "$STALE_REQUESTS"
  printf '__goto=%s now=%s requests=%s\n' "${1##*/}" "$FIELD_NOW" "${#requests[@]}" >&2
  if (( STALE_FIELD && FIELD_GOTOS == 0 )); then
    FIELD_GOTOS=1
    _LAST_HTTP_CODE=200
    return 0
  fi
  if [[ "${STALE_NEXT:-0}" == 1 ]]; then
    FIELD_NOW=$(( FIELD_NOW + 5 ))
    activity_state
    stale_poll "$_CACHED_CAM_STATE"
    mapfile -t requests < "$STALE_REQUESTS"
    printf '__after_next requests=%s\n' "${#requests[@]}" >&2
  fi
  exit 0
}

stale_hold_probe() {
  local cap=$1 until=$2 reason=$3 STALE_NEXT=$4 at
  local STALE_LONG=0
  if [[ "$reason" == long ]]; then STALE_LONG=1; reason=smart-tracking; fi
  shift 4
  STALE_EVENTS=("$@")
  STALE_REQUESTS="$BATS_TEST_TMPDIR/events-requests"
  : > "$STALE_REQUESTS"
  local -a sequence=()
  for (( at=0; at<until; at+=5 )); do
    if [[ "$reason" == mixed ]]; then
      case "$at" in
        0) sequence+=(smart-tracking) ;;
        5) sequence+=(smart) ;;
        10) sequence+=(motion) ;;
        *) sequence+=(unknown) ;;
      esac
    elif [[ "$reason" == motion-after && "$at" -ge 125 ]]; then
      sequence+=(stale-motion)
    elif [[ "$reason" == motion-after ]]; then
      sequence+=(smart-tracking)
    else
      sequence+=("$reason")
    fi
  done
  sequence+=(clear)
  activity_hold_probe "{\"max_smart_wait\":$cap,\"max_tracking_wait\":30}" "${sequence[@]}"
}

api_get_camera_state() {
  if (( STALE_FIELD )); then
    local state=CONNECTED last_motion=0
    if (( FIELD_NOW == STALE_FIELD_START + 125 )); then state=DISCONNECTED; fi
    if (( FIELD_NOW >= STALE_FIELD_START + 30 )); then last_motion=$(( (STALE_FIELD_START + 30) * 1000 )); fi
    _CACHED_CAM_STATE="{\"id\":\"cam-1\",\"name\":\"Overwatch\",\"state\":\"$state\",\"isSmartDetected\":true,\"isMotionDetected\":false,\"lastMotion\":$last_motion,\"smartDetectSettings\":{\"autoTrackingObjectTypes\":[\"person\"]}}"
  else
    activity_state
  fi
}

api_get_with_retry() {
  if (( STALE_FIELD )); then
    api_get_camera_state
    _LAST_BODY=$_CACHED_CAM_STATE
    return 0
  fi
  if [[ "${ACTIVITY_SEQUENCE[$(( (FIELD_NOW - 1000) / 5 ))]:-}" == stale-motion ]]; then
    _LAST_BODY='{"id":"cam-1","state":"CONNECTED","isSmartDetected":true,"isMotionDetected":true}'
  else
    activity_state || return
    _LAST_BODY=$_CACHED_CAM_STATE
  fi
}

stale_field_probe() {
  STALE_FIELD=1
  STALE_REQUESTS="$BATS_TEST_TMPDIR/events-requests"
  : > "$STALE_REQUESTS"
  FIELD_NOW=$STALE_FIELD_START
  # shellcheck disable=SC2034 # get_camera_config reads this value.
  local FIELD_CONFIG='{"max_smart_wait":0,"ptz_settle_seconds":0}'
  patrol_camera cam-1 Overwatch "$FIELD_DISCOVERY"
}

stale_latch_probe() {
  local mode=$1
  STALE_REQUESTS="$BATS_TEST_TMPDIR/events-requests"
  : > "$STALE_REQUESTS"
  local smart_flag_stale_since=1120
  # shellcheck disable=SC2034
  local smart_latch_poll_failed=0 smart_latch_check_at=0
  local on='{"id":"cam-1","name":"Overwatch","state":"CONNECTED","isSmartDetected":true,"smartDetectSettings":{"autoTrackingObjectTypes":["person"]}}'
  local off='{"id":"cam-1","name":"Overwatch","state":"CONNECTED","isSmartDetected":false}'
  local explicit='{"id":"cam-1","state":"CONNECTED","isPtzAutoTracking":true,"isSmartDetected":true}'
  FIELD_NOW=1125
  case "$mode" in
    clear)
      stale_poll "$off"
      FIELD_NOW=1130
      stale_poll "$on"
      ;;
    new)
      STALE_EVENTS=(at-latch new)
      stale_poll "$on"
      FIELD_NOW=1130
      stale_poll "$on"
      FIELD_NOW=1135
      stale_poll "$on"
      FIELD_NOW=1140
      stale_poll "$on"
      ;;
    fail)
      STALE_EVENTS=(curl curl none empty empty)
      local i
      for (( i=0; i<9; i++ )); do
        stale_poll "$on"
        FIELD_NOW=$(( FIELD_NOW + 5 ))
      done
      ;;
    budget)
      STALE_JQ_COUNTS="$BATS_TEST_TMPDIR/event-jq"
      : > "$STALE_JQ_COUNTS"
      local i
      for (( i=0; i<12; i++ )); do
        stale_poll "$on"
        FIELD_NOW=$(( FIELD_NOW + 5 ))
      done
      local -a jq_calls=()
      mapfile -t jq_calls < "$STALE_JQ_COUNTS"
      printf '__event_jq=%s\n' "${#jq_calls[@]}"
      ;;
    explicit) stale_poll "$explicit" ;;
    outside) smart_flag_stale_since=0; stale_poll "$on" ;;
  esac
  local -a requests=()
  mapfile -t requests < "$STALE_REQUESTS"
  printf '__done latch=%s requests=%s\n' "$smart_flag_stale_since" "${#requests[@]}"
}
