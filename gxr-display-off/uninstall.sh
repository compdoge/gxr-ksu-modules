#!/system/bin/sh
# gxr-display-off - KernelSU module uninstall.
#
# Stop the watcher (supervisor first, or it would just restart watch.sh), turn
# the screens on if the module left them off, and hand the stock take-off
# sleep and eye-sleep back.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off
case "$MODDIR" in /*) ;; *) MODDIR=$(cd "$MODDIR" 2>/dev/null && pwd) ;; esac

pkill -f "$MODDIR/supervise.sh" 2>/dev/null
sleep 1
pkill -f "$MODDIR/watch.sh" 2>/dev/null
sleep 1
# screens on (only if the module left them off and the headset is awake).
# KernelSU runs this in the post-fs-data step of the next soft reboot, with
# Android stopped: no system_server means nothing to restore (the reboot
# powers the screens on), and the SurfaceFlinger call would only wait.
pidof system_server >/dev/null 2>&1 && sh "$MODDIR/supervise.sh" --restore >/dev/null 2>&1
pkill -f "gxr-display-off-sfd" 2>/dev/null

T=/data/local/tmp/gxr-display-off
rm -f $T.pipe $T.pid $T.body $T.state $T.state.unknown $T.awake $T.screen \
      $T.panel $T.hb $T.shutdown $T.sfin $T.sfout $T.body.tmp* $T.state.tmp \
      $T.awake.tmp* $T.screen.tmp $T.txr 2>/dev/null
rm -rf $T.lock 2>/dev/null

# Hand the take-off (doff) sleep back to the system. KernelSU may run this in
# post-fs-data, while system_server is NOT running, so `settings` can fail
# here; the watcher normally clears it when the module is marked for removal,
# and a detached helper retries once the framework is up (up to ~10 min).
settings delete system doff_screen_timeout_ms >/dev/null 2>&1
setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
setsid sh -c '
  i=0
  while [ "$i" -lt 120 ]; do
    if [ "$(getprop sys.boot_completed)" = "1" ]; then
      settings delete system doff_screen_timeout_ms >/dev/null 2>&1
      setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
      [ "$(settings get system doff_screen_timeout_ms 2>/dev/null)" = "null" ] && exit 0
    fi
    i=$((i + 1)); sleep 5
  done
' >/dev/null 2>&1 < /dev/null &
