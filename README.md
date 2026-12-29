# gxr-ksu-modules

A **KernelSU module source** for the Samsung Galaxy XR (`SM-I610`). It is the
catalogue that tells the KernelSU manager where to find my modules and their
updates. Most modules are built and released from their own repository and this
repo only mirrors their release metadata; `gxr-display-off` is the exception -
its source lives here in full (see below).

The current contents are:

| Module | What it does | Source |
| --- | --- | --- |
| `gxr-alvr` - Galaxy XR face tracking relay | Runs the headset-side face/eye relay (`gxr_alvr`) as root and streams the full face/eye parameter set to VRCFaceTracking over UDP 41463. | [`compdoge/gxr-root-ft`](https://github.com/compdoge/gxr-root-ft) |
| `gxr-display-off` - Galaxy XR display-off | Sleeps the system or blanks both panels when the wearer's eyes are gone and when the headset is taken off, with off-head sleep timers; WebUI to pick the behaviour. | this repo: [`gxr-display-off/`](gxr-display-off) |
| `gxr-handtracking-toggle` - Galaxy XR hand tracking toggle | The Manager Action button live-patches `surfaceflinger`'s own memory so the headset cannot switch its active input mode to HAND. Confirmed live: controllers keep tracking through a grip release while enabled. | this repo: [`gxr-handtracking-toggle/`](gxr-handtracking-toggle) |
| `gxr-fanctl-focus` - Galaxy XR Fan Control (focus) | Fork of BreadDoesStuff's `gxr-fanctl`: fans at max only while Steam Link or Virtual Desktop is focused, stock Samsung fan curve otherwise. WebUI included. | this repo: [`gxr-fanctl-focus/`](gxr-fanctl-focus) |
| `gxr-time-keeper` - Galaxy XR time keeper | The headset forgets the time when its battery is unplugged and boots at the firmware build date until it gets Wi-Fi. Saves the clock every minute; the Manager Action button sets it back to the last saved time, offline. | this repo: [`gxr-time-keeper/`](gxr-time-keeper) |

## Requirements

This source targets the KernelSU build used on the Galaxy XR:
[`4uva4ek/KernelSU-GXR`](https://github.com/4uva4ek/KernelSU-GXR) (branch
`galaxyxr`), whose manager has a **Module sources** feature. It is not the
official `modules.kernelsu.org` catalogue and does not use the same format.

## Add this source

1. Open the KernelSU Manager on the headset.
2. Go to **Modules**, then tap **Sources**.
3. Under **Module sources**, paste:

   ```
   https://github.com/compdoge/gxr-ksu-modules
   ```

   and tap **Add source**. It becomes the active source.
4. The module list now shows **Galaxy XR face tracking relay**. Select it and tap
   **Install selected**. Installing does not start the relay; reboot the headset
   as the module's own README describes.

Updates are picked up from this source too: when a newer release appears, the
module is offered as an update.

## Modules whose source lives here

`gxr-display-off`, `gxr-handtracking-toggle`, `gxr-fanctl-focus` and
`gxr-time-keeper` are
developed in this repository, not in a separate one. All have a published
release and are already in `modules.json`, picked up automatically by the
module source above.
To build a new version by hand:

```sh
python tools/make_module_zip.py gxr-handtracking-toggle dist/gxr-handtracking-toggle-v<version>.zip
```

The ZIP has `module.prop` at the root and forward-slash entry names (KernelSU
will not show a module's WebUI if `webroot/index.html` is stored with a
backslash, which is what Windows ZIP tools write). See each module's own
README ([`gxr-display-off/README.md`](gxr-display-off/README.md),
[`gxr-handtracking-toggle/README.md`](gxr-handtracking-toggle/README.md),
[`gxr-fanctl-focus/README.md`](gxr-fanctl-focus/README.md),
[`gxr-time-keeper/README.md`](gxr-time-keeper/README.md)) for
details and recovery.

## License

MIT - see [`LICENSE`](LICENSE). Module code is licensed in its own repository.
