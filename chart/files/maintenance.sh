#!/bin/sh
# code-server one-shot maintenance (0.1.16; the PaaS service page's「維護」buttons).
# Rendered into the <release>-code-server-settings ConfigMap as maintenance.sh and
# started by files/pi-seed.sh inside the pi-seed init container, BEFORE the image's
# pi-seed: the IDE (and every agent in it) has not started yet, so nothing holds or
# rewrites the files removed here. Kept as a file so tests/test-maintenance.sh
# EXECUTES it (sh/dash, bash, busybox sh) against fake volumes.
#
# Contract (values maintenance.<id>, written by the platform only, never a tenant
# setting): a request is "<32 lowercase hex>.<10-digit epoch seconds>", minted per
# button press and passed as env WOOW_MAINT_<ID> (never part of a script). Per request:
#   1. not exactly that format       -> one log line, nothing done
#   2. the receipts location is not what this script creates itself: .woow-maintenance
#      exists and is not a real directory, or receipts exists and is not a regular
#      file (a symbolic link - dangling or not -, a FIFO, a device, a directory, ...)
#      or cannot be read (a "done" line would be invisible: the request would run
#      again at every start)
#                                    -> ONE log line, nothing done and nothing touched;
#                                       decided before any receipt is read or written
#   3. exact done or failed receipt -> nothing done (rollback, redeploy, restart)
#   4. older than 24 h, or more than 1 h in the future
#                                    -> one log line, nothing done (a volume restored
#                                       from an old backup lost its receipts and must
#                                       not replay a request that is long past)
#   5. append "<id> <request> started" to the receipts; cannot write it -> nothing
#      done (better not done than done without a record)
#   6. the action: it removes only fixed paths; every failure it detects is logged and
#      none ends the script early (fail-soft)
#   7. append a terminal receipt: done for success, failed for a partial reset.
#      Neither outcome must wipe the new state at the next start.
# "started" alone (the init container was killed) -> the next start runs it
# again: the IDE never ran in between (it starts only after this init container).
# Receipts: $PI_DATA/.woow-maintenance/receipts, one line per step, never trimmed.
#
# Exit status: 0 on every path that reaches the end of the script. Every failure it
# detects itself (an unremovable path, an unwritable receipt, a malformed, expired or
# future request, a refused receipts location, an unreadable clock, no volume) is one
# log line and exit 0 - never a non-zero status. It has no time limit (a volume root with
# tens of thousands of top-level entries takes minutes) and it cannot report anything
# when it is killed (then "started" stays without "done": see above).
#
# What the receipts do NOT cover: they live on the pi-data volume. A volume restored
# from a backup older than a request has no receipt for it, so the SAME request still
# in the release values runs again while it is younger than 24 h (rule 4 is the only
# bound). The platform therefore sends a request in ONE deploy, takes it out of the
# values afterwards and never re-sends it (README "平台怎麼用"); this script cannot
# tell a first send from a re-send.
PI_DATA=${PI_DATA:-/data/pi-agent}
MAINT_DIR=$PI_DATA/.woow-maintenance
RECEIPTS=$MAINT_DIR/receipts
MAX_AGE=86400   # a request is valid for 24 h ...
MAX_SKEW=3600   # ... and up to 1 h ahead of this node's clock

log() { printf '[maintenance] %s\n' "$*"; }

# valid_request <value>: "<32 lowercase hex>.<10-digit epoch seconds>".
valid_request() {
  case $1 in *[!0123456789abcdef.]*) return 1 ;; esac
  vr_hex=${1%%.*}
  vr_ts=${1#*.}
  [ "$vr_hex.$vr_ts" = "$1" ] || return 1
  case $vr_hex in '' | *[!0123456789abcdef]*) return 1 ;; esac
  case $vr_ts in '' | 0* | *[!0123456789]*) return 1 ;; esac
  [ "${#vr_hex}" -eq 32 ] && [ "${#vr_ts}" -eq 10 ]
}

# receipts_refusal: when the receipts location cannot be used, prints why and returns 0;
# otherwise prints nothing and returns 1. It is used only when it is what this script
# creates itself: .woow-maintenance absent or a real directory, receipts absent or a
# regular file, neither of them a symbolic link (dangling or not). Anything else is
# refused: a link would send the receipts (and the chmod of the directory) somewhere
# outside the volume, a FIFO would block the opening of the receipts for writing for
# ever (the init container would never end), a device such as /dev/null would keep
# nothing (the request would run again at every start), a directory or a file where
# a directory belongs cannot hold receipts, and a receipts file this user cannot read
# (made write-only) would hide its "done" line, so the request would also run again at
# every start while it is in the pod template. Nothing is followed, read, written or
# created. The tenant owns the volume root and this init container runs as the same
# user as the IDE, so this is not a privilege boundary; it keeps an odd layout from
# turning into a hang, a repeat or writes outside the volume. The check runs in the init
# container, before the IDE of this pod starts, so nothing in this pod can swap the path
# between the check and its use.
receipts_refusal() {
  if [ -L "$MAINT_DIR" ]; then
    printf '%s is a symbolic link' "$MAINT_DIR"
  elif [ -e "$MAINT_DIR" ] && [ ! -d "$MAINT_DIR" ]; then
    printf '%s is not a directory' "$MAINT_DIR"
  elif [ -L "$RECEIPTS" ]; then
    printf '%s is a symbolic link' "$RECEIPTS"
  elif [ -e "$RECEIPTS" ] && [ ! -f "$RECEIPTS" ]; then
    printf '%s is not a regular file' "$RECEIPTS"
  elif [ -e "$RECEIPTS" ] && [ ! -r "$RECEIPTS" ]; then
    printf '%s cannot be read' "$RECEIPTS"
  else
    return 1
  fi
}

