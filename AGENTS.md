# AGENTS.md

Bash-only daemon that patrols UniFi Protect PTZ cameras. It runs **on the NVR itself**
(UDM / UDR / UNVR / Cloud Key) from `/data/ptz-patrol` under systemd as root.

`CONTRIBUTING.md` and `.github/PULL_REQUEST_TEMPLATE.md` both point contributors here for
the style guide and architecture — keep this file in sync when either changes.

## Verification

There are two automated gates. CI runs the two gates on each pull request and each push
to `main`. The release workflow cuts a release only from a commit that the two gates accept:

```bash
git ls-files -z '*.sh' | xargs -0 shellcheck -s bash   # zero warnings
tests/.bats/node_modules/.bin/bats tests/              # see tests/README.md for setup
```

CI pins shellcheck 0.11.0 and jq 1.6, the jq version on the device. Put jq 1.6 first on
`PATH` when you run the suite locally. The suite tests logic offline with stubbed API
calls. It cannot test timing or hardware behavior.

You cannot run the daemon on a dev machine: it needs a live Protect NVR at
`nvr_address` with a local admin user. Verify logic by reading, not by executing.
Runtime checks happen on hardware:

```bash
bash /data/ptz-patrol/discover.sh          # dump cameras, presets, effective config
journalctl -u ptz-patrol.service -f        # all logging goes to the journal, no log files
systemctl restart ptz-patrol.service       # required after ANY config.json edit
```

## Layout and the sourcing chain

Five scripts, sourced (not imported). Beware: **`patrol.sh` and `ptz-patrol.sh` are
different files** and it is easy to edit the wrong one.

| File | Role |
|---|---|
| `ptz-patrol.sh` | **Sole entrypoint.** systemd `ExecStart`. Discovery, per-camera subshells, shutdown. |
| `patrol.sh` | Sourced library: `patrol_camera` (the per-camera loop), external-control + schedule logic. |
| `api.sh` | Sourced base library: auth, HTTP+retry, config, logging, `is_tracking`, PTZ queries. |
| `lease.sh` | SSH command of an external tracker: one lease request for each call. The lease functions are in `api.sh`. |
| `discover.sh` | Dual-mode: source `discover_ptz_cameras`, `get_camera_config`, `get_install_version`, `discover_camera_lines`, `discover_duplicate_names`, `discover_duplicate_name_groups` and `discover_id_suffix`, or run directly as a CLI dump. |

```
ptz-patrol.sh -> api.sh, patrol.sh
patrol.sh     -> api.sh, discover.sh
discover.sh   -> api.sh
lease.sh      -> api.sh
```

- Every sourced file defends `SCRIPT_DIR="${SCRIPT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}"`.
  `BASH_SOURCE[0]`, never `$0` — sourcing must work from any cwd. `CONFIG_FILE` defaults
  from `SCRIPT_DIR` in `api.sh` and is env-overridable.
- `discover.sh` guards its CLI half with `[[ "${BASH_SOURCE[0]}" != "$0" ]] && return 0`.
  `return`, not `exit` — changing that breaks every script that sources it.
- **`set -euo pipefail` belongs only in the executables** (`ptz-patrol.sh`, `discover.sh`'s
  direct-run branch, `install.sh`, `uninstall.sh`). Never add it to `api.sh` or `patrol.sh`;
  `set -e` inside a sourced library kills the caller on any non-zero probe.
- `install.sh` deploys only `install.sh api.sh lease.sh discover.sh patrol.sh ptz-patrol.sh VERSION` +
  `uninstall.sh` + the unit file. Adding a new device script means editing that loop and the
  file list in `.github/scripts/release-assets.sh`.
- `/data/ptz-patrol/install-info` records the install ref, commit, and UTC install time.
- `PTZ_PATROL_VERSION` in `discover.sh` uses release-please `extra-files` updates.
  `tests/install_version.bats` checks it against `VERSION`.

## Platform constraints

- Target is UniFi OS (Debian-based, systemd, `apt-get`) — **bashisms are fine**
  (`mapfile`, `declare -A`, `[[ ]]`, `(( ))`). Not busybox.
- Hard deps: `jq` and `curl` (installed by `install.sh`). All JSON goes through `jq` —
  never hand-roll parsing. The one exception is the CSRF token, which is scraped from
  curl's header dump because it is a response header, not a body field.
- The hardware is resource-constrained, so **process spawns are deliberately minimized**:
  `api_get_camera_state` / `is_tracking` extract every field they need in a *single* `jq`
  call, and `date` is called once per cycle. Don't "clean up" these into a chain of
  small `jq`/`date` invocations.
