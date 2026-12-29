#!/system/bin/sh
# gxr-time-keeper - KernelSU service stage (boot and soft reboot).
# Starts the saver in the background and returns immediately.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-time-keeper

(
  # Early in boot the clock is still near 1970; wait until boot is done.
  i=0
  while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 120 ]; do
    sleep 2; i=$(( i + 1 ))
  done
  exec sh "$MODDIR/keeper.sh"
) </dev/null >/dev/null 2>&1 &
# Always succeed: KernelSU refuses to run a service.sh that failed last time
# until a full reboot.
exit 0
