#!/system/bin/sh
# gxr-display-off - KernelSU module installer customization (sourced by the
# installer after extraction).
set_perm $MODPATH/service.sh    0 0 0755
set_perm $MODPATH/supervise.sh  0 0 0755
set_perm $MODPATH/watch.sh      0 0 0755
set_perm $MODPATH/webui.sh      0 0 0755
set_perm $MODPATH/action.sh     0 0 0755
set_perm $MODPATH/uninstall.sh  0 0 0755
set_perm $MODPATH/sfd.dex       0 0 0644
# Do NOT set permissions on $MODPATH/webroot -- KernelSU sets them itself.

# Preserve the user's option files across an in-place update. KernelSU extracts
# the new version to modules_update/<id> and, at boot, WIPES the old module dir
# and renames the new one into place -- so any mode/delay/... file left in the
# module dir is otherwise lost on every update. customize.sh runs while the OLD
# module dir still exists, so copy them forward here. The `paused` marker is
# deliberately NOT preserved: a fresh install starts unpaused.
OLD=/data/adb/modules/gxr-display-off
KEPT=
FRESH=1
# An installed module has its scripts; a dir holding only module.prop + update
# is the placeholder KernelSU leaves for an install still waiting for its
# reboot (a second install before rebooting is still a fresh install).
if [ -n "$MODPATH" ] && [ -d "$MODPATH" ] && [ -f "$OLD/service.sh" ]; then
  FRESH=0
  for f in mode delay doff anypair doffdelay offsleep onsleep timerunlock failsleep; do
    if [ -f "$OLD/$f" ] && [ ! -e "$MODPATH/$f" ]; then
      cp -af "$OLD/$f" "$MODPATH/$f" 2>/dev/null && KEPT="$KEPT $f"
    fi
  done
  # Upgrade from v1.3.x or older (versionCode < 12): there `offsleep` 0 was the
  # normal default and meant "never", and `timerunlock` only unlocked
  # `onsleep`. Since v1.4.0 timerunlock also allows offsleep 0 = never, so an
  # old 0 would silently become "never sleep". Reset it to the default and
  # drop the unlock: the burn-in dialog must be accepted again.
  oldvc=$(sed -n 's/^versionCode=//p' "$OLD/module.prop" 2>/dev/null)
  case "$oldvc" in ''|*[!0-9]*) oldvc=0 ;; esac
  if [ "$oldvc" -lt 12 ]; then
    os=$(tr -d ' \t\r\n' < "$MODPATH/offsleep" 2>/dev/null)
    case "$os" in ''|*[!0-9]*|0) printf '30\n' > "$MODPATH/offsleep" 2>/dev/null ;; esac
    rm -f "$MODPATH/timerunlock" 2>/dev/null
    MIGRATED=1
  fi
fi
# A fresh install starts DISABLED: the user enables it in the Manager when ready.
# An upgrade keeps the current enabled/disabled state. KernelSU does not do
# that by itself: after this script its installer deletes the old module's
# disable file, so the new module would come up enabled. Carry it over here.
[ "$FRESH" = "1" ] && [ -n "$MODPATH" ] && : > "$MODPATH/disable" 2>/dev/null
[ "$FRESH" = "0" ] && [ -f "$OLD/disable" ] && : > "$MODPATH/disable" 2>/dev/null

# Kill any watcher/supervisor still running from an OLDER module version so it
# cannot keep blanking after an in-place update. v1.x blanked with raw panel
# commands: its own stop path restores the panels; v2 does not touch them here.
# (The new watcher starts on the next (soft) reboot -- KernelSU modules are not active until
# then.) Logged to /data/local/tmp/gxr-display-off_install.log.
KLOG=/data/local/tmp/gxr-display-off_install.log
{
  echo "install: stopping old watcher + supervisor (watcher pid before: $(cat /data/local/tmp/gxr-display-off.pid 2>/dev/null)); kept:${KEPT:- none}"
  if [ -f "$OLD/sfd.dex" ]; then
    pkill -f "$OLD/supervise.sh" 2>/dev/null
    sleep 1
    pkill -f "$OLD/watch.sh" 2>/dev/null
  else
    # v1.x: SIGKILL, so its exit path sends no raw panel command; the soft
    # reboot that activates this update powers the panels up normally
    pkill -9 -f "$OLD/supervise.sh" 2>/dev/null
    pkill -9 -f "$OLD/watch.sh" 2>/dev/null
    pkill -f "logcat -T 1 -b main,system -s EyesMonitor" 2>/dev/null
  fi
  # hand stock back here too (the old watcher's trap may not have run)
  settings delete system doff_screen_timeout_ms >/dev/null 2>&1
  setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
  sleep 1
  # v2.x: screens on if the old watcher left them off (awake only)
  [ -f "$OLD/sfd.dex" ] && sh "$OLD/supervise.sh" --restore 2>/dev/null
  echo "install: after stop (watcher pid: $(cat /data/local/tmp/gxr-display-off.pid 2>/dev/null))"
} >> "$KLOG" 2>&1

ui_print "- gxr-display-off: Galaxy XR display-off installed"
if [ "$FRESH" = "1" ]; then
  ui_print "  installed DISABLED - enable it in the Manager when you are ready"
else
  ui_print "  update: settings kept${KEPT:+ ($KEPT )}"
fi
[ "$MIGRATED" = "1" ] && ui_print "  update from v1.3.x: Blank screens timer 0 -> 30 min, timer unlock off"
ui_print "  soft reboot from the KernelSU Manager to activate (no PIN needed)"
ui_print "  configure the mode and delay from the Manager: tap WebUI on this module"
ui_print "  v2: screens turn off through SurfaceFlinger (no raw panel commands)"
ui_print "  defaults = stock: eyes gone -> sleep after 90 s, take-off -> sleep"
ui_print "  rollback: Pause in the WebUI, disable the module, then soft reboot"
