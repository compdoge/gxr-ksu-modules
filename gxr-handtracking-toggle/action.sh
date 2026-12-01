#!/system/bin/sh
# gxr-handtracking-toggle - KernelSU Manager "Action" button.
#
# Each press flips whether the headset can switch its active input to hands
# on a grip release, decided from the REAL live bytes, not from a saved flag:
#   any target stock   -> patch every stock target (hands disabled)
#   all targets patched -> revert all (stock behaviour restored)
#
# Two targets, both live process memory only (never a file on disk):
#   surfaceflinger      - CPM refuses the switch to HAND (OpenXR apps)
#   com.android.systemui - home/system UI keeps a released controller active
# Neither persists across a reboot or a restart of that process; press Action
# again after either.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-handtracking-toggle
. "$MODDIR/common.sh"
ECHO=1

echo "gxr-handtracking-toggle: Galaxy XR hand tracking toggle"
echo "mechanism: live-patches surfaceflinger (CPM) and system UI input code"
echo "           (no file is changed)"
echo

if ht_toggle; then
  echo
  echo "RESULT: hand tracking is now $(echo "$NEWSTATE" | tr a-z A-Z)"
  if [ "$NEWSTATE" = disabled ]; then
    echo "        releasing the grips no longer switches to hands, in apps"
    echo "        (Steam Link) and in the home area; controllers stay active"
    echo "        a powered-off/disconnected controller still falls back to hands"
  else
    echo "        stock behaviour restored: grip release can switch to hands again"
  fi
  echo "boot  : NOT remembered - a reboot always comes back stock; press Action again"
  echo "undo  : press Action again"
else
  echo
  echo "RESULT: FAILED or PARTIAL - see the lines above and $LOG."
  echo "        If a refusal is shown, nothing was written."
  echo "        Press Action again to retry; full rollback (if you ever doubt the"
  echo "        state): disable this module in the Manager and reboot - both"
  echo "        processes always reload stock code from disk."
fi
