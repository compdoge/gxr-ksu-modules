#!/system/bin/sh
# gxr-display-off - supervisor.
#
# Both service.sh (boot) and webui.sh (set/opt/resume) start the watcher
# through this script. Its jobs:
#   - run watch.sh under a respawn loop with a growing retry delay,
#   - after EVERY watcher exit: hand the stock take-off sleep and eye-sleep
#     back, then turn the screens on (SurfaceFlinger power mode ON) if the
#     watcher left them off and the headset is awake,
#   - never respawn when the module is paused, disabled or marked for removal.
#
# A deliberate stop must kill the SUPERVISOR first (see webui.sh pause): killing
# watch.sh alone would just make the supervisor start it again.
#
# Modes:
#   supervise.sh                  stop any old watcher, restore, start a new one
#                                 (serialised by a lock: two starts never overlap)
#   supervise.sh --loop <cmd...>  the respawn loop (internal)
#   supervise.sh --restore [all]  screens on now if the module left them off
#                                 and print screens=on|failed|asleep|untouched;
#                                 "all" also hands stock behaviour back
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off
# absolute path: processes are found by "$MODDIR/<script>"
case "$MODDIR" in /*) ;; *) MODDIR=$(cd "$MODDIR" 2>/dev/null && pwd) ;; esac
LOGDIR=/data/adb/gxr-display-off/logs
LOG=$LOGDIR/watch.log
mkdir -p "$LOGDIR" 2>/dev/null
PIDF=/data/local/tmp/gxr-display-off.pid
SCRF=/data/local/tmp/gxr-display-off.screen
PAUSED="$MODDIR/paused"
LOCK=/data/local/tmp/gxr-display-off.lock
DEX=$MODDIR/sfd.dex

stopped() { [ -f "$PAUSED" ] || [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; }

if command -v timeout >/dev/null 2>&1; then TO10="timeout 10"; else TO10=""; fi
# restore_screens: power mode ON only if the watcher left the screens off
# (screen file) and the headset is awake - ON on a sleeping headset would
# light its screens. Sets RS.
restore_screens() {
  RS=untouched
  so=0; [ -f "$SCRF" ] && read so _ < "$SCRF" 2>/dev/null
  [ "$so" = "1" ] || return 0
  wk=$($TO10 dumpsys power 2>/dev/null | sed -n 's/.*mWakefulness=\([A-Za-z]*\).*/\1/p' | head -n 1)
  # only a KNOWN sleep skips it; an unreadable state tries ON (harmless if awake)
  if [ "$wk" = "Asleep" ] || [ "$wk" = "Dozing" ] || [ "$wk" = "Dreaming" ]; then
    RS=asleep
  else
    r=$( ( export CLASSPATH="$DEX"
           [ -n "$SYSTEMSERVERCLASSPATH" ] || export SYSTEMSERVERCLASSPATH=/system/framework/services.jar
           $TO10 app_process /system/bin --nice-name=gxr-display-off-sfd1 com.gxr.displayoff.Sfd on 2>/dev/null ) | sed -n 's/^R 0 //p' | head -n 1)
    case "$r" in
      ok*) RS=on ;;
      *) RS=failed
         # last resort: sleep + wake makes the system power the screens on
         $TO10 input keyevent 223 >/dev/null 2>&1; sleep 1; $TO10 input keyevent 224 >/dev/null 2>&1 ;;
    esac
    echo "$(date '+%Y-%m-%d %H:%M:%S') supervisor: screens left off by the watcher - power mode ON: ${r:-no reply}" >> "$LOG"
  fi
  printf '0 0 0 0 0\n' > "$SCRF" 2>/dev/null
}
restore_now() {
  # stock take-off sleep and eye-sleep back first
  $TO10 settings delete system doff_screen_timeout_ms >/dev/null 2>&1
  setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
  restore_screens
}
# kill_leftovers: after a watcher died hard (kill -9), its reader subshell and
# logcat processes may still run. Never kills this process.
kill_leftovers() {
  for p in $(pgrep -f "$MODDIR/watch.sh" 2>/dev/null); do
    [ "$p" = "$$" ] || kill "$p" 2>/dev/null
  done
  pkill -f "logcat -T 1 -b main,system -s EyesMonitor" 2>/dev/null
  pkill -f "$LOGDIR/system.log" 2>/dev/null
  pkill -f "gxr-display-off-sfd" 2>/dev/null
  pkill -f "com.gxr.displayoff.Sfd" 2>/dev/null
}
# stale_watch: a clean watcher stop removes its pid file, so a leftover one
# means the watcher died hard (kill -9, killed with its supervisor). Its eye
# state may be hours old: mark it unknown so the next watcher waits for a
# real eye line instead of acting on it.
stale_watch() {
  [ -f "$PIDF" ] || return 0
  : > /data/local/tmp/gxr-display-off.state.unknown 2>/dev/null
  rm -f "$PIDF" 2>/dev/null
}
# uptime in whole seconds (immune to wall-clock steps)
up_s() { cut -d. -f1 /proc/uptime 2>/dev/null; }

# ---- restore mode: "supervise.sh --restore [all]" ----
if [ "$1" = "--restore" ]; then
  if [ "$2" = "all" ]; then restore_now; else restore_screens; fi
  echo "screens=$RS"
  exit 0
fi

