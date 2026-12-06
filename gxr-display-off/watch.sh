#!/system/bin/sh
# gxr-display-off - the root daemon (v2.0.0).
#
# Plan: 02-Headset-Research/gxr-display-off-incidents-20261205/PLAN-v2.0.0.md
#
# Screens go dark through SurfaceFlinger display power mode (OFF / NORMAL),
# set by a small helper (sfd.dex under app_process) that stays running and
# takes one command at a time on a pipe. Both eyes are one display. No raw
# panel commands, no kernel debug interface.
#
#   1. Eyes gone while worn (`mode`, `delay`), v0.2.0 behavior:
#        sleep      - sleep after `delay` s. At exactly 90 s (the stock value)
#                     the module leaves the stock eye-sleep alone.
#        displayoff - screens dark after `delay` s, awake; eyes back -> on.
#                     No timer while worn.
#        off        - nothing (screens stay on).
#   2. Take-off (`doff`):
#        sleep      - stock (the module does nothing).
#        displayoff - screens dark `doffdelay` s after take-off; sleep after
#                     `offsleep` min (0 = never, only with `timerunlock`).
#        off        - screens on; sleep after `onsleep` min.
#      Every off-head timer sleep is the module's own KEYCODE_SLEEP; the stock
#      take-off sleep stays armed as a <= 5 min watchdog that this daemon keeps
#      pushing back (a dead daemon still ends in a stock sleep).
#   3. Blank engine (plan 2.4):
#      - one switch at a time; a hung switch is never stacked on (wait for it
#        to return or for SurfaceFlinger to restart),
#      - checked via SurfaceFlinger's power mode after each switch and every
#        60 s while dark,
#      - retried after 2 s, 5 s, 30 s, then doubling up to 5 min, for as long
#        as a blank is wanted (never disabled for the boot),
#      - blame: SurfaceFlinger / system_server dying within 15 s of our own
#        switch is a strike; 2 strikes -> no more switches until a fresh
#        trigger (take-off, put-on, eye loss, wake),
#      - fail-safe sleep (`failsleep`, default on): blank wanted but the
#        screens not confirmed dark for 5 min in total within 10 min,
#      - screen-on failure: retried, then a sleep + wake.
#
# Signals (logcat, new lines only: -T 1):
#   EyesMonitor: eyeDetected : No eye detected / Eyes detected!  (eyes)
#   CpmInput: XREyeDevice - eyeState changed LEFT: n, RIGHT: n   (eyes, supplement)
#   XrServiceHelperService: Off Body Detected. / On Body Detected. (body)
#   XrServiceHelperService: PowerManager still interactive.  (off body, ~1/s
#      while off head and awake)
#   PowerManagerService: Waking up from ... / Sleeping (uid ...) / Going to sleep
#      due to ... (wake / sleep; a sleep key or power button logs the last one)
#
# Logs: /data/adb/gxr-display-off/logs/ (watch.log, system.log).
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off
# absolute path: the supervisor finds this process by "$MODDIR/watch.sh"
case "$MODDIR" in /*) ;; *) MODDIR=$(cd "$MODDIR" 2>/dev/null && pwd) ;; esac

LOGDIR=/data/adb/gxr-display-off/logs
LOG=$LOGDIR/watch.log
SYSLOG=$LOGDIR/system.log
mkdir -p "$LOGDIR" 2>/dev/null
T=/data/local/tmp/gxr-display-off
STATE=$T.state
BODY=$T.body
AWAKEF=$T.awake       # "<1|0> <mono>" from the PowerManagerService wake / sleep lines
SCRF=$T.screen        # "<off_by_us> <confirmed_dark> <failing_since> <strikes> <paused>"
PIDF=$T.pid
FIFO=$T.pipe
SHUTF=$T.shutdown
HB=$T.hb              # time of the last off-body heartbeat line
EYEU=$T.state.unknown # present: the eye state is a default, not a real eye line
SFIN=$T.sfin          # helper command pipe
SFOUT=$T.sfout        # helper replies
DEX=$MODDIR/sfd.dex
# DRM connector power nodes (kernel state of both panels; card0 = left eye)
DPMS_L=/sys/class/drm/card0-DSI-1/dpms
DPMS_R=/sys/class/drm/card1-DSI-2/dpms

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }
# Monotonic seconds (boot time incl. suspend); never the wall clock.
mono() { read u _ < /proc/uptime; echo "${u%%.*}"; }

echo -1000 > /proc/$$/oom_score_adj 2>/dev/null

if command -v timeout >/dev/null 2>&1; then TO10="timeout 10"; TO5="timeout 5"; else TO10=""; TO5=""; fi

# ---- config: read once at start (the WebUI restarts the watcher on change) ----
readval() { [ -f "$MODDIR/$1" ] && tr -d ' \t\r\n' < "$MODDIR/$1" 2>/dev/null | sed 's/^0*\([0-9]\)/\1/'; }
num_st() {
  case "$1" in ''|*[!0-9]*|??????????*) echo "$2" ;; *) v=${1#"${1%%[!0]*}"}; echo "${v:-0}" ;; esac
}
num_or() {
  case "$1" in ''|*[!0-9]*|??????*) echo "$2" ;; *) v=${1#"${1%%[!0]*}"}; echo "${v:-0}" ;; esac
}
clamp() { v=$1; [ "$v" -lt "$2" ] && v=$2; [ "$v" -gt "$3" ] && v=$3; echo "$v"; }
MODE=$(readval mode); case "$MODE" in sleep|displayoff|off) ;; *) MODE=sleep ;; esac
DELAY=$(clamp "$(num_or "$(readval delay)" 90)" 15 600)
DOFF=$(readval doff)
case "$DOFF" in
  sleep|displayoff|off) ;;
  never) DOFF=off ;;        # v0.3.0 dev value
  *) DOFF=sleep ;;
esac
DOFF_DELAY=$(clamp "$(num_or "$(readval doffdelay)" 1)" 0 60)
TIMERUNLOCK=$(readval timerunlock); [ "$TIMERUNLOCK" = "1" ] || TIMERUNLOCK=0
FAILSLEEP=$(readval failsleep); [ "$FAILSLEEP" = "0" ] || FAILSLEEP=1
TMIN=1; [ "$TIMERUNLOCK" = "1" ] && TMIN=0
OFFSLEEP=$(num_or "$(readval offsleep)" 30)
[ "$OFFSLEEP" -lt "$TMIN" ] && OFFSLEEP=30
OFFSLEEP=$(clamp "$OFFSLEEP" "$TMIN" 1440)
ONSLEEP=$(num_or "$(readval onsleep)" 5)
[ "$ONSLEEP" -lt "$TMIN" ] && ONSLEEP=5
if [ "$TIMERUNLOCK" = "1" ]; then ONSLEEP=$(clamp "$ONSLEEP" 0 1440); else ONSLEEP=$(clamp "$ONSLEEP" 1 30); fi

# Priority rule: take-off at least as strong as eye loss, unless `anypair`.
ANYPAIR=$(readval anypair); [ "$ANYPAIR" = "1" ] || ANYPAIR=0
strength() { case "$1" in sleep) echo 2 ;; displayoff) echo 1 ;; *) echo 0 ;; esac; }
DOFF_EFF=$DOFF
if [ "$ANYPAIR" = "0" ] && [ "$(strength "$DOFF")" -lt "$(strength "$MODE")" ]; then
  DOFF_EFF=$MODE
fi
case "$DOFF_EFF" in
  displayoff) LIMIT=$OFFSLEEP ;;
  off)        LIMIT=$ONSLEEP ;;
  *)          LIMIT=0 ;;
esac
# Eye sleep at exactly the stock value: the stock eye-sleep does it.
STOCK_EYE=0
[ "$MODE" = "sleep" ] && [ "$DELAY" = "90" ] && STOCK_EYE=1

# ---- stock take-off sleep (Settings.System doff_screen_timeout_ms) ----
DOFF_KEY=doff_screen_timeout_ms
DOFF_CUR="?"       # last value written ("stock" = deleted, "?" = unknown)
DOFF_RETRY_AT=0
doff_stock() {
  if $TO10 settings delete system "$DOFF_KEY" >/dev/null 2>&1; then DOFF_CUR=stock
  else DOFF_CUR="?"; DOFF_RETRY_AT=$(( $(mono) + 10 )); fi
}
doff_hold() {
  if $TO10 settings put system "$DOFF_KEY" "$1" >/dev/null 2>&1; then DOFF_CUR=$1
  else DOFF_CUR="?"; DOFF_RETRY_AT=$(( $(mono) + 10 )); log "settings: writing $DOFF_KEY=$1 failed - retry in 10 s"; fi
}
# Take-off displayoff / off: the module sleeps at LIMIT; stock is a backup at
# LIMIT + 60 s, held as a watchdog of at most WD_S that is rewritten every
# WD_STEP s while off head and awake (PowerManagerService reschedules on every
# change). "Never": the same watchdog, pushed back for as long as this runs.
WD_S=300; WD_STEP=120
WD_VAL=0; WD_NEXT=0
doff_base() {
  t=$(( LIMIT * 60 + 60 )); { [ "$LIMIT" -eq 0 ] || [ "$t" -gt "$WD_S" ]; } && t=$WD_S
  echo $(( t * 1000 ))
}
doff_desired() {
  if [ "$DOFF_EFF" = "sleep" ]; then echo stock
  elif [ "$WD_VAL" -gt 0 ]; then echo "$WD_VAL"
  else doff_base
  fi
}
doff_watchdog() {
  [ "$now" -ge "$WD_NEXT" ] || return 0
  left=$(( OFF_BASE_EFF + LIMIT * 60 + 60 - now ))
  [ "$LIMIT" -eq 0 ] && left=999999
  [ "$left" -lt 1 ] && left=1
  if [ "$left" -gt "$WD_S" ]; then
    v=$(( WD_S * 1000 )); WD_NEXT=$(( now + WD_STEP ))
  else
    v=$(( left * 1000 )); WD_NEXT=999999999
  fi
  [ "$v" = "$DOFF_CUR" ] && v=$(( v + 1 ))
  WD_VAL=$v
}
sync_doff() {
  [ "$SHUTDOWN_SEEN" = "1" ] && return 0
  [ "$SLEEP_FORCED_KEY" = "1" ] && return 0
  [ "$DOFF_CUR" = "?" ] && [ "$(mono)" -lt "$DOFF_RETRY_AT" ] && return 0
  d=$(doff_desired)
  [ "$d" = "$DOFF_CUR" ] && return 0
  if [ "$d" = "stock" ]; then doff_stock; else doff_hold "$d"; fi
}
nudge_doff() { WD_NEXT=0; }

LOGCAT_CMD="logcat -T 1 -b main,system -s EyesMonitor:D CpmInput:I XrServiceHelperService:D ShutdownThread:I PowerManagerService:I"

rotate_log() {
  if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt 1048576 ]; then
    mv -f "$LOG.2" "$LOG.3" 2>/dev/null; mv -f "$LOG.1" "$LOG.2" 2>/dev/null; mv -f "$LOG" "$LOG.1"
    log "watch: log rotated"
  fi
}
SYSLOG_FILTER="PowerManagerService:I PowerGroup:I DisplayPowerController2:I DisplayManagerService:W
  LockSettingsService:I KeyguardService:I AndroidRuntime:E DEBUG:F libc:F RescueParty:V
  PackageWatchdog:I BootReceiver:I Watchdog:W SurfaceFlinger:E ActivityManager:E
  screen_toggled:I power_screen_state:I am_crash:I am_anr:I am_proc_died:I
  boot_progress_start:I boot_progress_system_run:I rescue_note:I"
SYSLOG_PID=""
start_syslog() {
  logcat -b main,system,events,crash -v threadtime -T 1 -f "$SYSLOG" -r 1024 -n 4 \
    $SYSLOG_FILTER '*:S' >/dev/null 2>&1 &
  SYSLOG_PID=$!
}

# ---- PowerManagerService read (bounded): PM_WAKE (Awake/Asleep/Dozing/...)
# and PM_DON (mXrDonDetected 1/0) ----
pm_read() {
  pmo=$($TO10 dumpsys power 2>/dev/null | grep -m2 -E 'mWakefulness=|mXrDonDetected=')
  PM_WAKE=$(printf '%s\n' "$pmo" | sed -n 's/.*mWakefulness=\([A-Za-z]*\).*/\1/p' | head -n 1)
  PM_DON=$(printf '%s\n' "$pmo" | sed -n 's/.*mXrDonDetected=\(-\{0,1\}[0-9]*\).*/\1/p' | head -n 1)
}

