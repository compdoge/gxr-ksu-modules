# `gxr-handtracking-toggle` - Galaxy XR hand tracking toggle (KernelSU module)

One button in the KernelSU Manager that turns off the headset's ability to
switch its active input mode to hand tracking, and turns it back on again - so
releasing a controller's grip (or putting it down) can no longer hand control
away from it.

**Status: confirmed working, live, on the owner's headset (2026-11-13).** With
the patch applied (Action pressed once), releasing a controller's grip no
longer switches the active input mode to HAND and no longer suspends the
controller - tracking continues through the grip release. Pressing Action
again restores stock behaviour.

## v1.1.0 - home area fix (second patch)

v1.0.0 fixed OpenXR apps (Steam Link): controllers kept tracking on grip
release. In the **home area / system UI**, though, releasing the grips still
made the controller models fade out and controller input stop - and hands
never appeared, because CPM had (correctly) refused HAND.

Live log on 2026-11-28 with the v1.0.0 patch active showed why: the system UI
process (`com.android.systemui`) makes its **own** local decision from the
grip bits, without asking CPM:

```
CpmInput: XRControllerDevice: updateGripState 0 for deviceType hand_controller_right
SpaceFlingerInput: Auto transition triggered for current input mode CONTROLLER
SpaceFlingerInput: Input mode changed with primary input mode=RAYCAST_HANDS, ...
PhysicalControllerPlatform: Input mode changed from CONTROLLER. Requesting FadeOut
```

That code is `spaceflinger::InputTransitionManager::CheckCurrentInputModeIsUsable`
in `/system_ext/lib64/libspaceflinger_jni_vulkan.so` (sha256
`7c72d2bd2284223877d5d5701fb69206fd2a202fa4867650b606c9245ff36fc5`, pinned in `common.sh`). For the CONTROLLER mode it
asks `ControllerDevice::isRequestingActivation` (= any controller *gripped*);
if false it auto-transitions to the natural mode (hands).

v1.1.0 patches 5 instructions in that CONTROLLER case only, live in the
system UI process's memory:

| vaddr (= file offset) | original | patched |
|---|---|---|
| `0x4DB45C4` (20 bytes) | `adrp/ldr/bl IsEnabled(force flag)/tbnz/ldr x0,[x19,#0x80]` | `ldr x0,[x19,#0x80]; ldr x8,[x0]; ldr x8,[x8,#0x58]; blr x8; b 0x4DB45E4` |

Effect: "controller usable" now means `ControllerDevice::isEligibleForActivation`
(vtable +0x58: force flag OR any controller **connected**) instead of "any
controller gripped". A released but connected controller stays the active
input; a powered-off / disconnected controller still falls back to hands.
Regrip and every other mode use untouched code. Evidence (offline, from the
pulled lib): vtable `_ZTVN12spaceflinger16ControllerDeviceE` slots +0x50 /
+0x58 resolve to `isRequestingActivation` / `isEligibleForActivation`; the
constructor stores the `ControllerDevice&` at `this+0x80`; the original 20
bytes occur exactly once in the file.

One Action press now handles both targets. Direction is decided from the live
bytes: if every target is already patched it reverts all; otherwise it patches
whichever targets are stock. So if only the system UI restarted (which puts
just that target back to stock), one press re-applies it instead of toggling
surfaceflinger off. The system UI restarts more often than surfaceflinger, so
if controllers start fading in home again, press Action once.

Status of the v1.1.0 system UI patch: **not yet tested live** (offline
analysis plus a read-only live check that the address and original bytes
match).

## How it works (replaces the v0.1 mechanism)

v0.1 tried disabling the hand-tracking DNN (`perceptionhost`). A live
grip-release capture proved that **did not work**: the headset still switched
to HAND and suspended the controllers even with the hand pipeline off. Reverse
engineering `surfaceflinger` (read-only, via a rooted memory dump) found why:
the switch is requested over Binder from another process and surfaceflinger
just applies it in `XRInputManager::setInputModeType`. That function has a
check for mode `HAND` (value 1) that, if true, stores the new mode, logs
`"Updated active input mode to HAND"`, and tells the hand device to start.

This module patches **two instructions** inside that one function, live, in
the running `surfaceflinger` process's own memory:

| offset (= vaddr) | original | patched | effect |
|---|---|---|---|
| `0x285EBC` | `cmp w8, #9` | `cmp w8, #1` | test for mode 1 (HAND) instead of 9 (DWELL_WITH_EYE) |
| `0x285EC0` | `b.eq 0x285F28` (apply the mode) | `b.eq 0x286274` (function epilogue) | a request for HAND falls straight through to "do nothing, return" |

Every other mode (`CONTROLLER`, `EYE`, `AUTO`, ...) is handled by the unchanged
code below and is unaffected. **Nothing on disk is ever touched** - only the
live process's memory, through `/proc/<pid>/mem`. A reboot, or the (very
unlikely) crash-respawn of `surfaceflinger`, always comes back stock, because
nothing persists. This version has **no boot-time re-apply**: press Action
again after every reboot if you want it disabled again.

Each press re-finds the live address from `/proc/<pid>/maps` (ASLR gives
`surfaceflinger` a new load address every time it starts) and decides the
direction from what the live bytes actually are, the same way the earlier
module decided mount state - not from a saved flag.

