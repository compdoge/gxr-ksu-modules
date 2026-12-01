#!/system/bin/sh
# gxr-display-off - the root daemon.
#
# While the module is enabled this daemon OWNS two behaviours:
#
#   1. Eye loss (`mode`, `delay`): it suppresses the stock SystemUI eye-sleep
#      while it runs (setprop debug.ix.sysui.eyes_monitor.enabled false; set back
#      to true when it stops or is paused) and, after `delay` seconds without eyes, sleeps
#      (`sleep`), blanks both panels (`displayoff`) or does nothing (`off`).
#
#   2. Take-off / proximity (`doff`):
#        `sleep` (default) = stock: the system sleeps ~100 ms after take-off and
#                  wakes on put-on. The module leaves it alone (setting deleted).
#        `displayoff` / `off`: the stock take-off sleep is switched off LIVE with
#                  `settings put system doff_screen_timeout_ms 0`; this daemon
#                  then blanks both panels DOFF_DELAY s after take-off
#                  (`displayoff`) or does nothing (`off`), and restores the
#                  panels on put-on. The stock put-on wake (XR_DON) is kept.
#      PowerManagerService observes that setting and re-reads it at once
#      (updateSettingsLocked -> mXrDoffTimeoutMs; <= 0 cancels the doff sleep),
#      and keeps the off-body sensor armed, so mXrDonDetected keeps tracking and
#      the stock put-on wake still fires (see
#      02-Headset-Research/gxr-doff-livepatch-20261130/REPORT.md). No reboot.
#
#   3. Off-headset sleep timers (minutes): `offsleep` for take-off
#      `displayoff` (screens black; 0-1440, 0 = never, default 0) and `onsleep`
#      for take-off `off` (screens stay lit; default 5, locked to 1-30 unless
#      the developer option `timerunlock` = 1, which allows 0 = never to 1440).
#      Why: on this XR build PowerManagerService never runs the screen-off timeout
#      (updateUserActivitySummaryLocked forces "bright" when mHasXrFeature), so
#      an awake headset that is off your head would otherwise stay awake until
#      the battery runs out. The timers make this daemon sleep it after that many
#      minutes off head (Display off / off take-off modes; Auto sleep already
#      sleeps on take-off). See SCREEN-TIMEOUT-AND-STEAMLINK.md in the same
#      research folder.
#   Note: doff_screen_timeout_ms persists across reboots, so it is DELETED whenever this
#      daemon stops (and by supervise.sh, webui.sh pause and uninstall.sh).
#
# Priority rule -- take-off is always AT LEAST AS STRONG as eye loss
# (strength: sleep > displayoff > off). Taking the headset off always also
# means "no eyes", so a weaker take-off action would only be overridden by the
# eye action later anyway. Allowed pairs (eye -> take-off):
#   eye sleep      -> take-off sleep only
#   eye displayoff -> take-off sleep or displayoff
#   eye off        -> take-off sleep, displayoff or off
# Take-off `off` therefore implies eye `off`: nothing ever sleeps or blanks,
# and the WebUI warns twice (text + dialog) before saving it. The WebUI and
# webui.sh enforce the rule; this daemon also clamps take-off up to the eye
# setting if a file was edited by hand. The Advanced unlock (`anypair` = 1)
# turns the rule off: any pair is allowed and each section acts on its own.
# The panels are blanked while EITHER reason wants it and restored only when
# neither does.
#
# Eye signal (02-Headset-Research/gxr-eyesmonitor-sleep-20261016/research/
# 7-eye-signal.md):
#   EyesMonitor: eyeDetected : No eye detected   -> absent  (authoritative)
#   EyesMonitor: eyeDetected : Eyes detected!    -> present (authoritative)
#   CpmInput: XREyeDevice - eyeState changed LEFT: n, RIGHT: n
#      present when either side == 1 (supplement).
# Take-off signal (system buffer; XrServiceHelperService has its own
# off-body listener, independent of the power service):
#   XrServiceHelperService: Off Body Detected.             -> off body
#   XrServiceHelperService: PowerManager still interactive. -> off body (repeats
#      about once a second while off body and awake)
#   XrServiceHelperService: On Body Detected.              -> on body
#
# FAIL-SAFE: any exit or signal restores both panels (DCS 0x29) and re-enables
# esd_check. The displays must NEVER be left blanked.
#
# Log: /data/local/tmp/gxr-display-off.log (fresh per start; previous as .1).
MODDIR=${0%/*}
[ -f "$MODDIR/module.prop" ] || MODDIR=/data/adb/modules/gxr-display-off

LOG=/data/local/tmp/gxr-display-off.log
STATE=/data/local/tmp/gxr-display-off.state
BODY=/data/local/tmp/gxr-display-off.body
PANEL=/data/local/tmp/gxr-display-off.panel
PIDF=/data/local/tmp/gxr-display-off.pid
FIFO=/data/local/tmp/gxr-display-off.pipe

# Confirmed live mapping (RESULTS.md, 2026-10-16): dri/0/DSI-1 = LEFT,
# dri/1/DSI-2 = RIGHT.
LEFT=/sys/kernel/debug/dri/0/DSI-1/tx_cmd
RIGHT=/sys/kernel/debug/dri/1/DSI-2/tx_cmd
DPMS_L=/sys/class/drm/card0-DSI-1/dpms
DPMS_R=/sys/class/drm/card1-DSI-2/dpms
ESD_L=/sys/devices/virtual/lcd/panel/esd_check
ESD_R=/sys/devices/virtual/lcd/panel1/esd_check
# DCS over debugfs: 0x28 = display off (blank), 0x29 = display on (restore).
OFF="0x39 0x01 0x00 0x00 0x00 0x00 0x01 0x28"
ON="0x39 0x01 0x00 0x00 0x00 0x00 0x01 0x29"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"; }

# ---- config: read once at start (the WebUI/Manager restarts the watcher on change) ----
readval() { [ -f "$MODDIR/$1" ] && cat "$MODDIR/$1" 2>/dev/null; }
MODE=$(readval mode); case "$MODE" in sleep|displayoff|off) ;; *) MODE=displayoff ;; esac
DELAY=$(readval delay); case "$DELAY" in ''|*[!0-9]*) DELAY=90 ;; esac
ESD=$(readval esd); [ "$ESD" = "1" ] || ESD=0
DOFF=$(readval doff)
case "$DOFF" in
  sleep|displayoff|off) ;;
  never) DOFF=off ;;        # v0.3.0 dev value
  *) DOFF=sleep ;;          # default, and v0.3.0 "stock"
esac
DOFF_DELAY=$(readval doffdelay); case "$DOFF_DELAY" in ''|*[!0-9]*) DOFF_DELAY=1 ;; esac  # s off body before Display off blanks
# Off-head sleep timers (minutes).
#   offsleep (take-off displayoff, screens black): 0-1440, 0 = never, default 0.
#   onsleep  (take-off off, screens stay LIT): default 5, locked to 1-30 unless
#            the developer option timerunlock=1 (then 0 = never, up to 1440).
OFFSLEEP=$(readval offsleep); case "$OFFSLEEP" in ''|*[!0-9]*) OFFSLEEP=0 ;; esac
[ "$OFFSLEEP" -gt 1440 ] && OFFSLEEP=1440
TIMERUNLOCK=$(readval timerunlock); [ "$TIMERUNLOCK" = "1" ] || TIMERUNLOCK=0
ONSLEEP=$(readval onsleep); case "$ONSLEEP" in ''|*[!0-9]*) ONSLEEP=5 ;; esac
if [ "$TIMERUNLOCK" = "1" ]; then
  [ "$ONSLEEP" -gt 1440 ] && ONSLEEP=1440
else
  [ "$ONSLEEP" -lt 1 ] && ONSLEEP=5
  [ "$ONSLEEP" -gt 30 ] && ONSLEEP=30
fi

# Priority rule: take-off is at least as strong as eye loss (clamp up), unless
# the Advanced "allow any combination" unlock (`anypair` = 1) is on; then each
# section simply does its own action at its own timing.
ANYPAIR=$(readval anypair); [ "$ANYPAIR" = "1" ] || ANYPAIR=0
strength() { case "$1" in sleep) echo 2 ;; displayoff) echo 1 ;; *) echo 0 ;; esac; }
DOFF_EFF=$DOFF
if [ "$ANYPAIR" = "0" ] && [ "$(strength "$DOFF")" -lt "$(strength "$MODE")" ]; then
  DOFF_EFF=$MODE
fi

DOFF_KEY=doff_screen_timeout_ms

# doff_stock: give the take-off sleep back to the system (stock 100 ms config).
doff_stock() { settings delete system "$DOFF_KEY" >/dev/null 2>&1; }
# doff_hold: switch the stock take-off sleep off (live).
doff_hold() { settings put system "$DOFF_KEY" 0 >/dev/null 2>&1; }

LOGCAT_CMD="logcat -b main,system -s EyesMonitor:D CpmInput:I XrServiceHelperService:D"

BLANKED=0      # 1 while both panels are blanked by us
ESD_OFF=0      # 1 while we have forced esd_check to 0
ACTED=0        # 1 once the eye sleep/off action ran for the current absence
DOFF_ACTED=0   # 1 once the take-off sleep/off action ran for the current take-off
OFF_SLEPT=0    # 1 once the off-headset timer slept the headset for this take-off
BLANK_FAIL_LOGGED=0
LAST_PRESENT=""
LAST_BODY=""
READER_PID=""
LOGPID=""

# ---- panel helpers ----
dpms_on() {
  [ "$(cat "$DPMS_L" 2>/dev/null)" = "On" ] && [ "$(cat "$DPMS_R" 2>/dev/null)" = "On" ]
}

# tx <node> <bytes>: write the DCS packet and return the reported
# last_cmd_tx_sts value (e.g. 0x1). The write() itself always "succeeds"; only
# this read-back tells the truth (sde_connector.c).
tx() {
  echo "$2" > "$1" 2>/dev/null
  cat "$1" 2>/dev/null | sed -n 's/.*last_cmd_tx_sts:\(0x[0-9a-fA-F]*\).*/\1/p'
}

