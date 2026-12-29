# Galaxy XR time keeper (`gxr-time-keeper`)

The Galaxy XR does not keep the time while its battery is unplugged. On the
next boot the clock starts near 1970, Android moves it to the firmware build
date, and it stays there until the headset gets network time. Apps that check
the clock break in the meantime - for example YouTube refuses to play
downloaded videos and shows "Waiting for connection".

This module saves the clock every minute. After a battery pull, press the
module's **Action** button in the KernelSU Manager and the clock is set back
to the last saved time. No network needed.

## What was measured

Firmware `I610UEU2AZF3`, 2026-12-29, headset offline (airplane mode, Wi-Fi off):

| Test | Clock after boot | YouTube downloads |
| --- | --- | --- |
| Battery pulled while running, 5 min | 2026-06-12 (firmware build date) | "Waiting for connection" |
| Normal shutdown, then battery pulled, 5 min | 2026-06-12 (firmware build date) | "Waiting for connection" |
| Normal shutdown, battery left connected, 5 min | correct | play |
| Battery pulled while running, 5 min, then Action (v0.1.0) | set to the saved time, 7 min behind real time | play |

Android's own log on the bad boots:
`Current time only 18979, advancing to build time 1781243164000`.

## How it works

- `keeper.sh` (started by `service.sh`) writes `date +%s` to
  `/data/adb/gxr-time-keeper/saved-time.a` / `.b` every 60 seconds, alternating
  between the two files and flushing each write to disk. A power cut during a
  write can only damage the file being written.
- It only saves while the clock is **at or ahead of** the newest saved time.
  After a battery pull the clock is months behind, so the good value is not
  overwritten.
- If the clock is behind the saved time but agrees with the network time
  Android applied in this boot, the saved time is the wrong one (the clock was
  once set too far ahead) and it is replaced.
- The saver never changes the clock.
- `action.sh` (the Action button) prints the clock and the saved time. If the
  clock is more than 2 minutes behind the saved time, and does not agree with
  network time, it sets the clock with `cmd alarm set-time` (falls back to
  `date @<seconds>` only if the clock is still behind afterwards).

## Limits

- The restored time is when the saver last ran, not the real time. It is
  behind by however long the headset was off, plus any time the headset ran
  without the saver (root not started yet after a full reboot, or after a
  module update before the soft reboot). The saver also does not tick while
  the headset is suspended.
- YouTube's check found in XR `1.94.08` tolerates the clock being up to 12
  hours behind the time it stored, so a longer gap may still need Wi-Fi once.
  With automatic time on, Wi-Fi corrects the clock exactly.
- Root has to be active. After a full reboot KernelSU must be started first
  (on setups where that is manual: in the DirtyFrag app), then press Action.
- An app that was already open may need to be closed and reopened.
- If the clock was ever set far into the future while the saver ran, the
  saved time is wrong until the saver sees network time in the same boot.
  Action would restore that wrong time. To reset by hand:
  `su -c 'rm /data/adb/gxr-time-keeper/saved-time.*'`.
- Saved times from 2038 on are treated as damaged (32-bit shell arithmetic).

## Install / remove

Install the ZIP in the KernelSU Manager, then **soft reboot from the Manager**
(no PIN needed). Installing changes nothing except starting the saver. When
updating, the old saver is stopped at install and the new one starts at the
soft reboot. A disabled module stays disabled across an update.

Uninstalling stops the saver and deletes `/data/adb/gxr-time-keeper/`. The
clock is left as it is.

Build:

```sh
python tools/make_module_zip.py gxr-time-keeper dist/gxr-time-keeper-v1.0.0.zip
```

## Status

v0.1.0 was confirmed live on `I610UEU2AZF3` (KernelSU-GXR): battery pulled
offline, the saved time survived, Action set the clock and YouTube downloads
played. v1.0.0 adds the hardening below; its changed code paths were checked
on a PC with a stubbed environment and its helpers read-only on the headset,
not yet through a second battery pull.

Changes in v1.0.0:

- Each save is flushed to disk (`fsync`).
- "Clock agrees with network time" is now computed from the network time
  Android applied, not just from the fact that it applied one.
- Action refuses to touch a clock that agrees with network time, and no
  longer falls back to `date` when something else already moved the clock on.
- Replacing a wrong saved time writes one file at a time.
- Updating stops the old saver completely and keeps a disabled module
  disabled.