## What this does and does not touch

- Patches only `surfaceflinger`'s own live memory. No file on `/system` or
  `/vendor` is ever written. No other process is touched.
- Does **not** disable the hand-tracking DNN itself (unlike v0.1) - hands keep
  being computed in the background; only the ability to switch *into* HAND
  mode is blocked.
- Settings keys (`auto_switch_hand_controllers`, `natural_input_mode`) and the
  `com.android.xr.flags.force_controller_use_without_grip_and_pairing`
  DeviceConfig flag were confirmed, by reverse engineering, **not** to be read
  anywhere near this logic in `surfaceflinger` - so this module does not rely
  on them.

## Risk - read this before installing

`surfaceflinger` is the core display compositor, not a simple restartable HAL
like `perceptionhost`. This is a materially bigger risk than the v0.1
mechanism:

- If the patch ever landed wrong, realistic failure modes are a frozen/black
  display or the compositor process crashing.
- Recovering from that would likely need a forced reboot (power button), which
  means re-entering your PIN afterward, and losing root.
- Mitigations built into this module: the write only happens after the
  device/build match, the **whole `surfaceflinger` file's SHA-256** matches the
  pinned build, a 64-bit-arithmetic self-check passes (the device's normal
  shell arithmetic is only 32-bit and silently wraps on addresses this large -
  found and worked around during development), and the **live 8 bytes at the
  computed address** match byte-for-byte one of the two shipped reference
  files before anything is written. The write is read back and compared, and
  the process's pid is checked before and after to catch a crash. Any
  mismatch aborts without writing.
- Validated live in stages on 2026-11-13: first read-only (the live bytes
  matched the offline analysis exactly), then a content-identical write-back
  (a true no-op, to prove the write path itself before any semantic change),
  then the real patch - `surfaceflinger` kept running under the same pid each
  time, with no crash, and the owner confirmed the actual grip-release fix
  worked (controllers kept tracking through a grip release with the patch
  applied).
- No ptrace-attach/thread-freeze is used, only a plain, root-gated read/write
  of `/proc/<pid>/mem` (this already proved sufficient and SELinux-permitted
  live, without any extra `sepolicy.rule`). The patched branch is only reached
  when a grip-release/HAND request actually arrives, not a hot loop, so the
  realistic window for a conflicting concurrent read is small; it was judged
  an acceptable trade for not adding ptrace-seize complexity. Flagging this
  explicitly as a judgement call, not a proven-zero risk.

## Install

1. Build the zip (see Packaging) and install it from the KernelSU Manager. If
   you still have v0.1 installed, install this zip over it (same module id).
2. The installer reverts the v0.1 mechanism if it is still active (unmounts its
   `host_config.json` replacement and restarts `perceptionhost`), and reverts
   this version's own patch if it happens to already be applied, so you always
   start from a clean stock state.
3. Soft reboot from the KernelSU Manager to activate (KernelSU loads modules
   in its boot stages, which a soft reboot runs). Installing changes nothing:
   hand-switching stays stock until you press Action.
4. Press **Action** on the module. The output shows the new state and checks.

A soft reboot needs no PIN and keeps root; ADB reconnects by itself. Only a
FULL reboot needs your PIN on the headset before ADB works again.
Either kind of reboot clears the live patches: press Action again afterwards.

## Manual recovery

```sh
# is surfaceflinger alive, and what pid?
pidof surfaceflinger

# forcibly put it back to stock without the module (root): recompute the live
# address the same way the module does, then write the ORIGINAL bytes back -
# see common.sh for the exact steps (sf_load_bias, then ORIG_REF).

# the only ALWAYS-reliable rollback: disable the module in the Manager and
# reboot. Nothing on disk was ever changed, so stock behaviour is guaranteed
# back the moment surfaceflinger restarts.
```

## Files

| file | purpose |
|---|---|
| `module.prop` | module metadata |
| `common.sh` | shared helpers: pinned hashes/offsets, 64-bit math self-check, address computation, the toggle itself (sourced) |
| `action.sh` | the toggle (Manager Action button) |
| `customize.sh` | installer: build/device gate, v0.1 migration cleanup, ensures a clean stock start, permissions |
| `uninstall.sh` | revert the patch if active |
| `payload/sf_setinputmode_orig.bin` | the 8 original bytes at the patch offset |
| `payload/sf_setinputmode_patched.bin` | the 8 patched bytes |
| `payload/sysui_controllerusable_orig.bin` | the 20 original bytes in libspaceflinger_jni_vulkan.so |
| `payload/sysui_controllerusable_patched.bin` | the 20 patched bytes |

Log: `/data/local/tmp/gxr-handtracking-toggle.log` (appended).

## Live test (done - 2026-11-13)

Installed, rebooted, pressed Action once ("hand tracking is now DISABLED"),
then released a controller's grip while wearing the headset: the controller
kept tracking instead of switching to hands and losing pose. Pressed Action
again to restore stock behaviour.

## Packaging

```sh
python tools/make_module_zip.py gxr-handtracking-toggle dist/gxr-handtracking-toggle-v1.1.0.zip
```

The script writes forward-slash entry names with `module.prop` at the zip root.
A published release exists and this module is in `modules.json`, so it is also
picked up automatically by the module source described in the repo's main
README - packaging by hand is only needed for building a new version.