set_panel_state() { printf '%s\n' "$1" > "$PANEL" 2>/dev/null; }

blank_panels() {
  # Transfers are accepted only while the display is On (dpms=On).
  if ! dpms_on; then
    [ "$BLANK_FAIL_LOGGED" = "0" ] && log "blank refused: display not On (dpms L=$(cat "$DPMS_L" 2>/dev/null) R=$(cat "$DPMS_R" 2>/dev/null))"
    return 1
  fi
  # ESD guard: disable the ESD IRQ on both panels BEFORE blanking (esd=1 only).
  if [ "$ESD" = "1" ]; then
    echo 0 > "$ESD_L" 2>/dev/null
    echo 0 > "$ESD_R" 2>/dev/null
    ESD_OFF=1
    log "esd_check disabled on both panels (esd=1)"
  fi
  ls=$(tx "$LEFT" "$OFF")
  rs=$(tx "$RIGHT" "$OFF")
  [ "$BLANK_FAIL_LOGGED" = "0" ] && log "blank 0x28: last_cmd_tx_sts LEFT=$ls RIGHT=$rs"
  # Success is confirmed ONLY by last_cmd_tx_sts:0x1. On 0x0 the transfer was
  # refused; do not claim success, and retry on the next evaluation.
  if [ "$ls" = "0x1" ] && [ "$rs" = "0x1" ]; then
    BLANKED=1
    set_panel_state 1
    return 0
  fi
  # Half-done: put both back on and re-enable the guard, then report failure.
  tx "$LEFT" "$ON" >/dev/null
  tx "$RIGHT" "$ON" >/dev/null
  if [ "$ESD_OFF" = "1" ]; then
    echo 1 > "$ESD_L" 2>/dev/null
    echo 1 > "$ESD_R" 2>/dev/null
    ESD_OFF=0
  fi
  set_panel_state 0
  return 1
}