# ---- SurfaceFlinger power mode: dark | lit | half | unknown ----
# SurfaceFlinger reports its own cached mode (it ignores a composer error), so
# "Off" also needs both DRM connectors Off ("half" = SurfaceFlinger says Off
# but a panel is still powered; asking for Off again would be a no-op there,
# so the fix is on, then off). Unreadable DRM nodes: SurfaceFlinger alone.
# Never run while a switch is hung (it would queue on the same SurfaceFlinger
# thread), and a timed-out check waits 30 s before the next one.
SFCHK_NEXT_OK=0
sf_check() {
  if [ -n "$SW_PEND" ] && [ "$HUNG" = "1" ]; then echo unknown; return; fi
  if [ "$(mono)" -lt "$SFCHK_NEXT_OK" ]; then echo unknown; return; fi
  m=$($TO5 dumpsys SurfaceFlinger --displays 2>/dev/null | grep -o 'powerMode=[A-Za-z_]*' | sort -u | tr '\n' ' ')
  case "$m" in
    "") echo unknown ;;   # the caller sets the 30 s back-off (this runs in a subshell)
    "powerMode=Off ")
      case "$(dpms_pair)" in Off/Off|/) echo dark ;; *) echo half ;; esac ;;
    *) echo lit ;;
  esac
}
dpms_pair() { echo "$(cat "$DPMS_L" 2>/dev/null)/$(cat "$DPMS_R" 2>/dev/null)"; }

