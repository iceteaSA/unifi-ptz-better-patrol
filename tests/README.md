# Bats tests

This suite runs `is_tracking` with injected camera-state JSON. It performs no
network requests, needs no NVR or root access, and sets `_LOG_LEVEL=3` so every
warning is visible. The target device uses Bash 5.1.4 and jq 1.6; tests avoid
jq features newer than 1.6. The development host may have a newer jq.

## Setup

Install the pinned Bats runner locally:

```bash
npm install --prefix tests/.bats bats@1.13.0 --no-audit --no-fund
```

The local runner is ignored by Git. CI can run the same setup command.

## Run

```bash
tests/.bats/node_modules/.bin/bats tests/
```

The missing-field test is a characterization test for a known source defect:
`.id // empty` once collapsed the positional jq `@tsv` output when `id` was
absent. It now asserts the corrected invalid-response fail-safe.

`failed_goto.bats` and `patrol_drift.bats` test the acquisition gate. Two
consecutive target reads enable ordinary drift checks. During acquisition, a
position that is not in the pan, tilt, or zoom range goes to the drift check.
HomeView, positions in the range, and an unknown start keep the retry path.
Unreadable positions do not consume retries.

## Hardware fixture

`fixtures/camera-0.json` is derived from a live UNVR camera response. The
camera identifier was replaced with `fixture-camera-0`, and the camera name was
removed. No hostnames, addresses, credentials, tokens, MACs, serials, or real
camera names remain. The presets response was not copied because `is_tracking`
only consumes camera-state JSON.

`patrol_drift.bats` sources the patrol library and uses queue-backed PTZ/API
stubs to exercise all three drift call sites. It covers convergence, the
confirmation streak and attempt cap, fail-safe reads, and two-read home
baseline stabilization without sleeping or contacting hardware.

`failed_goto.bats` checks the goto start age, the manual hold after an excursion,
the failed-goto side channel, bounded re-issues, and fail-safe position reads.

`schedule_constrain.bats` covers same-hour and cross-hour minute windows,
schedule intersection, and startup validation of the optional constraint.

The patrol probes pass discovery JSON as the real `launch_patrol_for_camera`
caller does; no test relies on the unreachable empty-discovery call shape.
`startup_settle.bats` covers stable, capped, unreadable, and once-per-loop
startup settling.

`camera_enabled.bats` tests the `enabled` config field: `false` skips the
camera, and a missing, `null` or `true` value patrols it.

`preset_dwell.bats` tests the dwell map, slot timing, invalid slots, rejected gotos, and home timing.

`path_mode.bats` tests pingpong paths, two-slot paths, and the fallback for invalid modes.

`camera_name.bats` tests name changes, the name side channel, empty names, and duplicate-name suffixes.

`homeview.bats` tests HomeView checks, read errors, axis thresholds, and position-read suppression.

`discover_duplicates.bats` tests duplicate names, PTZ filters, and camera-id suffixes.

`discover_tracking.bats` tests camera output, object types, zoom, and firmware flags.

`install_version.bats` tests version metadata, the embedded fallback, and the release version guard.

`tracking_config.bats` tests type validation, duplicate types, zoom settings, and schedule resume.

`status_webhook.bats` tests state changes, heartbeats, transport privacy, slot values, and shutdown.

`installer_config.bats` tests private config files, temporary update files, bootstrap, and proxy settings.

`startup_spawn.bats` checks the startup jq count with tracking and webhooks disabled. Cue validation adds one jq at startup and none at disabled cue polls.

`curl_failure.bats` checks stale and truncated bodies after curl transfer errors. It checks the unreadable activity cause, not only the active exit code.

`cues.bats` checks cue validation, event polling, per-entry event deduplication, arbitration, resume order, acquisition, status, and the disabled path.

`cue_zones.bats` checks zone resolution, status `none`, and zone filters. `cue_reacquire.bats` checks lost-track cues, activity gates, current zone presence, config-order ties, per-entry seen state, cooldown, zone log names, and the 120-second window.

`fixtures/cue-events.json` contains the complete person and animal event objects from the supplied Protect 7.3.74 sample. The event ids are different UUIDs in the same shape as the sample. Tests change the top-level camera, start, and end fields for each scenario. Nested `labels` and `params` keep the sample values. The event filter reads only the top-level camera and ignores end.

`field_test_helper.bash` supplies virtual time and patrol API stubs for field-feature tests.

`cue_arbitration.bats` checks cue-hold pre-emption, activity gates, the resume step, and already-there holds without a goto. It uses `cue_arbitration_helper.bash` for virtual time and real-shaped events.

`cue_debug.bats` checks cue skip reasons, event snapshots, and the one-jq budget at info and debug levels.

