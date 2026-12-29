#!/system/bin/sh
# gxr-time-keeper - shared paths and helpers (sourced).
DATADIR=/data/adb/gxr-time-keeper
# Two slots, written in turn. A power cut (battery pulled) while one slot is
# being written can only damage that slot; the other still holds an older
# time (normally one interval older).
SLOT_A=$DATADIR/saved-time.a
SLOT_B=$DATADIR/saved-time.b
LOG=$DATADIR/time-keeper.log
PIDF=$DATADIR/keeper.pid
mkdir -p "$DATADIR" 2>/dev/null

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

rotate_log() {
  if [ -f "$LOG" ] && [ "$(wc -c < "$LOG" 2>/dev/null)" -gt 65536 ]; then
    mv -f "$LOG" "$LOG.1"
  fi
}

# True for a usable epoch-seconds value: exactly 10 digits starting with 1
# (2001 .. 2033). mksh arithmetic is 32-bit signed, so anything from 2038 on
# would compare wrongly; such values are treated as damaged.
valid_epoch() {
  case "$1" in
    1[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) return 0;;
  esac
  return 1
}

# Prints the epoch seconds stored in a slot, or 0 if the slot is missing,
# empty or damaged.
read_slot() {
  v=$(head -c 32 "$1" 2>/dev/null | tr -d '\r\n ')
  if valid_epoch "$v"; then echo "$v"; else echo 0; fi
}

# Sets SAVED (newest valid saved time, 0 if none), OLDSLOT (the slot to
# overwrite next: the older or damaged one) and NEWSLOT (the other one).
read_saved() {
  a=$(read_slot "$SLOT_A")
  b=$(read_slot "$SLOT_B")
  if [ "$a" -ge "$b" ]; then
    SAVED=$a; OLDSLOT=$SLOT_B; NEWSLOT=$SLOT_A
  else
    SAVED=$b; OLDSLOT=$SLOT_A; NEWSLOT=$SLOT_B
  fi
}

# write_slot <file> <epoch seconds>: write and push it to disk, so a battery
# pull right afterwards does not lose it.
write_slot() {
  echo "$2" > "$1"
  fsync "$1" 2>/dev/null
}

# save_time <epoch seconds>. Call read_saved first.
save_time() {
  write_slot "$OLDSLOT" "$1"
}

# fmt <epoch seconds> -> local date and time
fmt() {
  date -d "@$1" '+%Y-%m-%d %H:%M:%S %Z' 2>/dev/null || echo "epoch $1"
}

# Prints what the time should be right now according to the last network time
# Android applied in this boot, in epoch seconds; prints nothing if Android
# has not set the clock from the network in this boot.
# On I610UEU2AZF3 the time detector dump has
#   mLastAutoSystemClockTimeSet=null
# until then, and afterwards
#   mLastAutoSystemClockTimeSet=UnixEpochTime{mElapsedRealtimeMillis=261167, mUnixEpochTimeMillis=1798585102295}
# The millisecond values are cut to seconds as text before any arithmetic
# (mksh arithmetic is 32-bit).
network_time() {
  l=$(cmd time_detector dump 2>/dev/null |
      grep -m1 'mLastAutoSystemClockTimeSet=UnixEpochTime')
  [ -n "$l" ] || return
  e=$(echo "$l" | sed -n 's/.*mElapsedRealtimeMillis=\([0-9]*\).*/\1/p')
  u=$(echo "$l" | sed -n 's/.*mUnixEpochTimeMillis=\([0-9]*\).*/\1/p')
  case "$e" in ''|*[!0-9]*) return;; esac
  u=${u%???}
  valid_epoch "$u" || return
  if [ "${#e}" -gt 3 ]; then e=${e%???}; else e=0; fi
  read up rest < /proc/uptime
  up=${up%%.*}
  case "$up" in ''|*[!0-9]*) return;; esac
  echo $(( u + up - e ))
}

# True when the clock agrees (within 2 minutes) with the network time Android
# applied in this boot. False when there was no network time, or when
# something moved the clock away from it afterwards.
network_confirmed() {
  n=$(network_time)
  valid_epoch "$n" || return 1
  c=$(date +%s)
  valid_epoch "$c" || return 1
  d=$(( c - n ))
  [ "$d" -lt 0 ] && d=$(( 0 - d ))
  [ "$d" -le 120 ]
}

# Prints the pid of the running keeper, or nothing.
keeper_pid() {
  p=$(cat "$PIDF" 2>/dev/null)
  case "$p" in ''|*[!0-9]*) return;; esac
  if kill -0 "$p" 2>/dev/null &&
     grep -q 'gxr-time-keeper/keeper.sh' "/proc/$p/cmdline" 2>/dev/null; then
    echo "$p"
  fi
}

# Stops every keeper and the sleep it is waiting on. KernelSU does not run
# service.sh again while a child of the previous run is still alive, and
# sleep is a separate program on this headset.
stop_keeper() {
  for kp in $(pgrep -f 'gxr-time-keeper/keeper.sh' 2>/dev/null); do
    kids=$(pgrep -P "$kp" 2>/dev/null)
    kill "$kp" 2>/dev/null
    for kc in $kids; do kill "$kc" 2>/dev/null; done
  done
  rm -f "$PIDF"
}
