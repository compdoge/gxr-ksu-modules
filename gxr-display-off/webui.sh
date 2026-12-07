#!/system/bin/sh
# gxr-display-off - helper for the module WebUI (webroot/index.html).
#
# The KernelSU Manager invokes this as root. It validates its arguments, reads
# and writes the module's option files, restarts / pauses / resumes the watcher
# and exports the logs. Output is machine-readable: one "key=value" per line
# (the page parses it). Untrusted input is never echoed back.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off
LOGDIR=/data/adb/gxr-display-off/logs
LOG=$LOGDIR/watch.log
STATE=/data/local/tmp/gxr-display-off.state
BODY=/data/local/tmp/gxr-display-off.body
DOFFKEY=doff_screen_timeout_ms
SCRF=/data/local/tmp/gxr-display-off.screen
AWAKEF=/data/local/tmp/gxr-display-off.awake
PIDF=/data/local/tmp/gxr-display-off.pid
PAUSED="$MODDIR/paused"

# Same parsing as watch.sh: whitespace / CR stripped.
# numz: a state-file number (digits, at most 9, leading zeros dropped) or empty
numz() { case "$1" in ''|*[!0-9]*|??????????*) echo "" ;; *) v=${1#"${1%%[!0]*}"}; echo "${v:-0}" ;; esac; }
# Leading zeros of a number are dropped ("08" is invalid octal in busybox ash).
readval() { [ -f "$MODDIR/$1" ] && tr -d ' \t\r\n' < "$MODDIR/$1" 2>/dev/null | sed 's/^0*\([0-9]\)/\1/'; }
# Monotonic seconds: the watcher's state files use /proc/uptime, not the clock.
mono() { read u _ < /proc/uptime; echo "${u%%.*}"; }
stopped_marker() { [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; }

# start_watcher: (re)start through supervise.sh, detached, and return at once
# (a restart can take ~10 s; the page shows the result through `status`).
start_watcher() {
  setsid sh "$MODDIR/supervise.sh" </dev/null >/dev/null 2>&1 &
  if stopped_marker; then echo "blocked=1"; else echo "starting=1"; fi
}

watcher_pid() {
  p=$(cat "$PIDF" 2>/dev/null)
  # the pid must still be our watcher (a stale pid file can name a reused pid)
  if [ -n "$p" ] && grep -q watch.sh "/proc/$p/cmdline" 2>/dev/null; then echo "$p"; fi
}

# strength <mode>: sleep 2 > displayoff 1 > off 0 (priority rule: take-off must
# be at least as strong as eye loss).
strength() { case "$1" in sleep) echo 2 ;; displayoff) echo 1 ;; *) echo 0 ;; esac; }

# read_doff: the saved take-off choice (default sleep; v0.3.0 dev values mapped).
read_doff() {
  v=$(readval doff)
  case "$v" in
    sleep|displayoff|off) echo "$v" ;;
    never) echo off ;;
    *) echo sleep ;;
  esac
}

# Off-head timers, minutes. offsleep (Blank screens): 1-1440, default 30.
# onsleep (screens stay on): 1-30, default 5. With the developer option
# timerunlock=1 both may be 0 (= never) and onsleep may go up to 1440.
read_unlock() { [ "$(readval timerunlock)" = "1" ] && echo 1 || echo 0; }
read_offsleep() {
  v=$(readval offsleep); case "$v" in ''|*[!0-9]*) v=30 ;; esac
  if [ "$v" -lt 1 ] && [ "$(read_unlock)" = "0" ]; then v=30; fi
  [ "$v" -gt 1440 ] && v=1440
  echo "$v"
}
offsleep_ok() {
  case "$1" in ''|*[!0-9]*|?????*) return 1 ;; esac
  [ "$1" -le 1440 ] || return 1
  [ "$1" -ge 1 ] || [ "$2" = "1" ]
}
read_onsleep() {
  v=$(readval onsleep); case "$v" in ''|*[!0-9]*) v=5 ;; esac
  if [ "$(read_unlock)" = "1" ]; then
    [ "$v" -gt 1440 ] && v=1440
  else
    [ "$v" -lt 1 ] && v=5
    [ "$v" -gt 30 ] && v=30
  fi
  echo "$v"
}
# onsleep_ok <value> <unlock 0|1>: valid for that lock state?
onsleep_ok() {
  case "$1" in ''|*[!0-9]*|?????*) return 1 ;; esac
  if [ "$2" = "1" ]; then [ "$1" -le 1440 ]; else [ "$1" -ge 1 ] && [ "$1" -le 30 ]; fi
}