restore_panels() {
  ls=$(tx "$LEFT" "$ON")
  rs=$(tx "$RIGHT" "$ON")
  log "restore 0x29: last_cmd_tx_sts LEFT=$ls RIGHT=$rs"
  BLANKED=0
  set_panel_state 0
  if [ "$ESD_OFF" = "1" ]; then
    echo 1 > "$ESD_L" 2>/dev/null
    echo 1 > "$ESD_R" 2>/dev/null
    ESD_OFF=0
    log "esd_check re-enabled on both panels"
  fi
}

fail_safe() {
  # Never leave the panels blanked: force 0x29 on both and re-enable esd_check.
  echo "$ON" > "$LEFT" 2>/dev/null
  echo "$ON" > "$RIGHT" 2>/dev/null
  echo 1 > "$ESD_L" 2>/dev/null
  echo 1 > "$ESD_R" 2>/dev/null
  BLANKED=0
  ESD_OFF=0
  set_panel_state 0
}

# go_sleep <why>: KEYCODE_SLEEP. The OS powers the panels down and re-inits them
# on wake, so a DCS blank does not survive a sleep: forget it (and put the ESD
# guard back) instead of flashing the panels on just before sleeping.
go_sleep() {
  if [ "$ESD_OFF" = "1" ]; then
    echo 1 > "$ESD_L" 2>/dev/null
    echo 1 > "$ESD_R" 2>/dev/null
    ESD_OFF=0
  fi
  BLANKED=0
  set_panel_state 0
  input keyevent 223 2>/dev/null
  log "ACT: sleep - sent input keyevent 223 (KEYCODE_SLEEP) ($1) [LIVE VALIDATION PENDING]"
}


