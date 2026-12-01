#!/system/bin/sh
# gxr-display-off - helper for the module WebUI (webroot/index.html).
#
# The KernelSU Manager invokes this as root. It validates its arguments, reads
# and writes the module's option files, restarts / pauses / resumes the watcher
# and exports the logs. Output is machine-readable: one "key=value" per line
# (the page parses it). Untrusted input is never echoed back.
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off
LOG=/data/local/tmp/gxr-display-off.log
STATE=/data/local/tmp/gxr-display-off.state
BODY=/data/local/tmp/gxr-display-off.body
DOFFKEY=doff_screen_timeout_ms
PANEL=/data/local/tmp/gxr-display-off.panel
PIDF=/data/local/tmp/gxr-display-off.pid
PAUSED="$MODDIR/paused"

LEFT=/sys/kernel/debug/dri/0/DSI-1/tx_cmd
RIGHT=/sys/kernel/debug/dri/1/DSI-2/tx_cmd
ESD_L=/sys/devices/virtual/lcd/panel/esd_check
ESD_R=/sys/devices/virtual/lcd/panel1/esd_check
ON="0x39 0x01 0x00 0x00 0x00 0x00 0x01 0x29"

readval() { [ -f "$MODDIR/$1" ] && cat "$MODDIR/$1" 2>/dev/null; }

watcher_pid() {
  p=$(cat "$PIDF" 2>/dev/null)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then echo "$p"; fi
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

# Screens-stay-on (take-off "off") sleep timer, minutes. Default 5, locked to
# 1-30 unless the developer option timerunlock=1 (then 0 = never .. 1440).
read_unlock() { [ "$(readval timerunlock)" = "1" ] && echo 1 || echo 0; }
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
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  if [ "$2" = "1" ]; then [ "$1" -le 1440 ]; else [ "$1" -ge 1 ] && [ "$1" -le 30 ]; fi
}

# Take-off (doff) state, printed as key=value lines:
#   doff      = saved choice (sleep / displayoff / off)
#   doff_ctl  = "held" when the stock take-off sleep is switched off right now
#               (Settings.System doff_screen_timeout_ms <= 0, set live by the
#               watcher), otherwise "stock"
doff_kv() {
  echo "doff=$(read_doff)"
  k=$(settings get system "$DOFFKEY" 2>/dev/null)
  case "$k" in
    0|-*) echo "doff_ctl=held" ;;
    *) echo "doff_ctl=stock" ;;
  esac
}

