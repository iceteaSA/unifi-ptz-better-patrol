#!/usr/bin/env bash

# shellcheck source=/dev/null
source "$BATS_TEST_DIRNAME/capped_hold_helper.bash"

MOVE_POSITION_OFFSET=0
MOVE_TARGETS=1
MOVE_END=0

printf() {
  if [[ "${1:-}" == -v && "${3:-}" == '%(%s)T' ]]; then
    builtin printf -v "$2" '%s' "$FIELD_NOW"
  else
    # shellcheck disable=SC2059 # Preserve the caller's format in this time stub.
    builtin printf "$@"
  fi
}

api_get_preset_positions() {
  if (( MOVE_TARGETS )); then
    printf '[{"slot":0,"pan":7000,"tilt":10000,"zoom":97},{"slot":4,"pan":7000,"tilt":10000,"zoom":97},{"slot":2,"pan":7000,"tilt":10000,"zoom":97}]'
  else
    printf '[]'
  fi
}

api_get_ptz_position() { printf '%s\t10000\t97\n' "$(( 7000 + MOVE_POSITION_OFFSET ))"; }

# The real mv must see a complete temp file while the old file is still visible.
move_audit_mv() {
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/mv" <<SCRIPT
#!/usr/bin/env bash
source_file=\${*: -2:1} target=\${*: -1}
{
  printf 'same_dir=%s hidden=%s\n' "\$([[ "\${source_file%/*}" == "\${target%/*}" ]] && echo yes || echo no)" "\$([[ "\${source_file##*/}" == .* ]] && echo yes || echo no)"
  printf 'new=%s\n' "\$(< "\$source_file")"
  [[ ! -f "\$target" ]] || printf 'old=%s\n' "\$(< "\$target")"
} >> "$BATS_TEST_TMPDIR/moves"
exit_code=\${MOVE_MV_FAILS:-0}
(( exit_code == 0 )) || exit "\$exit_code"
exec $(command -v mv) "\$@"
SCRIPT
  chmod +x "$BATS_TEST_TMPDIR/bin/mv"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"
}

sleep() {
  FIELD_NOW=$(( FIELD_NOW + $1 ))
  if (( MOVE_END > 0 && FIELD_NOW >= MOVE_END )); then
    printf '__end gotos=%s\n' "$FIELD_GOTOS"
    exit 0
  fi
  (( FIELD_NOW < 20000 )) || exit 99
}

move_probe() {
  capped_probe "$(jq -nc --argjson extra "$1" '{dwell_seconds: 12, ptz_settle_seconds: 2} + $extra')" "$2"
}

move_file() { printf '%s' "$(< "$GOOD_MOVE_DIR/${1:-cam-1}")"; }

move_count() {
  local rest=$output count=0
  while [[ "$rest" == *"$1"* ]]; do
    rest=${rest#*"$1"}
    count=$(( count + 1 ))
  done
  printf '%s' "$count"
}

move_record_probe() {
  local cam_id=$1 cam_name=$2
  _patrol_record_good_move 3 position
  printf '__record=%s\n' "$?"
}