# Take-off (doff) state, printed as key=value lines:
#   doff      = saved choice (sleep / displayoff / off)
#   doff_ctl  = "held" when the module has set Settings.System
#               doff_screen_timeout_ms (0 = no stock take-off sleep, N = stock
#               sleeps N ms after take-off), otherwise "stock" (deleted)
#   doff_ms   = the current value ("null" when deleted)
doff_kv() {
  echo "doff=$(read_doff)"
  if command -v timeout >/dev/null 2>&1; then k=$(timeout 5 settings get system "$DOFFKEY" 2>/dev/null)
  else k=$(settings get system "$DOFFKEY" 2>/dev/null); fi
  case "$k" in
    ''|null) echo "doff_ctl=stock" ;;
    *) echo "doff_ctl=held" ;;
  esac
  echo "doff_ms=${k:-null}"
}

# Screen restore is shared with the supervisor (power mode ON, only if the
# module left the screens off and the headset is awake):
#   sh supervise.sh --restore [all]  -> screens=on|failed|asleep|untouched

case "$1" in
  status)
    m=$(readval mode); case "$m" in sleep|displayoff|off) ;; *) m=sleep ;; esac
    d=$(readval delay); case "$d" in ''|*[!0-9]*|??????*) d=90 ;; esac
    [ "$d" -lt 15 ] && d=15; [ "$d" -gt 600 ] && d=600

    body=""
    if [ -f "$BODY" ]; then read body bsince < "$BODY" 2>/dev/null; fi
    bsince=$(numz "$bsince")
    case "$body" in
      1) bodys=on ;;
      0) bodys=off ;;
      *) bodys=unknown ;;
    esac

    present=""
    if [ -f "$STATE" ]; then read present since < "$STATE" 2>/dev/null; fi
    since=$(numz "$since")
    case "$present" in
      1) eye=eyes ;;
      0) eye=no-eyes ;;
      *) eye=unknown ;;
    esac

    # Screens: the watcher's record ("<off_by_us> <confirmed> <failing_since>
    # <strikes> <paused>") and the awake state from PowerManagerService lines.
    so=0; sc=0; sf=0; sk=0; sp=0
    [ -f "$SCRF" ] && read so sc sf sk sp < "$SCRF" 2>/dev/null
    aw=1; [ -f "$AWAKEF" ] && read aw _ < "$AWAKEF" 2>/dev/null
    now=$(mono)
    sf=$(numz "$sf"); [ -n "$sf" ] || sf=0
    # no watcher and no supervisor: the saved body / eye state is stale
    if [ -z "$(watcher_pid)" ] && ! pgrep -f "$MODDIR/supervise.sh --loop" >/dev/null 2>&1; then
      bodys=unknown; eye=unknown; present=""; body=""
    fi
    if [ "$aw" = "0" ]; then panel=asleep
    elif [ "$so" = "1" ] && [ "$sc" = "1" ]; then panel=blanked
    elif [ "$sf" -gt 0 ] && [ -n "$(watcher_pid)" ]; then panel=failing
    elif [ "$so" = "1" ]; then panel=blanking
    else panel=on; fi
    failing=0; [ "$panel" = "failing" ] && failing=$(( now - sf ))
    [ "$failing" -lt 0 ] && failing=0
    idle=0
    if [ "$present" = "0" ] && [ -n "$since" ]; then
      idle=$(( now - since )); [ "$idle" -lt 0 ] && idle=0
    fi
    rem=$(( d - idle )); [ "$rem" -lt 0 ] && rem=0
    offidle=0
    if [ "$body" = "0" ] && [ -n "$bsince" ]; then
      offidle=$(( now - bsince )); [ "$offidle" -lt 0 ] && offidle=0
    fi

    echo "mode=$m"
    echo "delay=$d"
    doff_kv
    echo "anypair=$( [ "$(readval anypair)" = "1" ] && echo 1 || echo 0 )"
    dd=$(readval doffdelay); case "$dd" in ''|*[!0-9]*|??????*) dd=1 ;; esac
    [ "$dd" -gt 60 ] && dd=60
    echo "doffdelay=$dd"
    echo "offsleep=$(read_offsleep)"
    echo "failsleep=$( [ "$(readval failsleep)" = "0" ] && echo 0 || echo 1 )"
    echo "failing=$failing"
    echo "strikes=${sk:-0}"
    echo "blamepause=${sp:-0}"
    echo "onsleep=$(read_onsleep)"
    echo "timerunlock=$(read_unlock)"
    echo "body=$bodys"
    echo "offidle=$offidle"
    echo "paused=$([ -f "$PAUSED" ] && echo 1 || echo 0)"
    echo "blocked=$(stopped_marker && echo 1 || echo 0)"
    echo "supervisor=$(pgrep -f "$MODDIR/supervise.sh --loop" >/dev/null 2>&1 && echo 1 || echo 0)"
    echo "pid=$(watcher_pid)"
    echo "eye=$eye"
    echo "idle=$idle"
    echo "remaining=$rem"
    echo "panel=$panel"
    echo "tail=$(tail -n 12 "$LOG" 2>/dev/null | tr '\n' '~')"
    ;;
  set)
    # set <mode> <delay> <esd> [<doff sleep|displayoff|off> [confirm-never]]
    # (<esd> is a v1.x leftover: still required for old callers, ignored)
    # Priority rule: doff must be at least as strong as mode
    # (sleep > displayoff > off); a weaker explicit doff is refused. When doff
    # is omitted (older callers) the saved one is kept, raised to `mode` if it
    # is weaker. An explicit doff "off" means nothing ever sleeps or blanks, so
    # it is refused unless the literal token confirm-never follows it (the WebUI
    # sends it only after its warning dialog). Applies live: no reboot.
    # Optional trailing timers in the same call:
    #   offsleep=<1-1440>  Blank screens: minutes off head before sleeping
    #                      (0 = never only when timerunlock=1)
    #   onsleep=<1-30>     Screens stay on: minutes off head before sleeping
    #                      (0-1440 only when timerunlock=1)
    MODE="$2"; DELAY="$3"; ESDV="$4"; DOFFV=""; CONF=""
    OFFS=""; HAVE_OFFS=0; ONS=""; HAVE_ONS=0
    if [ $# -ge 4 ]; then shift 4; else set --; fi
    for a in "$@"; do
      case "$a" in
        sleep|displayoff|off) DOFFV=$a ;;
        confirm-never) CONF=$a ;;
        offsleep=*) OFFS=${a#offsleep=}; HAVE_OFFS=1 ;;
        onsleep=*) ONS=${a#onsleep=}; HAVE_ONS=1 ;;
        *) echo "error=unexpected argument"; exit 2 ;;
      esac
    done
    if [ "$HAVE_OFFS" = "1" ] && ! offsleep_ok "$OFFS" "$(read_unlock)"; then
      echo "error=invalid offsleep (1-1440 min; 0 only when unlocked)"; exit 2
    fi
    if [ "$HAVE_ONS" = "1" ] && ! onsleep_ok "$ONS" "$(read_unlock)"; then
      echo "error=invalid onsleep (1-30 min unless unlocked)"; exit 2
    fi
    case "$MODE" in sleep|displayoff|off) ;; *) echo "error=invalid mode"; exit 2 ;; esac
    case "$DELAY" in ''|*[!0-9]*|????*) echo "error=invalid delay"; exit 2 ;; esac
    if [ "$DELAY" -lt 15 ] || [ "$DELAY" -gt 600 ]; then echo "error=invalid delay"; exit 2; fi
    case "$ESDV" in 0|1) ;; *) echo "error=invalid esd"; exit 2 ;; esac
    # With the Advanced unlock (anypair file = 1) any pair is accepted; the
    # confirm-never token is then needed only when BOTH are off.
    AP=$(readval anypair); [ "$AP" = "1" ] || AP=0
    if [ -z "$DOFFV" ]; then
      DOFFV=$(read_doff)
      if [ "$AP" = "0" ] && [ "$(strength "$DOFFV")" -lt "$(strength "$MODE")" ]; then DOFFV=$MODE; fi
    else
      case "$DOFFV" in sleep|displayoff|off) ;; *) echo "error=invalid doff"; exit 2 ;; esac
      if [ "$AP" = "0" ] && [ "$(strength "$DOFFV")" -lt "$(strength "$MODE")" ]; then
        echo "error=take-off must be at least as strong as eye loss (sleep > displayoff > off)"; exit 2
      fi
    fi
    # Checked after DOFFV is resolved, so an omitted take-off (kept as "off")
    # cannot slip through either.
    if [ "$DOFFV" = "off" ] && [ "$MODE" = "off" ] && [ "$CONF" != "confirm-never" ]; then
      echo "error=eye loss and take-off both off needs the confirm-never token"; exit 2
    fi
    printf '%s\n' "$MODE" > "$MODDIR/mode"
    printf '%s\n' "$DELAY" > "$MODDIR/delay"
    rm -f "$MODDIR/esd" "$MODDIR/settle" 2>/dev/null
    printf '%s\n' "$DOFFV" > "$MODDIR/doff"
    [ "$HAVE_OFFS" = "1" ] && printf '%s\n' "$OFFS" > "$MODDIR/offsleep"
    [ "$HAVE_ONS" = "1" ] && printf '%s\n' "$ONS" > "$MODDIR/onsleep"
    # Applying a setting means it should run: clear a pause and (re)start.
    rm -f "$PAUSED" 2>/dev/null
    echo "ok=1"
    start_watcher
    doff_kv
    ;;
  opt|anypair)
    # Developer options, also usable over ADB:
    #   opt <name>=<value> [<name>=<value> ...]
    #     doffdelay=0-60   seconds off head before Blank screens (default 1)
    #     failsleep=0|1    sleep after 5 min when the screens cannot be turned
    #                      off (default 1; 0 = only the normal timer)
    #     anypair=0|1      allow any eye-loss / take-off pair (default 0)
    #     offsleep=1-1440  Blank screens: minutes off head before sleeping (default 30)
    #     onsleep=1-30     Screens stay on: minutes off head before sleeping (default 5)
    #     timerunlock=0|1  allow 0 (= never) for both timers and onsleep up to 1440; turning it ON needs
    #                      the literal token accept-burnin (the WebUI sends it
    #                      only after its disclaimer dialog)
    # Every pair is validated before anything is written; then the watcher is
    # restarted once (unless paused). Turning anypair off clamps the saved
    # take-off up to the eye setting again (the priority rule); turning
    # timerunlock off pulls the timers back into their locked ranges.
    # `anypair <0|1>` is kept as a short form of `opt anypair=<0|1>`.
    if [ "$1" = "anypair" ]; then set -- opt "anypair=$2"; fi
    shift
    [ $# -gt 0 ] || { echo "error=usage: opt doffdelay=0-60 failsleep=0|1 anypair=0|1 offsleep=1-1440 onsleep=1-30 timerunlock=0|1 [accept-burnin]"; exit 2; }
    ACCEPT=0; NEWUNLOCK=$(read_unlock)
    for kv in "$@"; do
      [ "$kv" = "accept-burnin" ] && { ACCEPT=1; continue; }
      k=${kv%%=*}; v=${kv#*=}
      [ "$k" = "timerunlock" ] && NEWUNLOCK=$v
    done
    for kv in "$@"; do
      [ "$kv" = "accept-burnin" ] && continue
      k=${kv%%=*}; v=${kv#*=}
      [ "$k" != "$kv" ] || { echo "error=expected name=value"; exit 2; }
      case "$k" in
        failsleep|anypair) case "$v" in 0|1) ;; *) echo "error=invalid $k"; exit 2 ;; esac ;;
        timerunlock)
          case "$v" in 0|1) ;; *) echo "error=invalid timerunlock"; exit 2 ;; esac
          if [ "$v" = "1" ] && [ "$(read_unlock)" = "0" ] && [ "$ACCEPT" != "1" ]; then
            echo "error=timerunlock=1 needs the accept-burnin token"; exit 2
          fi
          ;;
        doffdelay)
          case "$v" in ''|*[!0-9]*|???*) echo "error=invalid doffdelay"; exit 2 ;; esac
          [ "$v" -le 60 ] || { echo "error=invalid doffdelay"; exit 2; }
          ;;
        offsleep)
          offsleep_ok "$v" "$NEWUNLOCK" || { echo "error=invalid offsleep (1-1440 min; 0 only when unlocked)"; exit 2; }
          ;;
        onsleep)
          onsleep_ok "$v" "$NEWUNLOCK" || { echo "error=invalid onsleep (1-30 min unless unlocked)"; exit 2; }
          ;;
        *) echo "error=unknown option"; exit 2 ;;
      esac
    done
    for kv in "$@"; do
      [ "$kv" = "accept-burnin" ] && continue
      k=${kv%%=*}; v=${kv#*=}
      case "$k" in
        doffdelay|offsleep|onsleep) printf '%s\n' "$v" > "$MODDIR/$k" ;;
        failsleep)
          if [ "$v" = "0" ]; then printf '0\n' > "$MODDIR/failsleep"; else rm -f "$MODDIR/failsleep" 2>/dev/null; fi
          ;;
        timerunlock)
          if [ "$v" = "1" ]; then printf '1\n' > "$MODDIR/timerunlock"; else rm -f "$MODDIR/timerunlock" 2>/dev/null; fi
          ;;
        anypair)
          if [ "$v" = "1" ]; then
            printf '1\n' > "$MODDIR/anypair"
          else
            rm -f "$MODDIR/anypair" 2>/dev/null
            m=$(readval mode); case "$m" in sleep|displayoff|off) ;; *) m=sleep ;; esac
            df=$(read_doff)
            if [ "$(strength "$df")" -lt "$(strength "$m")" ]; then printf '%s\n' "$m" > "$MODDIR/doff"; fi
          fi
          ;;
      esac
    done
    # Locked again: keep the saved timers inside their locked ranges.
    if [ "$(read_unlock)" = "0" ]; then
      [ -f "$MODDIR/onsleep" ] && printf '%s\n' "$(read_onsleep)" > "$MODDIR/onsleep"
      [ -f "$MODDIR/offsleep" ] && printf '%s\n' "$(read_offsleep)" > "$MODDIR/offsleep"
    fi
    echo "ok=1"
    if [ -f "$PAUSED" ]; then echo "paused=1"; else start_watcher; fi
    doff_kv
    ;;
  pause)
    # The marker first (so a start in progress does not start a new watcher),
    # then every supervisor (a start in progress included; killing watch.sh
    # alone would just make it respawn), then the watcher; wait for its own
    # cleanup, then restore the displays and hand stock behaviour back.
    : > "$PAUSED"
    # leave the Manager app's cgroup first: if the Manager is closed mid-pause,
    # Android kills that group, and a pause cut off after the supervisor kill
    # would leave the watcher running unsupervised (see supervise.sh)
    for f in /sys/fs/cgroup/cgroup.procs /dev/cpuset/cgroup.procs /dev/cpuctl/cgroup.procs \
             /acct/cgroup.procs /dev/cg2_bpf/cgroup.procs; do
      [ -w "$f" ] && echo "$$" > "$f" 2>/dev/null
    done
    pkill -f "$MODDIR/supervise.sh" 2>/dev/null
    sleep 1
    pkill -f "$MODDIR/watch.sh" 2>/dev/null
    i=0
    while [ "$i" -lt 20 ] && pgrep -f "$MODDIR/watch.sh" >/dev/null 2>&1; do sleep 0.5; i=$((i + 1)); done
    rm -rf /data/local/tmp/gxr-display-off.lock 2>/dev/null
    sh "$MODDIR/supervise.sh" --restore all
    # The saved body / eye state goes stale while paused.
    rm -f "$STATE" "$BODY" "$STATE.unknown" "$AWAKEF" 2>/dev/null
    echo "ok=1"
    echo "paused=1"
    ;;
  resume)
    rm -f "$PAUSED" 2>/dev/null
    echo "ok=1"
    echo "paused=0"
    start_watcher
    ;;
  restore)
    # One-shot: screens on now (power mode ON, only if the module left them
    # off and the headset is awake). Does not change the mode or stop the
    # watcher: a running watcher turns them off again if a blank is wanted.
    echo "ok=1"
    sh "$MODDIR/supervise.sh" --restore
    echo "running=$([ -n "$(watcher_pid)" ] && echo 1 || echo 0)"
    ;;
  exportlog)
    # Copy the logs where the user can reach them (Downloads on internal
    # storage), overwriting the previous copy. Uses `cat >` so it does not
    # depend on cp being allowed to write to /sdcard.
    # Everything in the persistent log folder (watch.log*, system.log*) plus a
    # fresh `dumpsys power` snapshot goes to Download/gxr-display-off-logs/.
    DST=/sdcard/Download/gxr-display-off-logs
    mkdir -p "$DST" 2>/dev/null
    sync
    n=0
    for src in "$LOGDIR"/*; do
      [ -f "$src" ] || continue
      cat "$src" > "$DST/${src##*/}.txt" 2>/dev/null && n=$(( n + 1 ))
    done
    dumpsys power > "$DST/dumpsys-power.txt" 2>/dev/null && n=$(( n + 1 ))
    echo "ok=$n"
    echo "dir=$DST"
    ;;
  *)
    echo "error=usage: status | set <mode sleep|displayoff|off> <delay 15-600> <esd 0|1> [<doff sleep|displayoff|off>] [confirm-never] [offsleep=1-1440] [onsleep=1-30] | opt <name>=<value>... (doffdelay=0-60 failsleep=0|1 anypair=0|1 offsleep=1-1440 onsleep=1-30 timerunlock=0|1 [accept-burnin]) | pause | resume | restore | exportlog"
    exit 2
    ;;
esac
