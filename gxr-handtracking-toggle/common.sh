#!/system/bin/sh
# gxr-handtracking-toggle (v1.1.0) - shared helpers. SOURCED by the other
# scripts; the caller must set MODDIR first.
#
# Two live-memory patches, applied and reverted together by one Action press.
# Neither ever touches a file on disk - only the running process's own memory,
# through /proc/<pid>/mem.
#
#   sf    - /system/bin/surfaceflinger (the XR "CPM" input code).
#           XRInputManager::setInputModeType is made to refuse every request
#           to switch the active input mode to HAND, so CPM never suspends the
#           controllers / starts hand tracking on a grip release. This is what
#           fixes OpenXR apps such as Steam Link (v1.0.0 behaviour).
#
#   sysui - /system_ext/lib64/libspaceflinger_jni_vulkan.so inside
#           com.android.systemui (the home / system UI space). Its own
#           InputTransitionManager decides LOCALLY, from grip bits only, that a
#           released controller is "not usable" and auto-transitions the system
#           UI to RAYCAST_HANDS, fading the controller models out and dropping
#           controller pointer input - even when CPM refused HAND. Patched
#           function: InputTransitionManager::CheckCurrentInputModeIsUsable,
#           CONTROLLER case. Stock: usable = force-flag || any controller
#           GRIPPED (ControllerDevice::isRequestingActivation, vtable+0x50).
#           Patched: usable = ControllerDevice::isEligibleForActivation
#           (vtable+0x58) = force-flag || any controller CONNECTED. So a
#           released-but-connected controller stays the active input; a
#           disconnected/powered-off controller still falls back to hands.
#
# For both ELFs the executable LOAD segment has p_offset == p_vaddr, so the
# live address is always:
#   (start - file_offset of the r-xp mapping in /proc/<pid>/maps) + PATCH_OFF
# recomputed every press, because ASLR moves both on every process start.
#
# Fail closed, per target: nothing is written unless the device/build match,
# the whole backing file's SHA-256 matches the pinned one, the 64-bit
# arithmetic self-check passes, and the live bytes at the computed address
# match EXACTLY the shipped original or patched reference. Every write is read
# back, and the pid is checked before and after to catch a crash.
#
# A reboot, or a restart of that process, always comes back stock for that
# target, because nothing persists. No boot-time re-apply: press Action again.

STATE_DIR=/data/adb/gxr-handtracking-toggle
LOG=/data/local/tmp/gxr-handtracking-toggle.log

PIN_DEVICE=xrvst2
PIN_INCREMENTAL=I610UEU2AZF3

TARGETS="sf sysui"

# --- target: sf (surfaceflinger, CPM setInputModeType)
sf_PROC=surfaceflinger
sf_FILE=/system/bin/surfaceflinger
sf_SHA=21c9cfe2da316536439871a3e95ca68a74ba5dcab45abc92a29821f62275158d
sf_OFF=0x285EBC
sf_LEN=8
sf_ORIG=$MODDIR/payload/sf_setinputmode_orig.bin
sf_PATCHED=$MODDIR/payload/sf_setinputmode_patched.bin
sf_DESC="surfaceflinger CPM (OpenXR apps, e.g. Steam Link)"

# --- target: sysui (com.android.systemui, home/system UI input transitions)
sysui_PROC=com.android.systemui
sysui_FILE=/system_ext/lib64/libspaceflinger_jni_vulkan.so
sysui_SHA=7c72d2bd2284223877d5d5701fb69206fd2a202fa4867650b606c9245ff36fc5
sysui_OFF=0x4DB45C4
sysui_LEN=20
sysui_ORIG=$MODDIR/payload/sysui_controllerusable_orig.bin
sysui_PATCHED=$MODDIR/payload/sysui_controllerusable_patched.bin
sysui_DESC="system UI input transitions (home area)"

ECHO=0

out() {
  [ "$ECHO" = 1 ] && echo "$*"
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
}

gate_ok() {
  [ "$(getprop ro.product.device)" = "$PIN_DEVICE" ] &&
    [ "$(getprop ro.build.version.incremental)" = "$PIN_INCREMENTAL" ]
}

# The device's own shell arithmetic ($(( ))) is only 32-bit and silently wraps
# on addresses this large - verified empirically. KernelSU's bundled busybox
# ash does real 64-bit arithmetic; fall back to a PATH busybox if that exact
# path is missing. math_ok() proves it before any address math is trusted.
BB=/data/adb/ksu/bin/busybox
[ -x "$BB" ] || BB=busybox
bb_math() { "$BB" ash -c "echo \$(( $1 ))" 2>/dev/null; }
math_ok() { [ "$(bb_math '0x100000000 + 0x1')" = "4294967297" ]; }

# tv <target> <FIELD> - read a per-target variable, e.g. tv sf FILE
tv() { eval "echo \"\$${1}_$2\""; }

t_pid() { pidof "$(tv "$1" PROC)" 2>/dev/null | awk '{print $1}'; }

