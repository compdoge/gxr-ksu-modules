#!/system/bin/sh
# gxr-display-off - KernelSU Manager "Action" button.
#
# This is an ENGLISH status-and-recovery report ONLY. It NEVER toggles or
# changes the running mode, and never starts or stops the watcher; the KernelSU
# checkbox is the activation preference and the WebUI is where settings change.
#
# The report is read-only: it reads the option files and the live state files
# and prints the recovery commands.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off

echo "gxr-display-off: Galaxy XR display-off"
echo "status report (read-only; the running mode was not changed)"
echo
sh "$MODDIR/webui.sh" status 2>/dev/null
echo
echo "Recovery commands:"
echo "  restore both panels now : sh $MODDIR/webui.sh restore"
echo "  stop the watcher        : sh $MODDIR/webui.sh pause"
echo "  start the watcher       : sh $MODDIR/webui.sh resume"
echo "  change the settings     : sh $MODDIR/webui.sh set <eye sleep|displayoff|off> <delay 15-600> <esd 0|1> [<take-off sleep|displayoff|off>] [confirm-never] [offsleep=0-1440] [onsleep=1-30]"
echo "                            (take-off must be at least as strong as eye: sleep > displayoff > off; live, no reboot)"
echo "  developer options       : sh $MODDIR/webui.sh opt doffdelay=0-60 anypair=0|1 esd=0|1 offsleep=0-1440 onsleep=1-30 timerunlock=0|1 [accept-burnin]"
echo "  stock take-off sleep now: settings delete system doff_screen_timeout_ms"
echo "                            (done automatically whenever the watcher stops or is paused)"
echo "  full rollback           : Pause in the WebUI (or the command above), then disable this module"
echo "                            the doff_screen_timeout_ms setting persists across reboots, so clear it first"
