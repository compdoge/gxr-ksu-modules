#!/system/bin/sh
# gxr-time-keeper - background saver.
#
# Every INTERVAL seconds, write the current clock to disk - but only while the
# clock is at or ahead of the newest saved time. After a battery pull the
# headset boots at the firmware build date; that is BEHIND the saved time, so
# the good value is kept until the Action button (or Wi-Fi) fixes the clock.
#
# This script never changes the clock. Only action.sh does.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-time-keeper
. "$MODDIR/common.sh"

INTERVAL=60

# One keeper only (service.sh can run again on a soft reboot).
running=$(keeper_pid)
if [ -n "$running" ] && [ "$running" != "$$" ]; then
  exit 0
fi
echo $$ > "$PIDF"
rotate_log
log "keeper: started (pid $$)"

behind=0
while [ ! -f "$MODDIR/disable" ] && [ ! -f "$MODDIR/remove" ]; do
  # Two keepers that started at the same moment: the one not in the pid file
  # leaves.
  running=$(keeper_pid)
  if [ -n "$running" ] && [ "$running" != "$$" ]; then
    exit 0
  fi

  now=$(date +%s)
  if ! valid_epoch "$now"; then
    sleep "$INTERVAL"
    continue
  fi
  read_saved
  if [ "$now" -ge "$SAVED" ]; then
    save_time "$now"
    if [ "$behind" = 1 ]; then
      log "keeper: clock is at or ahead of the saved time again; saving resumed"
      behind=0
    fi
  elif network_confirmed; then
    # The clock agrees with network time, yet the saved time is ahead of it:
    # the saved time is the wrong one (the clock was once set too far ahead).
    # Read the clock again: the network may have set it after "now" was read.
    now=$(date +%s)
    read_saved
    if valid_epoch "$now" && [ "$now" -lt "$SAVED" ]; then
      log "keeper: saved time $(fmt "$SAVED") is ahead of the network clock; replacing it"
      # Older slot first, and only touch the second one once the first holds
      # the new value, so a power cut or a full disk cannot empty both.
      first=$OLDSLOT; second=$NEWSLOT
      write_slot "$first" "$now"
      if [ "$(read_slot "$first")" = "$now" ]; then
        write_slot "$second" "$now"
      fi
    fi
    behind=0
  elif [ "$behind" = 0 ]; then
    log "keeper: clock $(fmt "$now") is behind the saved time $(fmt "$SAVED"); not saving. If the clock is the wrong one, press Action to restore."
    behind=1
  fi
  sleep "$INTERVAL"
done
log "keeper: module disabled/removed; exiting"
rm -f "$PIDF"