`own_smart_event.bats` checks failed-goto holds for the PTZ's own events, face-only events, recent ends, request errors, the hold cap, and both retry call sites. It uses `own_smart_event_helper.bash` for virtual time and request and jq counters.

`stale_smart.bats` uses `stale_smart_helper.bash` for virtual time and file-backed request counts. It checks the two-poll stale verdict, long holds, recent event ends, request errors, the latch request budget, latch recovery, motion fall-through, and hold heartbeats. The field timeline includes a disconnect and two new events.

`offline_camera.bats` checks the log lines of a camera that is not `CONNECTED`, with the return code and globals of each poll. `offline_camera_helper.bash` supplies virtual time. `discover_offline.bats` checks the log lines for PTZ cameras that discovery skips.

`supervisor.bats` runs the real `ptz-patrol.sh` with the stubs in `fixtures/supervisor-env`, which bash loads through `BASH_ENV`. It checks exit statuses, startup retries, failed logins, and the last-good-move directory. Only sleeps of the main process move the virtual clock.

`auth_backoff.bats` checks the login delay, its reset, its use across command substitutions, the retained session after a failed login, and the login count in one hour of an activity hold.

`log_body.bats` checks that log lines go to stderr and not into a captured API body or HTTP code. `log_body_helper.bash` supplies a queue of replies. It does not replace the `log` function.

`login_limit.bats` checks the login limit that all processes share: the 60-second window, reservations of requests that did not return, failed requests, failed ledger writes, bad uptime values, the race for the last slot with the real `flock`, and the fallback with one warning. `session_copy.bats` checks the session copy of a camera process, its faults, and six renewals at the same time. `login_limit_helper.bash` supplies a virtual clock and a ledger in the temp directory of each test. `supervisor.bats` counts the login requests of a start with five cameras.

`lease_command.bats` runs the real `lease.sh` with a virtual uptime and the real `flock`. It checks the answers, the bad requests, the file modes, the manual reasons and concurrent requests. `lease_patrol.bats` runs the real patrol loop and request functions with a fake `curl`. It checks the pause, the end of a lease, the write lock, the cue cutoff, the manual file and the comparison without the lease code. `lease_faults.bats` checks an unreadable uptime, lock errors, a new lease during the end of the last one, steps of the wall clock, loops that read the position, and the proof of a person. `fixtures/lease-clock-env` gives `lease.sh` the wall clock of the test. `lease_helper.bash` supplies the virtual time and the trace of writes. `test_helper.bash` sets `LEASE_DIR` and `MANUAL_DIR` to the temp directory of each test. `supervisor.bats` checks a start and a shutdown during a lease.

`capped_hold.bats` checks the next slot after a capped hold without dynamic auto-tracking. `tracking_retry.bats` checks the time between auto-tracking enable attempts.

`preset_refresh.bats` checks the times of the preset reads, a moved preset, and a failed read that must not remove the old positions.

`good_move.bats` checks the last-good-move line, its UTC time, the rename, and patrol with a read-only directory. `test_helper.bash` sets `GOOD_MOVE_DIR` to the temp directory of each test.

`homeview_test_helper.bash` supplies HomeView responses and counts home and position reads.

`nadir_handoff.bats` checks startup validation, process counts, one-second sampling after tracking, and HomeView read retries and filtering. It checks selection of the steepest recent sample, the newest-sample tie rule, the age limit, crossing logs, and one decision per tracking stretch. It also checks sector selection, cue priority, event-time filters, cued status, patrol resume, and tracking gaps in one activity hold. It uses `nadir_handoff_helper.bash` for virtual time and file-backed counters.

### Provenance — read this before trusting the fixture

A fixture is evidence about one system at one moment, not a permanent fact.
Captured **2026-08-09** from:

| | |
|---|---|
| Device | UNVR, `UNVR4.al324.v5.1.25.84c48e7.260710.1602` |
| unifi-protect | 7.1.87 |
| unifi-core | 5.1.126 |
| Camera | UVC G6 PTZ |
| Captured via | `curl` against `/proxy/protect/api/cameras/{id}`, parsed with jq 1.6 |

**The load-bearing observation:** across 19 samples of 4 PTZ cameras (76 records),
`isAutoTracking`, `isPtzAutoTracking` and `isTracking` were *absent* — `has()`
returned false, not merely null — in every record. That included a 104-second
window where one camera reported `isSmartDetected: true` continuously while
configured with `autoTrackingObjectTypes: ["person"]`, which is precisely when
the camera should have been auto-tracking.

That is why `is_tracking` infers active tracking from `autoTrackingObjectTypes`
plus `isSmartDetected` rather than trusting the three status flags: on this
firmware the flags never appear, so a gate reading only them can never fire.

If a future Protect release starts populating those fields, this reasoning needs
re-checking. Re-sample before assuming either way.
