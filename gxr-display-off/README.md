# `gxr-display-off` - Galaxy XR display-off (KernelSU module)

**Status: v1.1.0, confirmed working, live, on the owner's headset
(I610UEU2AZF3),** including the take-off section and its sleep timers.

Turns the Galaxy XR's own "eyes are gone" moment into a **visible** action. When
the wearer's eyes have been absent for the configured delay, the module either
blanks both micro-OLED panels with a DCS display-off (burn-in-safe, system stays
awake and eyes wake it again) or triggers the system sleep (stock-like). While
the module is enabled it suppresses the stock SystemUI eye-sleep so the delay is
yours to set. Taking the headset off has its own matching setting (see below).

This directory is the module **source**. It lives in the
[`compdoge/gxr-ksu-modules`](https://github.com/compdoge/gxr-ksu-modules) repo
(not a separate repository). Releases are published from this repo and listed in
its module source catalogue (see Packaging below).

Proven mechanism: `02-Headset-Research/gxr-eyesmonitor-sleep-20261016/RESULTS.md`
(a true per-eye panel blank via debugfs DSI `tx_cmd`, DCS `0x28`/`0x29`).
Eye-signal research: `.../research/7-eye-signal.md`.

## Install

1. Build the zip (`tools/make_module_zip.py`; see Packaging) and install it from
   the KernelSU Manager.
2. The module installs **disabled**. Enabling it is a separate, deliberate step.
3. **Soft reboot from the KernelSU Manager** to activate (it runs the module
   stages, including `service.sh`; root stays, no PIN needed).
4. Configure the mode and delay from the Manager: tap **WebUI** on this module.

Only after a **full** reboot must you enter your PIN on the headset before ADB
works again; a KernelSU soft reboot needs no PIN.

## Modes

At most one mode is on; both off is allowed.

| Mode | What happens after `delay` seconds with no eyes | Sleeps? | Panels |
|---|---|---|---|
| `displayoff` | Both panels blank (DCS `0x28`); restored on eyes (`0x29`) | No | Fully blank, system awake |
| `sleep` | `input keyevent 223` (KEYCODE_SLEEP) | Yes | Powered off by the OS |
| `off` | Nothing (the module only suppresses the stock eye-sleep) | No | Left on |

`displayoff` is meant to **replace** sleep, so it must not fire earlier than
sleep would; the same delay applies to whichever mode is on.

`displayoff` is the default when no `mode` file exists, so a freshly enabled
module blanks both panels after the delay instead of sleeping. `sleep` reproduces
the stock eye-sleep (the system sleeps after the delay). `off` is the safe inert
choice: the module suppresses the stock eye-sleep and does nothing else, so the
headset will not auto-sleep or auto-blank on eye loss (only a manual sleep
applies).

## When you take the headset off (doff)

A second section that mirrors the eye-loss modes, driven by the proximity
(off-body) sensor instead of the eyes. Same two toggles, at most one on, both
off allowed:

| `doff` | Taking the headset off | Putting it back on |
|---|---|---|
| `sleep` (default) | Stock: the system sleeps ~100 ms later | Stock wake (`XR_DON`) |
| `displayoff` | Stock sleep held off; both panels blank (DCS `0x28`) ~1 s later, system awake | Panels restored (`0x29`) |
| `off` | Stock sleep held off; screens stay on until the `onsleep` timer sleeps it (default 5 min) | - |

Changing it is **live** (Apply restarts the watcher). No reboot per change.

### Off-headset sleep timers (`offsleep`, `onsleep`)

Two text boxes in the take-off section, each shown only for its option
(take-off `sleep` already sleeps on take-off, so it has none). Both are
different from the eye-loss `delay` (seconds without eyes while worn).

| Take-off option | Box | Range | Default |
|---|---|---|---|
| `displayoff` (screens black) | `offsleep` | 0-1440 min, 0 = never | 0 (never) |
| `off` (neither ticked, screens stay ON) | `onsleep` | 1-30 min | 5 |

`onsleep` keeps the screens lit until it fires, so it is locked to 1-30 min.
The developer option **`timerunlock`** allows 0 (= never) up to 1440 min. It
shows a disclaimer in its description and a pop-up that must be accepted
(`webui.sh opt timerunlock=1` needs the token `accept-burnin`). **The module
author is not responsible for burned-in screens or any other damage.**
Turning `timerunlock` off pulls `onsleep` back into 1-30.

Why it exists (OBS in AZF3 `services.jar`, see
`02-Headset-Research/gxr-doff-livepatch-20261130/SCREEN-TIMEOUT-AND-STEAMLINK.md`):
on this XR firmware `PowerManagerService.updateUserActivitySummaryLocked`
(pc 0x0045) checks `mHasXrFeature` and always reports "screen bright", so the
Android screen-off timeout (`screen_off_timeout`, 30 min here) and
`sleep_timeout` **never** sleep the headset, worn or not, whatever apps do.
The only remaining timeout is the attentive timeout, which is disabled here
(`attentive_timeout` unset, `-1`). So with take-off `displayoff`/`off` an awake,
untouched headset off your head stays awake until the battery runs out unless
its timer is set. When it fires the watcher sends `KEYCODE_SLEEP`; putting the
headset on wakes it through the stock `XR_DON` wake.

Also why a worn, untouched headset never sleeps while you watch something: no
screen timeout runs on XR at all; it has nothing to do with Steam Link keeping
the screen on (its VR activity does not set `FLAG_KEEP_SCREEN_ON`).

### Priority rule (how the two sections combine)

Taking the headset off always also means "no eyes", so the take-off setting
must be **at least as strong** as the eye-loss setting
(`sleep` > `displayoff` > `off`):

| Eye loss | Allowed take-off |
|---|---|
| `sleep` | `sleep` only |
| `displayoff` | `sleep` or `displayoff` |
| `off` | `sleep`, `displayoff` or `off` |

- Choosing a stronger eye-loss option raises take-off to match (WebUI), and
  `webui.sh set` refuses a weaker explicit take-off. `watch.sh` also clamps if
  the files were edited by hand.
- Each section then acts at its own timing: take-off after ~1 s, eye loss after
  `delay`. The panels are blanked while either wants it and restored only when
  neither does.
- **Eye loss `off` + take-off `off`** means the headset never blanks on its own
  and never sleeps while worn; off your head only the `onsleep` timer sleeps it
  (never, if unlocked and set to 0). The WebUI shows a warning text (burn-in, battery, heat)
  whenever that pair is selected, and a blocking dialog with an "I understand"
  checkbox when it is applied. `webui.sh set off <delay> <esd> off` is refused
  unless the literal token `confirm-never` follows it.
- **`anypair`** (WebUI Developer options, option file `anypair`,
  `webui.sh opt anypair=1`): turns the rule off so any pair can be saved; each section then just does its
  own action at its own timing (e.g. eye `sleep` + take-off `displayoff` = black
  after 1 s, sleep after `delay`). Turning it off clamps take-off up again. The
  both-off warnings still apply.

### How the stock take-off sleep is held off (live, no reboot)

Research: `02-Headset-Research/gxr-doff-livepatch-20261130/REPORT.md`
(bytecode reading of AZF3 `services.jar`; the module was later confirmed
working live).

- `PowerManagerService` registers a settings observer on
  `Settings.System doff_screen_timeout_ms`. On change it runs
  `updateSettingsLocked()`, which copies the value (default: the stock 100 ms
  config) into `mXrDoffTimeoutMs`. A value `<= 0` cancels a pending take-off
  sleep, and every path that would sleep on take-off checks `> 0` first.
- `displayoff` / `off`: the watcher runs
  `settings put system doff_screen_timeout_ms 0` at start. `sleep`: it runs
  `settings delete system doff_screen_timeout_ms` (stock). Switching is live.
- The off-body sensor stays armed, so `mXrDonDetected` keeps tracking and the
  stock put-on wake (`XR_DON`) still fires.
- The take-off signal for the panel blank: `XrServiceHelperService` logs `Off
  Body Detected.` / `On Body Detected.` (system buffer); `watch.sh` also treats
  its repeating `PowerManager still interactive.` while off body as off.
- The setting **persists across reboots**. It is deleted (stock sleep back)
  whenever the watcher stops (its trap), after every watcher exit
  (`supervise.sh`), on **Pause**, and on uninstall. Disabling the module runs no
  script: **Pause first** (or run the delete command) before disabling it,
  otherwise the take-off sleep stays held off after the next boot.

Rejected approaches (see the report): the `moohan.disable_prox_wakeup` boot
property (read once at `systemReady`, needs a soft reboot per change, and leaves
`mXrDonDetected` at `-1`, which disables every app's keep-screen-on for the
whole boot), and live-patching `system_server` memory (moving GC, AOT code, no
lock -- not practical).

## Suppressing the stock eye-sleep

While enabled, `watch.sh` sets `debug.ix.sysui.eyes_monitor.enabled=false` once
at start. This stops the stock SystemUI 60 s warning and 90 s
`goToSleep(xr_doff)`, so the module's own delay is the only thing that acts. The
watcher sets it back to `true` (the default) whenever it stops, on **Pause**, and
on uninstall; a reboot also returns it to the default.

## Option files

Every setting is an optional file in the module directory. The WebUI writes them
for you and restarts the watcher on **Apply**. They are preserved across module
updates.

| file | values | default | purpose |
|---|---|---|---|
| `mode` | `sleep` / `displayoff` / `off` | `displayoff` | What to do after the delay with no eyes. |
| `delay` | integer seconds, 15-600 | `90` | Shared inactivity delay before acting (matches the stock sleep timing). |
| `esd` | `0` / `1` | `0` | `1` disables the ESD IRQ (`esd_check` -> 0) while blanked, so it cannot silently unblank during a long hold. |
| `doff` | `sleep` / `displayoff` / `off` | `sleep` | What happens when the headset is taken off (see above). Live. |
| `offsleep` | integer minutes, 0-1440 | `0` | Take-off `displayoff`: sleep after this long off head (0 = never). |
| `onsleep` | integer minutes, 1-30 (0-1440 if unlocked) | `5` | Take-off `off` (screens on): sleep after this long off head. |
| `timerunlock` | `1` / absent | absent | Developer option: unlock `onsleep` (0 = never .. 1440). Burn-in risk. |
| `doffdelay` | integer seconds, 0-60 | `1` | Developer option: seconds off head before take-off "Blank screens" blanks. |
| `anypair` | `1` / absent | absent | Developer option: skip the priority rule. |
| `paused` | marker (empty file) | absent | Written by WebUI **Pause**; cleared by **Resume** or **Apply**. A reboot starts the watcher regardless. |

Over ADB / a root shell (the WebUI uses exactly these commands, so the page
shows the new values on its next refresh):

```sh
M=/data/adb/modules/gxr-display-off
# eye loss + take-off (validated, priority rule enforced, restarts the watcher)
su -c "sh $M/webui.sh set displayoff 90 0 displayoff offsleep=0 onsleep=5"
#        set <eye sleep|displayoff|off> <delay 15-600> <esd 0|1> [<take-off sleep|displayoff|off>] [confirm-never] [offsleep=<0-1440>] [onsleep=<1-30>]
# just the timers (minutes)
su -c "sh $M/webui.sh opt offsleep=60 onsleep=10"
# unlock the screens-on timer (burn-in risk, at your own risk)
su -c "sh $M/webui.sh opt timerunlock=1 accept-burnin onsleep=0"
# developer options (any subset, validated first, one watcher restart)
su -c "sh $M/webui.sh opt doffdelay=1 anypair=0 esd=0"
# read everything back
su -c "sh $M/webui.sh status"
```

Writing the files by hand also works (then `sh $M/supervise.sh` to apply), but
skips the validation and the priority rule.

## WebUI

One page (`webroot/index.html`), matched to the `gxr-alvr` FT module's style and
bridge. It talks to `webui.sh` through `ksu.exec(...)` and reads `key=value`
output. Everything on it is a real control usable inside the headset; reference
material (signals, byte strings, commands, recovery) lives in this README.

- **Status**: mode pill, eye state and countdown, panels (On / Blanked), watcher
  pid, eye delay, ESD guard, headset worn / taken off, take-off state.
  **Pause** / **Resume** / **Restore displays now** / **Export logs**.
- **Eyes not detected**: `Sleep headset` / `Blank screens, keep headset on` toggles
  (at most one) and the eye-loss `Delay` (15-600 s, default 90). **Apply**.
- **Headset taken off**: the same two toggles for the proximity sensor, a
  **Sleep headset after (minutes off your head)** box under "Blank screens"
  (`offsleep`) and another one when neither is ticked (`onsleep`, screens stay
  on), the priority-rule notice, and the OLED burn-in warning + dialog for the
  both-off case. **Apply** (one Apply saves both sections).
- **Log tail**.
- **Developer options** (collapsed, like the FT module's): `doffdelay`,
  `anypair`, `esd`, `timerunlock` (with the burn-in disclaimer + pop-up),
  **Save & restart watcher**, **Reset to defaults**.
- **Unsaved changes**: editing any control clears every "Saved." message and
  shows an `unsaved changes` pill on that card until it is saved. A refresh or
  a save in another card never overwrites a card that has unsaved edits.

### Reference (moved off the page)

- Eye signal: `logcat -s EyesMonitor:D CpmInput:I`. Authoritative lines
  `EyesMonitor: eyeDetected : No eye detected` / `... Eyes detected!`; supplement
  `CpmInput: XREyeDevice - eyeState changed LEFT: n, RIGHT: n` (present when
  either side is 1).
- Take-off signal: `logcat -b system -s XrServiceHelperService:D`
  (`Off Body Detected.` / `On Body Detected.`).
- Blank / restore (DCS over debugfs): blank `0x39 0x01 0x00 0x00 0x00 0x00 0x01
  0x28`, restore `... 0x29`; left `/sys/kernel/debug/dri/0/DSI-1/tx_cmd`, right
  `/sys/kernel/debug/dri/1/DSI-2/tx_cmd`. Transfers work only while
  `dpms=On`; success is confirmed by reading back `last_cmd_tx_sts:0x1`.
- ESD guard: writes 0 to `/sys/devices/virtual/lcd/panel{,1}/esd_check` before
  blanking and 1 after restoring.

## Action button

The Manager **Action** button runs `action.sh`: an **English status-and-recovery
report only**. It never toggles or changes the running mode, and never starts or
stops the watcher. The KernelSU enable checkbox is the activation preference;
the WebUI is where settings change.

## Files

| file | purpose |
|---|---|
| `module.prop` | module metadata |
| `service.sh` | boot: mount debugfs if needed, then start the watcher via `supervise.sh` |
| `supervise.sh` | run `watch.sh` under a respawn supervisor; growing retry delay; fail-safe restore on every exit and before giving up |
| `watch.sh` | the eye-driven daemon (signal -> delay -> act -> restore) |
| `webui.sh` | root helper for the WebUI (`status` / `set` / `opt` / `pause` / `resume` / `restore` / `exportlog`) |
| `action.sh` | Manager Action button = status/recovery report (never toggles) |
| `customize.sh` | installer permissions, option-file preservation, ui_print |
| `uninstall.sh` | stop the watcher, restore both panels, re-enable `esd_check` |
| `sepolicy.rule` | allow the KernelSU root domain to use debugfs/sysfs (Enforcing) |
| `webroot/index.html` | the Manager WebUI page |
| `mode`, `delay`, `esd`, `doff`, `anypair`, `paused` | runtime config (not shipped - see Option files) |

## Logs

`/data/local/tmp/gxr-display-off.log` - a **fresh file on every start** (the
previous run is kept as `.1`). It records the eye-state transitions, every blank
and restore with the returned `last_cmd_tx_sts`, the ESD-guard changes, and a
status line every 15 s. `webui.sh exportlog` copies it (and `.1`) to
`/sdcard/Download` as `gxr-display-off-log.txt` and
`gxr-display-off-log-previous.txt`.

## Manual recovery

If the displays ever look wrong:

```sh
# restore both panels now (DCS 0x29), without changing the mode
sh /data/adb/modules/gxr-display-off/webui.sh restore

# stop the watcher and restore the displays
sh /data/adb/modules/gxr-display-off/webui.sh pause

# full rollback: Pause (clears the take-off setting), then disable the module
# in the Manager and soft reboot from the Manager
```

The watcher restores on any exit or signal (its `trap`), and the supervisor
restores after every watcher exit, so the panels are never left blanked. A
reboot re-initializes the panels. A reboot is a device action: ask before doing
it, and remember the PIN.

## Known limits

- Tested on I610UEU2AZF3 only. The panel paths and the take-off setting were
  worked out on that build; check them again after a firmware change.
- Whether any other app also writes `doff_screen_timeout_ms` is unknown.
- The logcat signal only emits on **state change**, so a watcher started while
  the eyes are already absent waits for the next change (it assumes "present"
  until then, which never blanks unexpectedly).

## Packaging

`tools/make_module_zip.py` (standard library only) builds the release zip with
**forward-slash** entry names and `module.prop` at the zip root:

```sh
python tools/make_module_zip.py gxr-display-off dist/gxr-display-off-v1.1.0.zip
```

Windows zip tools (Compress-Archive, `ZipFile.CreateFromDirectory`) write
backslashes, which turns `webroot/index.html` into a literal filename with a
backslash at the root; KernelSU then reports `web=false` and the WebUI never
appears. This script exists to avoid exactly that.

**Catalogue:** the module is listed in `modules.json`. After a **published,
stable GitHub release** with a zip asset named
`gxr-display-off-v<version>.zip`, `tools/sync.py` updates
`modules/gxr-display-off/update.json`, so the module source offers the update.

## Safety

- Reversible and systemless: nothing persistent except the module dir under
  `/data/adb/modules`; `0x28`/`0x29` write nothing persistent.
- The headset must stay bootable; nothing here writes firmware, boot images, or
  original system files.
- Fail-safe by construction: the watcher restores on exit, the supervisor
  restores after every exit, and `uninstall.sh` restores before removing.
- Live tests follow propose -> ready -> validation, one action at a time.