- `date -d "yesterday" || date -v-1d` (GNU/BSD fallback) and `LC_ALL=C date +%a` (locale-proof
  day names) exist on purpose in the schedule code.
- The systemd unit stayed installed in a measured firmware update. `install.sh` also
  writes `/data/on_boot.d/10-ptz-patrol.sh`, which runs `install.sh --bootstrap`. This hook is
  only for systems that run `/data/on_boot.d`. The measured recorders do not use it.
- `ptz-patrol.service` unsets proxy environment settings to prevent proxy exposure of
  webhook and NVR traffic.

## UniFi Protect API notes

- Base: `$_NVR_ADDRESS/proxy/protect/api`. **Login is the exception** — it POSTs to
  `$_NVR_ADDRESS/api/auth/login` (no `/proxy/protect` prefix) with `{username, password,
  rememberMe:true, token:""}`; the empty `token` field is required.
- Every request needs **all three** of: `TOKEN:` header (`.deviceToken` from the login body),
  `X-CSRF-Token:` header (from the login *response header*), and the cookie jar. `curl -k`
  everywhere — the NVR cert is self-signed; do not "fix" this.
- Re-auth is time-based: `api_ensure_auth` logs in again after `reauth_seconds` (default 3600).
  After a 401 or 403, the retry wrappers also try to log in again. But they send no login
  if the last good login was less than 60 seconds ago (`_api_reauth`). For an endpoint that a login did not
  correct, this time is 600 seconds. The login delay and the shared limit can also prevent it.
- **`ptzPresetPositions` on the camera object is empty on many firmware versions.** Presets
  must come from `GET /cameras/{id}/ptz/preset`.
- `POST /cameras/{id}/ptz/goto/{slot}` returns **200 *or* 204** — treat both as success; 404
  means the slot doesn't exist. **`goto/-1` is the home sentinel**, not a real preset.
- `api_patch` sends a JSON request body (`Content-Type: application/json`).
  `api_post` sends a bodyless Protect POST.
- `api_ptz_stop` sends `POST /cameras/{id}/move` with a continuous move of zero speed.
- `PATCH /cameras/{id}` sets `smartDetectSettings.autoTrackingObjectTypes` to configured
  types on enable or `[]` on disable.
  Optional `smartDetectSettings.autoTrackingWithZoom` applies only on enable.
- PATCH nulls `ptz.returnHomeAfterInactivityMs` so camera-initiated home moves do not
  conflict with patrol.
- Auto-tracking flag naming is firmware-dependent — `is_tracking` tolerates
  `.isAutoTracking // .isPtzAutoTracking // .isTracking`. Keep all three.
- `/ptz/position` returns `.steps.{pan,tilt,zoom}` in motor steps, the *same* coordinate
  system as preset `.ptz.{pan,tilt,zoom}`. No ISP/zoom scaling conversion is needed.
- For cue events, use repeated `cameras=` parameters and the `[]` fast path with no `jq` on an empty poll.
- Read a 120-second event-start window in every cue poll. Require readable PTZ state with no tracking or smart detection before re-acquire polls after tracking in the current activity hold.
- Match `enter` or `moving` in a configured zone, or any zone for an unfiltered entry. Also accept events from the last 15 seconds under the status-other-than-`none` rule. Prefer current presence, then config order.
- Keep cue seen state per entry and event, and prune it after the 120-second event-start window. Keep cooldown per entry. Use the existing cue goto and resume path after a re-acquire hit.
- Poll cues during cue holds with the usual activity, readability, and drift gates. On pre-emption, keep the selected resume step and the `cued` status until the last cue hold ends.
- Accept a normal cue for `last_commanded_slot` without a goto. Mark it seen, start its cooldown, and restart its cue hold. Keep the motor settle clock. Send gotos for re-acquire and home-dwell cues.
- Build cue diagnostic snapshots only at debug level, in the existing event parser. Keep the empty-event path free of jq processes.
- Check the PTZ's own smart events before a failed-goto retry at both call sites. Hold on open events or events that ended in the last 10 seconds, including face-only events. Apply `max_smart_wait` across retries in the same episode. On a request error, warn once and keep the retry path. Make no event request without a pending retry.

- Protect changes `ptz.recentMoveAutoTrackResumeAtTs` when a person moves the camera, and also at some gotos of patrol.

## Behavioral invariants

Break these and the camera ends up in a wrong state that nothing corrects.