# ---- helper (sfd) ----
SFD_PID=""; SEQ=0
SW_PEND=""; SW_CMD=""; SW_AT=0; HUNG=0; HUNG_SFPID=""; HUNG_SF_AT=0
start_helper() {
  stop_helper
  rm -f "$SFIN" 2>/dev/null
  if ! mkfifo "$SFIN" 2>/dev/null; then log "sfd: mkfifo failed"; return 1; fi
  : > "$SFOUT"
  (
    export CLASSPATH="$DEX"
    [ -n "$SYSTEMSERVERCLASSPATH" ] || export SYSTEMSERVERCLASSPATH=/system/framework/services.jar
    exec app_process /system/bin --nice-name=gxr-display-off-sfd com.gxr.displayoff.Sfd
  ) < "$SFIN" >> "$SFOUT" 2>&1 &
  SFD_PID=$!
  # hold the pipe open read-write: no blocking, and the helper gets EOF only
  # when this side closes it
  exec 3<> "$SFIN"
  log "sfd: helper started (pid $SFD_PID)"
}
stop_helper() {
  exec 3>&-
  if [ -n "$SFD_PID" ]; then
    kill "$SFD_PID" 2>/dev/null; sleep 0.2; kill -9 "$SFD_PID" 2>/dev/null
  fi
  SFD_PID=""
}
helper_alive() { [ -n "$SFD_PID" ] && kill -0 "$SFD_PID" 2>/dev/null; }
# sw_send <off|on>: queue one switch (caller checks that none is pending)
sw_send() {
  helper_alive || start_helper || return 1
  SEQ=$(( SEQ + 1 ))
  echo "$SEQ $1" >&3 2>/dev/null || { log "sfd: write to the helper failed"; stop_helper; return 1; }
  SW_PEND=$SEQ; SW_CMD=$1; SW_AT=$(mono); LAST_CALL_AT=$SW_AT; HUNG=0
  # an OFF in flight may still land: record it, so a stop turns the screens on
  if [ "$1" = "off" ]; then
    printf '1 0 %s %s %s\n' "$FAIL_SINCE" "$STRIKES" "$BLAME_PAUSE" > "$SCRF.tmp" 2>/dev/null && mv -f "$SCRF.tmp" "$SCRF" 2>/dev/null
  fi
  return 0
}
# sw_reply: the reply line for the pending switch ("ok ..." / "fail ..."), or empty
sw_reply() { sed -n "s/^R $SW_PEND //p" "$SFOUT" 2>/dev/null | head -n 1; }
# sw_wait <seconds>: wait for the pending switch (used before a sleep / at stop)
sw_wait() {
  i=0
  while [ "$i" -lt $(( $1 * 5 )) ]; do
    r=$(sw_reply); [ -n "$r" ] && { echo "$r"; return 0; }
    helper_alive || return 1
    sleep 0.2; i=$(( i + 1 ))
  done
  return 1
}
# one-shot call without the daemon (stop / cleanup when the helper is gone)
sf_oneshot() {
  ( export CLASSPATH="$DEX"
    [ -n "$SYSTEMSERVERCLASSPATH" ] || export SYSTEMSERVERCLASSPATH=/system/framework/services.jar
    $TO10 app_process /system/bin --nice-name=gxr-display-off-sfd1 com.gxr.displayoff.Sfd "$1" 2>/dev/null ) | sed -n 's/^R 0 //p' | head -n 1
}

# ---- screen state file (WebUI, supervisor, next watcher) ----
save_screen() {
  printf '%s %s %s %s %s\n' "$SF_OFF" "$CONF" "$FAIL_SINCE" "$STRIKES" "$BLAME_PAUSE" > "$SCRF.tmp" 2>/dev/null && \
    mv -f "$SCRF.tmp" "$SCRF" 2>/dev/null
}

# ---- retry back-off: 2 s, 5 s, 30 s, then doubling to 5 min ----
backoff() {
  case "$1" in
    1) echo 2 ;; 2) echo 5 ;; 3) echo 30 ;; 4) echo 60 ;; 5) echo 120 ;; 6) echo 240 ;; *) echo 300 ;;
  esac
}
blank_failed() {
  FAILS=$(( FAILS + 1 ))
  d=$(backoff "$FAILS")
  NEXT_TRY=$(( now + d ))
  [ "$FAIL_SINCE" = "0" ] && FAIL_SINCE=$now
  if [ "$FAILS" -le 6 ] || [ $(( FAILS % 10 )) -eq 0 ]; then
    log "blank: failed #$FAILS ($1) - retry in ${d}s"
  fi
  save_screen
}
# fresh trigger (take-off, put-on, eye loss, wake): strikes and back-off reset
fresh_trigger() {
  if [ "$BLAME_PAUSE" = "1" ]; then log "blank: switches allowed again ($1)"; fi
  STRIKES=0; BLAME_PAUSE=0; FAILS=0; NEXT_TRY=0
  save_screen
}

# ---- sleeping ----
# go_sleep <why> [offhead|failsafe]: screens back on first (power mode ON,
# up to 3 s) unless failsafe, then KEYCODE_SLEEP. Verified in the loop.
go_sleep() {
  if [ "$2" = "offhead" ] && [ -f "$BODY" ]; then
    read gb _ < "$BODY" 2>/dev/null
    if [ "$gb" = "1" ]; then log "sleep skipped - headset was just put on ($1)"; return 0; fi
  fi
  if [ "$2" != "failsafe" ] && [ "$SF_OFF" = "1" ] && [ -z "$SW_PEND" ]; then
    if sw_send on; then
      r=$(sw_wait 3)
      log "sleep: screens on before sleeping - ${r:-no reply in 3 s}"
      case "$r" in ok*) SF_OFF=0; CONF=0 ;; esac
      [ -n "$r" ] && SW_PEND=""
    fi
  fi
  out=$($TO10 input keyevent 223 2>&1)
  log "ACT: sleep - KEYCODE_SLEEP ($1)${out:+ - input said: $out}"
  SLEEP_PENDING=1; SLEEP_AT=$(mono); SLEEP_TRIES=1; SLEEP_WHY=$1
}
# sleep_retry: KEYCODE_SLEEP, and (off head) every other try a 1 s stock
# take-off delay so PowerManagerService sleeps the headset itself.
sleep_retry() {
  SLEEP_TRIES=$(( SLEEP_TRIES + 1 ))
  SLEEP_AT=$(mono)
  if [ $(( SLEEP_TRIES % 2 )) -eq 0 ] && [ "$body" = "0" ] && [ "$SHUTDOWN_SEEN" = "0" ]; then
    fk=$(( 1000 + (SLEEP_TRIES / 2) % 2 ))
    $TO10 settings put system "$DOFF_KEY" "$fk" >/dev/null 2>&1
    SLEEP_FORCED_KEY=1; DOFF_CUR=$fk
    how="stock take-off delay set to $fk ms"
  else
    out=$($TO10 input keyevent 223 2>&1)
    how="KEYCODE_SLEEP${out:+ - input said: $out}"
  fi
  if [ "$SLEEP_TRIES" -le 12 ] || [ $(( SLEEP_TRIES % 20 )) -eq 0 ]; then
    log "sleep: still awake - retry #$SLEEP_TRIES via $how ($SLEEP_WHY)"
  fi
}
sleep_done() {
  SLEEP_PENDING=0
  if [ "$SLEEP_FORCED_KEY" = "1" ]; then
    SLEEP_FORCED_KEY=0
    DOFF_CUR="?"
    sync_doff
  fi
  log "sleep: $1"
}

