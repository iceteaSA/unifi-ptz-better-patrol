# UniFi PTZ Better Patrol

[![CI](https://github.com/iceteaSA/unifi-ptz-better-patrol/actions/workflows/ci.yml/badge.svg)](https://github.com/iceteaSA/unifi-ptz-better-patrol/actions/workflows/ci.yml)

Motion-aware PTZ camera patrol system for Ubiquiti UniFi Protect devices running UniFi OS.

Confirmed working on: UDM, UDR, UNVR, UNVR Pro (any device running UniFi Protect with PTZ cameras)

Tested with: **G5 PTZ**, **G6 PTZ**, and **AI PTZ Industrial** cameras only. Other UniFi PTZ models may work but are untested.

> **Warning — Use at your own risk.** This software continuously moves PTZ cameras through preset positions. The pan/tilt motors in some cameras (particularly the G5 PTZ) may not be rated for sustained, continuous patrol operation. Extended use could accelerate motor wear or cause mechanical failure. The authors take no responsibility for any hardware damage, reduced camera lifespan, or warranty implications. **You have been warned.**

## Features

- **Motion-Aware Patrol**: Automatically pauses patrol when motion or smart detection is active
- **Manual Control Detection**: Detects when you're controlling the camera via the Protect app (any axis — pan, tilt, or zoom) and backs off — won't interrupt your PTZ session
- **Active Dwell Monitoring**: Polls for external control and motion during dwell with adaptive intervals — reacts within seconds, not minutes
- **Auto-Tracking Compatible**: Auto-tracking works with this patrol mode — patrol pauses while the camera tracks a subject and resumes when done. UniFi's built-in patrol mode does not support auto-tracking.
- **Dynamic Auto-Tracking**: Optionally enables auto-tracking once at patrol start so the camera can immediately track a person at any preset — no per-preset toggling overhead
- **Auto-Setup**: Automatically disables conflicting Protect settings on startup (built-in patrols, return-to-home, and static auto-tracking when dynamic mode is enabled)
- **Auto-Discovery**: Finds all connected PTZ cameras and their preset positions automatically
- **Per-Camera Overrides**: Customize dwell time, motion hold, and preset slots per camera
- **Per-Preset Dwell and Path Mode**: Set a dwell time for each preset, and patrol the presets in a loop or back and forth (`pingpong`)
- **Fixed-Camera Cues**: A smart detection on a fixed camera sends an idle PTZ to a mapped preset. Cues can filter by object type and smart zone. When the PTZ loses a track, a cue can send it to where a fixed camera sees the subject now
- **HomeView Handling**: When Protect sends the camera back to its HomeView, patrol does not treat the move as manual control
- **Camera Lease**: An external tracker can take a PTZ for some seconds. Patrol pauses for that camera, and continues also if the tracker stops
- **Home Assistant Status**: An optional webhook posts the patrol state of each camera and a periodic heartbeat
- **Optional Patrol Schedule**: Restrict patrol to specific time windows and days of the week, with optional "go home" when paused
- **Parallel Patrol Loops**: Each camera runs its own independent patrol process with isolated auth
- **Configurable Log Levels**: Control verbosity with `error`, `warn`, `info`, or `debug`
- **Hold Limits**: `max_tracking_wait` limits holds for motion only, and `max_smart_wait` limits holds for smart detection or tracking (`0` removes that limit)
- **Resilient Operation**: Automatic retry with exponential backoff, per-camera restart on errors
- **Graceful Shutdown**: Clean SIGTERM handling with optional "go home" on service stop
- **Re-Auth Handling**: Transparent token refresh keeps long-running patrols alive
- **Firmware Update Survival**: The systemd unit stayed installed in a measured UniFi OS update
- **Lightweight**: ~11 MB RSS total, ~8% of one CPU core for 3 cameras

> This project is built and maintained independently in spare time. If it saves you from wiring up Home Assistant automations or dealing with the terrible default patrol mode, [consider supporting it](https://ko-fi.com/H2H719VB0U).

## Prerequisites

Before installing, make sure the following are configured in UniFi Protect:

1. **Local user with admin role** — Create a dedicated local user (e.g. `patrol`) in UniFi OS Settings > Admins with the **Admin** role. This script uses local username/password authentication.

The script automatically handles these on startup (no manual action required):
- **Built-in patrols** — Stopped automatically if running (avoids conflicts)
- **Auto return home** — Disabled automatically if enabled (the script manages positioning itself)
- **Auto-tracking** — Disabled automatically when `dynamic_auto_tracking` is enabled (the script manages tracking dynamically)

## Installation

### One-Line Install

```bash
curl -sSL https://raw.githubusercontent.com/iceteaSA/unifi-ptz-better-patrol/main/install.sh | sudo bash
```

### With Credentials (skip manual config editing)

```bash
curl -sSL https://raw.githubusercontent.com/iceteaSA/unifi-ptz-better-patrol/main/install.sh \
  | sudo bash -s -- --nvr https://10.0.0.1 --username patrol --password secret
```

All three flags are optional — provide any combination. If `config.json` already exists, only the provided values are updated; everything else is preserved.

### Using a Different Branch

```bash
# Direct URL
curl -sSL https://raw.githubusercontent.com/iceteaSA/unifi-ptz-better-patrol/dev/install.sh | sudo bash

# Or via environment variable
PTZ_PATROL_BRANCH=dev curl -sSL https://raw.githubusercontent.com/iceteaSA/unifi-ptz-better-patrol/main/install.sh | sudo bash
```

### Security

The installer is the trust root. It is fetched from GitHub over HTTPS with certificate validation, then downloads the files systemd will run as root. Read `install.sh` before piping it to `bash` if you want to verify what it does. Remote installs resolve the selected branch to a commit before downloading. Every file then comes from that commit. If GitHub's API cannot resolve the branch, the installer prints a warning and falls back to the branch URL. Local-checkout installs record the checkout's commit when Git is available.

The installer writes `/data/ptz-patrol/install-info` with `ref`, `commit`, and UTC `installed_at` values. The daemon logs its version and commit at startup, for example `ptz-patrol 1.7.0 (main@33e810b) starting`. The `discover.sh` output header prints the same version string. Bootstrap does not change this metadata.

### Manual Installation

If you prefer to inspect the code before installation:

```bash
git clone https://github.com/iceteaSA/unifi-ptz-better-patrol.git
cd unifi-ptz-better-patrol

# Run the installer (optionally with credentials)
sudo ./install.sh --nvr https://10.0.0.1 --username patrol --password secret
```

## Configuration

Edit `/data/ptz-patrol/config.json`:

```json
{
  "nvr_address": "https://127.0.0.1",
  "username": "api-user",
  "password": "changeme",
  "reauth_seconds": 3600,
  "auto_discover": true,
  "rediscovery_interval_seconds": 600,
  "log_level": "info",

  "defaults": {
    "dwell_seconds": 30,
    "motion_hold_seconds": 15,
    "max_tracking_wait": 300,
    "max_smart_wait": 1800,
    "manual_control_hold_seconds": 120,
    "ptz_settle_seconds": 10,
    "home_on_shutdown": false,
    "home_between_cycles": false
  },

  "camera_overrides": {
    "YOUR_CAMERA_ID_HERE": {
      "enabled": true,
      "dwell_seconds": 45,
      "motion_hold_seconds": 20,
      "max_tracking_wait": 180,
      "max_smart_wait": 1800,
      "manual_control_hold_seconds": 60,
      "preset_slots": [0, 1, 3]
    }
  }
}
```

| Parameter | Default | Description |
|-----------|---------|-------------|
| `nvr_address` | `https://127.0.0.1` | UniFi Protect NVR address |
| `username` | `api-user` | Local admin username |
| `password` | `changeme` | Local admin password |
| `reauth_seconds` | `3600` | Token refresh interval (seconds) |
| `auto_discover` | `true` | Auto-discover PTZ cameras on startup. Patrol needs `true`. With `false`, the service does not patrol. |
| `rediscovery_interval_seconds` | `600` | Re-discover cameras periodically (seconds); `0` to disable |
| `log_level` | `info` | Log verbosity: `error`, `warn`, `info`, `debug` |
| `status_webhook_url` | `""` | Optional HTTP or HTTPS URL for status posts. The URL is a secret. |
| `defaults.dwell_seconds` | `30` | Time at each preset before advancing |
| `defaults.preset_dwell_seconds` | `{}` | Dwell seconds for each slot. Other slots use `dwell_seconds`. |
| `defaults.path_mode` | `"loop"` | `"loop"` uses the preset list again. `"pingpong"` uses the inner slots in the opposite order before the next cycle. |
| `defaults.motion_hold_seconds` | `15` | Hold time after motion/smart detection |
| `defaults.max_tracking_wait` | `300` | Motion-only hold seconds before patrol advances. Smart detection or tracking sets this counter to zero. Unreadable polls pause it. |
| `defaults.max_smart_wait` | `1800` | Total activity-hold seconds before patrol advances while smart detection or tracking is active. Use an integer ≥ 0. `0` disables this cap. Invalid values give a warning and use `1800`. |
| `defaults.manual_control_hold_seconds` | `120` | Seconds to hold after patrol finds manual control or more movement. |
| `defaults.ptz_settle_seconds` | `10` | Grace period after a goto before checking for drift (auto-clamped to `dwell_seconds/2` at startup) |
| `defaults.home_on_shutdown` | `false` | Send cameras to home position on service stop |
| `defaults.home_between_cycles` | `false` | Go to home position after completing a full preset cycle before starting again |
| `defaults.dynamic_auto_tracking` | `false` | Enable dynamic auto-tracking (see below) |
| `defaults.auto_tracking_object_types` | `["person"]` | Object types for dynamic auto-tracking. `vehicle` is available only on compatible cameras. |
| `defaults.auto_tracking_with_zoom` | `null` | `true` or `false` sets zoom when auto-tracking starts. `null` keeps the camera setting. |
| `defaults.status_heartbeat_seconds` | `300` | Seconds between status reports. Use an integer with a minimum of `30`, or `0` for state changes only. |

### Per-Camera Overrides

Activity holds check the camera at 5-second intervals. Smart detection and tracking do not use the motion-only cap. Set `max_smart_wait` to `0` to remove the smart hold cap. When a cap ends a hold, patrol goes to the next preset, also if dynamic auto-tracking is off.

Patrol checks the camera's `smartDetectZone` events after 60 seconds if the Protect `isSmartDetected` flag causes the hold. The query starts at the earlier of two times: one hour before the check or two minutes before the hold started. An event counts if it has no end time or ended in the last 30 seconds. The minimum interval between checks is 60 seconds. Patrol does not make this request for short holds or ordinary polls.

After two consecutive checks find no open event, patrol logs `Protect reports smart detection with no open smart event for <N>s — treating the flag as stale until it clears or a new smart event starts`. Patrol then ignores `isSmartDetected`, but still checks for motion and explicit tracking flags. A check error resets the count and keeps the hold.

While Protect reports a stale flag as `true`, patrol checks events for that camera. The minimum interval between checks is 10 seconds. The query starts at the time patrol set the latch. Patrol makes no request if an explicit tracking flag is active. If a request gives an error, patrol continues to ignore the stale flag.

Patrol logs `New smart event — trusting the smart flag again` when it finds an open event that started after the flag became stale. If Protect reports the flag as `false` and no explicit tracking flag is active, patrol logs `Protect smart flag cleared` and stops these requests. A patrol restart also clears the stale state.

Patrol logs the hold totals at 5-minute intervals. For example: `Still holding (tracking) after 5m — tracking 290s, smart 5s, motion 5s`. The hold-end log gives the final totals. The logs include unknown seconds only if the total is not zero. Each interval counts for the reason from the poll before it. The status webhook heartbeat and its `since` field do not change.

When tracking ends, patrol immediately logs its pan, tilt and zoom, or `Tracking ended (position unreadable)` if it cannot read the position.

Add entries under `camera_overrides` keyed by camera ID. Any field from `defaults` can be overridden. Set `"enabled": false` to skip a camera. Use `"preset_slots": [0, 1, 3]` to patrol specific presets instead of all discovered ones.

Set `preset_dwell_seconds` in `defaults` or a camera override. Each key is a preset slot string. Each value must be a positive integer, or a string of digits for that integer. Patrol logs a warning and ignores invalid entries and slots not in the patrol list.

For example, `{"4": 45, "2": 15}` sets 45 seconds for slot 4 and 15 seconds for slot 2.

For each slot, the settle window uses `ptz_settle_seconds`. Its maximum is half that slot's dwell (minimum 1 second). The poll interval is one third of that dwell. Its minimum is 2 seconds and its maximum is 5 seconds. Home-between-cycles uses the camera's `dwell_seconds`, settle window, and poll interval.

Protect can send the camera to its HomeView after auto-tracking. When a position is off target, patrol reads `/cameras/{id}/ptz/home` one time. A position matches HomeView if it is within 200 pan, 200 tilt, and 30 zoom steps of it. After target acquisition, a match skips the manual hold and stops position checks until the next goto. During acquisition, a HomeView match can mean that Protect overrode the goto. The goto remains eligible for retry.

During acquisition, patrol uses a live position no more than 30 seconds old as the goto start. If the live tilt is more than 200 steps outside the range from start to target, or zoom is more than 30 steps outside that range, patrol logs `Outside goto envelope` and checks for external control instead of retrying. Pan is not used because it can wrap through zero. Patrol can still retry if the position is within these limits or if the start is unknown.

Before a failed-goto retry, patrol checks this PTZ's smart events that started in the last 120 seconds. An open event, or one that ended in the last 10 seconds, holds patrol instead of pulling the camera off its subject. All event types count, including face-only events with no active zone. The status is `holding_activity`. Patrol checks again at each poll and limits the hold with `max_smart_wait` (`0` has no limit).

Patrol logs `Goto target not acquired — own smart event (<types>) open; holding instead of re-issuing` once for the hold. When the event clears or the hold reaches its limit, patrol checks the camera position again at the next poll. A retry follows only if the camera is still away from its target. The events API filters on event start, so an own event that started more than 120 seconds ago no longer holds patrol. An event request or parse error logs one warning and keeps the previous retry behaviour. Polls without a pending retry make no extra request.

If patrol cannot read HomeView, it cannot identify a HomeView return. After target acquisition, pushing Home in the Protect app has the same effect as a camera-initiated HomeView return.

Patrol ends a manual hold if two position reads, one after the other, are in the drift limits for HomeView. This also applies if you select Home in the Protect app. Patrol logs `Camera returned to its HomeView — ending manual hold` and clears the target from before the hold. A read error or incorrect data sets the count to `0`. If HomeView is unknown, this check does not apply.

Set `path_mode` to `"pingpong"` in `defaults` or a camera override to use the two directions. For example, `[0, 1, 2, 3]` becomes `[0, 1, 2, 3, 2, 1]`. The path does not duplicate its endpoints. Two slots keep their initial order. Other values log a warning and use `"loop"`.

With `home_between_cycles`, the camera goes home after it completes the full path, before the next cycle starts.

> **Tip**: Run `bash /data/ptz-patrol/discover.sh` to see all discovered cameras, their IDs, presets, zoom positions, and effective config.

Apply changes:
```bash
systemctl restart ptz-patrol.service
```

### Preset Orders

Set `preset_orders` in a camera override to change the patrol path by time of day.
For example, use these paths on a recorder set to South African Standard Time:

```json
"preset_orders": [
  {"name": "day", "start": "06:30", "end": "18:30", "preset_slots": [0, 3, 0, 3, 1, 0, 3, 0, 3, 2], "dwell_seconds": 10, "path_mode": "loop"},
  {"name": "night", "start": "18:30", "end": "06:30", "preset_slots": [0, 2, 3, 0, 2, 3, 0, 2, 3, 1], "dwell_seconds": 10, "path_mode": "loop"}
]
```

Patrol checks the windows in list order and uses the first one in effect.
Use different start and end times in 24-hour `HH:MM` in the recorder's local time.
Patrol includes the start time. It does not include the end time.

If `start` is after `end`, the window continues into the next day.
Optional `days` uses the same three-letter day names as `schedule`. Specify the day the window starts.
Without `days`, the window applies on all days.

`preset_slots` must list a minimum of one preset on the camera. You can list a slot more than one time.
Optional `dwell_seconds`, `preset_dwell_seconds`, and `path_mode` override the camera settings for the window.
Patrol uses the dwell for a slot in the window first, then the window dwell. If the window gives no dwell, patrol uses the camera dwell for that slot.

Home-between-cycles keeps the camera timing. Set `path_mode` to `"loop"` to replace the camera's `"pingpong"` path.

When the order changes, patrol starts at the first slot of the new order. It does not stop a dwell, hold, or cue.
A change between orders does not cause a service restart.
A schedule pause stops patrol. If no window is in effect, patrol uses the usual order.

Patrol logs `Patrol order changed to <name or window> (<slots>)` one time for each change. If there is no `name`, the log shows the time range.
Patrol checks windows at startup and logs one warning for each invalid window. It does not use invalid windows.

### Fixed-Camera Cues

Set `camera_overrides.<ptz id>.cues` to send a PTZ to a preset when a fixed camera detects a smart type:

```json
"cues": [
  {"camera_id": "FIXEDCAMERAID", "slot": 0, "types": ["person"], "hold_seconds": 30, "cooldown_seconds": 120}
]
```

| Cue key | Default | Requirement |
|---------|---------|-------------|
| `camera_id` | Necessary | The fixed camera id, not this PTZ's id. Use 1-64 ASCII letters or digits. |
| `slot` | Necessary | An integer slot in this PTZ's presets. A slot is permitted if `preset_slots` does not contain it. |
| `types` | `["person"]` | A non-empty array of non-empty strings. Patrol removes duplicates. |
| `zones` | No filter | A non-empty array of zone names, non-negative integer ids, or strings of digits. |
| `hold_seconds` | `30` | An integer with a minimum of 5 seconds. |
| `cooldown_seconds` | `120` | An integer with a minimum of 0 seconds, for each cue entry. |

Patrol checks entries one time at startup. It drops each invalid entry with one warning. It reads each source camera's Protect name one time. If patrol cannot read the name, it uses the id and logs a warning. Discovery shows the names and marks unknown camera ids.

With `zones`, an event must list at least one of the cue's zones with a status other than `none`, and one of its types. Patrol resolves zones at startup from the source camera's `smartDetectZones`. An exact name match comes first, then an id match. If a zone does not resolve, patrol logs `Cue zone "<zone>" not found on <source> — ignoring this cue entry` and drops only that entry.

Zone ids stay usable if the startup camera read fails. Zone names do not. If the read succeeds, the id must exist on that camera. Discovery shows zone names and marks unknown zones.

The cue log names the matched zone, for example `Cue: Path Cam person (Far side) → slot 0`. If no name is known, it shows the zone id. An entry without zones keeps the log without a zone name.

Patrol checks cues at preset, home, and cue dwell polls, after activity and manual-control checks. Normal cue checks stop during activity, tracking, manual holds, schedule pauses, and unreadable camera state. Current zone presence wins, then config order. Each entry has its own cooldown, which starts when that entry fires.

A cue for the current commanded slot logs `(already there)` and starts a cue hold without a goto. It marks the event seen and starts the entry's cooldown. During a cue hold at that slot, it starts the hold timer again with the new entry's `hold_seconds`. Re-acquire cues still send a goto because tracking moved the camera. Home dwell has no commanded preset slot, so a home-dwell cue also sends a goto.

The entry's cooldown limits these timer restarts. With the default 120 seconds, an entry can restart a hold at most once in 120 seconds. With `cooldown_seconds: 0`, new events from the source can keep the slot on hold. The same event cannot restart that entry's hold again.

A cue for a different slot ends a cue hold early. Its log adds `(pre-empts <previous cue name>)`. The status stays `cued`, with the new source in `cue_camera`. After the last cue hold, patrol resumes the path step selected before the first cue. A new cue does not apply the half-dwell rule again to that step.

After a track is lost, cues can end the activity hold and re-acquire the subject. Once an activity hold has had a tracking poll, each later poll can check cues. The PTZ must be readable, must not track, and must have no active smart detection.

This includes the poll that ends the hold. These checks use the usual poll interval, with no additional sleep. Holds that never had tracking do not check cues.

Every cue poll reads events that started in the last 120 seconds:

- For an event older than 15 seconds, a configured zone must show `enter` or `moving`. Protect changes this status to `leave` 0-9 seconds after the subject leaves the zone.
- Without a zone filter, any event zone with `enter` or `moving` is sufficient.
- An event from the last 15 seconds can also match the status-other-than-`none` rule.
- A match with `enter` or `moving` has priority over a match with another status. Config order breaks ties.

A hit logs `Tracking lost — Cue: <name> <type> (<zone name>) → slot N`. It then uses the usual cue goto, hold, status, and resume path.

The cue uses the usual goto, target acquisition, retry, drift, and HomeView checks. It uses `hold_seconds` for the dwell. The PTZ's own activity can extend that dwell through the usual hold. Motion-only time uses `max_tracking_wait`. Smart detection or tracking uses `max_smart_wait`. Unknown activity stays on hold without a cap.

If a cue stops a path step before half of that slot's dwell time, patrol repeats the step after the cue. Cues can cause only one repeat per path step. A second early cue counts that step as complete. The limit also applies with `cooldown_seconds: 0`. When the path advances, the next step can repeat one time. At half of the dwell time or more, patrol uses the next path step. This also applies on a `pingpong` path. If that advance ends a cycle, patrol skips that cycle's home visit. A cue from a home dwell resumes at the first path step, or the second if the cue held the first step's slot.

When a cue hold ends, patrol logs `Cue hold ended`. Activity or manual control can keep patrol on hold after this line. If the next normal path step is the cue slot, patrol skips that one step. It logs `Skipping slot N — the cue just held it` at debug level. This skip does not visit home on a cycle wrap. It applies to completed and interrupted cue holds, exhausted goto retries, and rejected cue commands.

Patrol sends the cue goto one time. The usual bounded goto retries can send that command again. Dynamic tracking does not cause an additional path-step skip after a cue.

Before the cue goto, patrol checks the time since the cue match. After more than 15 seconds, patrol drops the cue. This also applies after a schedule pause, manual hold, activity hold, or unreadable camera state. It logs `Cue dropped — <age>s old` and uses the path step selected by the half-dwell rule. Dynamic tracking does not skip that step.

If a pre-empting cue expires before its goto, the previous cue hold also ends. Patrol clears its cue status and resumes the selected path step. The previous hold cannot supply the dwell time or source name for that path step.

An event can become available while cue checks are off. It can fire when checks start again within the 120-second start window, if its zone status matches the rules above. Protect lists new events about 3 seconds after their start. Patrol ignores the event's `end` field: a null value does not prove that the subject is present.

Each cue entry can fire only once per event. Another entry can fire on the same event later, for example when the subject moves to another zone. Patrol reads event types and zone status again at each poll. This also applies when an entry is in cooldown. Fired entries stay in the seen map until their event start is older than 120 seconds.

Missing or empty `cues` adds no poll or goto processes and no HTTP requests. An empty event poll starts one curl and no jq. An event request error gives no cue and does not stop patrol.

The first event request error logs one warning with the HTTP code and curl exit code. This includes a JSON parse error. More errors give no new warning until an event request succeeds. That success logs `Cue poll recovered`, also for an empty `[]` response. Usual empty polls give no log line.

At debug level, `Cue skip` lines give the entry, short event id, event types, and a zone snapshot as `id:status` pairs. The reasons are `cooldown`, `seen`, `camera`, `type`, `zone`, and `window` (too old without current presence, or outside the 120-second window). `Cue fired` gives the same snapshot for a match. Info level adds no lines or jq processes for these diagnostics.

### Nadir Hand-Off

Set `camera_overrides.<ptz id>.nadir_handoff` for a trail that goes below the PTZ. Do not put these settings in `defaults`.

```json
"nadir_handoff": {
  "tilt_min": 15800,
  "hold_seconds": 20,
  "sectors": [
    {"pan_min": 34000, "pan_max": 1000, "slot": 3}
  ]
}
```

`tilt_min` must be a non-negative integer in motor steps. Higher tilt points more directly down on the AI PTZ Industrial. `hold_seconds` must be an integer with a minimum of 5. Its default is 20. Each sector must have non-negative integer `pan_min` and `pan_max` values and a preset `slot` from this PTZ. A range with `pan_min > pan_max` goes through zero.

Invalid settings give one warning and disable only nadir hand-off.

An empty `sectors` array selects logging-only mode. After a tracking poll, patrol samples position each second during the activity hold. If the HomeView read does not give valid coordinates, patrol tries again on the next sampling round. After a successful read, patrol skips positions within 200 pan, 200 tilt, and 30 zoom steps of HomeView. It does not read HomeView again during that hold. If a position read has an error, patrol keeps the last sample. Without these settings, patrol keeps its five-second sleep and makes no more requests for nadir hand-off.

Patrol makes one decision after each tracking stretch, at the first readable poll without smart detection or tracking. A new tracking poll lets patrol make one more decision in the same activity hold. Of the last five samples, patrol uses the sample with the greatest tilt that is no more than 15 seconds old. If two samples have the same tilt, patrol uses the newest. The selected tilt must be at or above `tilt_min`. The first sector that contains the selected pan wins. Each range includes its endpoints. Patrol also sends a goto when that slot was the last commanded slot, because tracking moved the PTZ.

The sector uses the usual cue acquisition, retry, and resume path. Its dwell uses `hold_seconds`. Its status is `cued`, with `cue_camera` set to `Nadir hand-off`. New PTZ activity uses the usual activity hold.

A cue can stop the crossing hold only if its event starts after the decision second. Events from that second or earlier cannot pull the PTZ back to the entry side. This filter ends with the crossing hold, when a newer cue replaces it, or when that newer cue expires before its goto.

If no sector matches, patrol logs `Nadir crossing` and runs the usual cue re-acquire poll. Empty sectors have the same result. The hand-off and crossing logs show the selected sample. The `Tracking ended` log gives the live position and the latest sample, not the decision sample. Debug output includes the last five samples and the cause of a skipped decision.

```text
Nadir hand-off: tilt_min=15800 sectors=0 (logging only)
Tracking ended at pan 18362 tilt 10914 zoom 0 (last tracked pan 35000 tilt 16000 zoom 0 3s earlier)
Nadir crossing: steepest pan 35000 tilt 16000 zoom 0 (3s ago) — no sector; using cues
Nadir hand-off: steepest pan 35000 tilt 16000 zoom 0 (3s ago) → slot 3
```

### Camera Lease

A program on a different host can take one PTZ camera for a short time, for example to follow an animal between two presets. While it has the lease, patrol sends nothing to that camera. There is no setting in `config.json`. Without a lease, patrol works as before.

The program runs `/data/ptz-patrol/lease.sh` on the recorder through SSH, as root. The installer makes no SSH key and changes no SSH setting. Thus no other host can get a lease until you give it access. There are two methods:

- The host already has a root key for the recorder. It sends the request as arguments: `ssh HOST /data/ptz-patrol/lease.sh acquire <cam> <ttl_s> <owner>`.
- The host has a key only for the lease. Put a forced command in `authorized_keys` of root. The host then sends only the request, for example `ssh HOST "status <cam>"`.

```text
command="/data/ptz-patrol/lease.sh",no-pty,no-port-forwarding,no-agent-forwarding,no-X11-forwarding ssh-ed25519 AAAA... tracker
```

If the command has arguments, `lease.sh` ignores `SSH_ORIGINAL_COMMAND`. Each call runs one request and prints one line:

| Request | Answer |
|---|---|
| `acquire <cam> <ttl_s> <owner>` | `ok <seq> <ms_left>`, `refused manual <s_left>`, `refused held <s_left>` or `error <text>` |
| `renew <cam> <seq> <ttl_s>` | `ok <seq> <ms_left>`, `lost`, `refused manual <s_left>` or `error <text>` |
| `release <cam> <seq>` | `ok <seq> 0`, `lost` or `error <text>` |
| `status <cam>` | `free`, `held <seq> <ms_left> <owner>`, `manual <s_left>` or `error <text>` |

- `<cam>` is the camera id, 24 characters from `0-9a-f`. `<ttl_s>` is an integer from 1 to 15. `<owner>` has 1 to 32 characters from `A-Za-z0-9._-`.
- The exit status is 0 for `ok`, `free`, `held` and `manual`. It is 1 for `refused` and `lost`, and 2 for `error`.
- Patrol can have a request to the camera in progress. `acquire` and `renew` then wait for a maximum of 0.5 seconds, and `release` waits for a maximum of 3 seconds. After that, the answer is `error busy`. Give your program a time limit of 1 second or more for `acquire`. With a shorter limit, a lease can start that the program does not know.
- If patrol cannot read the lease or the uptime of the recorder, it stays paused. It logs `Cannot read the lease files` at the start and each 300 seconds. If the file `/run/ptz-patrol/lease/<cam>` is damaged, make sure that the tracker is stopped, and then remove the file.
- If patrol cannot lock a camera with `flock`, or cannot make the files for that, it sends nothing to that camera and logs a warning.
- The lease ends at its expiry time if the program does not renew it. A step of the wall clock does not change this time. A restart of patrol keeps the lease, and a restart of the recorder clears it. For this reason, the service must not remove `/run/ptz-patrol` when it stops, and the unit must not have `RuntimeDirectory=`.

**During the lease**, patrol does not check the position and starts no hold. The status webhook reports `holding_activity`. If the service stops during a lease, it cannot turn off dynamic auto-tracking or send that camera home. It logs a warning for each.

**After the lease**, patrol forgets the old target, the cue and the hold. It does the usual activity check first, and then goes to its current preset. It ignores cue events that started before the end of the lease. It can also ignore an event that started in the first second after it. If the wall clock steps back, patrol ignores new events until the clock shows a time after the end of the lease again. The cooldown of each cue starts again from zero.

**Manual control** has priority over the lease if there is proof of a person. Patrol writes each manual hold to `/run/ptz-patrol/manual/<cam>` with a reason:

- `reason=moved`: Protect changed `ptz.recentMoveAutoTrackResumeAtTs` of the camera, and patrol did not cause the change. The baseline is the first value that patrol reads 3 seconds or more after its last command and after the last lease. `acquire` and `renew` then answer `refused manual`.
- `reason=drift`: The camera moved, but there is no such proof. A camera can also move with its own tracking, so a lease can start and then ends the hold.

Patrol sets the reason when the hold starts. In a hold for `drift`, patrol reads the value at each poll (5 seconds). If it shows a person, the reason changes to `moved`, and patrol stops these reads. The hold and its file end at the same time, also after a step of the wall clock.

```text
lease 12 held by tracker — patrol paused
lease 12 ended — patrol resumes
```

### Patrol Schedule

By default, patrol runs 24/7. Add a `schedule` block to restrict patrol to specific time windows. This can be set globally in `defaults` or per-camera in `camera_overrides`.

```json
{
  "defaults": {
    "schedule": {
      "start": "22:00",
      "end": "06:00",
      "days": ["mon", "tue", "wed", "thu", "fri"],
      "constrain_start_minute": 15,
      "constrain_end_minute": 45,
      "home_on_pause": true
    }
  }
}
```

| Field | Default | Description |
|-------|---------|-------------|
| `start` | — | Start time in 24h format (`"HH:MM"`). Required to enable schedule. |
| `end` | — | End time in 24h format (`"HH:MM"`). Required to enable schedule. |
| `days` | all days | Array of 3-letter day names: `"mon"`, `"tue"`, `"wed"`, `"thu"`, `"fri"`, `"sat"`, `"sun"` |
| `constrain_start_minute` | — | Optional numeric start minute (`0`-`59`) for the constrained patrol period. |
| `constrain_end_minute` | — | Optional numeric end minute (`0`-`59`) for the constrained patrol period. |
| `home_on_pause` | `false` | Send camera to home position when patrol pauses outside the schedule window |

Overnight windows work correctly — `"start": "22:00", "end": "06:00"` means patrol is active from 10 PM to 6 AM. Times use the system clock of the device (not UTC) — check with `date` on your NVR to verify the timezone.

The optional minute constraint uses the device clock, like the schedule. Patrol runs only when both windows are active. The example uses `15` to `45`. Patrol runs during minutes 15-44 of each hour inside the schedule. A same-hour window from `15` to `45` includes minute 15 and excludes minute 45. A cross-hour window from `45` to `15` includes minutes 45-59 and 0-14.

The windows intersect at schedule edges. For example, schedule `22:00`-`06:00` with `45` to `15` is active at 22:00-22:14 and 22:45-23:14. It continues each hour through 05:45-05:59.

If a hold is active when a window ends, it finishes first. Motion-only time uses `max_tracking_wait`. Smart detection or tracking uses the total hold-time cap `max_smart_wait`; `0` permits an unlimited smart hold. Unknown activity stays on hold without a cap. The next schedule check then pauses patrol. An invalid, incomplete, or equal minute pair logs a warning. Patrol runs without the constraint.

The schedule-pause actions also apply at each constrained-window end. If `home_on_pause` is `true`, the camera goes home at each end, including hourly ends inside the schedule. If `dynamic_auto_tracking` is `true`, auto-tracking turns off at each window end and on again when the next window starts.

If no `schedule` is set (or set to `null`), patrol runs continuously. Per-camera schedules override the global default:

```json
{
  "defaults": {
    "schedule": null
  },
  "camera_overrides": {
    "CAMERA_ID": {
      "schedule": {
        "start": "20:00",
        "end": "07:00",
        "home_on_pause": true
      }
    }
  }
}
```

### Dynamic Auto-Tracking

UniFi Protect suppresses motion events when auto-tracking is enabled (the camera is moving, so there's no relative motion in the frame). This creates a problem: you can't have both motion-aware patrol and auto-tracking at the same time.

Dynamic auto-tracking solves this by enabling auto-tracking **once at patrol start** and leaving it on permanently. The camera is always ready to track a person at any preset — no per-preset API toggling, minimal overhead. Tracking is only disabled on schedule pause and shutdown.

```json
{
  "defaults": {
    "dynamic_auto_tracking": true
  }
}
```

| Field | Default | Description |
|-------|---------|-------------|
| `dynamic_auto_tracking` | `false` | Enable dynamic auto-tracking |

Set `auto_tracking_object_types` to `["person","vehicle"]` for person and vehicle detection on a compatible camera, such as the AI PTZ Industrial. Patrol always accepts `person` as a type. Patrol checks the types at startup. It logs a warning for each unknown or unsupported type and removes it. A non-array or an empty result logs a warning and uses `["person"]`.

Set `auto_tracking_with_zoom` to `true` or `false` to change the camera setting in the same enable request. Do not set it, or use `null`, to keep the camera setting. Pause and shutdown disable auto-tracking without a zoom change. The two keys can use camera overrides.

When enabled, the script will:
1. Disable any existing auto-tracking on the camera at startup (clean slate)
2. Enable auto-tracking once before the patrol loop begins — camera is always ready to track. If the request fails, patrol tries again at most once in 60 seconds
3. If the camera tracks a target, patrol holds until detection clears, then advances to the **next** preset (not back to the one the camera tracked away from)
4. PTZ drift detection is suppressed while tracking is enabled (camera movement from tracking is not external control)
5. Disable auto-tracking on schedule pause (re-enable on resume) and shutdown
6. Stop the camera immediately after each request that disables auto-tracking, before a home goto. Without this stop, the camera can continue at the last speed of its tracker. During a lease, the lease owner must stop the camera

This is per-camera configurable — you can enable it on specific cameras via `camera_overrides`.

### Home Assistant

Set the top-level `status_webhook_url` to a Home Assistant webhook URL. For example:

```json
{
  "status_webhook_url": "https://homeassistant.example/api/webhook/REPLACE_WITH_RANDOM_ID",
  "defaults": {
    "status_heartbeat_seconds": 300
  }
}
```

The URL is a secret. Do not put it in logs, screenshots, or public reports. Use an empty string to disable posts. Patrol accepts only HTTP and HTTPS URLs. It rejects double-quote characters, backslashes, whitespace, and control characters.

Use `https://` with a certificate that the NVR trusts. An `http://` URL sends the webhook id unencrypted on a LAN. A device that can read that traffic can copy the id and send incorrect status reports. Patrol logs this risk without the URL. The service removes proxy settings from its environment to prevent a proxy from receiving the webhook id or NVR traffic. Each install or update sets `config.json` to mode `0600` because it holds the NVR password and webhook URL.

Patrol posts on each state change. A heartbeat sends the current state again after `status_heartbeat_seconds`. Camera overrides can set this interval. Use an integer with a minimum of 30 seconds, or `0` to disable heartbeats.

Reports follow the poll interval. Schedule pauses check at 60-second intervals. Use the default 300-second heartbeat for the notification example below.

Each background request has a five-second limit and no retry. A post error is silent. A slow webhook does not stop patrol. Shutdown sends `stopped` for all patrolled cameras in parallel and waits for those requests before exit.

The JSON payload has these fields:

```json
{
  "camera_id": "YOUR_CAMERA_ID",
  "camera": "Gate",
  "state": "patrolling",
  "slot": 4,
  "since": 1794513600,
  "ts": 1794513900,
  "version": "1.7.0 (main@33e810b)",
  "cue_camera": null
}
```

`since` and `ts` are Unix times in seconds, not milliseconds and not ISO text. In Home Assistant, `as_datetime` reads them directly. `since` is the time when the state started, and `ts` is the time of the post. A heartbeat keeps `since` unchanged.

`slot` is the last commanded slot. The first post after a start can come before the first preset command, so its `slot` is `null`. This value does not mean that the camera has no presets. Home uses slot `-1`. Shutdown uses `null` and sets `since` to the shutdown time.

| Payload field | Value |
|---------------|-------|
| `camera_id` | PTZ camera id. |
| `camera` | PTZ display name. |
| `state` | One of the states below. |
| `slot` | Last commanded slot, or `null` if unknown. |
| `since` | State start time in Unix seconds. |
| `ts` | Post time in Unix seconds. |
| `version` | Installed version and ref. |
| `cue_camera` | Source Protect name in `cued`, or JSON `null` in other states. An unsuccessful name read uses the source id. |

| State | Meaning |
|-------|---------|
| `patrolling` | Patrol commands and dwell at a selected slot or home. |
| `cued` | Dwell at a cue slot. `cue_camera` identifies the fixed camera. Activity during this dwell reports `holding_activity`. |
| `holding_activity` | Movement or auto-tracking holds patrol. Temporary read errors also hold patrol. |
| `holding_manual` | Manual PTZ control holds patrol. |
| `paused_schedule` | The schedule has paused patrol. |
| `unreadable` | The five-minute camera-read warning has occurred. The state stays until `is_tracking` gets a correct `CONNECTED` camera response. |
| `stopped` | The daemon is shutting down. |

Minimum Home Assistant version: `2024.10`. The example uses the `triggers:` and `actions:` keys.

This Home Assistant YAML stores the last report and state for one camera. It makes a notification when it gets no report for 600 seconds, two times the default heartbeat. A check runs each minute. Home Assistant uses the notification id to update the same notification. Change the webhook id, camera id, and helper names for your camera. Do not use this missing-heartbeat notification with a heartbeat of `0`.

```yaml
input_datetime:
  ptz_gate_last_seen:
    name: PTZ Gate last report
    has_date: true
    has_time: true

input_text:
  ptz_gate_status:
    name: PTZ Gate status

automation:
  - alias: PTZ Gate status report
    triggers:
      - trigger: webhook
        webhook_id: REPLACE_WITH_RANDOM_ID
        allowed_methods: [POST]
        local_only: true
    conditions:
      - condition: template
        value_template: '{{ trigger.json.camera_id == "YOUR_CAMERA_ID" }}'
    actions:
      - action: input_datetime.set_datetime
        target:
          entity_id: input_datetime.ptz_gate_last_seen
        data:
          timestamp: '{{ now().timestamp() }}'
      - action: input_text.set_value
        target:
          entity_id: input_text.ptz_gate_status
        data:
          value: '{{ trigger.json.state }}'

  - alias: PTZ Gate missing heartbeat
    triggers:
      - trigger: time_pattern
        minutes: "/1"
    conditions:
      - condition: template
        value_template: >-
          {{ states('input_datetime.ptz_gate_last_seen') not in ['unknown', 'unavailable']
             and as_timestamp(now()) - as_timestamp(states('input_datetime.ptz_gate_last_seen'), 0) > 600 }}
    actions:
      - action: persistent_notification.create
        data:
          notification_id: ptz_gate_missing_heartbeat
          title: PTZ patrol not reporting
          message: Gate patrol has sent no status for twice its heartbeat interval.
```

### Log Levels

| Level | Shows | Use case |
|-------|-------|----------|
| `error` | Errors only (auth failures, missing presets, fatal conditions) | Production — minimal output |
| `warn` | Errors + warnings (retries, backoff, unexpected HTTP codes) | Production — recommended minimum |
| `info` | Normal operations (goto, hold, resume, discovery) | **Default** — day-to-day monitoring |
| `debug` | Everything (retry details, hold countdowns, motion clear) | Troubleshooting only |

Log format: `[timestamp] [LEVEL] [tag] message`

The tag uses the camera name from Protect. Cameras with the same name add the last six camera ID characters: `Driveway #abc123`. The tag keeps this suffix after a name change. Each poll uses the name from the camera state response. A name change logs one info line, then subsequent lines use the new name. An empty or unreadable name does not change the tag.

```log
[2026-03-10 12:00:00] [ERROR] [api] Auth failed
[2026-03-10 12:00:10] [WARN] [api] Auth attempt 1 failed — retrying in 10s
[2026-03-10 12:00:20] [INFO] [api] Authenticated
[2026-03-10 12:00:20] [DEBUG] [api] GET /cameras returned HTTP 200 (attempt 1/3)
[2026-03-10 12:00:20] [INFO] [Driveway #abc123] Patrol: presets=[0 4 2] dwell=30s settle=10s poll=5s hold=15s max_wait=300s max_smart_wait=1800s manual_hold=120s preset_dwell=4:45,2:15
[2026-03-10 12:00:20] [INFO] [Garden] Patrol: presets=[0 1 2 3 2 1] dwell=30s settle=10s poll=5s hold=15s max_wait=300s max_smart_wait=1800s manual_hold=120s path=pingpong
[2026-03-10 12:00:25] [INFO] [Driveway #abc123] Camera renamed in Protect: 'Driveway' → 'Gate'
[2026-03-10 12:00:30] [INFO] [Gate #abc123] → Slot 4 [HTTP 200]
[2026-03-10 12:00:45] [INFO] [Gate #abc123] PTZ drift detected: pan(11127→10880) tilt(10412→11430) zoom(710→0)
[2026-03-10 12:00:45] [INFO] [Gate #abc123] Camera returned to its HomeView — not manual control
```

## Operational Overview

### Patrol Loop (per camera)

```
┌──────────────────────┐
│  Check auth token    │ <-- refreshes automatically
└──────────┬───────────┘
           │
     ┌─────▼──────┐
     │  Schedule  │──outside──> Pause (optional go-home)
     │  active?   │             Re-check every 60s
     └─────┬──────┘
           │ yes
     ┌─────▼──────┐
     │ Failures > │──yes──> Exponential backoff
     │ threshold? │
     └─────┬──────┘
           │ no
     ┌─────▼──────┐
      │  External  │──yes──> Hold (restart the timer on further movement)
      │  control?  │         (PTZ position drift detection)
     └─────┬──────┘
           │ no
     ┌─────▼──────┐
     │  Tracking  │──yes──> Hold (check every 5s; smart/motion caps)
     │  active?   │         (advance to next preset when clear;
     │            │          a cue can end the hold after a lost track)
     └─────┬──────┘
           │ no
     ┌─────▼──────┐
     │  Go to     │ --> Records timestamp
     │  preset    │ --> Handles HTTP errors (retry, re-auth)
     └─────┬──────┘
           │
     ┌─────▼──────────────────────────────┐
     │  Dwell (adaptive poll interval)   │ <-- NOT a blind sleep
     │  ├─ Settle window: ignore motor-  │
     │  │  induced motion after goto     │
     │  ├─ Check PTZ position drift      │──> Hold if external control
     │  │  (pan/tilt/zoom vs expected)   │    (skipped when tracking)
     │  ├─ Check motion/tracking         │──> Hold if activity detected
     │  │                                │    (back to tracking check)
     │  └─ Check fixed-camera cues       │──> Go to the cue preset
     └─────┬──────────────────────────────┘
           │
     next preset ──> (loop)
```

### Manual Control Detection

The Protect API doesn't expose a "camera is being controlled" flag. Detection uses full PTZ position comparison via the `/cameras/{id}/ptz/position` endpoint, which returns live pan, tilt, and zoom values in motor steps — the same coordinate system used by preset definitions.

**How it works:**

1. After each `goto`, the patrol waits for the settle window (`ptz_settle_seconds`) to let the motor reach its target. Motor-induced motion during this window is filtered out to prevent false triggers.
2. During the dwell period, the patrol polls at adaptive intervals (`min(5, dwell/3)` seconds, 2s floor) and compares the live pan/tilt/zoom position against the expected preset values.
3. During acquisition, an off-target position can cause a retry. If patrol has the start position and does not see HomeView, it checks the linear range from start to target. The range has margins of 200 pan steps, 200 tilt steps, and 30 zoom steps. Pan is not checked when start and target are more than 18000 steps apart, because the shortest path then crosses the pan seam. If the position is not in this range, patrol checks for external control and does not retry.
4. After two consecutive reads at the target, drift above a threshold starts an external-control check (pan: 200 steps, tilt: 200 steps, zoom: 30 steps). A position at HomeView ends position checks for that dwell. Otherwise, drift must continue for two polls before patrol starts a hold for `manual_control_hold_seconds`.
5. For the home position (which has no preset data), the live position is sampled after the settle window as the baseline.

This catches manual control on **all three axes** — pan, tilt, and zoom — including control from the Protect app, which doesn't trigger `isMotionDetected` for pan/tilt moves. No additional hardware or Home Assistant integration required.

During the hold, patrol reads the position at 5-second intervals. This includes holds with an unknown HomeView. If the change from the last correct read is more than a drift threshold, patrol restarts the `manual_control_hold_seconds` timer (120 seconds by default). A read error or incorrect data does not restart the timer or replace the last correct position. If the HomeView check ends the hold, patrol does not restart the timer.

Patrol logs `Manual control continues — extending hold` on the first extension. When the timer expires, the log reports the total time since the hold started.

### Detection Hierarchy

The patrol hold checks these signals in priority order:
1. **External control** — pan/tilt/zoom drift from expected preset position
2. **Tracking** — a smart detection (`isSmartDetected`) while the camera has auto-tracking object types (`smartDetectSettings.autoTrackingObjectTypes`). Patrol also reads the status flags `isAutoTracking`, `isPtzAutoTracking`, and `isTracking`, but the tested G5, G6, and AI PTZ firmware does not send them
3. **Smart detection** (`isSmartDetected`) — real-time boolean; true when person, vehicle, animal, etc. is actively detected. Sets the internal `_LAST_SMART_ACTIVE` flag used by dynamic auto-tracking
4. **Motion detection** (`isMotionDetected`) — real-time boolean for active motion; also catches pan/tilt manual control during dwell
5. **Motion timestamp fallback** (`lastMotion`) — covers the hold window tail after `isMotionDetected` clears

### Error Resilience

- **API retry**: HTTP calls retry up to 3 times. A 401 or 403 reply causes a new login, with a limit
- **Login limit**: If the last good login is less than 60 seconds old, a 401 or 403 reply causes no new login. If a new login does not correct an endpoint, the next login for that endpoint is after 600 seconds. Patrol logs this at most once a minute
- **Exponential backoff**: After 3+ consecutive failures, backs off 10s->20s->40s->...->120s
- **Per-camera restart**: If a patrol loop crashes, it restarts after 10 seconds
- **No-preset backoff**: Cameras with fewer than 2 presets re-check every 5 minutes instead of spamming retries
- **Login delay**: After a failed login, patrol sends no login request for 10 seconds. The delay doubles after each failure to a maximum of 300 seconds. A good login resets it. Each camera process has its own delay
- **Start login and shared limit**: At a start, only the main process logs in. Each camera process starts with a private copy of that session. If the copy is not usable, the camera process logs in. All patrol processes on the recorder together send a maximum of 4 login requests in 60 seconds. If no slot is free, a process keeps its session and tries again. If patrol cannot use the files of the limit in `/run/ptz-patrol/`, it logs a warning. Then only the login delay of each process applies
- **Session renewal**: If a login fails, patrol continues to use the old session until a new login works
- **Preset list**: Patrol reads the positions again each hour, and each minute while it has none. If a goto does not reach its target, patrol also reads them one time in an hour. If a reply has no usable position for a preset, patrol keeps the old position. A preset that you save at a new view then needs no restart. A new preset needs a restart
- **Startup retry**: The login and the camera discovery have no attempt limit. Each delay starts at 10 seconds and doubles to a maximum of 300 seconds. After a power cut, patrol waits until Protect and the cameras are ready.
- **Service restart**: The service exits with status 0 only for a requested stop. systemd starts it again 10 seconds after each other exit.
- **Configuration errors**: The service checks `config.json` before the first login. If it cannot patrol with the values, it logs the cause and waits 300 seconds before it exits. If all cameras are off and `rediscovery_interval_seconds` is `0`, the service stays idle until the next restart
- **Camera disconnect handling**: Treats disconnected cameras as "active" (fail-safe hold)
- **Process isolation**: Each camera process has its own cookie jar and auth headers. The only item that they share is the shared limit of 4 login requests in 60 seconds

#### Power-outage field report

In a production four-camera UNVR deployment reported on 2026-08-09, a site-wide power outage left the NVR running on UPS while all four cameras were down for about 2.5 hours. Every patrol loop held position through the camera-disconnected fail-safe path. The surrounding journal contains zero `Patrol loop exited — restarting in 10s` entries across about 14 hours, all four camera subshells kept their original PIDs, and patrol resumed without operator action when camera power returned.

The journal has a gap during the outage. The most likely cause is the log rate limit in versions before 1.6.1, described in Troubleshooting. This is a field report, not a lab result: the evidence for the outage window is the surviving process table and the surrounding hours of logs, not a continuous record.

#### Login limit field report

In version 1.10.0, each process logged in at the start. On a recorder with five cameras (Protect 7.4), Protect accepted five logins in 2.8 seconds and rejected the sixth (HTTP 429). Patrol of that camera started 71 seconds late. The shared limit is lower than this, so that other clients of the same Protect user can also log in.

## Resource Usage

The original three-camera figures below came from a UNVR with 30s dwell and 5s polling; the measurement date and hardware architecture were not recorded. The four-camera figures came from a live UNVR (aarch64, Debian 11) measured on 2026-08-09 at 15:25 SAST with `dwell_seconds=20`, `home_between_cycles=true`, and `dynamic_auto_tracking=true`.

| Resource | 3-camera baseline | 4-camera field measurement | Notes |
|----------|-------------------|--------------------------|-------|
| **Memory** | ~11 MB total | Not measured | The baseline is ~3 MB per process (1 main + 1 per camera). |
| **CPU** | ~8% of one core | 9.3% of one core | The field measurement was `CPUUsageNSec = 129022000000` over a 1387s active window. An independent ~16.5-hour lifetime average on the same deployment also measured 9.3%, including the camera outage; that is a coarse average with no measurable increase during fail-safe holding, not a controlled comparison. |
| **Processes** | 4 bash | 6 processes | The field deployment showed 1 main process + 4 camera subshells + 1 `sleep` for rediscovery. |
| **Temp files** | 12 | Not measured | 3 per process in the baseline (cookie, headers, body). From 1.6.1 there are 4 per process: the session headers have their own file. Patrol removes them on exit. |
| **File descriptors** | 3-4 per process | Not measured | Minimal; no long-lived connections. |

## Monitoring & Logging

Key operational signals:

```log
# Discovery
[2026-03-10 12:00:00] [INFO] [main] ptz-patrol 1.7.0 (main@33e810b) starting
[2026-03-10 12:00:00] [INFO] [main] Discovering PTZ cameras...
[2026-03-10 12:00:01] [INFO] [main] Found 3 PTZ camera(s) — launching patrol loops

# Normal patrol
[2026-03-10 12:00:02] [INFO] [Front Door] Patrol: presets=[0 1 2 3] dwell=30s settle=10s poll=5s hold=15s max_wait=300s max_smart_wait=1800s manual_hold=120s
[2026-03-10 12:00:32] [INFO] [Front Door] → Slot 1 [HTTP 200]

# PTZ manual control detection (any axis — pan, tilt, or zoom)
[2026-03-10 12:02:00] [WARN] [Front Door] PTZ drift: pan=22200/18500 tilt=9400/9400 zoom=873/873
[2026-03-10 12:02:00] [WARN] [Front Door] External control detected — holding patrol for 120s
[2026-03-10 12:04:00] [INFO] [Front Door] Manual control hold expired after 120s — resuming patrol

# Motion during dwell
[2026-03-10 12:05:02] [INFO] [Gate PTZ] Activity during dwell — holding
[2026-03-10 12:05:02] [INFO] [Gate PTZ] Tracking/motion active — holding (motion)

# Goto that the camera did not complete (patrol sends it again)
[2026-03-10 12:06:15] [WARN] [Gate PTZ] Goto target not acquired — live pan=22562 tilt=11078 zoom=0, target pan=20663 tilt=11737 zoom=0
[2026-03-10 12:06:15] [WARN] [Gate PTZ] Re-issued goto for slot 1 after failed execution (attempt 1/2, HTTP 200)

# Fixed-camera cues
[2026-03-10 12:00:02] [INFO] [Pole PTZ] Cues: Gate Cam→4, Path Cam→0, Path Cam→3
[2026-03-10 12:07:10] [INFO] [Pole PTZ] Cue: Gate Cam person (Trail) → slot 4
[2026-03-10 12:07:52] [INFO] [Pole PTZ] Tracking ended at pan 25436 tilt 9565 zoom 1381
[2026-03-10 12:07:52] [INFO] [Pole PTZ] Tracking lost — Cue: Path Cam person (Far side) → slot 0

# Camera with no presets configured
[2026-03-10 12:00:03] [WARN] [Back Yard] Only 0 preset(s) — need 2+. Skipping.
[2026-03-10 12:00:03] [WARN] [Back Yard] No presets — will re-check in 5 minutes

# Error recovery
[2026-03-10 12:10:00] [WARN] [api] Auth error on GET /cameras/abc123 (HTTP 401) — re-authenticating
[2026-03-10 12:10:00] [WARN] [Driveway] 3 consecutive failures — backing off 20s
[2026-03-10 12:10:20] [WARN] [Driveway] Patrol loop exited — restarting in 10s

# Dynamic auto-tracking (enabled once at start, always ready to track)
[2026-03-10 12:00:02] [INFO] [Driveway] Auto-tracking enabled (["person"])
[2026-03-10 12:00:02] [INFO] [Driveway] → Slot 0 [HTTP 200]
[2026-03-10 12:10:05] [INFO] [Driveway] Activity during dwell — holding
[2026-03-10 12:10:05] [INFO] [Driveway] Tracking/motion active — holding (tracking)
[2026-03-10 12:11:10] [INFO] [Driveway] Activity hold ended after 65s (tracking 65s, smart 0s, motion 0s)
[2026-03-10 12:11:10] [INFO] [Driveway] → Slot 4 [HTTP 200]

# Auto-setup on startup
[2026-03-10 12:00:01] [INFO] [main] Front Door: disabled auto-tracking for dynamic mode (was ["person"])
[2026-03-10 12:00:01] [INFO] [main] Front Door: stopped built-in patrol (was slot 0)

# Schedule pause/resume
[2026-03-10 06:00:01] [INFO] [Front Door] Outside schedule window (22:00-06:00) — pausing patrol
[2026-03-10 06:00:01] [INFO] [Front Door] Sent to home position
[2026-03-10 22:00:01] [INFO] [Front Door] Schedule window active (22:00-06:00) — resuming patrol

# Constrained schedule pause/resume
[2026-03-10 22:45:01] [INFO] [Front Door] Outside schedule window (22:00-06:00, constrained to minutes 15 through 45 after the hour) — pausing patrol
[2026-03-10 23:15:01] [INFO] [Front Door] Schedule window active (22:00-06:00, constrained to minutes 15 through 45 after the hour) — resuming patrol

# Graceful shutdown
[2026-03-10 13:00:00] [INFO] [main] Shutdown requested — stopping all patrols
[2026-03-10 13:00:00] [INFO] [main] Disabling dynamic auto-tracking...
[2026-03-10 13:00:00] [INFO] [main] Front Door: Camera stop sent after auto-tracking was turned off (HTTP 200)
[2026-03-10 13:00:00] [INFO] [main] Sending cameras to home position...
[2026-03-10 13:00:01] [INFO] [main] Shutdown complete
```

### Last Good Move

Patrol writes one file for each camera, so that a watch outside of the service can find a camera that does not move:

```text
/run/ptz-patrol/last-good-move/<camera_id>
```

The file has one line:

```text
1799128800 2027-01-05T06:00:00Z slot=4 confirmed=position camera=Front Door
```

| Field | Description |
|-------|-------------|
| First | Time of the move in seconds since 1970 |
| Second | The same time in UTC |
| `slot` | Preset slot of the move |
| `confirmed` | `position`: two reads, one after the other, found the camera at the preset. `http`: Protect accepted the goto, but the preset has no position data. |
| `camera` | Camera name. It is the last field and can contain spaces. |

If the newest time is older than N minutes, there was no confirmed move in N minutes. Set N to more than the longest hold that you permit. Activity holds (`max_smart_wait`), manual control, and schedule pauses also stop the moves. Home visits do not change the file.

Patrol replaces the file with a rename, so a reader does not see a partial line. Ignore names that start with a period. The recorder clears `/run` at each start, so a missing file means that there was no confirmed move after the start. If patrol cannot write the file, it continues and logs one warning in an hour.

View logs with:
```bash
journalctl -u ptz-patrol.service -f                        # Live monitoring
journalctl -u ptz-patrol.service --since "10 minutes ago"  # Recent history
journalctl -u ptz-patrol.service -p warning                # Warnings and errors only
```

## Troubleshooting

### A camera does not patrol after it goes offline

Look in the journal with `journalctl -u ptz-patrol.service`. Discovery writes `state DISCONNECTED — skipped by discovery` with the `main` tag for each PTZ camera that is not connected. A patrol that holds for an offline camera writes `Camera state=DISCONNECTED` with the camera id.

### Protect reports smart detection with no open smart event

Protect can keep `isSmartDetected` on after a camera stops tracking. A restart of `unifi-protect` clears the flag in Protect. Patrol can resume without that restart. It ignores the stale flag until the flag clears or a new smart event starts.

### Logs stop partway through the day

**Symptom:** `journalctl -u ptz-patrol` shows no new lines, but `systemctl status ptz-patrol` shows an active service with a live MainPID, and the cameras still move. A restart of `ptz-patrol` does not bring the logs back, not even the startup banner.

Before 1.6.1, the service limits logs to 10,000 lines in a 1-day window. Four cameras can use that budget by mid-morning. Patrol continues, but journald drops the later lines. journald keeps this limit for each unit, so a service restart does not reset it.

Check for dropped messages:

```bash
journalctl -u systemd-journald | grep 'Suppressed .* ptz-patrol'
```

With a 1-day window, journald reports the suppression only when the next window starts. Upgrade to version 1.6.1 or newer. The updated unit has a limit of 2000 lines in each 30-second window. This also limits a runaway loop. The installer replaces the unit and reloads systemd on upgrade.

In a measured firmware update, the unit stayed installed: a unit from 2026-11-19 was there after UNVR firmware 6.1.7 of 2026-11-25. The installer also writes a hook in `/data/on_boot.d`, but the measured recorders do not use that directory. If the unit is missing, run `bash /data/ptz-patrol/install.sh --bootstrap`, then `systemctl start ptz-patrol`.

`systemctl restart systemd-journald` clears journald's rate-limit state inside the window, but upgrading is the fix.

To confirm that patrol still runs while the log is silent, watch a camera in the Protect app for one dwell period. Do not use the log for this check.

> **NOTE:** `echo test > /proc/<MainPID>/fd/1` does not test the journald connection. The service's stdout is a socket, and Linux does not open a socket through `/proc`. The command fails with `No such device or address` also when logging works. Earlier versions of this README gave that command as a test.
## Maintenance

An upgrade from a version before 1.11.0 uses the installer of that version, which does not install `lease.sh`. Patrol works without it. Run `install.sh` a second time if you use the camera lease.

Upgrades from versions before 1.2.0 use that version's installer: the daemon logs the version, but `install-info` records the commit after the next `install.sh` run.

```bash
# Service Management
systemctl status ptz-patrol.service    # Current state
systemctl restart ptz-patrol.service   # Apply config changes

# Discovery (see cameras, presets, zoom, effective config)
bash /data/ptz-patrol/discover.sh

# Full Removal
/data/ptz-patrol/uninstall.sh
```

The discovery header reports the installed version and commit. Each camera block shows current auto-tracking object types separately from tracking support and the camera's tracking-with-zoom setting. For example:

```text
  G6 PTZ
  PTZ (firmware):   true
  Auto-tracking now: off
  Tracking support: person
  Tracking with zoom: on
```

## Project Structure

- **ptz-patrol.sh**: Main entrypoint — discovers cameras and launches parallel patrol loops with per-process isolation and graceful shutdown
- **api.sh**: Shared library for auth, HTTP with retry, config caching, motion/tracking detection, PTZ position queries, and log level filtering
- **lease.sh**: Lease requests of an external tracker (see Camera Lease). It uses the lease functions of `api.sh`
- **discover.sh**: PTZ camera discovery and config dump (dual-mode: sourceable + standalone). Fetches presets from the per-camera `/ptz/preset` endpoint (the `ptzPresetPositions` field on camera objects is empty on many firmware versions)
- **patrol.sh**: Core per-camera patrol loop with manual control detection, active dwell monitoring, and error resilience
- **config.json.example**: Example configuration template (copied to `config.json` on install)
- **VERSION** and **CHANGELOG.md**: Release version and release notes, managed by release-please
- **tests/**: Offline bats tests, run by CI with jq 1.6 (see `tests/README.md`)
- **install.sh**: Installation script with optional `--nvr`, `--username`, `--password` flags
  - Supports installation from different branches via the `PTZ_PATROL_BRANCH` environment variable
  - Automatically downloads required files if not found locally
- **uninstall.sh**: Script to remove the patrol system
- **ptz-patrol.service**: Systemd service configuration

## Credits & Acknowledgments

- **Original Concept**: [Jason Tucker — Adding Tour/Patrol Mode to UniFi G5 PTZ](https://jasontucker.blog/adding-a-tour-or-patrol-mode-to-unifi-g5-ptz-using-home-assistant/)
- **API Research**: [uiprotect](https://github.com/uilibs/uiprotect) — Unofficial Python API for UniFi Protect
- **Architecture**: Based on patterns from [ucg-max-fan-control](https://github.com/iceteaSA/ucg-max-fan-control)
- **PTZ State Discussion**: [uiprotect #436](https://github.com/uilibs/uiprotect/issues/436), [HA #142129](https://github.com/home-assistant/core/pull/142129)

---

If this project is useful to you, consider supporting continued development:

[![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/H2H719VB0U)

---

**Disclaimer**: This is a community project — not affiliated with or endorsed by Ubiquiti Inc. The authors accept no liability for hardware damage, motor wear, reduced camera lifespan, or any other consequences of using this software. PTZ cameras are mechanical devices; continuous automated patrol increases wear on pan/tilt/zoom motors beyond typical manual use. Use at your own risk.

**Compatibility**: Verified on UniFi OS 4.0.0+ with G5 PTZ, G6 PTZ, and AI PTZ Industrial cameras.
**License**: MIT

### Keywords

unifi, unifi-protect, ptz, ptz-patrol, ptz-tour, pan-tilt-zoom, g5-ptz, g6-ptz, ubiquiti, udm, udr, unvr, camera-patrol, preset-tour, motion-aware, auto-tracking, ai-ptz, camera-cues, home-assistant-alternative, bash, systemd, unifi-os