- **Fail-safe direction is "hold".** Any fetch/parse error, or a camera not `CONNECTED`,
  makes `is_tracking` return `active` so the patrol holds instead of advancing. A failed
  position read reports "not externally controlled". Preserve that asymmetry.
- Limit motion-only hold seconds with `max_tracking_wait`. Set the counter to zero on smart/tracking polls and pause it on unknown polls. Apply `max_smart_wait` to total hold time only while smart/tracking is active. Do not cap unknown activity.
- Check smart-flag holds after 60 seconds. Do not check again for 60 seconds. Start the query at the earlier of two times: one hour before the check or two minutes before the hold started. Ignore the flag if two checks, one after the other, find no open smart event for this camera. Include events that ended in the last 30 seconds. Set the count to zero on a request or parse error. Do not change motion checks or the event check for a goto retry.
- Keep `smart_flag_stale_since`, `smart_latch_check_at`, and `smart_latch_poll_failed` local to `patrol_camera`. Let `is_tracking` read and change them through Bash dynamic scope. Use `_LAST_SMART_INFERRED` to identify polls that can start an event check during a hold. Do not check the latch while an explicit tracking flag is active. While latched, query from the latch time and wait a minimum of 10 seconds between requests. Keep the latch on unreadable camera state or event errors. Clear it if the readable smart flag is `false` or an open event started after the latch time.
- Log an activity hold heartbeat at 300-second intervals of `waited`. Count each sleep for the reason from the poll before it. Do not change the webhook state or payload for the log.
- Log a camera state that is not `CONNECTED` at each change, then one time each 300 seconds. Log one `info` line when the camera is `CONNECTED` again. The hold and its side effects stay the same at each poll. Get the times from `$UPTIME_FILE`, not from the wall clock.
- Log the PTZ cameras that discovery skips only when their set changes. The daemon sets `_DISCOVER_SKIPPED_FILE` to keep the set, because discovery runs in a command substitution. The `discover.sh` command keeps no file. Each start logs the set again.
- **The settle-window motion filter is load-bearing.** The camera's own motor movement trips
  its motion sensor, so `is_tracking` ignores `isMotionDetected`/`lastMotion` inside
  `[last_goto_ts, last_goto_ts + settle_seconds]`. Without it, `motion_hold > dwell` becomes
  a permanent hold loop (every goto refreshes `lastMotion`).
- **External-control detection is skipped while auto-tracking is on** — a tracking camera is
  *supposed* to drift off-preset. Drift thresholds are motor steps: pan 200, tilt 200, zoom 30.
  When a manual-control hold expires, expected positions reset to `-1` so stale pre-hold
  values don't immediately re-trigger.
- Read the position one time for each manual hold poll, also if HomeView is unknown.
- Restart the hold timer only for a change of more than a drift threshold between correct reads.
- Keep the deadline and the last correct position if a read gives an error or incorrect data.
- End the hold after two reads, one after the other, in the drift limits for HomeView.
- While acquiring a goto, check HomeView once per off-target read. Keep the retry if the live position matches HomeView or the goto start is unknown.
- Use linear ranges from goto start to target, with margins of 200 pan steps, 200 tilt steps, and 30 zoom steps. Do the drift check if an off-target read is not in these ranges. Skip the pan range when start and target are more than 18000 pan steps apart, because the direct path then crosses the pan seam.
- Use a live position no more than 30 seconds old for the goto start. Do not add a position request to get it.
- **A HomeView return is camera-initiated.** After a tracking session, Protect sends the
  camera to its HomeView after `autoTrackingTimeoutSec`. On an acquired drift,
  `is_externally_controlled` reads `/ptz/home`. If the live position is in the drift
  thresholds of the HomeView on all axes, it is not manual control. The callers then clear
  `expected_pan/tilt/zoom`, so the dwell stops position reads until the next goto.
  If the home read fails, the manual-control hold rules stay.
