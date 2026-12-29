#!/system/bin/sh
# gxr-time-keeper - uninstall: stop the saver and delete the saved time.
# The clock itself is left as it is.
MODDIR=${0%/*}
[ -f "$MODDIR/common.sh" ] || MODDIR=/data/adb/modules/gxr-time-keeper
if [ -f "$MODDIR/common.sh" ]; then
  . "$MODDIR/common.sh"
  stop_keeper
else
  pkill -f "gxr-time-keeper/keeper.sh" 2>/dev/null
fi
rm -rf /data/adb/gxr-time-keeper
