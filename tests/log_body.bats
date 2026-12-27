#!/usr/bin/env bats

load log_body_helper

# body_prepare keeps the EXIT trap of api_init away from Bats.
teardown() { api_cleanup; }

CAMERAS='[{"id":"cam1","name":"Yard","type":"UVC G6 PTZ","state":"CONNECTED"}]'

@test "a GET that logs in again after a 401 captures only the JSON body" {
  body_prepare '401 ' "200 $CAMERAS"
  body_capture api_get_with_retry /cameras 3 5
  [ "$CAPTURED_RC" -eq 0 ]
  [ "$CAPTURED" = "$CAMERAS" ]
  [[ "$JOURNAL" == *'[WARN] [api] Auth error on GET /cameras (HTTP 401) — re-authenticating'* ]]
  [[ "$JOURNAL" == *'[INFO] [api] Authenticated'* ]]
}

@test "a GET with a rejected new login captures nothing and logs the cause" {
  body_prepare '401 '
  AUTH_MODE=rate-limited
  body_capture api_get_with_retry /cameras 3 5
  [ "$CAPTURED_RC" -eq 1 ]
  [ -z "$CAPTURED" ]
  [[ "$JOURNAL" == *'[ERROR] [api] Auth failed — login rate-limited (HTTP 429)'* ]]
}

@test "a GET that gets invalid JSON first captures only the valid body" {
  body_prepare '200 <html>starting</html>' "200 $CAMERAS"
  body_capture api_get_with_retry /cameras 3 5
  [ "$CAPTURED_RC" -eq 0 ]
  [ "$CAPTURED" = "$CAMERAS" ]
  [[ "$JOURNAL" == *'[WARN] [api] GET /cameras returned 200 but invalid JSON (attempt 1/3)'* ]]
}

@test "a GET that gets a server error first captures only the JSON body" {
  body_prepare '503 ' "200 $CAMERAS"
  body_capture api_get_with_retry /cameras 3 5
  [ "$CAPTURED_RC" -eq 0 ]
  [ "$CAPTURED" = "$CAMERAS" ]
  [[ "$JOURNAL" == *'[DEBUG] [api] GET /cameras returned HTTP 503 curl rc=0 (attempt 1/3)'* ]]
  [[ "$JOURNAL" != *Authenticated* ]]
}

@test "an hourly login between two GET attempts does not go into the body" {
  body_prepare '503 ' "200 $CAMERAS"
  _LAST_AUTH=0
  # Without debug lines, only the login can write to the captured output.
  _LOG_LEVEL=2
  body_capture api_get_with_retry /cameras 3 5
  [ "$CAPTURED_RC" -eq 0 ]
  [ "$CAPTURED" = "$CAMERAS" ]
  [[ "$JOURNAL" == *'[INFO] [api] Authenticated'* ]]
}

@test "a POST that logs in again after a 401 captures only the HTTP code" {
  body_prepare '401 ' '204 '
  body_capture api_post_with_retry /cameras/cam1/ptz/goto/1 2 3
  [ "$CAPTURED_RC" -eq 0 ]
  [ "$CAPTURED" = 204 ]
  [[ "$JOURNAL" == *'[WARN] [api] Auth error on POST /cameras/cam1/ptz/goto/1 (HTTP 401) — re-authenticating'* ]]
  [[ "$JOURNAL" == *'[INFO] [api] Authenticated'* ]]
}

@test "a POST that gets a server error first captures only the HTTP code" {
  body_prepare '503 ' '200 '
  body_capture api_post_with_retry /cameras/cam1/ptz/goto/1 2 3
  [ "$CAPTURED_RC" -eq 0 ]
  [ "$CAPTURED" = 200 ]
  [[ "$JOURNAL" == *'[DEBUG] [api] POST /cameras/cam1/ptz/goto/1 returned HTTP 503 (attempt 1/2)'* ]]
}

@test "discovery finds the cameras when the camera list needs a new login" {
  body_prepare '401 ' "200 $CAMERAS" '200 [{"slot":0,"name":"Gate","ptz":{"pan":1,"tilt":2,"zoom":3}}]'
  body_capture discover_ptz_cameras
  [ "$CAPTURED_RC" -eq 0 ]
  [ "$(jq -r '.[] | "\(.id) \(.preset_count)"' <<< "$CAPTURED")" = 'cam1 1' ]
  [[ "$JOURNAL" == *'(HTTP 401) — re-authenticating'*'Authenticated'* ]]
}

@test "a position read keeps its login lines for the journal" {
  body_prepare '401 ' '200 {"steps":{"pan":10,"tilt":20,"zoom":30}}'
  body_capture api_get_ptz_position cam1
  [ "$CAPTURED" = $'10\t20\t30' ]
  [[ "$JOURNAL" == *'(HTTP 401) — re-authenticating'*'Authenticated'* ]]
}