- Keep `nadir_handoff` only in camera overrides. Validate with the cue slot set at startup. Invalid settings disable only nadir hand-off.
- After a tracking poll, use five one-second sleeps and plain position reads for each 5s charge. Keep sleep/request/jq counts unchanged without nadir settings.
- Try the HomeView read again on later sampling rounds until it gives valid coordinates. Do not read HomeView again in that hold after success.
- Skip samples in the 200/200/30-step HomeView limits. Keep the last sample on position read errors. Limit the ring to five samples.
- Decide before re-acquire if the state is readable and smart detection and tracking are off.
- Use the greatest tilt from samples no more than 15 seconds old for the tilt and sector checks. Use the newest sample if tilt is equal.
- Reset the decision flag on tracking polls so a tracking gap does not prevent another decision.
- Choose the first containing sector, with endpoints and wrap through zero. Use the cue goto/acquisition/retry/status/resume path. Send gotos also for the last commanded slot.
- Keep the internal cue out of event matching, skip logs, startup lists and queries. Without real cues, keep event polls off.
- Accept crossing cues only from after the decision second. Clear the cutoff on hold end, pending-cue expiry or normal-cue acceptance. Clear sample/decision state at each activity hold.
- **Send each PATCH and POST for a camera through `_api_camera_write`** (`api_post` and `api_patch` use it). It keeps the camera lock during the lease check and curl, and never during a sleep. It prints `leased` instead of an HTTP code. A caller must then go to the top of the main loop, with no log line and no retry.
- Keep the lease functions in `api.sh`. An older installer does not install `lease.sh`, and patrol must start without it.
- `_patrol_lease_gate` is the only function that ends a pause. It clears all state from before the lease. Call it after each sleep in a loop that polls. Use `_patrol_lease_changed` where the caller cannot wait. Add new hold, cue or target state to the gate.
- `lease.sh` writes the lease before `.seq`, and `.end` before it removes the lease. Readers without the lock read `.seq` first. If you change this order, patrol can log the end of a lease that is still valid.
- Do not add `RuntimeDirectory=` to the unit, and do not remove `/run/ptz-patrol` at a stop. The lease must stay after a patrol restart, or patrol and the tracker write at the same time.
- Keep the lease times in uptime milliseconds. The cue cutoff is the later of two wall times: the end with the current clock offset, and `lease_event_bound` from `.wall`. The bound never goes down, also after a new lease or a restart. It has no end time, because a step back of the clock can bring an old event into the query again.
- If patrol cannot know that a lease ended, it must pause (`lease_held`). Only a missing record is no lease. A record that is not exactly one line of `lease.sh`, or has more than 15 seconds left, is damaged. Set `_LEASE_SEEN` only in `lease_commit_end`, with the lock. If the lock gives an error, send no write to a camera that can have a lease.
- The manual hold and its marker end at the same uptime (`_MANUAL_UNTIL`). Write the marker only through `_patrol_publish_manual_hold`. After a failure, `manual_pending` makes each hold poll try again. Do not use wall time for the hold.
- Start and extend a manual hold only through `lease_manual_store`. It checks the lease in the lock, so moves of the tracker start no hold. Keep the rule for `reason=moved` in `lease_person_moved`.
- **`_patrol_home_dwell` mutates caller-scope variables via bash dynamic scoping**
  (`last_goto_ts`, `expected_pan/tilt/zoom`, `acquisition_state`, `acquisition_streak`, `goto_start`,
  `tracking_enabled`, `external_control_until`, `cam_name`, `protect_name`).
  It looks pure from the signature; it is not. Adding `local` for any of those inside it
  silently breaks the loop.
- **Trap ordering in `ptz-patrol.sh`:** `api_init` installs its own `EXIT` trap, so
  `trap shutdown SIGTERM SIGINT EXIT` is set *after* it and overrides it — which is why
  `shutdown()` must call `api_cleanup` itself. `shutdown()` is re-entrancy-guarded because
  EXIT fires again after `exit 0`.
- **Dynamic auto-tracking must be disabled on shutdown** (PATCH `[]` for every id in
  `_DYN_TRACKING_IDS`), otherwise cameras are left tracking with no supervisor.
- After each request that turns off auto-tracking, call `api_stop_after_tracking`, also if the request failed.
  Without the stop, the camera keeps the last speed of its tracker. Send a home goto only after the stop.
  If a lease refused the request, send no stop.
- Concurrency model: each camera has one background subshell with its **own** `api_init`,
  cookie jar, header file and temp files. A camera process starts on a private copy of the
  main session (`api_save_session`, `api_use_session`). It logs in at its start only if it
  cannot use the copy. Each process then logs in again for its own
  session, each hour by default (`reauth_seconds`).
- All processes on the recorder use the shared limit in `/run/ptz-patrol/`: a maximum of
  4 login requests in 60 seconds. If the files of the limit are not usable, only the login
  delay of each process applies.
- A restart loop runs `patrol_camera`. Exit 2 is permanent, for example fewer than 2 presets,
  and the loop tries again after 300s. After all other exits, it tries again after 10s.
  A rediscovery loop removes dead PIDs and starts processes for new cameras.

## Config

