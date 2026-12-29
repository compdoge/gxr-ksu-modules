#!/system/bin/sh
# gxr-time-keeper - installer customization.
for f in common.sh keeper.sh service.sh action.sh uninstall.sh; do
  set_perm "$MODPATH/$f" 0 0 0755
done

OLD=/data/adb/modules/gxr-time-keeper
UPDATE=0
[ -f "$OLD/module.prop" ] && UPDATE=1

# KernelSU's installer drops the old disable file; keep a disabled module
# disabled across an update.
if [ -f "$OLD/disable" ]; then
  : > "$MODPATH/disable"
fi

# Stop a saver from an older version so two do not run after an update, and
# so the soft reboot starts the new one. The saved time in
# /data/adb/gxr-time-keeper is kept.
MODDIR=$MODPATH
. "$MODPATH/common.sh"
stop_keeper

ui_print "- Galaxy XR time keeper installed"
ui_print "  soft reboot from the KernelSU Manager to activate (no PIN needed)"
if [ "$UPDATE" = 1 ]; then
  ui_print "  update: saving is paused until that soft reboot"
fi
ui_print "  saves the clock every minute; it never changes the clock by itself"
ui_print "  Action button: set the clock to the last saved time"
ui_print "  (only when the clock is behind it, e.g. after a battery pull)"
ui_print "  log: /data/adb/gxr-time-keeper/time-keeper.log"