# remove <path> <label>: rm -rf, once more after making the tree writable (a read-only
# directory the run user owns); never follows a symbolic link. Returns rm's status.
remove() {
  rm -rf -- "$1" 2>/dev/null && return 0
  [ -L "$1" ] || chmod -R u+rwX -- "$1" 2>/dev/null
  rm -rf -- "$1" && return 0
  log "$2: could not remove it completely (continuing)"
  return 1
}

# reset_pi_state: the HA add-on's reset_pi_state (rm -rf /data/pi-agent, then pi-seed)
# on the PaaS pi-data volume, which also holds what HA keeps elsewhere. Removed:
# everything directly under $PI_DATA (the pi, Claude Code and Codex logins, sessions,
# skills, shared MCP config, pi settings and models, any other agent state) and pi's
# part of HOME, home/.pi. Kept: home/ otherwise (the tenant's HOME: ~/.ssh,
# ~/.gitconfig, ~/.local, ...), ide-user/ (IDE settings), extensions/ (installed
# extensions), omnigent/ (Omnigent host login), the receipts and the file system's
# lost+found. ide-user/, extensions/ and home/ are also the sources of the subPath
# mounts of the IDE container: they must stay in place.
reset_pi_state() {
  rp_rc=0
  rp_removed=
  for rp_p in "$PI_DATA"/* "$PI_DATA"/.[!.]* "$PI_DATA"/..?*; do
    { [ -e "$rp_p" ] || [ -L "$rp_p" ]; } || continue
    rp_n=${rp_p##*/}
    case $rp_n in
      # Velero owns this volume-root directory and its restore markers.
      # Never remove or chmod it. A link with this name is still unlinked.
      .velero) if [ ! -L "$rp_p" ] && [ -d "$rp_p" ]; then continue; fi ;;
      home | ide-user | extensions | omnigent | .woow-maintenance | lost+found) continue ;;
    esac
    if remove "$rp_p" "resetPiState: $rp_n"; then rp_removed="$rp_removed $rp_n"; else rp_rc=1; fi
  done
  if [ -L "$PI_DATA/home" ]; then
    log "resetPiState: home is a symbolic link; home/.pi left alone"
  elif [ -e "$PI_DATA/home/.pi" ] || [ -L "$PI_DATA/home/.pi" ]; then
    if remove "$PI_DATA/home/.pi" "resetPiState: home/.pi"; then rp_removed="$rp_removed home/.pi"; else rp_rc=1; fi
  fi
  log "resetPiState: removed:${rp_removed:- nothing}"
  log "resetPiState: kept: home/ (except .pi), ide-user/, extensions/, omnigent/, .velero/ (if present)"
  return $rp_rc
}

# run_request <id> <request> <action>
run_request() {
  rq_id=$1
  rq=$2
  [ -n "$rq" ] || return 0
  if ! valid_request "$rq"; then
    log "$rq_id: ignored: not a platform request (<32 hex>.<epoch seconds>)"
    return 0
  fi
  rq_ts=${rq#*.}
  rq_tag=$(printf '%.8s' "$rq")...$rq_ts
  if [ ! -d "$PI_DATA" ]; then
    log "$rq_id: $rq_tag not run: $PI_DATA is not a directory"
    return 0
  fi
  if rq_why=$(receipts_refusal); then
    log "$rq_id: $rq_tag not run: $rq_why (refused; nothing was changed)"
    return 0
  fi
  if [ -f "$RECEIPTS" ] && grep -Fqx "$rq_id $rq done" "$RECEIPTS" 2>/dev/null; then
    log "$rq_id: $rq_tag already done; nothing to do"
    return 0
  fi
  if [ -f "$RECEIPTS" ] && grep -Fqx "$rq_id $rq failed" "$RECEIPTS" 2>/dev/null; then
    log "$rq_id: $rq_tag previously failed; not retried"
    return 0
  fi
  rq_now=${MAINT_NOW:-$(date +%s)}
  case $rq_now in '' | *[!0123456789]*)
    log "$rq_id: $rq_tag not run: cannot read the clock"
    return 0 ;;
  esac
  rq_age=$((rq_now - rq_ts))
  if [ "$rq_age" -gt "$MAX_AGE" ]; then
    log "$rq_id: $rq_tag ignored: older than 24 h (press the button again)"
    return 0
  fi
  if [ "$rq_age" -lt "-$MAX_SKEW" ]; then
    log "$rq_id: $rq_tag ignored: more than 1 h in the future (clock skew?)"
    return 0
  fi
  if [ -f "$RECEIPTS" ] && grep -Fqx "$rq_id $rq started" "$RECEIPTS" 2>/dev/null; then
    log "$rq_id: $rq_tag was interrupted; running it again"
  fi
  mkdir -p "$MAINT_DIR" 2>/dev/null
  if ! { printf '%s %s started\n' "$rq_id" "$rq" >>"$RECEIPTS"; } 2>/dev/null; then
    log "$rq_id: $rq_tag not run: cannot write the receipt $RECEIPTS (nothing was changed)"
    return 0
  fi
  chmod 700 "$MAINT_DIR" 2>/dev/null
  log "$rq_id: $rq_tag started"
  rq_outcome=done
  "$3" || rq_outcome=failed
  if ! { printf '%s %s %s\n' "$rq_id" "$rq" "$rq_outcome" >>"$RECEIPTS"; } 2>/dev/null; then
    log "$rq_id: could not record $rq_outcome in $RECEIPTS (the next start runs it again)"
    return 0
  fi
  log "$rq_id $rq_outcome"
  return 0
}

run_request resetPiState "${WOOW_MAINT_RESETPISTATE:-}" reset_pi_state
exit 0