# ---- logcat reader (a background process; writes the state files) ----
set_state() {
  now=$(date +%s)
  printf '%s %s\n' "$1" "$now" > "$STATE.tmp" 2>/dev/null && mv -f "$STATE.tmp" "$STATE" 2>/dev/null
}

# set_body <1|0>: on/off body. Only a CHANGE rewrites the file, so the repeated
# "PowerManager still interactive." lines do not reset the off-body timer.
set_body() {
  cur=""
  [ -f "$BODY" ] && read cur _ < "$BODY" 2>/dev/null
  [ "$cur" = "$1" ] && return 0
  now=$(date +%s)
  printf '%s %s\n' "$1" "$now" > "$BODY.tmp" 2>/dev/null && mv -f "$BODY.tmp" "$BODY" 2>/dev/null
}

reader() {
  while IFS= read -r line; do
    case "$line" in
      *"XrServiceHelperService"*"Off Body Detected"*) set_body 0 ;;
      *"XrServiceHelperService"*"PowerManager still interactive"*) set_body 0 ;;
      *"XrServiceHelperService"*"On Body Detected"*)  set_body 1 ;;
      *"eyeDetected : No eye detected"*) set_state 0 ;;
      *"eyeDetected : Eyes detected!"*)  set_state 1 ;;
      *"XREyeDevice"*"eyeState changed"*)
        l=$(printf '%s\n' "$line" | sed -n 's/.*LEFT: *\([0-9][0-9]*\).*/\1/p')
        r=$(printf '%s\n' "$line" | sed -n 's/.*RIGHT: *\([0-9][0-9]*\).*/\1/p')
        [ -n "$l" ] && [ -n "$r" ] || continue
        if [ "$l" = "1" ] || [ "$r" = "1" ]; then
          set_state 1
        else
          set_state 0
        fi
        ;;
    esac
  done
}

cleanup() {
  [ -n "$READER_PID" ] && kill "$READER_PID" 2>/dev/null
  [ -n "$LOGPID" ] && kill "$LOGPID" 2>/dev/null
  [ -z "$LOGPID" ] && pkill -f "$LOGCAT_CMD" 2>/dev/null
  rm -f "$FIFO" "$PIDF" 2>/dev/null
  fail_safe
  doff_stock
  # Hand the eye-sleep back to SystemUI too (its default is true).
  setprop debug.ix.sysui.eyes_monitor.enabled true 2>/dev/null
  log "watch: stopped - fail-safe restore done (panels on, esd_check on, stock take-off sleep and eye-sleep back)"
}
trap 'log "watch: signal - fail-safe"; cleanup; exit 0' TERM INT HUP

