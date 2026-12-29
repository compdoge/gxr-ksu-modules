#!/system/bin/sh
# gxr-time-keeper - Manager Action button: set the clock to the last saved
# time. Only meant to move the clock FORWARD: it does nothing when the clock
# is already at or ahead of the saved time, or when the clock agrees with
# network time.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-time-keeper
. "$MODDIR/common.sh"

MIN_GAP=120   # seconds; smaller differences are not worth touching the clock

echo "gxr-time-keeper: Galaxy XR time keeper"
echo

pid=$(keeper_pid)
if [ -n "$pid" ]; then
  echo "saver      : running (pid $pid)"
else
  echo "saver      : NOT running (soft reboot from the Manager to start it)"
fi

now=$(date +%s)
read_saved
echo "clock now  : $(fmt "$now")"
if [ "$SAVED" = 0 ]; then
  echo "saved time : none"
  echo
  echo "RESULT: nothing to restore. No usable saved time was found."
  exit 0
fi
echo "saved time : $(fmt "$SAVED")"
echo

if [ $(( SAVED - now )) -lt "$MIN_GAP" ]; then
  echo "RESULT: clock is not behind the saved time. Nothing changed."
  if [ -n "$pid" ] && [ $(( now - SAVED )) -gt 300 ]; then
    echo "        Note: the last save is $(( (now - SAVED) / 60 )) min old although the saver is"
    echo "        running. See $LOG"
  fi
  exit 0
fi

if network_confirmed; then
  echo "RESULT: the clock matches network time, so it is the saved time that is"
  echo "        wrong (ahead of real time). Nothing changed; the saver replaces"
  echo "        it within a minute."
  exit 0
fi

# Read the clock again: network time may have arrived while we were checking.
now=$(date +%s)
if [ $(( SAVED - now )) -lt "$MIN_GAP" ]; then
  echo "RESULT: the clock was just corrected by something else. Nothing changed."
  exit 0
fi

echo "Clock is $(( (SAVED - now) / 3600 )) h $(( (SAVED - now) % 3600 / 60 )) min behind the saved time. Setting it..."
# AlarmManager sets the kernel clock and the RTC and tells apps the time
# changed. Plain date is the fallback, used only if the clock is still behind.
cmd alarm set-time "${SAVED}000" >/dev/null 2>&1
after=$(date +%s)
how="cmd alarm set-time"
if [ "$after" -lt "$SAVED" ]; then
  date "@$SAVED" >/dev/null 2>&1
  after=$(date +%s)
  how="date"
fi

if [ "$after" -lt "$SAVED" ]; then
  log "action: FAILED to set clock (now $(fmt "$after"), wanted $(fmt "$SAVED"))"
  echo
  echo "RESULT: FAILED - the clock still reads $(fmt "$after")."
  echo "        Manual fix: su -c 'date @$SAVED'"
  exit 1
fi

log "action: clock set from $(fmt "$now") to $(fmt "$SAVED") via $how"
echo
if [ $(( after - SAVED )) -gt 30 ]; then
  echo "RESULT: clock now reads $(fmt "$after") - something else (network"
  echo "        time?) set it at the same moment. That later time was kept."
  exit 0
fi
echo "RESULT: clock set to $(fmt "$after")"
echo "        This is when the saver last ran, so it is behind real time by"
echo "        however long the headset was off. Wi-Fi corrects it exactly."
echo "        Close and reopen an app that was already running (e.g. YouTube)."