`config.json` is **gitignored and holds credentials** — never commit it, never echo it into
logs. `config.json.example` is the schema and gets copied to `config.json` on install.

- `status_webhook_url` is a secret. Do not log it. `curl` uses `-q` first and `-K -` stdin.
- `install.sh` sets `config.json` to `0600`. `ptz-patrol.sh` removes group and other access
  at each start.
- Merge only in `get_camera_config`. Read overrides with `--slurpfile o` and use
  `. * $o[0]` for the deep merge. On a key conflict, use `camera_overrides[id]`, not `defaults`.
- Field defaults are applied at read time with jq `//` fallbacks in `patrol_camera`.
  For a boolean that can be `false`, use `if .x == null then <default> else .x end`
  (see `.enabled`), because `//` reads `false` as missing.
- `ptz_settle_seconds` is **clamped to `dwell/2`** (min 1s), so detection windows exist
  during dwell. The poll interval is `min(5, dwell/3)` with a 2s floor. `dwell` is the
  slot's `preset_dwell_seconds` value or `dwell_seconds`. Patrol calculates settle and poll
  again after each goto that gets HTTP 200/204. A rejected goto keeps the previous values.
  Home-between-cycles uses the camera values. `config.json.example` documents this in
  `_note_ptz_settle`.
- Adding a config field means touching: `config.json.example`, the reader in `patrol.sh`
  (or `api.sh` for top-level fields), `discover.sh`'s effective-config output, and README's
  Configuration section.

## Style

- Prefix functions by module: `api_*`, `patrol_*`, `is_*`, `_` for private helpers.
- All function-local variables use `local`. Split declaration from command substitution
  (`local val; val=$(cmd)`) so exit codes aren't swallowed.
- Always double-quote expansions.
- Do not use `$(< file)` for a file that can be missing. With `set -e`, Bash 5.2.37 (the recorder) exits, also in `{ ...; } ||`. Use `_api_read_file`.
- Read config through `cfg` / `jq -r '... // default'`. For a boolean, use the form in Config.
- Log with `log "<tag>" "<level>" "<message>"` (levels `error|warn|info|debug`, filtered by
  `_LOG_LEVEL`). Tag is the camera name, or `api`/`main`. Never `echo` directly.
- Return conventions differ and callers depend on it: `api_get_with_retry` **echoes the body**
  and returns 1 on failure; `api_post_with_retry` **echoes the HTTP code**;
  `api_get`/`api_post`/`api_patch` set the `_LAST_HTTP_CODE` / `_LAST_BODY` globals.
  `api_post_status` starts a background request and sets `_LAST_STATUS_PID`, without
  waiting for the request.
- In `api_get_with_retry` and `api_post_with_retry`, stdout has only the result, because
  callers capture it. Send their log lines to stderr (`>&2`). Do the same for the functions
  that they call and that can log.

## Contribution workflow

- Branches: `feature/`, `fix/`, `docs/`, `refactor/`, `ci/`.
- Rulesets apply to `main`: no force push or deletion, changes only through a pull request,
  and a successful `checks` result before a merge. Do not merge with `gh pr merge --admin`.
  That override is for the operator only.
- release-please opens its release PR with `GITHUB_TOKEN`, so the PR's CI run waits for
  approval. Give approval to that run (Actions → "Approve and run", or
  `gh api -X POST repos/iceteaSA/unifi-ptz-better-patrol/actions/runs/<run-id>/approve`),
  wait for `checks`, then merge. A `workflow_dispatch` run on the release branch does not
  satisfy the ruleset, because its check suite is not connected to the PR.
- Commits: imperative present tense, ≤72-char subject, conventional-style prefixes
  (`feat:`, `fix:`, `docs:`) as used in history.
- Releases are automated with release-please. Only `feat`, `fix`, `docs`, `chore`, `refactor`,
  `test`, and `ci` commits make release entries. A squash merge uses the PR title as the
  commit subject, so the PR title must use one of these prefixes.
- Each release gets `ptz-patrol-<version>.tar.gz` and `SHA256SUMS` from
  `.github/scripts/release-assets.sh`. Its file list must include each file that
  `install.sh` deploys, plus `README.md`, `CHANGELOG.md`, `LICENSE` and `VERSION`.
- PRs use `.github/PULL_REQUEST_TEMPLATE.md` and expect hardware test results (device model,
  camera model, Protect version) — say so explicitly when a change was not hardware-tested.
- Update `README.md` when behavior changes; it documents the patrol loop, detection
  hierarchy and log samples in detail and drifts easily.