# ---- start ----
echo "$$" > "$PIDF" 2>/dev/null
# Suppress the stock SystemUI eye-sleep while this daemon runs. cleanup(),
# webui.sh pause and uninstall.sh put it back to true (the default).
setprop debug.ix.sysui.eyes_monitor.enabled false 2>/dev/null
log "watch: start pid=$$ mode=$MODE delay=$DELAY esd=$ESD doff=$DOFF (effective $DOFF_EFF) anypair=$ANYPAIR doffdelay=$DOFF_DELAY offsleep=${OFFSLEEP}min onsleep=${ONSLEEP}min timerunlock=$TIMERUNLOCK"
log "watch: stock eye-sleep suppressed (debug.ix.sysui.eyes_monitor.enabled=false)"
if [ "$DOFF_EFF" = "sleep" ]; then
  doff_stock
  log "watch: take-off = stock sleep ($DOFF_KEY deleted; now '$(settings get system "$DOFF_KEY" 2>/dev/null)')"
else
  doff_hold
  log "watch: take-off = $DOFF_EFF; stock take-off sleep off ($DOFF_KEY now '$(settings get system "$DOFF_KEY" 2>/dev/null)')"
fi
[ "$DOFF_EFF" != "$DOFF" ] && log "watch: priority rule - take-off '$DOFF' is weaker than eye '$MODE'; using '$DOFF_EFF'"
if [ "$MODE" = "off" ] && [ "$DOFF_EFF" = "off" ]; then
  log "watch: WARNING - eye loss and take-off are both off: nothing will sleep or blank the displays"
fi

# Initial state: assume eyes present and on body (the safe default - no action
# until an absent/off-body event lands; the logcat signals only emit on state
# CHANGE, so a watcher started while already absent waits for the next change).
set_state 1
rm -f "$BODY" 2>/dev/null
set_body 1
set_panel_state 0

# Start the reader. A FIFO keeps both the logcat writer and the reader under our
# control for a clean shutdown.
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
start_reader
READER_RESTARTS=0

