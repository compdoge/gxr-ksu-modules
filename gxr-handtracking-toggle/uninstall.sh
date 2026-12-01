#!/system/bin/sh
# gxr-handtracking-toggle - KernelSU module uninstall.
#
# If either live patch (surfaceflinger or system UI) is currently active,
# revert it so input switching is back to stock before the module is removed.
# Nothing else to clean up: the patches never touched a file.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-handtracking-toggle
. "$MODDIR/common.sh"

revert_all

rm -rf "$STATE_DIR" 2>/dev/null