case "$1" in
  status)
    m=$(readval mode); case "$m" in sleep|displayoff|off) ;; *) m=displayoff ;; esac
    d=$(readval delay); case "$d" in ''|*[!0-9]*) d=90 ;; esac
    e=$(readval esd); [ "$e" = "1" ] || e=0

    body=""
    if [ -f "$BODY" ]; then read body bsince < "$BODY" 2>/dev/null; fi
    case "$body" in
      1) bodys=on ;;
      0) bodys=off ;;
      *) bodys=unknown ;;
    esac

    present=""
    if [ -f "$STATE" ]; then read present since < "$STATE" 2>/dev/null; fi
    case "$present" in
      1) eye=eyes ;;
      0) eye=no-eyes ;;
      *) eye=unknown ;;
    esac

    bl=""
    [ -f "$PANEL" ] && bl=$(cat "$PANEL" 2>/dev/null)
    if [ "$bl" = "1" ]; then panel=blanked; else panel=on; fi

    now=$(date +%s)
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
    echo "esd=$e"
    doff_kv
    echo "anypair=$( [ "$(readval anypair)" = "1" ] && echo 1 || echo 0 )"
    dd=$(readval doffdelay); case "$dd" in ''|*[!0-9]*) dd=1 ;; esac
    echo "doffdelay=$dd"
    os=$(readval offsleep); case "$os" in ''|*[!0-9]*) os=0 ;; esac
    echo "offsleep=$os"
    echo "onsleep=$(read_onsleep)"
    echo "timerunlock=$(read_unlock)"
    echo "body=$bodys"
    echo "offidle=$offidle"
    echo "paused=$([ -f "$PAUSED" ] && echo 1 || echo 0)"
    echo "pid=$(watcher_pid)"
    echo "eye=$eye"
    echo "idle=$idle"
    echo "remaining=$rem"
    echo "panel=$panel"
    echo "tail=$(tail -n 12 "$LOG" 2>/dev/null | tr '\n' '~')"
    ;;
  set)
    # set <mode> <delay> <esd> [<doff sleep|displayoff|off> [confirm-never]]
    # Priority rule: doff must be at least as strong as mode
    # (sleep > displayoff > off); a weaker explicit doff is refused. When doff
    # is omitted (older callers) the saved one is kept, raised to `mode` if it
    # is weaker. An explicit doff "off" means nothing ever sleeps or blanks, so
    # it is refused unless the literal token confirm-never follows it (the WebUI
    # sends it only after its warning dialog). Applies live: no reboot.
    # Optional trailing timers in the same call:
    #   offsleep=<0-1440>  Blank screens: minutes off head before sleeping (0 = never)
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
    if [ "$HAVE_OFFS" = "1" ]; then
      case "$OFFS" in ''|*[!0-9]*) echo "error=invalid offsleep"; exit 2 ;; esac
      [ "$OFFS" -le 1440 ] || { echo "error=invalid offsleep"; exit 2; }
    fi
    if [ "$HAVE_ONS" = "1" ] && ! onsleep_ok "$ONS" "$(read_unlock)"; then
      echo "error=invalid onsleep (1-30 min unless unlocked)"; exit 2
    fi
    case "$MODE" in sleep|displayoff|off) ;; *) echo "error=invalid mode"; exit 2 ;; esac
    case "$DELAY" in ''|*[!0-9]*) echo "error=invalid delay"; exit 2 ;; esac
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
    printf '%s\n' "$ESDV" > "$MODDIR/esd"
    printf '%s\n' "$DOFFV" > "$MODDIR/doff"
    [ "$HAVE_OFFS" = "1" ] && printf '%s\n' "$OFFS" > "$MODDIR/offsleep"
    [ "$HAVE_ONS" = "1" ] && printf '%s\n' "$ONS" > "$MODDIR/onsleep"
    # Applying a setting means it should run: clear a pause and (re)start.
    rm -f "$PAUSED" 2>/dev/null
    sh "$MODDIR/supervise.sh" >/dev/null 2>&1
    sleep 1
    echo "ok=1"
    echo "pid=$(watcher_pid)"
    doff_kv
    ;;
  opt|anypair)
    # Developer options, also usable over ADB:
    #   opt <name>=<value> [<name>=<value> ...]
    #     esd=0|1          ESD guard while blanked (default 0)
    #     doffdelay=0-60   seconds off head before Display off blanks (default 1)
    #     anypair=0|1      allow any eye-loss / take-off pair (default 0)
    #     offsleep=0-1440  Blank screens: minutes off head before sleeping (0 = never, default)
    #     onsleep=1-30     Screens stay on: minutes off head before sleeping (default 5)
    #     timerunlock=0|1  allow onsleep 0 (= never) .. 1440; turning it ON needs
    #                      the literal token accept-burnin (the WebUI sends it
    #                      only after its disclaimer dialog)
    # Every pair is validated before anything is written; then the watcher is
    # restarted once (unless paused). Turning anypair off clamps the saved
    # take-off up to the eye setting again (the priority rule); turning
    # timerunlock off pulls onsleep back into 1-30.
    # `anypair <0|1>` is kept as a short form of `opt anypair=<0|1>`.
    if [ "$1" = "anypair" ]; then set -- opt "anypair=$2"; fi
    shift
    [ $# -gt 0 ] || { echo "error=usage: opt esd=0|1 doffdelay=0-60 anypair=0|1 offsleep=0-1440 onsleep=1-30 timerunlock=0|1 [accept-burnin]"; exit 2; }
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
        esd|anypair) case "$v" in 0|1) ;; *) echo "error=invalid $k"; exit 2 ;; esac ;;
        timerunlock)
          case "$v" in 0|1) ;; *) echo "error=invalid timerunlock"; exit 2 ;; esac
          if [ "$v" = "1" ] && [ "$(read_unlock)" = "0" ] && [ "$ACCEPT" != "1" ]; then
            echo "error=timerunlock=1 needs the accept-burnin token"; exit 2
          fi
          ;;
        doffdelay)
          case "$v" in ''|*[!0-9]*) echo "error=invalid doffdelay"; exit 2 ;; esac
          [ "$v" -le 60 ] || { echo "error=invalid doffdelay"; exit 2; }
          ;;
        offsleep)
          case "$v" in ''|*[!0-9]*) echo "error=invalid offsleep"; exit 2 ;; esac
          [ "$v" -le 1440 ] || { echo "error=invalid offsleep"; exit 2; }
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
        esd|doffdelay|offsleep|onsleep) printf '%s\n' "$v" > "$MODDIR/$k" ;;
        timerunlock)
          if [ "$v" = "1" ]; then printf '1\n' > "$MODDIR/timerunlock"; else rm -f "$MODDIR/timerunlock" 2>/dev/null; fi
          ;;
        anypair)
          if [ "$v" = "1" ]; then
            printf '1\n' > "$MODDIR/anypair"
          else
            rm -f "$MODDIR/anypair" 2>/dev/null
            m=$(readval mode); case "$m" in sleep|displayoff|off) ;; *) m=displayoff ;; esac
            df=$(read_doff)
            if [ "$(strength "$df")" -lt "$(strength "$m")" ]; then printf '%s\n' "$m" > "$MODDIR/doff"; fi
          fi
          ;;
      esac
    done
    # Locked again: keep the saved screens-on timer inside 1-30.
    if [ "$(read_unlock)" = "0" ] && [ -f "$MODDIR/onsleep" ]; then
      printf '%s\n' "$(read_onsleep)" > "$MODDIR/onsleep"
    fi
    if [ ! -f "$PAUSED" ]; then sh "$MODDIR/supervise.sh" >/dev/null 2>&1; sleep 1; fi
    echo "ok=1"
    echo "pid=$(watcher_pid)"
    doff_kv
    ;;
  pause)
    # Stop the supervisor first (killing watch.sh alone would just make it
    # respawn), then the watcher, and restore the displays.
    pkill -f "$MODDIR/supervise.sh --loop" 2>/dev/null
    sleep 1
    pkill -f "$MODDIR/watch.sh" 2>/dev/null
    sleep 1
    echo "$ON" > "$LEFT" 2>/dev/null
    echo "$ON" > "$RIGHT" 2>/dev/null
    echo 1 > "$ESD_L" 2>/dev/null
    echo 1 > "$ESD_R" 2>/dev/null
    printf '0\n' > "$PANEL" 2>/dev/null
    # While paused the stock take-off sleep and eye-sleep are back in charge.
    settings delete system "$DOFFKEY" >/dev/null 2>&1
    setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
    : > "$PAUSED"
    echo "ok=1"
    echo "paused=1"
    ;;
  resume)
    rm -f "$PAUSED" 2>/dev/null
    sh "$MODDIR/supervise.sh" >/dev/null 2>&1
    sleep 1
    echo "ok=1"
    echo "paused=0"
    echo "pid=$(watcher_pid)"
    ;;
  restore)
    # One-shot: unblank both panels now. Does not change the mode or stop the
    # watcher (the watcher would restore again on the next present event).
    echo "$ON" > "$LEFT" 2>/dev/null
    echo "$ON" > "$RIGHT" 2>/dev/null
    echo 1 > "$ESD_L" 2>/dev/null
    echo 1 > "$ESD_R" 2>/dev/null
    printf '0\n' > "$PANEL" 2>/dev/null
    echo "ok=1"
    echo "panel=on"
    ;;
  exportlog)
    # Copy the logs where the user can reach them (Downloads on internal
    # storage), overwriting the previous copy. Uses `cat >` so it does not
    # depend on cp being allowed to write to /sdcard.
    DST=/sdcard/Download
    mkdir -p "$DST" 2>/dev/null
    n=0
    for pair in "gxr-display-off-log.txt:$LOG" "gxr-display-off-log-previous.txt:$LOG.1"; do
      out="${pair%%:*}"; src="${pair#*:}"
      if [ -f "$src" ]; then cat "$src" > "$DST/$out" 2>/dev/null && n=$(( n + 1 )); fi
    done
    echo "ok=$n"
    echo "dir=$DST"
    ;;
  *)
    echo "error=usage: status | set <mode sleep|displayoff|off> <delay 15-600> <esd 0|1> [<doff sleep|displayoff|off>] [confirm-never] [offsleep=0-1440] [onsleep=1-30] | opt <name>=<value>... (esd=0|1 doffdelay=0-60 anypair=0|1 offsleep=0-1440 onsleep=1-30 timerunlock=0|1 [accept-burnin]) | pause | resume | restore | exportlog"
    exit 2
    ;;
esac