# ---- logcat reader (background; writes the state files) ----
set_state() {
  t=$(mono)
  printf '%s %s\n' "$1" "$t" > "$STATE.tmp" 2>/dev/null && mv -f "$STATE.tmp" "$STATE" 2>/dev/null
  rm -f "$EYEU" 2>/dev/null
}
eye_unknown() {
  t=$(mono)
  printf '1 %s\n' "$t" > "$STATE.tmp" 2>/dev/null && mv -f "$STATE.tmp" "$STATE" 2>/dev/null
  : > "$EYEU" 2>/dev/null
  EYE_KNOWN=0
  [ "$SUPPRESS" = "1" ] && setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
  log "eye state: unknown ($1) - counted as present, stock eye-sleep ON until the next eye line"
}
set_body() {
  cur=""
  [ -f "$BODY" ] && read cur _ < "$BODY" 2>/dev/null
  [ "$cur" = "$1" ] && return 0
  t=${3:-$(mono)}
  printf '%s %s\n' "$1" "$t" > "$BODY.tmp${2:-r}" 2>/dev/null && mv -f "$BODY.tmp${2:-r}" "$BODY" 2>/dev/null
}
# set_awake <1|0> [r|m]: every wake / sleep line rewrites the time
set_awake() {
  t=$(mono)
  printf '%s %s\n' "$1" "$t" > "$AWAKEF.tmp${2:-r}" 2>/dev/null && mv -f "$AWAKEF.tmp${2:-r}" "$AWAKEF" 2>/dev/null
}
reader() {
  onb=0
  while IFS= read -r line; do
    case "$line" in
      *"ShutdownThread"*)
        if [ ! -f "$SHUTF" ]; then
          : > "$SHUTF"
          $TO10 settings delete system doff_screen_timeout_ms >/dev/null 2>&1
          log "shutdown: ShutdownThread seen - doff_screen_timeout_ms cleared"
          sync
        fi
        ;;
      *"PowerManagerService"*"Waking up from"*) set_awake 1 ;;
      *"PowerManagerService"*"Sleeping (uid"*|*"PowerManagerService"*"Going to sleep due to"*) set_awake 0 ;;
      *"XrServiceHelperService"*"Off Body Detected"*) set_body 0; mono > "$HB" 2>/dev/null ;;
      *"XrServiceHelperService"*"PowerManager still interactive"*)
        [ $(( $(mono) - onb )) -ge 3 ] || continue
        set_body 0; mono > "$HB" 2>/dev/null ;;
      *"XrServiceHelperService"*"On Body Detected"*)  set_body 1; onb=$(mono) ;;
      *"eyeDetected : No eye detected"*) set_state 0 ;;
      *"eyeDetected : Eyes detected!"*)  set_state 1 ;;
      *"XREyeDevice"*"eyeState changed"*)
        l=$(printf '%s\n' "$line" | sed -n 's/.*LEFT: *\([0-9][0-9]*\).*/\1/p')
        r=$(printf '%s\n' "$line" | sed -n 's/.*RIGHT: *\([0-9][0-9]*\).*/\1/p')
        [ -n "$l" ] && [ -n "$r" ] || continue
        if [ "$l" = "1" ] || [ "$r" = "1" ]; then set_state 1; else set_state 0; fi
        ;;
    esac
  done
}
start_reader() {
  rm -f "$FIFO" 2>/dev/null
  LOGPID=""
  if mkfifo "$FIFO" 2>/dev/null; then
    reader < "$FIFO" &
    READER_PID=$!
    $LOGCAT_CMD > "$FIFO" 2>/dev/null &
    LOGPID=$!
  else
    log "watch: mkfifo unavailable; using a pipeline fallback"
    $LOGCAT_CMD 2>/dev/null | reader &
    READER_PID=$!
  fi
}

give_back_stock() {
  doff_stock
  setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
}

# screens_on_now: at stop - power mode ON if this daemon turned it off and the
# headset is awake (ON while asleep would light the screens of a sleeping headset)
screens_on_now() {
  [ -n "$SW_PEND" ] && [ "$SW_CMD" = "off" ] && SF_OFF=1
  [ "$SF_OFF" = "1" ] || return 0
  pm_read
  case "$PM_WAKE" in Asleep|Dozing|Dreaming)
    log "stop: screens were off by the module but the headset is '$PM_WAKE' - left to the system"
    SF_OFF=0; CONF=0; save_screen; return 0 ;;
  esac
  r=""
  if [ -z "$SW_PEND" ] && helper_alive && sw_send on; then r=$(sw_wait 3); fi
  [ -z "$r" ] && r=$(sf_oneshot on)
  log "stop: screens on - ${r:-no reply}"
  case "$r" in ok*) SF_OFF=0; CONF=0 ;; esac
  save_screen
}

cleanup() {
  [ -n "$READER_PID" ] && kill "$READER_PID" 2>/dev/null
  [ -n "$LOGPID" ] && kill "$LOGPID" 2>/dev/null
  [ -n "$SYSLOG_PID" ] && kill "$SYSLOG_PID" 2>/dev/null
  rm -f "$FIFO" "$PIDF" "$HB" 2>/dev/null
  give_back_stock
  screens_on_now
  stop_helper
  rm -f "$SFIN" 2>/dev/null
  log "watch: stopped - stock take-off sleep and eye-sleep back"
  sync
}
trap 'log "watch: signal - stopping"; cleanup; exit 0' TERM INT HUP

# ---- state ----
SF_OFF=0          # 1 = this daemon set power mode OFF (and no wake / sleep since)
CONF=0            # 1 = SurfaceFlinger confirmed OFF at the last check
FAIL_SINCE=0      # blank wanted and not confirmed since (0 = fine)
STRIKES=0; BLAME_PAUSE=0
FAILS=0; NEXT_TRY=0
ON_FAILS=0; ON_NEXT=0
LAST_CALL_AT=-999
VERIFY_AT=0; DPMS_CHK_AT=0; CYCLE=0; HUNG_WK_FOR=-1
# reload a previous run's screen state: screens it left off are turned on
if [ -f "$SCRF" ]; then
  read so _ < "$SCRF" 2>/dev/null
  [ "$so" = "1" ] && SF_OFF=1
fi
ACTED=0; OFF_SLEPT=0
SLEEP_PENDING=0; SLEEP_AT=0; SLEEP_TRIES=0; SLEEP_WHY=""; SLEEP_FORCED_KEY=0
SHUTDOWN_SEEN=0; SHUTDOWN_AT=0
OFF_BASE=0; OFF_BASE_EFF=0
LAST_PRESENT=""; LAST_BODY=""; LAST_AWAKE=""; LAST_AWAKE_T=""
READER_PID=""; LOGPID=""; READER_RESTARTS=0
EYE_BASE=$(mono)
BODY_CHECK_AT=0; WORN_CHECK_AT=0; WORN_DISAGREE=0; WAKE_CHECK_AT=0
BS_MEM=0; LAST_BSINCE=""
WAKE_AT=0
SFPID=""; SSPID=""; PID_CHECK_AT=0
FS_B0=0; FS_B1=0; FS_B2=0; FS_B3=0; FS_B4=0; FS_B5=0; FS_B6=0; FS_B7=0; FS_B8=0; FS_B9=0
FS_MIN=-1; FS_LOGGED=0; FS_LAST=0
LAST_WANT=0

# ---- start ----
echo "$$" > "$PIDF" 2>/dev/null
if [ ! -f "$DEX" ]; then
  log "watch: $DEX missing - not starting, stock behaviour kept"
  give_back_stock; rm -f "$PIDF" 2>/dev/null; exit 3
fi
# stock eye-sleep: suppressed unless eye mode is the stock sleep (90 s)
SUPPRESS=1; [ "$STOCK_EYE" = "1" ] && SUPPRESS=0
EYE_KNOWN=0; [ -f "$STATE" ] && [ ! -f "$EYEU" ] && EYE_KNOWN=1
if [ "$SUPPRESS" = "0" ]; then
  setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
  EYE_NOTE="stock eye-sleep left ON (eye sleep at the stock 90 s)"
