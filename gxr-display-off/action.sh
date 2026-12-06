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
echo "  screens on now          : sh $MODDIR/webui.sh restore"
echo "  stop the watcher        : sh $MODDIR/webui.sh pause"
echo "  start the watcher       : sh $MODDIR/webui.sh resume"
echo "  change the settings     : sh $MODDIR/webui.sh set <eye sleep|displayoff|off> <delay 15-600> 0 [<take-off sleep|displayoff|off>] [confirm-never] [offsleep=1-1440] [onsleep=1-30]"
echo "                            (take-off must be at least as strong as eye: sleep > displayoff > off; live, no reboot)"
echo "  developer options       : sh $MODDIR/webui.sh opt doffdelay=0-60 failsleep=0|1 anypair=0|1 offsleep=1-1440 onsleep=1-30 timerunlock=0|1 [accept-burnin]"
echo "  stock take-off sleep now: settings delete system doff_screen_timeout_ms"
echo "                            (done when the watcher stops, on Pause, disable and at shutdown; if the whole module"
echo "                            was killed, the held value is at most 5 min, so stock still sleeps the headset)"
echo "  full rollback           : Pause in the WebUI (or the command above), then disable this module"
echo "                            the doff_screen_timeout_ms setting persists across reboots, so clear it first"