# t_addr <target> <pid> - echo the live decimal address of the patch, or
# nothing on failure. Uses the EXECUTABLE (r-xp) mapping backed by the file.
t_addr() {
  file=$(tv "$1" FILE)
  line=$(grep -m1 "r-xp.*$file\$" "/proc/$2/maps" 2>/dev/null)
  [ -n "$line" ] || return 1
  range=$(echo "$line" | awk '{print $1}')
  off_hex=$(echo "$line" | awk '{print $3}')
  start_hex=${range%-*}
  [ -n "$start_hex" ] && [ -n "$off_hex" ] || return 1
  bias=$(bb_math "0x$start_hex - 0x$off_hex")
  [ -n "$bias" ] || return 1
  bb_math "$bias + $(tv "$1" OFF)"
}

# t_read <target> <pid> <addr> <outfile>
t_read() {
  dd if=/proc/$2/mem bs=1 skip=$3 count=$(tv "$1" LEN) of="$4" 2>/dev/null
  [ -s "$4" ]
}

# t_state <target> - sets T_PID, T_ADDR, T_STATE (stock|patched|unknown|absent)
# and T_WHY. Read-only.
t_state() {
  T_PID=; T_ADDR=; T_STATE=unknown; T_WHY=
  t=$1
  [ -f "$(tv "$t" ORIG)" ] && [ -f "$(tv "$t" PATCHED)" ] ||
    { T_WHY="reference payload files missing from the module"; return 1; }
  got=$(sha256sum "$(tv "$t" FILE)" 2>/dev/null | cut -d' ' -f1)
  [ "$got" = "$(tv "$t" SHA)" ] ||
    { T_WHY="$(tv "$t" FILE) hash is not the pinned one ($got)"; return 1; }
  T_PID=$(t_pid "$t")
  [ -n "$T_PID" ] || { T_STATE=absent; T_WHY="$(tv "$t" PROC) is not running"; return 1; }
  T_ADDR=$(t_addr "$t" "$T_PID")
  [ -n "$T_ADDR" ] || { T_WHY="could not compute address from /proc/$T_PID/maps"; return 1; }
  mkdir -p "$STATE_DIR"
  cur=$STATE_DIR/${t}_cur.bin
  t_read "$t" "$T_PID" "$T_ADDR" "$cur" ||
    { T_WHY="could not read live bytes at $T_ADDR (pid $T_PID)"; return 1; }
  if cmp -s "$cur" "$(tv "$t" ORIG)"; then T_STATE=stock
  elif cmp -s "$cur" "$(tv "$t" PATCHED)"; then T_STATE=patched
  else T_WHY="live bytes at $T_ADDR are neither the pinned original nor patched pattern"; return 1
  fi
  return 0
}

# t_write <target> <stock|patched> - only call right after a successful
# t_state for the same target. Writes, reads back, checks the pid.
t_write() {
  t=$1
  if [ "$2" = patched ]; then src=$(tv "$t" PATCHED); else src=$(tv "$t" ORIG); fi
  pid=$T_PID; addr=$T_ADDR
  dd if="$src" of=/proc/$pid/mem bs=1 seek=$addr conv=notrunc 2>/dev/null
  after=$STATE_DIR/${t}_after.bin
  t_read "$t" "$pid" "$addr" "$after"
  if ! cmp -s "$after" "$src"; then
    out "[$t] WARNING: write did not verify (expected $(od -An -tx1 "$src" | tr -d ' \n'), got $(od -An -tx1 "$after" 2>/dev/null | tr -d ' \n'))"
    return 1
  fi
  newpid=$(t_pid "$t")
  if [ "$newpid" != "$pid" ]; then
    out "[$t] WARNING: $(tv "$t" PROC) pid changed during the write ($pid -> $newpid) - it may have restarted, which reverts that target to stock"
    return 1
  fi
  out "[$t] verified: pid $pid at $addr now $2"
  return 0
}

# revert_all - put every target that is currently patched back to stock.
# Used by the installer and uninstaller. Silent best effort, never fails.
revert_all() {
  gate_ok && math_ok || return 0
  for t in $TARGETS; do
    if t_state "$t" && [ "$T_STATE" = patched ]; then
      t_write "$t" stock && out "[$t] reverted to stock"
    fi
  done
  return 0
}

# One Action press. Direction is decided from the REAL live bytes:
#   every target already patched -> revert all to stock (hands enabled)
#   otherwise                    -> patch every target that is stock
# so a press after a system UI restart (which puts only that target back to
# stock) re-applies it instead of toggling the others off.
# Sets NEWSTATE to "enabled" or "disabled" on success.
ht_toggle() {
  gate_ok || { out "refused: not $PIN_DEVICE / $PIN_INCREMENTAL"; return 1; }
  math_ok || { out "refused: 64-bit arithmetic self-check failed (busybox missing/broken)"; return 1; }

  all_patched=1
  for t in $TARGETS; do
    if ! t_state "$t"; then
      out "refused: [$t] $T_WHY - nothing was written to any target"
      return 1
    fi
    out "[$t] $(tv "$t" DESC): pid=$T_PID addr=$T_ADDR state=$T_STATE"
    [ "$T_STATE" = patched ] || all_patched=0
  done

  if [ "$all_patched" = 1 ]; then want=stock; NEWSTATE=enabled
  else want=patched; NEWSTATE=disabled
  fi
  out "direction: set every target to $want"

  rc=0
  for t in $TARGETS; do
    t_state "$t" || { out "[$t] state changed before write: $T_WHY"; rc=1; continue; }
    [ "$T_STATE" = "$want" ] && { out "[$t] already $want"; continue; }
    t_write "$t" "$want" || rc=1
  done
  return $rc
}
