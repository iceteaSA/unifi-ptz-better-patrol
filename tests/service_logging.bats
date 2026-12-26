#!/usr/bin/env bats

load test_helper

@test "service bounds runaway logging without a daily silence window" {
  local line interval="" burst=""
  while IFS= read -r line; do
    case "$line" in
      LogRateLimitIntervalSec=*) interval=${line#*=} ;;
      LogRateLimitBurst=*) burst=${line#*=} ;;
    esac
  done < "$BATS_TEST_DIRNAME/../ptz-patrol.service"
  [ "$interval" = 30s ]
  [ "$burst" = 2000 ]
}

@test "service disables core dumps containing in-memory credentials" {
  local line core=""
  while IFS= read -r line; do
    [[ "$line" != LimitCORE=* ]] || core=${line#*=}
  done < "$BATS_TEST_DIRNAME/../ptz-patrol.service"
  [ "$core" = 0 ]
}

@test "service restarts after every exit without a start limit" {
  local line section="" restart="" delay="" limit=""
  while IFS= read -r line; do
    case "$line" in
      \[*\]) section=$line ;;
      Restart=*) restart=$section${line#*=} ;;
      RestartSec=*) delay=$section${line#*=} ;;
      StartLimitIntervalSec=*) limit=$section${line#*=} ;;
    esac
  done < "$BATS_TEST_DIRNAME/../ptz-patrol.service"
  [ "$restart" = '[Service]always' ]
  [ "$delay" = '[Service]10' ]
  # systemd ignores this key outside of [Unit].
  [ "$limit" = '[Unit]0' ]
}