# ---- supervisor mode: "supervise.sh --loop <cmd...>" ----
if [ "$1" = "--loop" ]; then
  shift
  echo -1000 > /proc/$$/oom_score_adj 2>/dev/null
  delay=2
  fails=0
  while :; do
    started=$(up_s)
    "$@" </dev/null >> "$LOG" 2>&1
    rc=$?
    stale_watch
    kill_leftovers
    restore_now
    if stopped; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') supervisor: paused/disabled/removed - not restarting" >> "$LOG"
      exit 0
    fi
    ran=$(( $(up_s) - started ))
    if [ "$ran" -ge 60 ]; then delay=2; fails=0; else fails=$(( fails + 1 )); fi
    if [ "$fails" -ge 15 ]; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') supervisor: watcher failed to stay up ${fails} times; giving up (screens restored, stock behaviour back)" >> "$LOG"
      exit 0
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') supervisor: watcher exited rc=$rc after ${ran}s; restarting in ${delay}s" >> "$LOG"
    sleep "$delay"
    delay=$(( delay * 2 ))
    [ "$delay" -gt 60 ] && delay=60
  done
fi

# ---- leave the caller's cgroup, before anything else ----
# Started from the KernelSU Manager WebUI, this shell sits in the Manager app's
# cgroup (0::/uid_<app>/pid_<n>, cpuset
# apps/background); when the Manager is closed or swiped away, Android kills
# that whole group, and the supervisor, watcher and helper would die with it
# (setsid does not help). Boot-started processes live in the root groups;
# move there before the lock wait, the old watcher's stop and the restore,
# so a Manager kill mid-start cannot leave the module stopped or half-started;
# everything started below inherits the root groups.
for f in /sys/fs/cgroup/cgroup.procs /dev/cpuset/cgroup.procs /dev/cpuctl/cgroup.procs \
         /acct/cgroup.procs /dev/cg2_bpf/cgroup.procs; do
  [ -w "$f" ] && echo "$$" > "$f" 2>/dev/null
done
CG_NOTE=$(grep '^0::' /proc/$$/cgroup 2>/dev/null)

# ---- one start at a time (boot, WebUI and ADB may race) ----
# The lock holds its owner's pid. It is stale only when that owner is gone
# (or no pid was ever written within 30 s); a live owner is never robbed. The
# pid is read again right before removal, so two waiters cannot both remove
# a fresh lock.
i=0; w=0
while ! mkdir "$LOCK" 2>/dev/null; do
  lp=$(cat "$LOCK/pid" 2>/dev/null)
  [ -n "$lp" ] && i=0          # i counts back-to-back polls with no pid only
  w=$((w + 1))
  # an owner stuck for 120 s is ended
  if [ "$w" -ge 240 ] && [ -n "$lp" ]; then
    kill -9 "$lp" 2>/dev/null; sleep 0.5
    w=0
  fi
  # gone, or the pid now belongs to something else (pid reuse after a kill -9)
  if { [ -n "$lp" ] && { ! kill -0 "$lp" 2>/dev/null || ! grep -q supervise "/proc/$lp/cmdline" 2>/dev/null; }; } ||      { [ -z "$lp" ] && [ "$i" -ge 60 ]; }; then
    [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$lp" ] && rm -rf "$LOCK" 2>/dev/null
    i=0
  fi
  i=$((i + 1)); sleep 0.5
done
echo "$$" > "$LOCK/pid"
# remove the lock only while it is still ours
unlock() { [ "$(cat "$LOCK/pid" 2>/dev/null)" = "$$" ] && rm -rf "$LOCK" 2>/dev/null; }
trap 'unlock' EXIT
trap 'unlock; exit 0' TERM INT HUP

# ---- stop any previous supervisor + watcher ----
pkill -f "$MODDIR/supervise.sh --loop" 2>/dev/null
sleep 1
pkill -f "$MODDIR/watch.sh" 2>/dev/null
# Wait (up to ~10 s) for the old watcher's cleanup to finish, so it cannot
# undo the new watcher's settings or remove its files.
i=0
while [ "$i" -lt 20 ] && pgrep -f "$MODDIR/watch.sh" >/dev/null 2>&1; do
  sleep 0.5; i=$((i + 1))
done
# still there after 10 s (stalled cleanup): end it, so a late cleanup cannot
# undo the new watcher
pkill -9 -f "$MODDIR/watch.sh" 2>/dev/null
stale_watch
kill_leftovers
restore_now

if stopped; then
  echo "$(date '+%Y-%m-%d %H:%M:%S') supervisor: paused/disabled/removed marker present; not starting the watcher" >> "$LOG"
  exit 0
fi

# ---- logs are appended (never wiped per start); rotate only by size ----
if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt 1048576 ]; then
  mv -f "$LOG.2" "$LOG.3" 2>/dev/null; mv -f "$LOG.1" "$LOG.2" 2>/dev/null; mv -f "$LOG" "$LOG.1"
fi
echo "$(date '+%Y-%m-%d %H:%M:%S') ======== watcher (re)start requested ========" >> "$LOG"
echo "$(date '+%Y-%m-%d %H:%M:%S') supervisor: cgroup ${CG_NOTE:-unknown}" >> "$LOG"

setsid sh "$MODDIR/supervise.sh" --loop sh "$MODDIR/watch.sh" &
sleep 1
echo "$(date '+%Y-%m-%d %H:%M:%S') supervisor: watcher started (pid $(cat "$PIDF" 2>/dev/null))" >> "$LOG"