# ---- 1 Hz evaluation loop ----
tick=0
while :; do
  now=$(date +%s)

  # If logcat / the reader died, no new eye or body event can ever arrive, so a
  # blank could get stuck. Fall back to the safe state (eyes present, on body:
  # panels restored on this tick) and start a new reader.
  if ! kill -0 "$READER_PID" 2>/dev/null; then
    READER_RESTARTS=$(( READER_RESTARTS + 1 ))
    [ "$READER_RESTARTS" -le 5 ] && log "watch: logcat reader exited - restoring the safe state and restarting it (#$READER_RESTARTS)"
    [ -n "$LOGPID" ] && kill "$LOGPID" 2>/dev/null
    [ -z "$LOGPID" ] && pkill -f "$LOGCAT_CMD" 2>/dev/null
    set_state 1
    rm -f "$BODY" 2>/dev/null
    set_body 1
    start_reader
  fi

  # ---- body (take-off) state ----
  body=1
  bsince=$now
  if [ -f "$BODY" ]; then
    read body bsince < "$BODY" 2>/dev/null
  fi
  case "$body" in 0|1) ;; *) body=1 ;; esac
  case "$bsince" in ''|*[!0-9]*) bsince=$now ;; esac
  if [ "$body" != "$LAST_BODY" ]; then
    if [ "$body" = "1" ]; then
      log "body: on (headset worn)"
      if [ "$LAST_BODY" = "0" ]; then
        DOFF_ACTED=0
        OFF_SLEPT=0
        # (The stock put-on wake, XR_DON, is kept in every take-off mode.)
        # Putting it on restarts the eye countdown, so a stale "no eyes" from
        # while it was off cannot blank the panels the moment it goes on.
        if [ -f "$STATE" ]; then
          read p0 _ < "$STATE" 2>/dev/null
          [ "$p0" = "0" ] && set_state 0
        fi
      fi
    else
      log "body: off (headset taken off; take-off action '$DOFF_EFF' in ${DOFF_DELAY}s)"
    fi
    LAST_BODY=$body
  fi
  offidle=0
  if [ "$body" = "0" ]; then
    offidle=$(( now - bsince ))
    [ "$offidle" -lt 0 ] && offidle=0
  fi

  # ---- eye state ----
  present=1
  since=$now
  if [ -f "$STATE" ]; then
    read present since < "$STATE" 2>/dev/null
  fi
  case "$present" in 0|1) ;; *) present=1 ;; esac
  case "$since" in ''|*[!0-9]*) since=$now ;; esac

  if [ "$present" != "$LAST_PRESENT" ]; then
    if [ "$present" = "1" ]; then
      log "eye state: present"
    else
      log "eye state: absent (eye action '$MODE' after ${DELAY}s)"
    fi
    LAST_PRESENT=$present
  fi

  if [ "$present" = "1" ]; then
    ACTED=0
    idle=0
  else
    idle=$(( now - since ))
    [ "$idle" -lt 0 ] && idle=0
  fi

  # ---- one-shot actions: sleep (eye, take-off) ----
  if [ "$present" = "0" ] && [ "$ACTED" = "0" ] && [ "$idle" -ge "$DELAY" ]; then
    case "$MODE" in
      sleep) ACTED=1; go_sleep "${idle}s without eyes" ;;
      off)   ACTED=1; log "ACT: eye off - nothing to do after ${idle}s without eyes" ;;
    esac
  fi
  if [ "$body" = "0" ] && [ "$DOFF_ACTED" = "0" ] && [ "$offidle" -ge "$DOFF_DELAY" ]; then
    case "$DOFF_EFF" in
      sleep) DOFF_ACTED=1 ;;   # stock: the system itself sleeps ~100 ms after take-off
      off)   DOFF_ACTED=1; log "ACT: take-off off - nothing to do (headset off for ${offidle}s)" ;;
    esac
  fi
  # Off-headset sleep timers: sleep after N minutes off head, whatever the
  # other settings say (0 = never, only when unlocked). On this XR build nothing
  # else would ever sleep an awake, untouched headset (see the header).
  case "$DOFF_EFF" in
    displayoff) LIMIT=$OFFSLEEP ;;   # screens black
    off)        LIMIT=$ONSLEEP ;;    # screens stay on
    *)          LIMIT=0 ;;           # sleep: stock already slept it
  esac
  if [ "$body" = "0" ] && [ "$OFF_SLEPT" = "0" ] && [ "$LIMIT" -gt 0 ] && \
     [ "$offidle" -ge $(( LIMIT * 60 )) ]; then
    OFF_SLEPT=1
    go_sleep "off-headset timer: off head for ${offidle}s (limit ${LIMIT} min, take-off $DOFF_EFF)"
  fi

  # ---- blank while either reason wants it; restore when neither does ----
  want=0
  why=""
  if [ "$MODE" = "displayoff" ] && [ "$present" = "0" ] && [ "$idle" -ge "$DELAY" ]; then
    want=1; why="${idle}s without eyes"
  fi
  if [ "$DOFF_EFF" = "displayoff" ] && [ "$body" = "0" ] && [ "$offidle" -ge "$DOFF_DELAY" ]; then
    want=1; why="${why:+$why, }headset off for ${offidle}s"
  fi

  if [ "$want" = "1" ]; then
    if [ "$BLANKED" = "0" ]; then
      if blank_panels; then
        BLANK_FAIL_LOGGED=0
        log "ACT: displayoff - both panels blanked ($why)"
      elif [ "$BLANK_FAIL_LOGGED" = "0" ]; then
        # Refused/failed (e.g. the system is asleep): retry every second, but
        # log it once per episode.
        BLANK_FAIL_LOGGED=1
        log "ACT: displayoff - blank failed ($why); will keep retrying"
      fi
    fi
  else
    BLANK_FAIL_LOGGED=0
    if [ "$BLANKED" = "1" ] || [ "$ESD_OFF" = "1" ]; then
      restore_panels
    fi
  fi

  tick=$(( tick + 1 ))
  if [ $(( tick % 15 )) -eq 0 ]; then
    log "status: mode=$MODE delay=$DELAY esd=$ESD doff=$DOFF eff=$DOFF_EFF present=$present idle=${idle}s body=$body off=${offidle}s acted=$ACTED/$DOFF_ACTED blanked=$BLANKED"
  fi
  sleep 1
done

cleanup