elif [ "$EYE_KNOWN" = "1" ]; then
  setprop debug.ix.sysui.eyes_monitor.enabled false 2>/dev/null
  EYE_NOTE="stock eye-sleep suppressed"
else
  setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
  EYE_NOTE="eye state unknown - stock eye-sleep left ON until the first eye line"
fi
log "watch: start pid=$$ mode=$MODE delay=$DELAY doff=$DOFF (effective $DOFF_EFF) anypair=$ANYPAIR doffdelay=$DOFF_DELAY offsleep=${OFFSLEEP}min onsleep=${ONSLEEP}min timerunlock=$TIMERUNLOCK failsleep=$FAILSLEEP; $EYE_NOTE"
log "watch: boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) uptime=$(cut -d' ' -f1 /proc/uptime 2>/dev/null)s boot_reason=$(getprop sys.boot.reason) version=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null) screens-off-from-last-run=$SF_OFF"
start_syslog
sync_doff
log "watch: take-off=$DOFF_EFF timer=${LIMIT}min; $DOFF_KEY now '$($TO10 settings get system "$DOFF_KEY" 2>/dev/null)'"
[ "$DOFF_EFF" != "$DOFF" ] && log "watch: priority rule - take-off '$DOFF' is weaker than eye '$MODE'; using '$DOFF_EFF'"
[ "$FAILSLEEP" = "0" ] && log "watch: WARNING - failsleep off: screens that cannot be turned off follow only the normal timer"

if [ "$EYE_KNOWN" = "0" ]; then
  t=$(mono); printf '1 %s\n' "$t" > "$STATE.tmp" 2>/dev/null && mv -f "$STATE.tmp" "$STATE" 2>/dev/null
  : > "$EYEU" 2>/dev/null
fi
[ -f "$BODY" ] || set_body 1
# awake state now (the reader only sees changes)
pm_read
case "$PM_WAKE" in Awake) set_awake 1 m ;; Asleep|Dozing|Dreaming) set_awake 0 m ;; *) [ -f "$AWAKEF" ] || set_awake 1 m ;; esac
log "watch: power '$PM_WAKE', worn(mXrDonDetected)='$PM_DON'"
rm -f "$SHUTF" 2>/dev/null
start_reader
# the helper starts on the first switch (nothing runs while no blank is used)
save_screen
SFPID=$(pidof surfaceflinger 2>/dev/null); SSPID=$(pidof system_server 2>/dev/null)

