#!/usr/bin/env bats

load log_body_helper

# body_prepare keeps the EXIT trap of api_init away from Bats.
teardown() { api_cleanup; }

EAST='{"id":"aa1","name":"East","type":"UVC G6 PTZ","state":"CONNECTED"}'
WEST='{"id":"bb2","name":"Overwatch West - PTZ","type":"UVC G6 PTZ","state":"DISCONNECTED"}'
NORTH='{"id":"cc3","name":"North","featureFlags":{"isPtz":true},"state":"CONNECTING"}'
FIXED='{"id":"dd4","name":"Door","type":"UVC G5 Bullet","state":"DISCONNECTED"}'
WEST_LINE='[WARN] [main] Overwatch West - PTZ (bb2): state DISCONNECTED — not patrolled until it is CONNECTED'
NORTH_LINE='[WARN] [main] North (cc3): state CONNECTING — not patrolled until it is CONNECTED'

# Arguments: the ids that discovery must return, then the log lines without their time.
discover_check() {
  body_capture discover_ptz_cameras
  [ "$(command jq -r 'map(.id) | join(" ")' <<< "$CAPTURED")" = "$1" ]
  [ "$(sed 's/^\[[^]]*\] //' <<< "$JOURNAL")" = "$2" ]
}

@test "discovery logs a skipped PTZ camera and does not return it" {
  body_prepare "200 [$EAST,$WEST,$FIXED]" '200 []'
  discover_check aa1 "$WEST_LINE"
}

@test "discovery logs skipped cameras again only when their set changes" {
  body_prepare "200 [$WEST]" "200 [$WEST]" "200 [$NORTH,$WEST]" "200 [$WEST,$NORTH]" "200 [$NORTH]" \
    '200 []' "200 [$NORTH]"
  discover_check '' "$WEST_LINE"
  discover_check '' ''
  discover_check '' "$WEST_LINE"$'\n'"$NORTH_LINE"
  discover_check '' ''
  discover_check '' "$NORTH_LINE"
  discover_check '' ''
  discover_check '' "$NORTH_LINE"
}

@test "a failed camera list does not change the set of skipped cameras" {
  body_prepare "200 [$WEST]" '503 ' '503 ' '503 ' "200 [$WEST]"
  _LOG_LEVEL=2
  discover_check '' "$WEST_LINE"
  discover_check '' ''
  discover_check '' ''
}

@test "a PTZ camera without a state or a name still gets a complete line" {
  body_prepare '200 [{"id":"ee5","type":"PTZ"}]'
  discover_check '' '[WARN] [main] (unnamed) (ee5): state UNKNOWN — not patrolled until it is CONNECTED'
}

@test "cleanup removes the file with the skipped cameras" {
  body_prepare "200 [$WEST]"
  discover_check '' "$WEST_LINE"
  [ -e "$_COOKIE_TEMP.skipped" ]
  api_cleanup
  [ ! -e "$_COOKIE_TEMP.skipped" ]
}
