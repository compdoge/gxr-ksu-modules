# `gxr-display-off` - Galaxy XR display-off (KernelSU module)

**Status: v2.0.1 (v2.0.0 confirmed working live on the owner's headset,
I610UEU2AZF3; v2.0.1 adds lifecycle fixes).** The SurfaceFlinger switch takes about 180 ms (screens off) and
500 ms (screens on) in desk tests. v1.4.3 and older used raw panel commands and
are gone (see History).

Choose **when the Galaxy XR sleeps**, or turn the **screens off instead of
sleeping**, for two moments: your eyes are gone while you wear it, or you take
the headset off. The defaults are the stock behaviour (sleep after 90 s without
eyes, sleep on take-off), so installing and enabling the module changes nothing
until you pick something else in the WebUI.

**Burn-in note.** Off your head, a lit screen nobody looks at is the burn-in
case, so with screens on every take-off option ends in a sleep after a timer
(up to 24 h) unless you explicitly unlock "never". "Blank screens" powers the
display off (it is not just black), so a blanked headset cannot burn in. The
module cannot protect anything on a boot where it is not running (no root,
paused, disabled). The author is not responsible for burned-in screens.

This directory is the module **source**. It lives in the
[`compdoge/gxr-ksu-modules`](https://github.com/compdoge/gxr-ksu-modules) repo
(not a separate repository). Releases are published from this repo and listed in
its module source catalogue (see Packaging below).

Plan and design notes:
`02-Headset-Research/gxr-display-off-incidents-20261205/PLAN-v2.0.0.md`.
Eye-signal research: `02-Headset-Research/gxr-eyesmonitor-sleep-20261016/research/7-eye-signal.md`.

## Install

1. Build the zip (`tools/make_module_zip.py`; see Packaging) and install it from
   the KernelSU Manager.
2. A fresh install is **disabled** (`customize.sh` creates the `disable`
   file). Enabling it is a separate, deliberate step. An update keeps the
   current enabled / disabled state and the settings (the old `settle` and
   `esd` files are dropped).
3. **Soft reboot from the KernelSU Manager** to activate (it runs the module
   stages, including `service.sh`; root stays, no PIN needed).
4. Configure the mode and delay from the Manager: tap **WebUI** on this module.

Only after a **full** reboot must you enter your PIN on the headset before ADB
works again; a KernelSU soft reboot needs no PIN.

## How screens go dark (v2)

- The module sets the **SurfaceFlinger display power mode** to OFF (screens
  dark) or NORMAL (screens on). It is the same call the system makes on a sleep
  and a wake, so the panels go through the driver's own power path. Both eyes
  are one display, so both go dark and come back together. There are no raw
  panel commands and no kernel debug interface.
- The call is made by a small helper, `sfd` (`sfd.dex`, run by `app_process`),
  which stays running and takes "off" / "on" on a pipe, so a switch costs
  about 180 ms (off) / 500 ms (on) instead of starting a new process each time.
- The **system still owns sleep and wake**. A sleep, a wake, a put-on or the
  power button is never touched: the system powers the screens itself, and the
  module forgets its blank at every sleep or wake.

Blank engine rules:

- **One switch at a time.** A hung switch is never stacked on: the module waits
  for that call to return or for SurfaceFlinger to restart, with no new calls
  and no helper restart in between.
- **Verified.** After each switch, and every 60 s while blanked, the module
  checks that SurfaceFlinger reports `powerMode=Off` **and** that both DRM
  `dpms` nodes read `Off`. SurfaceFlinger off but a panel still on is handled
  by switching on and off again.
- **Retries, never disabled.** A failed switch, a crashed helper, a
  SurfaceFlinger restart or something else turning the screens back on counts
  as a failed try. Retries come after 2 s, 5 s, 30 s, then double up to every
  5 min, for as long as a blank is wanted.
- **Blame.** If SurfaceFlinger or system_server restarts within ~15 s after the
  module's own switch, that is a strike. 2 strikes -> no more switches until a
  fresh trigger (take-off, put-on, eye loss, wake). Restarts not right after
  the module's call never count.
- **Fail-safe sleep** (`failsleep`, default on). If a blank is wanted but the
  screens were not confirmed off for 5 min in total within the last 10 min
  ("unknown" counts as lit), the headset sleeps, worn or off head. The sleep
  does not depend on the helper. The WebUI shows "blank failing" meanwhile.
- **Screen-on failure.** If eyes are back or the headset is put on but the ON
  switch fails, it is retried (after 2 s, then 5 s); after that the module sends
  a sleep and a wake so the system powers the screens on itself. A helper that
  stays stuck gets the same sleep + wake.
- If the helper or the module stops while the screens are off, the supervisor
  turns them on first (power mode ON, only when the headset is awake).

## Modes

### When your eyes are gone (worn)

At most one of the first two is on; both off means "Nothing". The `delay` (15-600
s, default 90) applies to whichever is on.

| Mode | After `delay` seconds without eyes | Headset stays awake? |
|---|---|---|
| `sleep` (default, 90 s = stock) | Sleep. At exactly 90 s the module leaves the stock eye-sleep alone; with another delay it takes the stock eye-sleep over and sleeps at your delay (`KEYCODE_SLEEP`). | No |
| `displayoff` | Screens go dark. Eyes seen again -> screens on at once (~0.5 s). **No timer while worn:** it stays like that as long as it is on your head and your eyes stay closed. | Yes (VRChat, music, calls keep running) |
| `off` ("Nothing") | Nothing; screens stay on. Burn-in warning and a confirm dialog in the WebUI. | Yes |

### When you take the headset off (doff)

Driven by the proximity (off-body) sensor instead of the eyes.

| `doff` | Taking the headset off | Putting it back on |
|---|---|---|
| `sleep` (default) | Stock: the system sleeps ~100 ms later; the module does nothing | Stock wake (`XR_DON`) |
| `displayoff` | Screens go dark `doffdelay` (default 1 s) later, system awake; the module sleeps it after `offsleep` (default 30 min) | Screens on at once |
| `off` | Screens stay on; the module sleeps it after `onsleep` (default 5 min) | - |

Changing any of this is **live** (Apply restarts the watcher). No reboot.

### Off-headset sleep timers (`offsleep`, `onsleep`)

Two text boxes in the take-off section, each shown only for its option
(take-off `sleep` already sleeps on take-off, so it has none). Both differ
from the eye-loss `delay` (seconds without eyes while worn).

| Take-off option | Box | Range | Default |
|---|---|---|---|
| `displayoff` (screens dark) | `offsleep` | 1-1440 min | 30 |
| `off` (screens stay ON) | `onsleep` | 1-30 min | 5 |

Neither can be "never" by default: a headset left awake off-head for a day ran
out of memory (incident Dec 3-5). The developer option **`timerunlock`** allows
0 (= never) for both, and `onsleep` up to 1440 min. With "Blank screens" and a
never timer the headset stays awake with the screens off on your desk for as
long as you like. `timerunlock` shows a disclaimer and a pop-up that must be
accepted (`webui.sh opt timerunlock=1` needs the token `accept-burnin`). **The
module author is not responsible for burned-in screens or any other damage.**
Turning `timerunlock` off pulls both timers back into their locked ranges (a
saved `offsleep` of 0 becomes 30).

**Why the timers stop at 1440 min (24 h), and a firmware note.** On
I610UEU2AZF3 (seen 2026-12-03 to 2026-12-05), a headset left awake for about
22 hours ran out of memory: SystemUI leaks memory while the system stays
awake, and in the end the system killed SystemUI and the other apps. This is a
firmware problem, not the module's, and a 24 h timer does not prevent it: any
timer above ~20 h (or "never") can run into it. The 1440 min limit only keeps
a typo from meaning "weeks". If you use long timers, expect the system UI to
restart now and then; a later firmware may fix the leak.

Before a timer sleep the module turns the screens back on (power mode ON), then
sends `KEYCODE_SLEEP`, so the screens always go to sleep in their normal state.
It skips the sleep if the headset was put on in the meantime. Putting the
headset on wakes it through the stock `XR_DON` wake. (The fail-safe sleep
described above skips the screens-on step, because the screens are the problem.)

Why take-off needs a watchdog (OBS in AZF3 `services.jar`, see
`02-Headset-Research/gxr-doff-livepatch-20261130/SCREEN-TIMEOUT-AND-STEAMLINK.md`):
on this XR firmware `PowerManagerService.updateUserActivitySummaryLocked`
(pc 0x0045) checks `mHasXrFeature` and always reports "screen bright", so the
Android screen-off timeout (`screen_off_timeout`, 30 min here) and
`sleep_timeout` **never** sleep the headset, worn or not, whatever apps do.
The only remaining timeout is the attentive timeout, which is disabled here
(`attentive_timeout` unset, `-1`). So with take-off `displayoff`/`off` an awake,
untouched headset off your head stays awake until the battery runs out unless
a timer ends it.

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
- Each section then acts at its own timing: take-off after `doffdelay`, eye
  loss after `delay`. The screens are dark while either wants it and come back
  only when neither does.
- **Eye loss `off` + take-off `off`** means the headset never blanks on its own
  and never sleeps while worn; off your head only the `onsleep` timer sleeps it
  (never, if unlocked and set to 0). The WebUI shows a warning (burn-in,
  battery, heat) whenever that pair is selected, and a blocking dialog with an
  "I understand" checkbox when it is applied. `webui.sh set off <delay> 0 off`
  is refused unless the literal token `confirm-never` follows it.
- **`anypair`** (WebUI Developer options, `webui.sh opt anypair=1`): turns the
  rule off so any pair can be saved; each section then just does its own action
  at its own timing (e.g. eye `sleep` + take-off `displayoff` = dark after 1 s,
  sleep after `delay`). Turning it off clamps take-off up again. The both-off
  warnings still apply.

### How the stock take-off sleep is held off (live, no reboot)

Research: `02-Headset-Research/gxr-doff-livepatch-20261130/REPORT.md`
(bytecode reading of AZF3 `services.jar`).

- `PowerManagerService` registers a settings observer on
  `Settings.System doff_screen_timeout_ms`. On change it copies the value
  (default: the stock 100 ms config) into `mXrDoffTimeoutMs`. A value `<= 0`
  cancels a pending take-off sleep, and every path that would sleep on take-off
  checks `> 0` first.
- The take-off sleep is posted at `uptimeMillis() + mXrDoffTimeoutMs`, and
  putting the headset back on cancels it. So the value is the **delay** of the
  stock take-off sleep.
- For take-off `sleep` the setting is deleted (stock). For `displayoff` / `off`
  the module owns the timed sleep and the stock value is a **watchdog**: stock
  is a backup 60 s after the module's timer, held at **at most 5 min**
  (`min(minutes x 60 + 60, 300) x 1000`). While off head and awake the module
  rewrites it every 2 min (PowerManagerService reschedules "now + value" on
  every change) and, in the last 5 min before the backup, writes exactly the
  time left. So if the module dies, or the next boot has no root, stock sleeps
  the headset within ~5 min. A timer of `0` (never, unlock only) uses the same
  5 min watchdog, pushed back for as long as the module runs.
- The off-body sensor stays armed, so the stock put-on wake (`XR_DON`) still
  fires.
- The take-off signal: `XrServiceHelperService` logs `Off Body Detected.` /
  `On Body Detected.` (system buffer); the module also treats its repeating
  `PowerManager still interactive.` while off body as off, and cross-checks the
  state with PowerManagerService's own `mXrDonDetected`.
- The setting **persists across reboots**. It is deleted (stock sleep back)
  whenever the watcher stops (its trap), after every watcher exit
  (`supervise.sh`), on **Pause**, when the module is **disabled or marked for
  removal** in the Manager (the watcher sees the marker and cleans up while
  Android is still running), on uninstall (best effort: KernelSU runs
  `uninstall.sh` while Android is stopped, so a detached helper retries once
  it is up), and **at shutdown**: the watcher reacts to `sys.shutdown.requested`
  (polled every second) and to the `ShutdownThread` log line, which both
  appear at the start of a normal reboot / power-off while system_server can
  still write settings.

### Booting without root

The module only runs on a boot where root (KernelSU) is loaded. On a boot
without root nothing blanks the screens and the module's timers do not run.
What is left depends on how the previous boot ended:

| Previous boot ended with | Take-off on the unrooted boot |
|---|---|
| Normal reboot / power-off (setting cleared at shutdown) | Stock: sleeps on take-off |
| Forced restart, power cut, crash (setting left behind) | Stock sleep at most ~5 min after take-off (your timer + 1 min if shorter), screens **on** until then |
| Same, with the timer unlocked to 0 (never) | Stock sleep at most ~5 min after take-off |
| Pause pressed before rebooting | Stock: sleeps on take-off |

Fix it on an unrooted boot without root (plain ADB, or root once and Pause):

```sh
adb shell settings delete system doff_screen_timeout_ms
```

The WebUI shows this warning under the take-off section whenever "Blank
screens" or neither option is selected.

Rejected approaches (see the report): the `moohan.disable_prox_wakeup` boot
property (read once at `systemReady`, needs a soft reboot per change, and leaves
`mXrDonDetected` at `-1`, which disables every app's keep-screen-on for the
whole boot), and live-patching `system_server` memory (moving GC, AOT code, no
lock -- not practical).

## Suppressing the stock eye-sleep

When your eye setting is not "sleep at 90 s", `watch.sh` sets
`debug.ix.sysui.eyes_monitor.enabled=false` at start. This stops the stock
SystemUI 60 s warning and 90 s `goToSleep(xr_doff)`, so the module's own
setting acts instead (blank, nothing, or sleep at your delay). At the default
(sleep, 90 s) the stock eye-sleep is left on and untouched. While the eye state
is unknown (after a boot or Pause, until the first eye line) it also stays
`true`, so an unknown state, which counts as "eyes present", never leaves the
headset without any eye-sleep. It is set back to `true` whenever the watcher
stops, after every watcher exit (`supervise.sh`), on **Pause**, at shutdown and
on uninstall; a reboot also returns it to the default.

## Option files

Every setting is an optional file in the module directory. The WebUI writes them
for you and restarts the watcher on **Apply**. They are preserved across module
updates.

| file | values | default | purpose |
|---|---|---|---|
| `mode` | `sleep` / `displayoff` / `off` | `sleep` | What to do after the delay with no eyes. |
| `delay` | integer seconds, 15-600 | `90` | Seconds without eyes before acting (90 with `sleep` = stock). |
| `doff` | `sleep` / `displayoff` / `off` | `sleep` | What happens when the headset is taken off. Live. |
| `offsleep` | integer minutes, 1-1440 (0 only if unlocked) | `30` | Take-off `displayoff`: sleep after this long off head. |
| `onsleep` | integer minutes, 1-30 (0-1440 if unlocked) | `5` | Take-off `off` (screens on): sleep after this long off head. |
| `timerunlock` | `1` / absent | absent | Developer option: allow 0 (= never) for both timers and `onsleep` up to 1440. Burn-in risk. |
| `doffdelay` | integer seconds, 0-60 | `1` | Developer option: seconds off head before take-off "Blank screens" goes dark. |
| `anypair` | `1` / absent | absent | Developer option: skip the priority rule. |
| `failsleep` | `0` / absent | on | Developer option: `0` turns the 5 min fail-safe sleep off (then only your normal timer applies; with a never timer, screens that cannot be turned off stay lit). |
| `paused` | marker (empty file) | absent | Written by WebUI **Pause**; cleared by **Resume** or **Apply**. A reboot starts the watcher regardless. |

Over ADB / a root shell (the WebUI uses exactly these commands, so the page
shows the new values on its next refresh):

```sh
M=/data/adb/modules/gxr-display-off
# eye loss + take-off (validated, priority rule enforced, restarts the watcher)
su -c "sh $M/webui.sh set displayoff 90 0 displayoff offsleep=30 onsleep=5"
#        set <eye sleep|displayoff|off> <delay 15-600> 0 [<take-off sleep|displayoff|off>] [confirm-never] [offsleep=<1-1440>] [onsleep=<1-30>]
#        (the 3rd value is a v1 leftover: still required, ignored - write 0)
#        (offsleep / onsleep 0 = never, and onsleep up to 1440, only with timerunlock=1)
# just the timers (minutes)
su -c "sh $M/webui.sh opt offsleep=60 onsleep=10"
# unlock both timers (0 = never; burn-in risk, at your own risk)
su -c "sh $M/webui.sh opt timerunlock=1 accept-burnin onsleep=0"
# developer options (any subset, validated first, one watcher restart)
su -c "sh $M/webui.sh opt doffdelay=1 failsleep=1 anypair=0 timerunlock=0"
# read everything back
su -c "sh $M/webui.sh status"
```

Writing the files by hand also works (then `sh $M/supervise.sh` to apply). It
skips `webui.sh`'s checks, but `watch.sh` still clamps every value to its range
and enforces the priority rule (unless `anypair`=1).

`set`, `opt` and `resume` return at once (`starting=1`, or `blocked=1` when the
module is disabled in the Manager); the watcher (re)starts in the background
within ~2-12 s. Starts are serialised by a lock
(`/data/local/tmp/gxr-display-off.lock`). A start (and Pause) first moves itself
out of the KernelSU Manager's cgroup into the root groups, like a boot-started
process: the Manager's root shell lives in the app's cgroup, which Android
freezes when the Manager leaves the screen and kills when it is closed or swiped
away, taking anything still inside with it.

## WebUI

One page (`webroot/index.html`), matched to the `gxr-alvr` FT module's style and
bridge. It talks to `webui.sh` through `ksu.exec(...)` and reads `key=value`
output. Everything on it is a real control usable inside the headset; reference
material (signals, commands, recovery) lives in this README.

- **Status**: mode pill, eye state and countdown, screens (on / blanked /
  asleep, and "blank failing - retrying" while the module cannot turn them
  off), watcher pid, eye delay, headset worn / taken off, take-off state.
  **Pause** / **Resume** / **Screens on now** / **Export logs**.
- **Eyes not detected**: `Sleep headset` / `Blank screens, keep headset on`
  toggles (at most one; neither = Nothing, with a burn-in warning and confirm
  dialog) and the eye-loss `Delay` (15-600 s, default 90). **Apply**.
- **Headset taken off**: the same two toggles for the proximity sensor, a
  **sleep headset after (minutes off your head)** box under "Blank screens"
  (`offsleep`) and another one when neither is ticked (`onsleep`, screens stay
  on), the priority-rule notice, the "needs root" warning, and the OLED burn-in
  warning + dialog for the both-off case. **Apply** (one Apply saves both
  sections).
- **Log tail**.
- **Developer options** (collapsed): `doffdelay`, `anypair`, `failsleep`,
  `timerunlock` (with the burn-in disclaimer + pop-up), **Save & restart
  watcher**, **Reset to defaults**.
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
- Screen state: `dumpsys SurfaceFlinger --displays | grep powerMode` (`Off` while
  dark) and the DRM power nodes `/sys/class/drm/card0-DSI-1/dpms` (left eye) and
  `/sys/class/drm/card1-DSI-2/dpms` (right eye), both `Off` while dark.
- Awake / asleep: `dumpsys power | grep mWakefulness` and `mXrDonDetected`
  (worn = 1).

## Action button

The Manager **Action** button runs `action.sh`: an **English status-and-recovery
report only**. It never toggles or changes the running mode, and never starts or
stops the watcher. The KernelSU enable checkbox is the activation preference;
the WebUI is where settings change.

## Files

| file | purpose |
|---|---|
| `module.prop` | module metadata |
| `service.sh` | boot: clear stale state files, then start the watcher via `supervise.sh` |
| `supervise.sh` | run `watch.sh` under a respawn supervisor; growing retry delay; hands stock back and turns the screens on after every exit; `--restore` mode |
| `watch.sh` | the daemon (signals -> timers -> blank engine -> sleeps) |
| `sfd.dex` | the SurfaceFlinger power-mode helper, run by `app_process` |
| `src/` | helper source: `com/gxr/displayoff/Sfd.java` and `build.ps1` (rebuilds `sfd.dex`) |
| `webui.sh` | root helper for the WebUI (`status` / `set` / `opt` / `pause` / `resume` / `restore` / `exportlog`) |
| `action.sh` | Manager Action button = status/recovery report (never toggles) |
| `customize.sh` | installer permissions, option-file preservation, stops an older watcher, fresh install disabled, ui_print |
| `uninstall.sh` | stop the watcher, screens on if the module left them off, remove the state files, detached helper that clears `doff_screen_timeout_ms` once Android is up |
| `sepolicy.rule` | harmless placeholder (read-only sysfs); v2 needs no extra SELinux rules |
| `webroot/index.html` | the Manager WebUI page |
| `mode`, `delay`, `doff`, `anypair`, `doffdelay`, `offsleep`, `onsleep`, `timerunlock`, `failsleep`, `paused` | runtime config (not shipped - see Option files) |
| `/data/local/tmp/gxr-display-off.*` | runtime state: `state` (eyes), `state.unknown`, `body`, `hb` (off-body heartbeat), `awake`, `screen` (what the module did to the screens), `sfin` / `sfout` (helper command pipe and replies), `pid`, `pipe`, `lock`, `shutdown`; times are `/proc/uptime` seconds |

## Logs

Persistent, in `/data/adb/gxr-display-off/logs/` (on flash, outside the module
folder, so they survive reboots, power cuts and module updates; uninstalling
the module leaves them for diagnosis -- delete the folder by hand):

| file | content |
|---|---|
| `watch.log` (+ `.1` .. `.3`, 1 MB each) | Every decision: eye / body changes, awake / asleep, every screens off / on switch with the helper's reply and the SurfaceFlinger check, failed tries and back-off, blame strikes, timers, sleeps, a status line every 15 s, a `health:` line every minute, and a boot line (boot id, uptime, boot reason, version) on every start. Appended, never wiped on restart. |
| `system.log` (+ rotations, 1 MB x 5) | Filtered Android log captured live: PowerManagerService, display power, unlock / keyguard, app crashes and ANRs, native crashes, Rescue Party, PackageWatchdog, system_server watchdog, boot progress (framework restarts). |

Both are flushed to flash with `sync` once a minute, so a hard power cut loses
at most about a minute. **Export logs** (WebUI) / `webui.sh exportlog` copies
everything plus a fresh `dumpsys power` to
`/sdcard/Download/gxr-display-off-logs/`.

Why: on 2026-12-02 a black-screen hang ended in a power cut, which wiped
Android's RAM logs, and the old single-run log had already been rotated away
by later restarts, so the cause could not be reconstructed.

## History

- **v0.2.0** - eye blank: screens black while the eyes are gone.
- **v1.0 - v1.1** - take-off handling (the `doff_screen_timeout_ms` watchdog,
  off-head timers, WebUI).
- **v1.3 - v1.4** - fixes to the raw-panel path (burn-in / lifecycle audits,
  settle, ESD guard, re-blank, caps and extra sleeps).
- **v1.4.3 (known issue)** - a raw panel write caused an interrupt storm /
  system stall on the headset, which no later tweak of the raw path could rule
  out. So v2 drops raw panel commands entirely.
- **v2.0.0** - screens go dark through the SurfaceFlinger display power mode
  (one switch for both eyes, no raw panel commands). Defaults are stock: eyes
  gone -> sleep after 90 s, take-off -> sleep. Worn behaviour is v0.2.0 again
  (only your eye setting decides; no worn no-eyes cap). New blank engine
  (verified, retried, blame, `failsleep`); `settle` and `esd` removed,
  `failsleep` added.
- **v2.0.1** - lifecycle fixes from a KernelSU / lifecycle audit. A watcher
  started from the WebUI no longer dies (or freezes) with the KernelSU Manager:
  starts and Pause leave the Manager's cgroup first. After a hard kill the next
  watcher no longer trusts the old eye state; the WebUI shows body / eyes as
  unknown while no watcher runs and no longer mistakes a reused pid for the
  watcher. Updating a disabled module keeps it disabled (KernelSU's installer
  deletes the old `disable` file); a second install before the reboot still
  installs disabled. `service.sh` always exits 0 (KernelSU skips a failed
  `service.sh` until a full reboot); `uninstall.sh` skips the screen restore
  when Android is not running; the respawn loop uses uptime, not the clock.

## Manual recovery

If the screens ever look wrong:

```sh
# screens on now (power mode ON), without changing the mode;
# only if the module left them off and the headset is awake
sh /data/adb/modules/gxr-display-off/webui.sh restore

# the same from the supervisor; prints screens=on|failed|asleep|untouched
sh /data/adb/modules/gxr-display-off/supervise.sh --restore

# stop the watcher, screens on, stock settings back
sh /data/adb/modules/gxr-display-off/webui.sh pause

# full rollback: Pause (clears the take-off setting), then disable the module
# in the Manager and soft reboot from the Manager
```

If nothing helps and you wear it blanked: press the power button twice (sleep,
then wake); the system powers the screens on itself.

The watcher turns the screens on and hands stock back on any exit or signal
(its `trap`), and the supervisor does it again after every watcher exit. A
`kill -9` of the whole tree skips both; a reboot powers the screens up again.
A reboot is a device action: ask before doing it, and remember the PIN after a
full reboot.

## Known limits

- **If the module is killed while you wear the headset blanked** (eyes closed)
  and cannot turn the screens back on, opening your eyes does nothing. Press
  the power button twice (sleep, then wake).
- **Blank screens keeps the headset awake**: battery use, apps keep running,
  and the SystemUI memory leak (see "Why the timers stop at 1440 min") keeps
  growing as long as it stays awake.
- The "screens are dark" state is SurfaceFlinger's own record of the display
  power mode, cross-checked with both DRM `dpms` nodes; it is not an
  independent light measurement.
- Tested on I610UEU2AZF3 only. The take-off setting and the SurfaceFlinger call
  were worked out on that build; check them again after a firmware change.
- Whether any other app also writes `doff_screen_timeout_ms` is unknown.
- The eye signal only emits on **state change**, so a watcher started while
  the eyes are already absent waits for the next change. Off-head is
  re-detected within ~1 s from the stock "still interactive" line.
- On KernelSU-GXR a soft reboot does not run `service.sh` again while the
  boot-started watcher is still alive (ksud waits for all of the script's
  children); the running watcher just carries on. After an update the old
  watcher is stopped by `customize.sh`, so the next soft reboot starts the
  new one.
- If the supervisor and the watcher are killed together (only possible by
  hand now), nothing restores the stock take-off sleep or the eye-sleep
  property until the next start, Pause or uninstall.
- Open points (v2.0.x): how fast "eyes open -> screens on"
  feels in practice, and battery use while blanked.

## Packaging

`tools/make_module_zip.py` (standard library only) builds the release zip with
**forward-slash** entry names and `module.prop` at the zip root:

```sh
python tools/make_module_zip.py gxr-display-off dist/gxr-display-off-v2.0.1.zip
```

Windows zip tools (Compress-Archive, `ZipFile.CreateFromDirectory`) write
backslashes, which turns `webroot/index.html` into a literal filename with a
backslash at the root; KernelSU then reports `web=false` and the WebUI never
appears. This script exists to avoid exactly that.

`sfd.dex` is built from `src/` by `src/build.ps1` (javac + d8 from the
retained build-tools); rebuild it after changing `Sfd.java`.

**Catalogue:** the module is listed in `modules.json`. After a **published,
stable GitHub release** with a zip asset named
`gxr-display-off-v<version>.zip`, `tools/sync.py` updates
`modules/gxr-display-off/update.json`, so the module source offers the update.

## Safety

- Reversible and systemless: nothing persistent except the module dir under
  `/data/adb/modules`; the power-mode switch itself writes nothing persistent.
- No raw panel commands, no kernel debug interface, and nothing is written
  during a wake.
- The headset must stay bootable; nothing here writes firmware, boot images, or
  original system files.
- The stock settings the module changes (`doff_screen_timeout_ms`, the eye-sleep
  switch) are handed back first on Pause, disable, uninstall, shutdown and
  whenever the module stops.
- Fail-safe toward "screens on" on exit (watcher trap, supervisor, uninstall),
  and toward "asleep" while running (timers, watchdog, fail-safe sleep). Neither
  holds while the module is not running; see "Booting without root".
- Live tests follow propose -> ready -> validation, one action at a time.