# ---- 1 Hz evaluation loop ----
FS_LAST=$(mono)
tick=0
while :; do
  now=$(mono)

  # ---- module disabled / marked for removal in the Manager ----
  if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
    log "watch: module disabled/removed in the Manager - giving everything back to stock and stopping"
    : > "$MODDIR/paused" 2>/dev/null
    cleanup
    exit 0
  fi

  # ---- reader health ----
  if ! kill -0 "$READER_PID" 2>/dev/null; then
    READER_RESTARTS=$(( READER_RESTARTS + 1 ))
    [ "$READER_RESTARTS" -le 5 ] && log "watch: logcat reader exited - restarting it, keeping the last known state (#$READER_RESTARTS)"
    [ -n "$LOGPID" ] && kill "$LOGPID" 2>/dev/null
    start_reader
  fi

  # ---- shutdown / reboot requested ----
  if [ "$SHUTDOWN_SEEN" = "0" ]; then
    sr=$(getprop sys.shutdown.requested)
    if [ -n "$sr" ] || [ -f "$SHUTF" ]; then
      SHUTDOWN_SEEN=1
      give_back_stock
      SHUTDOWN_AT=$now
      log "shutdown: sys.shutdown.requested='$sr' - stock take-off sleep and eye-sleep back"
      sync
    fi
  elif [ -z "$(getprop sys.shutdown.requested)" ] && [ $(( now - SHUTDOWN_AT )) -ge 60 ]; then
    SHUTDOWN_SEEN=0; rm -f "$SHUTF" 2>/dev/null
    DOFF_CUR="?"; WD_NEXT=0
    [ "$SUPPRESS" = "1" ] && [ "$EYE_KNOWN" = "1" ] && setprop debug.ix.sysui.eyes_monitor.enabled false 2>/dev/null
    log "shutdown: no shutdown followed in 60 s - module back in charge"
  fi

  # ---- SurfaceFlinger / system_server restarts (blame) ----
  # every second within 20 s of our own switch, else every 5 s
  if [ $(( now - LAST_CALL_AT )) -le 20 ] || [ "$now" -ge "$PID_CHECK_AT" ]; then
    PID_CHECK_AT=$(( now + 5 ))
    sp=$(pidof surfaceflinger 2>/dev/null); ss=$(pidof system_server 2>/dev/null)
    if { [ -n "$sp" ] && [ -n "$SFPID" ] && [ "$sp" != "$SFPID" ]; } || \
       { [ -n "$ss" ] && [ -n "$SSPID" ] && [ "$ss" != "$SSPID" ]; }; then
      what=""
      [ -n "$sp" ] && [ "$sp" != "$SFPID" ] && what="surfaceflinger"
      [ -n "$ss" ] && [ "$ss" != "$SSPID" ] && what="${what:+$what+}system_server"
      if [ $(( now - LAST_CALL_AT )) -le 15 ]; then
        STRIKES=$(( STRIKES + 1 ))
        log "blame: $what restarted $(( now - LAST_CALL_AT ))s after our '$SW_CMD' switch - strike $STRIKES"
        if [ "$STRIKES" -ge 2 ] && [ "$BLAME_PAUSE" = "0" ]; then
          BLAME_PAUSE=1
          log "blame: 2 strikes - no more blank switches until a fresh trigger (take-off, put-on, eye loss, wake)"
        fi
      else
        log "watch: $what restarted (not after our switch) - blank re-applied after 10 s if still wanted"
      fi
      # the restarted system powers the screens itself; our OFF is gone
      SF_OFF=0; CONF=0; CYCLE=0
      [ "$NEXT_TRY" -lt $(( now + 10 )) ] && NEXT_TRY=$(( now + 10 ))
      # a hung switch is released by the restart; the helper starts fresh
      if [ -n "$SW_PEND" ] && [ "$HUNG" = "1" ]; then
        HUNG_SF_AT=$now
      elif [ -z "$SW_PEND" ]; then
        stop_helper
      fi
      # (eye / off-head timers keep running: a wanted blank comes back after
      # the 10 s settle above, not after a new eye delay)
      WAKE_CHECK_AT=0
      save_screen
    fi
    [ -n "$sp" ] && SFPID=$sp
    [ -n "$ss" ] && SSPID=$ss
  fi

  # ---- body state ----
  body=1; bsince=""
  [ -f "$BODY" ] && read body bsince < "$BODY" 2>/dev/null
  case "$body" in 0|1) ;; *) body=1 ;; esac
  case "$bsince" in ''|*[!0-9]*|??????????*) bsince="" ;; esac
  [ -n "$bsince" ] && bsince=${bsince#"${bsince%%[!0]*}"} && bsince=${bsince:-0}
  [ -n "$bsince" ] && [ "$bsince" -gt "$now" ] && bsince=""
  if [ -z "$bsince" ]; then
    if [ "$body" != "$LAST_BODY" ] || [ "$BS_MEM" = "0" ]; then bsince=$now; else bsince=$BS_MEM; fi
  fi
  BS_MEM=$bsince

  # ---- awake / asleep (PowerManagerService lines; checked every 60 s) ----
  aw=1; awt=""
  [ -f "$AWAKEF" ] && read aw awt < "$AWAKEF" 2>/dev/null
  case "$aw" in 0|1) ;; *) aw=1 ;; esac
  if [ "$now" -ge "$WAKE_CHECK_AT" ]; then
    WAKE_CHECK_AT=$(( now + 60 ))
    pm_read
    case "$PM_WAKE" in
      Awake) [ "$aw" = "0" ] && { log "power: PowerManagerService says Awake (missed wake line)"; set_awake 1 m; aw=1; awt=$now; } ;;
      Asleep|Dozing|Dreaming) [ "$aw" = "1" ] && { log "power: PowerManagerService says $PM_WAKE (missed sleep line)"; set_awake 0 m; aw=0; awt=$now; } ;;
    esac
  fi
  awake=$aw
  if [ "$aw" != "$LAST_AWAKE" ] || { [ "$aw" = "1" ] && [ -n "$LAST_AWAKE_T" ] && [ "$awt" != "$LAST_AWAKE_T" ]; }; then
    if [ -n "$LAST_AWAKE" ]; then
      if [ "$aw" = "1" ]; then
        log "power: awake - timers re-armed"
        WAKE_AT=$now
        ACTED=0; EYE_BASE=$now
        if [ "$body" = "0" ]; then OFF_BASE=$now; OFF_SLEPT=0; nudge_doff; fi
        fresh_trigger "wake"
      else
        log "power: asleep"
        [ "$SLEEP_PENDING" = "1" ] && sleep_done "confirmed - asleep $(( now - SLEEP_AT ))s after try #$SLEEP_TRIES"
      fi
      # any sleep or wake: the system owns the screen power now
      if [ "$SF_OFF" = "1" ]; then SF_OFF=0; CONF=0; save_screen; fi
      ON_FAILS=0; ON_NEXT=0; CYCLE=0
    fi
    LAST_AWAKE=$aw; LAST_AWAKE_T=$awt
  fi

  # ---- off-body sanity (heartbeat silent -> ask PowerManagerService) ----
  if [ "$body" = "0" ] && [ "$awake" = "1" ]; then
    hb=0; [ -f "$HB" ] && read hb < "$HB" 2>/dev/null
    hb=$(num_st "$hb" 0)
    last=$hb; [ "$bsince" -gt "$last" ] && last=$bsince; [ "$WAKE_AT" -gt "$last" ] && last=$WAKE_AT
    if [ $(( now - last )) -ge 6 ] && [ "$now" -ge "$BODY_CHECK_AT" ]; then
      BODY_CHECK_AT=$(( now + 10 ))
      pm_read
      if [ "$PM_DON" = "1" ]; then
        log "body: no off-body heartbeat for $(( now - last ))s and PowerManagerService says worn - correcting to worn"
        set_body 1 m "$now"; body=1; bsince=$now; BS_MEM=$now
        eye_unknown "put-on found by PowerManagerService"
        [ -n "$LOGPID" ] && kill "$LOGPID" 2>/dev/null
      else
        echo "$now" > "$HB" 2>/dev/null
      fi
    fi
  fi

  # ---- worn sanity: PowerManagerService every 60 s while worn and awake ----
  if [ "$body" = "1" ] && [ "$awake" = "1" ] && [ "$now" -ge "$WORN_CHECK_AT" ]; then
    WORN_CHECK_AT=$(( now + 60 ))
    if [ $(( now - bsince )) -ge 30 ]; then
      pm_read
      ep=1; [ -f "$STATE" ] && read ep _ < "$STATE" 2>/dev/null
      if [ "$PM_DON" = "0" ] && { [ "$WORN_DISAGREE" = "1" ] || [ "$ep" = "0" ]; }; then
        WORN_DISAGREE=0
        log "body: worn per the log but PowerManagerService says off body - correcting to off body"
        set_body 0 m "$now"; body=0; bsince=$now; BS_MEM=$now
        echo "$now" > "$HB" 2>/dev/null
        [ -n "$LOGPID" ] && kill "$LOGPID" 2>/dev/null
      elif [ "$PM_DON" = "0" ]; then
        WORN_DISAGREE=1; WORN_CHECK_AT=$(( now + 15 ))
        log "body: PowerManagerService says off body while worn with eyes - checking again in 15 s"
      else
        WORN_DISAGREE=0
      fi
    fi
  else
    [ "$body" = "1" ] || WORN_DISAGREE=0
  fi

  # ---- sleep verification ----
  if [ "$SLEEP_PENDING" = "1" ]; then
    wait_s=30; [ "$SLEEP_TRIES" = "1" ] && wait_s=5
    if [ $(( now - SLEEP_AT )) -ge "$wait_s" ]; then
      pm_read
      if [ "$PM_WAKE" = "Awake" ]; then sleep_retry
      elif [ -n "$PM_WAKE" ]; then
        set_awake 0 m
        sleep_done "confirmed - PowerManagerService says $PM_WAKE"
      fi
    fi
  fi

  # ---- body edges ----
  if [ "$body" != "$LAST_BODY" ]; then
    if [ "$body" = "1" ]; then
      log "body: on (headset worn)"
      if [ "$LAST_BODY" = "0" ]; then
        OFF_SLEPT=0
        [ "$SLEEP_PENDING" = "1" ] && sleep_done "cancelled - headset put on"
        EYE_BASE=$now; ACTED=0
        WD_VAL=0; WD_NEXT=0
        fresh_trigger "put-on"
      fi
    else
      log "body: off (take-off action '$DOFF_EFF', timer ${LIMIT}min)"
      OFF_BASE=0
      WD_VAL=0; WD_NEXT=$(( now + WD_STEP ))
      [ -z "$LAST_BODY" ] && WD_NEXT=0
      [ -n "$LAST_BODY" ] && fresh_trigger "take-off"
    fi
    LAST_BODY=$body
  elif [ "$body" = "0" ] && [ -n "$LAST_BSINCE" ] && [ "$bsince" != "$LAST_BSINCE" ]; then
    log "body: put on and taken off again within a second - timers re-armed"
    OFF_SLEPT=0; OFF_BASE=0
    [ "$SLEEP_PENDING" = "1" ] && sleep_done "cancelled - headset put on"
    EYE_BASE=$now; ACTED=0
    WD_VAL=0; WD_NEXT=0
    fresh_trigger "take-off"
  fi
  LAST_BSINCE=$bsince
  offt=0
  if [ "$body" = "0" ]; then
    base=$bsince; [ "$OFF_BASE" -gt "$base" ] && base=$OFF_BASE
    offt=$(( now - base )); [ "$offt" -lt 0 ] && offt=0
    OFF_BASE_EFF=$base
  fi

  # ---- eye state ----
  present=1; since=$now
  [ -f "$STATE" ] && read present since < "$STATE" 2>/dev/null
  case "$present" in 0|1) ;; *) present=1 ;; esac
  since=$(num_st "$since" "$now"); [ "$since" -gt "$now" ] && since=$now
  if [ "$EYE_KNOWN" = "0" ] && [ ! -f "$EYEU" ]; then
    EYE_KNOWN=1
    if [ "$SUPPRESS" = "1" ] && [ "$SHUTDOWN_SEEN" = "0" ]; then
      setprop debug.ix.sysui.eyes_monitor.enabled false 2>/dev/null
      log "eye state: first eye line - stock eye-sleep suppressed"
    fi
  fi
  if [ "$present" != "$LAST_PRESENT" ]; then
    if [ "$present" = "1" ]; then log "eye state: present"
    else
      log "eye state: absent (eye action '$MODE' after ${DELAY}s)"
      [ -n "$LAST_PRESENT" ] && fresh_trigger "eye loss"
    fi
    LAST_PRESENT=$present
  fi
  idle=0
  if [ "$present" = "1" ]; then
    ACTED=0
    [ "$SLEEP_PENDING" = "1" ] && [ "$body" = "1" ] && [ $(( now - since )) -ge 3 ] && sleep_done "cancelled - eyes back"
  else
    eb=$since; [ "$EYE_BASE" -gt "$eb" ] && eb=$EYE_BASE
    idle=$(( now - eb )); [ "$idle" -lt 0 ] && idle=0
  fi

  # ---- sleeps owned by this daemon (awake only) ----
  if [ "$awake" = "1" ]; then
    # eye loss "sleep" (not at the stock 90 s: stock does that one)
    if [ "$body" = "1" ] && [ "$present" = "0" ] && [ "$ACTED" = "0" ] && [ "$idle" -ge "$DELAY" ]; then
      ACTED=1
      if [ "$MODE" = "sleep" ] && [ "$STOCK_EYE" = "0" ] && [ "$SLEEP_PENDING" = "0" ]; then
        go_sleep "${idle}s without eyes"
      fi
    fi
    # off-head timer (take-off displayoff / off)
    if [ "$body" = "0" ] && [ "$LIMIT" -gt 0 ] && [ "$OFF_SLEPT" = "0" ] && \
       [ "$offt" -ge $(( LIMIT * 60 )) ]; then
      OFF_SLEPT=1
      [ "$SLEEP_PENDING" = "0" ] && go_sleep "off-head timer: ${LIMIT} min (off head ${offt}s, take-off $DOFF_EFF)" offhead
    fi
  fi

  # ---- what should the screens be? 1 = dark, 0 = on, k = leave as is ----
  want=0; why=""
  # eye rules apply while worn (off head, the take-off rules decide)
  if [ "$MODE" = "displayoff" ] && [ "$body" = "1" ] && [ "$present" = "0" ] && [ "$idle" -ge "$DELAY" ]; then
    want=1; why="${idle}s without eyes"
  fi
  if [ "$DOFF_EFF" = "displayoff" ] && [ "$body" = "0" ] && [ "$offt" -ge "$DOFF_DELAY" ]; then
    want=1; why="${why:+$why, }off head ${offt}s"
  fi
  # take-off "sleep": stock sleeps the headset; do not touch the screens
  [ "$DOFF_EFF" = "sleep" ] && [ "$body" = "0" ] && want=k
  # a module sleep in progress: leave the screens alone
  [ "$SLEEP_PENDING" = "1" ] && want=k
  [ "$SHUTDOWN_SEEN" = "1" ] && want=k

  # ---- the pending switch ----
  if [ -n "$SW_PEND" ]; then
    r=$(sw_reply)
    if [ -n "$r" ]; then
      cmd=$SW_CMD; took=$(( now - SW_AT ))
      [ "$HUNG" = "1" ] && log "sfd: hung '$cmd' switch returned after ${took}s: $r"
      SW_PEND=""; HUNG=0
      case "$cmd:$r" in
        off:ok*)
          SF_OFF=1
          if [ "$awake" = "0" ]; then
            SF_OFF=0; CONF=0      # asleep meanwhile: the system owns it
          else
            v=$(sf_check); [ "$v" = unknown ] && [ "$HUNG" = "0" ] && [ "$now" -ge "$SFCHK_NEXT_OK" ] && SFCHK_NEXT_OK=$(( now + 30 ))
            case "$v" in
              dark)
                CONF=1; VERIFY_AT=$(( now + 60 ))
                [ "$FAILS" -gt 0 ] && log "blank: worked after $FAILS failed tries"
                log "ACT: screens off (${why:-blank}) - $r, SurfaceFlinger Off"
                FAILS=0; NEXT_TRY=0; FAIL_SINCE=0 ;;
              lit)
                CONF=0; SF_OFF=0
                blank_failed "switch ok but SurfaceFlinger still on" ;;
              half)
                CONF=0
                log "blank: SurfaceFlinger says Off but a panel is still on (DRM $(dpms_pair)) - on, then off again"
                CYCLE=1 ;;
              *)
                CONF=0; VERIFY_AT=$(( now + 30 ))
                log "ACT: screens off (${why:-blank}) - $r, SurfaceFlinger state unknown - checking again in 30 s" ;;
            esac
          fi
          save_screen ;;
        off:*)
          CONF=0
          blank_failed "$r" ;;
        on:ok*)
          SF_OFF=0; CONF=0; ON_FAILS=0; ON_NEXT=0
          if [ "$CYCLE" = "1" ]; then
            CYCLE=0
            blank_failed "panel stayed on after off (cycled)"
            save_screen
          else
          # asleep meanwhile: our ON may have come after the system's OFF
          aw2=1; [ -f "$AWAKEF" ] && read aw2 _ < "$AWAKEF" 2>/dev/null
          if [ "$aw2" = "0" ]; then
            log "screens on raced a sleep - power mode OFF again for the sleeping headset"
            sw_send off && { r2=$(sw_wait 3); SW_PEND=""; log "sfd: off after the race - ${r2:-no reply}"; }
          else
            v=$(sf_check); [ "$v" = unknown ] && [ "$HUNG" = "0" ] && [ "$now" -ge "$SFCHK_NEXT_OK" ] && SFCHK_NEXT_OK=$(( now + 30 ))
            if [ "$v" = "dark" ]; then
              ON_FAILS=$(( ON_FAILS + 1 )); SF_OFF=1; ON_NEXT=$(( now + 2 ))
              log "screens on: switch ok but SurfaceFlinger still Off (#$ON_FAILS)"
            else
              log "ACT: screens on - $r"
            fi
          fi
          save_screen
          fi ;;
        on:*)
          if [ "$CYCLE" = "1" ]; then CYCLE=0; blank_failed "cycle on failed ($r)"; fi
          ON_FAILS=$(( ON_FAILS + 1 ))
          if [ "$ON_FAILS" -ge 2 ]; then ON_NEXT=$(( now + 5 )); else ON_NEXT=$(( now + 2 )); fi
          log "screens on: failed #$ON_FAILS ($r)" ;;
      esac
    elif ! helper_alive; then
      log "sfd: helper died during '$SW_CMD' - restarting it"
      if [ "$SW_CMD" = "off" ]; then blank_failed "helper died"
      else ON_FAILS=$(( ON_FAILS + 1 )); ON_NEXT=$(( now + 2 )); fi
      SW_PEND=""; HUNG=0; SFD_PID=""
    elif [ "$HUNG" = "0" ] && [ $(( now - SW_AT )) -ge 8 ]; then
      HUNG=1; HUNG_SFPID=$SFPID; HUNG_SF_AT=0
      log "sfd: '$SW_CMD' switch hung for 8 s - waiting for it (no new calls, no helper restart)"
      [ "$SW_CMD" = "off" ] && [ "$FAIL_SINCE" = "0" ] && FAIL_SINCE=$now
    elif [ "$HUNG" = "1" ] && [ "$HUNG_SF_AT" -gt 0 ] && [ $(( now - HUNG_SF_AT )) -ge 20 ]; then
      # SurfaceFlinger restarted 20 s ago and the call still has not returned:
      # the old call is gone with it, start the helper fresh
      log "sfd: hung switch did not return 20 s after the SurfaceFlinger restart - restarting the helper"
      stop_helper
      SW_PEND=""; HUNG=0
    fi
  fi

  # ---- act ----
  if [ "$awake" = "1" ] && [ -z "$SW_PEND" ]; then
    if [ "$want" = "1" ]; then
      ON_FAILS=0
      if [ "$CYCLE" = "1" ]; then
        if [ "$BLAME_PAUSE" = "0" ]; then sw_send on || { CYCLE=0; blank_failed "helper could not start"; }
        else CYCLE=0; fi
      elif [ "$SF_OFF" = "0" ] && [ "$BLAME_PAUSE" = "0" ] && [ "$now" -ge "$NEXT_TRY" ]; then
        sw_send off || blank_failed "helper could not start"
      elif [ "$SF_OFF" = "1" ]; then
        # every 60 s, and at once (at most every 5 s) when a DRM node is not Off
        chk=0
        [ "$now" -ge "$VERIFY_AT" ] && chk=1
        if [ "$now" -ge "$DPMS_CHK_AT" ]; then
          case "$(dpms_pair)" in Off/Off|/) ;; *) chk=1; DPMS_CHK_AT=$(( now + 5 )) ;; esac
        fi
        if [ "$chk" = "1" ]; then
          v=$(sf_check); [ "$v" = unknown ] && [ "$HUNG" = "0" ] && [ "$now" -ge "$SFCHK_NEXT_OK" ] && SFCHK_NEXT_OK=$(( now + 30 ))
          case "$v" in
            dark)
              [ "$CONF" = "0" ] && log "blank: SurfaceFlinger confirms Off"
              CONF=1; FAIL_SINCE=0; VERIFY_AT=$(( now + 60 )) ;;
            lit)
              log "blank: screens were turned back on by something else - counts as a failed try"
              SF_OFF=0; CONF=0
              blank_failed "reverted" ;;
            half)
              [ "$CONF" = "1" ] && log "blank: a panel is on again while SurfaceFlinger says Off (DRM $(dpms_pair)) - on, then off again"
              CONF=0; CYCLE=1
              [ "$FAIL_SINCE" = "0" ] && FAIL_SINCE=$now ;;
            *)
              CONF=0; VERIFY_AT=$(( now + 30 ))
              [ "$FAIL_SINCE" = "0" ] && FAIL_SINCE=$now ;;
          esac
          save_screen
        fi
      fi
    elif [ "$want" = "0" ]; then
      CYCLE=0
      if [ "$LAST_WANT" = "1" ]; then FAIL_SINCE=0; save_screen; fi
      if [ "$SF_OFF" = "1" ] && [ "$now" -ge "$ON_NEXT" ]; then
        if [ "$ON_FAILS" -ge 3 ]; then
          log "screens on: failed $ON_FAILS times - sleep + wake so the system powers them on"
          $TO10 input keyevent 223 >/dev/null 2>&1; sleep 1; $TO10 input keyevent 224 >/dev/null 2>&1
          SF_OFF=0; CONF=0; ON_FAILS=0; ON_NEXT=0; save_screen
        else
          sw_send on || { ON_FAILS=$(( ON_FAILS + 1 )); ON_NEXT=$(( now + 2 )); }
        fi
      fi
    fi
  elif [ "$awake" = "1" ] && [ "$want" = "0" ] && { [ "$SF_OFF" = "1" ] || [ "$SW_CMD" = "off" ]; } && [ "$HUNG" = "1" ] && \
       [ $(( now - SW_AT )) -ge 13 ]; then
    # screens must come on but the helper is stuck: sleep + wake, once
    if [ "$HUNG_WK_FOR" != "$SW_AT" ]; then
      log "screens on: helper stuck - sleep + wake so the system powers them on"
      $TO10 input keyevent 223 >/dev/null 2>&1; sleep 1; $TO10 input keyevent 224 >/dev/null 2>&1
      HUNG_WK_FOR=$SW_AT
    fi
  fi
  if [ "$want" = "1" ] || [ "$want" = "0" ]; then LAST_WANT=$want; fi

  # ---- fail-safe sleep: blank wanted, not confirmed dark for 5 min in total
  # within the last 10 min ("unknown" counts as lit) ----
  m=$(( (now / 60) % 10 ))
  if [ "$m" != "$FS_MIN" ]; then eval "FS_B$m=0"; FS_MIN=$m; fi
  if [ "$want" = "1" ] && [ "$awake" = "1" ] && [ "$CONF" != "1" ]; then
    # real seconds since the last pass (a slow pass must not stretch the 5 min)
    dt=$(( now - FS_LAST )); [ "$dt" -lt 1 ] && dt=1; [ "$dt" -gt 30 ] && dt=30
    eval "FS_B$m=\$(( FS_B$m + dt ))"
  fi
  FS_LAST=$now
  fs=$(( FS_B0 + FS_B1 + FS_B2 + FS_B3 + FS_B4 + FS_B5 + FS_B6 + FS_B7 + FS_B8 + FS_B9 ))
  if [ "$FAILSLEEP" = "1" ] && [ "$fs" -ge 300 ] && [ "$SLEEP_PENDING" = "0" ] && [ "$awake" = "1" ]; then
    log "fail-safe: screens not confirmed off for ${fs}s in the last 10 min - sleeping (failsleep=1)"
    FS_B0=0; FS_B1=0; FS_B2=0; FS_B3=0; FS_B4=0; FS_B5=0; FS_B6=0; FS_B7=0; FS_B8=0; FS_B9=0
    if [ "$body" = "0" ]; then go_sleep "fail-safe: blank failing" failsafe
    else go_sleep "fail-safe: blank failing (worn, no eyes)" failsafe; fi
  elif [ "$FAILSLEEP" = "0" ] && [ "$fs" -ge 300 ] && [ "$FS_LOGGED" = "0" ]; then
    FS_LOGGED=1
    log "fail-safe: screens not confirmed off for 5 min - failsleep=0, only the normal timer applies"
  fi
  [ "$fs" = "0" ] && FS_LOGGED=0

  # ---- stock watchdog: off head, awake, module timer ----
  if [ "$body" = "0" ] && [ "$DOFF_EFF" != "sleep" ] && [ "$awake" = "1" ]; then
    doff_watchdog
  fi
  sync_doff

  tick=$(( tick + 1 ))
  if [ $(( tick % 60 )) -eq 0 ]; then
    log "health: load=$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null) awake=$awake body=$body eyes=$present screens_off=$SF_OFF confirmed=$CONF fails=$FAILS strikes=$STRIKES helper=${SFD_PID:-none}"
    if ! kill -0 "$SYSLOG_PID" 2>/dev/null; then log "watch: system log capture exited - restarting"; start_syslog; fi
    rotate_log
    # helper reply file: keep it small (only while nothing is pending)
    if [ -z "$SW_PEND" ] && [ "$(wc -c < "$SFOUT" 2>/dev/null)" -gt 65536 ]; then : > "$SFOUT"; fi
    sync
  fi
  if [ $(( tick % 15 )) -eq 0 ]; then
    log "status: mode=$MODE eff=$DOFF_EFF present=$present idle=${idle}s body=$body off=${offt}s awake=$awake want=$want screens_off=$SF_OFF confirmed=$CONF lit_s=$fs sleep_pending=$SLEEP_PENDING"
  fi
  sleep 1
done

cleanup
