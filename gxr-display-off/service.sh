#!/system/bin/sh
# gxr-display-off - KernelSU boot service script (v2).
#
# Starts the watcher through supervise.sh (which respawns it, hands stock
# behaviour back and turns the screens on after any watcher exit).
# Never blocks boot: supervise.sh backgrounds the watcher with setsid.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off

# Give SystemUI/logcat/surfaceflinger a moment after the (soft) reboot.
sleep 8

# A reboot always brings the module up: a WebUI "Pause" lasts until Resume or
# a reboot.
rm -f "$MODDIR/paused" 2>/dev/null

# A fresh boot starts from "worn, eyes present, awake": state files from before
# the reboot are stale. The screen file goes too: a reboot powered the screens
# on anyway.
rm -f /data/local/tmp/gxr-display-off.state /data/local/tmp/gxr-display-off.body \
      /data/local/tmp/gxr-display-off.state.unknown /data/local/tmp/gxr-display-off.awake \
      /data/local/tmp/gxr-display-off.screen /data/local/tmp/gxr-display-off.panel \
      /data/local/tmp/gxr-display-off.hb /data/local/tmp/gxr-display-off.lock/pid 2>/dev/null
rmdir /data/local/tmp/gxr-display-off.lock 2>/dev/null

sh "$MODDIR/supervise.sh"
# Always succeed: KernelSU refuses to run a service.sh that failed last time
# until a full reboot.
exit 0
