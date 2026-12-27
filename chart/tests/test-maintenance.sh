#!/usr/bin/env bash
# code-server one-shot maintenance (0.1.15, values maintenance.resetPiState; the PaaS
# 「維護」button「重設 pi 狀態」). EXECUTES the rendered maintenance.sh (settings
# ConfigMap = files/maintenance.sh) with sh/dash and bash (and busybox sh when
# OG_TEST_BUSYBOX points to one) against fake pi-data volumes:
#   * no request → nothing touched, no receipts;
#   * a new request runs once: everything under /data/pi-agent goes except home/
#     (only home/.pi goes), ide-user/, extensions/, omnigent/, .woow-maintenance/ and
#     lost+found/ — those stay byte-for-byte; a symlink is removed, never followed;
#     receipts "<id> <request> started" + "… done"; "[maintenance] resetPiState done";
#   * the same request again, or an older one already done (rollback) → untouched; only an
#     exact "<id> <request> done" receipt line counts (near misses leave it to run);
#   * not "<32 hex>.<10-digit epoch>" (incl. shell injection attempts) → untouched;
#   * older than 24 h or more than 1 h ahead → untouched (boundaries run);
#   * receipts cannot be written (a read-only file; a write that fails the way it does on a
#     100% full volume) → untouched (nothing done without a record), the log is the only trace;
#   * the receipts location is not what the script creates itself - .woow-maintenance a
#     symbolic link (also a dangling one) or a file/FIFO, receipts a symbolic link (to an
#     outside file, to /dev/null, to nothing, to itself), a FIFO, a directory, a device,
#     or a receipts file that cannot be read (write-only) -
#     → ONE log line, nothing removed, written or created (also outside the volume), exit
#     0, and no hang: every run is under a timeout (a FIFO used to block the init
#     container for ever, /dev/null or an unreadable receipts file made the request run
#     again at every start);
#   * "started" without "done" (killed mid-way) → finished at the next start;
#   * a path that cannot be removed → logged, the rest removed, done recorded, exit 0 (every
#     failure the script detects itself ends in exit 0; it has no time limit);
#   * a volume restored from a backup has no receipts: the SAME request, younger than
#     24 h, runs AGAIN (the documented limit: the platform must not re-send a request),
#     an older one does not;
#   * render: nothing new without a request; with one, only the pi-seed init env
#     WOOW_MAINT_RESETPISTATE and checksum/maintenance (sha256 of "resetPiState=<req>");
#     taking the request out renders exactly the default again (the pod is recreated
#     once more, nothing runs); odd shapes of the maintenance value never fail a render;
#     a NON-empty value that is not a string (number, true, map, list, an unquoted
#     all-digit "<hex>.<epoch>" that a values file turns into scientific notation) is
#     rendered like a request (env + checksum/maintenance: the pod is recreated) and
#     the script ignores it - requests must be sent as strings.
set -u
CHART_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; HELM="${HELM_BINARY:-helm}"
command -v yq >/dev/null 2>&1 || { echo "SKIP (maintenance): yq (mikefarah) required"; exit 0; }
rc=0
ok() { printf '  ok   %s\n' "$*"; }
bad() { printf '  FAIL %s\n' "$*"; rc=1; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', want '$3')"; fi; }

T=$(mktemp -d); trap 'chmod -R u+rwX "$T" 2>/dev/null; rm -rf "$T"' EXIT
OUT=$($HELM template svc-3a1e0001 "$CHART_DIR")
CMQ='select(.kind=="ConfigMap" and .metadata.name=="svc-3a1e0001-code-server-settings")'
printf '%s' "$OUT" | yq -N "$CMQ | .data[\"maintenance.sh\"]" >"$T/maintenance.sh"
[ -s "$T/maintenance.sh" ] || { echo "FAIL (maintenance): no maintenance.sh in the settings ConfigMap"; exit 1; }
eq "ConfigMap carries files/maintenance.sh verbatim" "$(cat "$T/maintenance.sh")" "$(cat "$CHART_DIR/files/maintenance.sh")"

# ── render ───────────────────────────────────────────────────────────────────
REQ=0123456789abcdef0123456789abcdef.1765267200
dep() { $HELM template svc-3a1e0001 "$CHART_DIR" --set-string config.sensitive.admin_password=fixed-for-the-test "$@" | yq 'select(.kind=="Deployment")'; }
D0=$(dep); D1=$(dep --set-string maintenance.resetPiState=$REQ)
eq "default: no checksum/maintenance" "$(printf '%s' "$D0" | yq '.spec.template.metadata.annotations | has("checksum/maintenance")')" false
eq "default: no WOOW_MAINT_* env anywhere" "$(printf '%s' "$D0" | yq '[.spec.template.spec | (.initContainers + .containers)[] | .env[]? | select(.name | test("^WOOW_MAINT_"))] | length')" 0
eq "request: init env WOOW_MAINT_RESETPISTATE = the request" "$(printf '%s' "$D1" | yq '.spec.template.spec.initContainers[] | select(.name=="pi-seed") | .env[] | select(.name=="WOOW_MAINT_RESETPISTATE") | .value')" "$REQ"
eq "request: no WOOW_MAINT_* env in the app containers" "$(printf '%s' "$D1" | yq '[.spec.template.spec.containers[] | .env[]? | select(.name | test("^WOOW_MAINT_"))] | length')" 0
eq "request: still exactly one init container (pi-seed)" "$(printf '%s' "$D1" | yq '[.spec.template.spec.initContainers[].name] | join(",")')" pi-seed
eq "request: checksum/maintenance = sha256(resetPiState=<request>)" "$(printf '%s' "$D1" | yq '.spec.template.metadata.annotations["checksum/maintenance"]')" "$(printf 'resetPiState=%s' "$REQ" | sha256sum | cut -d' ' -f1)"
eq "request: nothing else in the pod template changes" \
  "$(printf '%s' "$D1" | yq 'del(.spec.template.metadata.annotations["checksum/maintenance"]) | del(.spec.template.spec.initContainers[0].env[] | select(.name=="WOOW_MAINT_RESETPISTATE")) | .spec.template' | sha256sum)" \
  "$(printf '%s' "$D0" | yq '.spec.template' | sha256sum)"
eq "request: only the Deployment changes (every other object renders as without it)" \
  "$($HELM template svc-3a1e0001 "$CHART_DIR" --set-string config.sensitive.admin_password=fixed-for-the-test --set-string maintenance.resetPiState=$REQ | yq 'select(.kind != "Deployment")' | sha256sum)" \
  "$($HELM template svc-3a1e0001 "$CHART_DIR" --set-string config.sensitive.admin_password=fixed-for-the-test | yq 'select(.kind != "Deployment")' | sha256sum)"
eq "another request → another checksum (the pod is recreated)" \
  "$([ "$(printf '%s' "$D1" | yq '.spec.template.metadata.annotations["checksum/maintenance"]')" != "$(dep --set-string maintenance.resetPiState=fedcba9876543210fedcba9876543210.1765267300 | yq '.spec.template.metadata.annotations["checksum/maintenance"]')" ] && echo differs)" differs
# What the platform does on every deploy after the one that carried the request: the
# request is gone from the values. The pod template then differs from the one that
# carried it (the pod is recreated once more) but equals the default - nothing runs.
eq "taking the request out changes the pod template (recreated once more)" "$([ "$(printf '%s' "$D1" | yq '.spec.template' | sha256sum)" != "$(printf '%s' "$D0" | yq '.spec.template' | sha256sum)" ] && echo differs)" differs
eq "an empty request renders like the default" "$(dep --set-string maintenance.resetPiState= | sha256sum)" "$(printf '%s\n' "$D0" | sha256sum)"
eq "an absent maintenance map (older values) renders like the default" "$(dep --set maintenance=null | sha256sum)" "$(printf '%s\n' "$D0" | sha256sum)"
eq "an empty maintenance map renders like the default" "$(dep --set-json 'maintenance={}' | sha256sum)" "$(printf '%s\n' "$D0" | sha256sum)"
eq "a null request renders like the default" "$(dep --set maintenance.resetPiState=null | sha256sum)" "$(printf '%s\n' "$D0" | sha256sum)"
eq "a blank request renders like the default" "$(dep --set-string 'maintenance.resetPiState=   ' | sha256sum)" "$(printf '%s\n' "$D0" | sha256sum)"
# odd shapes are never a render failure (the platform writes this subtree, still)
for odd in '--set-string maintenance=oops' '--set maintenance=7' '--set maintenance.resetPiState=12345' '--set-json maintenance.resetPiState={"a":1}' '--set-json maintenance=[1,2]'; do
  # shellcheck disable=SC2086
  $HELM template svc-3a1e0001 "$CHART_DIR" $odd >/dev/null 2>&1 && ok "odd value ($odd) still renders" || bad "odd value ($odd) must not fail the render"
done
# A NON-empty value that is not a string is not "no request": the chart renders it like a request (init env +
# checksum/maintenance, so the pod is recreated) and the script ignores it (executed below, JUNK). The platform
# must send requests as strings. An unquoted all-digit "<hex>.<epoch>" in a values FILE is a float to YAML/Helm.
JUNK=()
add_junk() { # <label> <helm args...>: asserts it renders as a request and records the init env value
  aj_l=$1; shift
  aj_v=$(dep "$@" 2>/dev/null | yq '.spec.template.spec.initContainers[0].env[] | select(.name=="WOOW_MAINT_RESETPISTATE") | .value')
  aj_c=$(dep "$@" 2>/dev/null | yq '.spec.template.metadata.annotations | has("checksum/maintenance")')
  eq "non-string request ($aj_l): rendered like a request (init env set, checksum/maintenance present)" "$([ -n "$aj_v" ] && echo "$aj_c")" true
  JUNK+=("$aj_v")
}
add_junk "number" --set maintenance.resetPiState=12345
add_junk "true" --set maintenance.resetPiState=true
add_junk "map" --set-json 'maintenance.resetPiState={"a":1}'
add_junk "list" --set-json 'maintenance.resetPiState=[1,2]'
printf 'maintenance:\n  resetPiState: 12345678901234567890123456789012.1765267200\n' >"$T/unquoted-values.yaml"
add_junk "unquoted all-digit request in a values file" -f "$T/unquoted-values.yaml"
printf 'maintenance:\n  resetPiState: "12345678901234567890123456789012.1765267200"\n' >"$T/quoted-values.yaml"
eq "the same request quoted in a values file reaches the init env byte for byte" "$(dep -f "$T/quoted-values.yaml" | yq '.spec.template.spec.initContainers[0].env[] | select(.name=="WOOW_MAINT_RESETPISTATE") | .value')" "12345678901234567890123456789012.1765267200"
eq "a request padded with blanks reaches the init env trimmed" "$(dep --set-string "maintenance.resetPiState=  $REQ  " | yq '.spec.template.spec.initContainers[0].env[] | select(.name=="WOOW_MAINT_RESETPISTATE") | .value')" "$REQ"
eq "the request never reaches the ConfigMaps (only the env)" "$($HELM template svc-3a1e0001 "$CHART_DIR" --set-string maintenance.resetPiState=$REQ | yq 'select(.kind=="ConfigMap")' | grep -c "$REQ")" 0
eq "the request never reaches the Secret" "$($HELM template svc-3a1e0001 "$CHART_DIR" --set-string maintenance.resetPiState=$REQ | yq 'select(.kind=="Secret")' | grep -c "$REQ")" 0
# a password reset (helm upgrade --atomic --timeout 15s) never carries a request: it must
# leave the pod template alone, so the request is the only thing that can change it here.
eq "the admin password does not touch the maintenance part of the pod template" \
  "$(dep --set-string maintenance.resetPiState=$REQ --set-string config.sensitive.admin_password=other-password-123 | yq '.spec.template' | sha256sum)" \
  "$(printf '%s' "$D1" | yq '.spec.template' | sha256sum)"

# ── execution ────────────────────────────────────────────────────────────────
NOW=1765270000
shells="sh bash"
[ -n "${OG_TEST_BUSYBOX:-}" ] && [ -x "${OG_TEST_BUSYBOX}" ] && shells="$shells busybox"

mk_vol() { # <case dir>: a pi-data volume as the PaaS chart lays it out
  V=$1/vol; O=$1/outside
  mkdir -p "$V"/claude "$V"/codex/sessions "$V"/sessions "$V"/skills/s1 "$V"/shared "$V"/connectors \
    "$V"/home/.pi/agent "$V"/home/.pi/pi-acp "$V"/home/.ssh "$V"/home/.config/tool "$V"/home/.local/bin \
    "$V"/ide-user "$V"/extensions/ext.one-1.0.0 "$V"/omnigent/omnigent-host "$V"/lost+found "$O" \
    "$1"/workspace/project
  echo auth >"$V/auth.json"; echo settings >"$V/settings.json"; echo '{"providers":{}}' >"$V/models.json"
  echo catalogue >"$V/models-store.json"; : >"$V/.woow-pi-store"
  echo claude-login >"$V/claude/.credentials.json"; echo codex-login >"$V/codex/auth.json"
  echo transcript >"$V/sessions/s.jsonl"; echo skill >"$V/skills/s1/SKILL.md"
  echo '{"mcpServers":{}}' >"$V/shared/mcp.json"; echo connector >"$V/connectors/c.json"
  ln -s ../../skills "$V/home/.pi/agent/skills"; echo '{}' >"$V/home/.pi/pi-acp/session-map.json"
  echo private-key >"$V/home/.ssh/id_ed25519"; chmod 600 "$V/home/.ssh/id_ed25519"; chmod 700 "$V/home/.ssh"
  echo gitconfig >"$V/home/.gitconfig"; echo history >"$V/home/.bash_history"
  echo conf >"$V/home/.config/tool/conf"; echo tool >"$V/home/.local/bin/tool"; echo notes >"$V/home/notes.txt"
  echo '{"editor.fontSize": 20}' >"$V/ide-user/settings.json"; echo ext >"$V/extensions/ext.one-1.0.0/package.json"
  echo omnigent-login >"$V/omnigent/config.yaml"; echo status >"$V/omnigent/omnigent-host/status.json"
  echo fsck >"$V/lost+found/f"; echo code >"$1/workspace/project/main.py"
  # odd names at the volume root, a read-only directory, a link out of the volume
  echo x >"$V/.hidden-state"; echo x >"$V/..double-dot"; echo x >"$V/name with space"; echo x >"$V/-dash"
  mkdir -p "$V/ro/sub"; echo x >"$V/ro/sub/f"; chmod 555 "$V/ro/sub"
  echo precious >"$O/precious"; ln -s "$O" "$V/link-out"
}
# snap <volume> → a listing (type, mode, link target, sha256) of everything that must survive
snap() {
  (cd "$1" && {
    find home -path home/.pi -prune -o -printf '%y %m %p %l\n'
    find ide-user extensions omnigent lost+found .woow-maintenance -printf '%y %m %p %l\n' 2>/dev/null
    find home ide-user extensions omnigent lost+found -path home/.pi -prune -o -type f -exec sha256sum {} +
  } | sort)
}
all() { (cd "$1" && find . -printf '%y %m %p %l\n' | sort && find . -type f -exec sha256sum {} + | sort); }
# Every run is under a timeout: a script that hangs (it once did on a FIFO receipts path) is a FAIL (rc 124),
# not a test suite that never ends.
TMO=; command -v timeout >/dev/null 2>&1 && TMO="timeout ${MAINT_TEST_TIMEOUT:-20}"
run() { # <shell> <case dir> <request> [VAR=value ...]; prints the exit code (124 = timed out)
  sh_=$1; d=$2; r=$3; shift 3
  if [ "$sh_" = busybox ]; then cmd=("$OG_TEST_BUSYBOX" sh); else cmd=("$sh_"); fi
  # shellcheck disable=SC2086
  $TMO env PI_DATA="$d/vol" MAINT_NOW="$NOW" WOOW_MAINT_RESETPISTATE="$r" "$@" "${cmd[@]}" "$T/maintenance.sh" >"$d/log" 2>&1
  echo $?
}
receipts() { cat "$1/vol/.woow-maintenance/receipts" 2>/dev/null; }
gone() { # <volume> <paths...>: prints the paths that still exist
  for p in "${@:2}"; do { [ -e "$1/$p" ] || [ -L "$1/$p" ]; } && printf '%s ' "$p"; done
}
REMOVED=(auth.json settings.json models.json models-store.json .woow-pi-store claude codex sessions skills shared connectors .hidden-state ..double-dot "name with space" -dash ro link-out home/.pi)
untouched() { # <label> <case dir> <before-all>: nothing on the volume changed, nothing removed
  eq "$1: volume untouched" "$(all "$2/vol")" "$3"
}
# A receipts location that is not what the script creates itself is REFUSED (case P).
mk_rf() { # <case dir>: a volume plus an "elsewhere" directory (mode 755, one file) that no refusal may touch
  mk_vol "$1"; mkdir -p "$1/elsewhere"; chmod 755 "$1/elsewhere"; echo outside >"$1/elsewhere/target"; chmod 644 "$1/elsewhere/target"
}
refusal_case() { # <label> <case dir> <reason text>: run once (the setup is done) and check the facts of a refusal
  rf_vol=$(all "$2/vol"); rf_out=$(all "$2/elsewhere")
  rf_rc=$(run "$s" "$2" "$REQ")
  eq "$1: rc 0 and no hang (124 = timed out)" "$rf_rc" 0
  eq "$1: nothing removed, written or created on the volume" "$(all "$2/vol")" "$rf_vol"
  eq "$1: nothing changed outside the volume (content and modes)" "$(all "$2/elsewhere")" "$rf_out"
  eq "$1: exactly one log line, the refusal, with the reason" \
    "$(grep -c '' "$2/log") $(grep -c "^\[maintenance\] resetPiState: .* not run: .* $3 (refused; nothing was changed)\$" "$2/log")" "1 1"
}

# rm shim for the fail-soft case: refuses paths ending in /stuck, else the real rm.
mkdir -p "$T/shim"; REAL_RM=$(command -v rm)
printf '#!/bin/sh\nfor a in "$@"; do case $a in */stuck) echo "rm: cannot remove $a: shim" >&2; exit 1 ;; esac; done\nexec %s "$@"\n' "$REAL_RM" >"$T/shim/rm"
chmod +x "$T/shim/rm"

for s in $shells; do
  command -v "${s%% *}" >/dev/null 2>&1 || [ "$s" = busybox ] || { echo "  skip shell $s (not installed)"; continue; }
  echo "── shell: $s"

  # A: no request → nothing at all
  d="$T/$s-none"; mk_vol "$d"; B=$(all "$d/vol")
  eq "[$s] no request: rc 0" "$(run "$s" "$d" "")" 0
  untouched "[$s] no request" "$d" "$B"
  eq "[$s] no request: no output" "$(cat "$d/log")" ""

  # B: a new request runs once
  d="$T/$s-run"; mk_vol "$d"; K=$(snap "$d/vol"); W=$(all "$d/workspace")
  eq "[$s] new request: rc 0" "$(run "$s" "$d" "$REQ")" 0
  eq "[$s] new request: agent state removed" "$(gone "$d/vol" "${REMOVED[@]}")" ""
  eq "[$s] new request: home/ (but .pi), ide-user/, extensions/, omnigent/, lost+found/ byte-for-byte" "$(snap "$d/vol" | grep -v '^d 700 .woow-maintenance\|woow-maintenance/receipts')" "$K"
  eq "[$s] new request: a link out of the volume is removed, its target kept" "$(cat "$d/outside/precious" 2>/dev/null)" precious
  eq "[$s] new request: the workspace (another volume) is not touched" "$(all "$d/workspace")" "$W"
  eq "[$s] new request: receipts started + done" "$(receipts "$d")" "$(printf 'resetPiState %s started\nresetPiState %s done' "$REQ" "$REQ")"
  eq "[$s] new request: receipts dir 0700" "$(stat -c %a "$d/vol/.woow-maintenance")" 700
  eq "[$s] new request: logs '[maintenance] resetPiState done'" "$(grep -cx '\[maintenance\] resetPiState done' "$d/log")" 1
  eq "[$s] new request: logs what was kept" "$(grep -c 'kept: home/ (except .pi), ide-user/, extensions/, omnigent/' "$d/log")" 1

  # C: the same request again (e.g. a later settings change keeps the value) → untouched
  echo new-login >"$d/vol/auth.json"; mkdir -p "$d/vol/claude"; echo new >"$d/vol/claude/x"; B=$(all "$d/vol")
  eq "[$s] same request again: rc 0" "$(run "$s" "$d" "$REQ")" 0
  untouched "[$s] same request again" "$d" "$B"
  eq "[$s] same request again: says already done" "$(grep -c 'already done' "$d/log")" 1

  # D: rollback to an older request that was done → untouched
  OLD=fedcba9876543210fedcba9876543210.1765260000
  printf 'resetPiState %s started\nresetPiState %s done\n' "$OLD" "$OLD" >>"$d/vol/.woow-maintenance/receipts"
  B=$(all "$d/vol")
  eq "[$s] rollback to an older done request: rc 0" "$(run "$s" "$d" "$OLD")" 0
  untouched "[$s] rollback to an older done request" "$d" "$B"

  # E: not a platform request → untouched, no receipts
  i=0
  for bad_req in 0123456789ABCDEF0123456789ABCDEF.1765267200 0123456789abcdef0123456789abcde.1765267200 \
      0123456789abcdef0123456789abcdef0.1765267200 0123456789abcdef0123456789abcdef 0123456789abcdef0123456789abcdef. \
      0123456789abcdef0123456789abcdef.176526720 0123456789abcdef0123456789abcdef.17652672000 \
      0123456789abcdef0123456789abcdef.0765267200 0123456789abcdef0123456789abcdef.1765267200.1 \
      ".1765267200" "0123456789abcdef0123456789abcdef.1765267200 " " 0123456789abcdef0123456789abcdef.1765267200" \
      "$(printf '0123456789abcdef0123456789abcdef.1765267200\nx')" '$(touch PWNED).1765267200' \
      '0123456789abcdef0123456789abcdef.1765267200;touch PWNED' '*' 'true'; do
    i=$((i + 1)); d="$T/$s-bad$i"; mk_vol "$d"; B=$(all "$d/vol")
    r=$( (cd "$d" && run "$s" "$d" "$bad_req") )
    eq "[$s] malformed #$i: rc 0, untouched, no receipts, no side effect" \
      "$r $( [ "$(all "$d/vol")" = "$B" ] && echo untouched ) $( [ -e "$d/vol/.woow-maintenance" ] && echo receipts ) $( [ -e "$d/PWNED" ] || [ -e "$d/vol/PWNED" ] && echo PWNED ) $(grep -c 'not a platform request' "$d/log")" \
      "0 untouched   1"
  done

  # E2: what the chart renders for a non-string "request" (number, true, map, list, scientific notation of an
  #     unquoted values-file number) is ignored: rc 0, nothing removed, no receipts
  i=0
  for junk in "${JUNK[@]}"; do
    i=$((i + 1)); d="$T/$s-junk$i"; mk_vol "$d"; B=$(all "$d/vol")
    r=$(run "$s" "$d" "$junk"); u=untouched; [ "$(all "$d/vol")" = "$B" ] || u=CHANGED
    eq "[$s] non-string request #$i ($junk): rc 0, $u, no receipts, logged as ignored" \
      "$r $u $([ -e "$d/vol/.woow-maintenance" ] && echo receipts || echo no-receipts) $(grep -c 'not a platform request' "$d/log")" "0 untouched no-receipts 1"
  done

  # F: expiry — older than 24 h is ignored, exactly 24 h still runs
  d="$T/$s-expired"; mk_vol "$d"; B=$(all "$d/vol")
  eq "[$s] 24 h + 1 s old: rc 0" "$(run "$s" "$d" "0123456789abcdef0123456789abcdef.$((NOW - 86401))")" 0
  untouched "[$s] 24 h + 1 s old" "$d" "$B"
  eq "[$s] 24 h + 1 s old: says older than 24 h" "$(grep -c 'older than 24 h' "$d/log")" 1
  d="$T/$s-24h"; mk_vol "$d"
  run "$s" "$d" "0123456789abcdef0123456789abcdef.$((NOW - 86400))" >/dev/null
  eq "[$s] exactly 24 h old: runs" "$(gone "$d/vol" auth.json claude)" ""
  # G: clock skew — more than 1 h ahead is ignored, exactly 1 h runs
  d="$T/$s-future"; mk_vol "$d"; B=$(all "$d/vol")
  run "$s" "$d" "0123456789abcdef0123456789abcdef.$((NOW + 3601))" >/dev/null
  untouched "[$s] 1 h + 1 s ahead" "$d" "$B"
  eq "[$s] 1 h + 1 s ahead: says more than 1 h in the future" "$(grep -c 'more than 1 h in the future' "$d/log")" 1
  d="$T/$s-skew"; mk_vol "$d"
  run "$s" "$d" "0123456789abcdef0123456789abcdef.$((NOW + 3600))" >/dev/null
  eq "[$s] exactly 1 h ahead: runs" "$(gone "$d/vol" auth.json claude)" ""
  d="$T/$s-noclock"; mk_vol "$d"; B=$(all "$d/vol")
  run "$s" "$d" "$REQ" MAINT_NOW=not-a-number >/dev/null
  untouched "[$s] unreadable clock" "$d" "$B"

  # H: receipts cannot be written (a plain, writable-looking location that the filesystem refuses) → nothing done
  d="$T/$s-norcpt-ro"; mk_vol "$d"; mkdir -p "$d/vol/.woow-maintenance"; : >"$d/vol/.woow-maintenance/receipts"
  chmod 444 "$d/vol/.woow-maintenance/receipts"; B=$(all "$d/vol")
  if ( : >>"$d/vol/.woow-maintenance/receipts" ) 2>/dev/null; then
    echo "  skip [$s] read-only receipts file: writable anyway (running as root?)"
  else
    eq "[$s] read-only receipts file: rc 0" "$(run "$s" "$d" "$REQ")" 0
    untouched "[$s] read-only receipts file" "$d" "$B"
    eq "[$s] read-only receipts file: says cannot write the receipt" "$(grep -c 'cannot write the receipt' "$d/log")" 1
  fi
  # H2: the WRITE itself fails: on a 100% full volume the open succeeds and the write returns ENOSPC. The reset refuses
  #     (nothing removed, the pi-seed log is the only trace) while the platform's helm upgrade would still succeed (README
  #     known limit 1). Stand-in without root: file size limit 0 with SIGXFSZ ignored (the write returns EFBIG); the
  #     receipts file exists already, so nothing new is created either.
  d="$T/$s-nospace"; mk_vol "$d"; mkdir -p "$d/vol/.woow-maintenance"; : >"$d/vol/.woow-maintenance/receipts"; B=$(all "$d/vol")
  if [ "$s" = busybox ]; then cmd=("$OG_TEST_BUSYBOX" sh); else cmd=("$s"); fi
  # shellcheck disable=SC2086
  ( trap '' XFSZ; ulimit -f 0; $TMO env PI_DATA="$d/vol" MAINT_NOW="$NOW" WOOW_MAINT_RESETPISTATE="$REQ" "${cmd[@]}" "$T/maintenance.sh" 2>&1; echo "rc=$?" ) | cat >"$d/log"
  eq "[$s] write fails (full-volume stand-in): rc 0" "$(tail -n 1 "$d/log")" "rc=0"
  untouched "[$s] write fails (full-volume stand-in)" "$d" "$B"
  eq "[$s] write fails (full-volume stand-in): one log line, cannot write the receipt (nothing was changed)" "$(grep -c '^\[maintenance\]' "$d/log") $(grep -c 'cannot write the receipt .* (nothing was changed)' "$d/log")" "1 1"

  # P: the receipts location is not what the script creates itself → REFUSED: ONE log line, nothing removed,
  #    written or created (also outside the volume), exit 0, no hang. Before the guard: a link made the receipts
  #    (and a chmod 700) go outside the volume, a FIFO blocked the init container for ever, /dev/null kept nothing
  #    so the request ran again at every start.
  d="$T/$s-rf-dirlink"; mk_rf "$d"; ln -s "$d/elsewhere" "$d/vol/.woow-maintenance"
  refusal_case "[$s] .woow-maintenance is a link to a directory outside the volume" "$d" "is a symbolic link"
  eq "[$s] .woow-maintenance → outside directory: that directory kept mode 755 (it used to become 700)" "$(stat -c %a "$d/elsewhere")" 755
  d="$T/$s-rf-filelink"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"; ln -s "$d/elsewhere/target" "$d/vol/.woow-maintenance/receipts"
  refusal_case "[$s] receipts is a link to a file outside the volume" "$d" "is a symbolic link"
  eq "[$s] receipts → outside file: nothing was appended to it" "$(cat "$d/elsewhere/target")" outside
  # refused BEFORE any receipt is read: a link to an outside file that already says "this request is done" must
  # not be believed ("already done" would be a read through the link)
  d="$T/$s-rf-readlink"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"
  printf 'resetPiState %s started\nresetPiState %s done\n' "$REQ" "$REQ" >"$d/elsewhere/target"
  ln -s "$d/elsewhere/target" "$d/vol/.woow-maintenance/receipts"
  refusal_case "[$s] receipts is a link to an outside file that says the request is done (refused before it is read)" "$d" "is a symbolic link"
  d="$T/$s-rf-devnull"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"; ln -s /dev/null "$d/vol/.woow-maintenance/receipts"
  refusal_case "[$s] receipts is a link to /dev/null" "$d" "is a symbolic link"
  echo new-login >"$d/vol/auth.json"; B=$(all "$d/vol")
  eq "[$s] receipts → /dev/null: a second start does not wipe a login made since (the request used to repeat)" "$(run "$s" "$d" "$REQ") $([ "$(all "$d/vol")" = "$B" ] && echo untouched)" "0 untouched"
  eq "[$s] receipts → /dev/null: /dev/null is still the character device" "$([ -c /dev/null ] && echo device)" device
  d="$T/$s-rf-dangling"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"; ln -s "$d/elsewhere/not-there" "$d/vol/.woow-maintenance/receipts"
  refusal_case "[$s] receipts is a dangling link" "$d" "is a symbolic link"
  eq "[$s] receipts → nothing: the link target was not created" "$([ -e "$d/elsewhere/not-there" ] && echo created)" ""
  d="$T/$s-rf-dangling-dir"; mk_rf "$d"; ln -s "$d/elsewhere/no-dir" "$d/vol/.woow-maintenance"
  refusal_case "[$s] .woow-maintenance is a dangling link" "$d" "is a symbolic link"
  eq "[$s] .woow-maintenance → nothing: the link target was not created" "$([ -e "$d/elsewhere/no-dir" ] && echo created)" ""
  d="$T/$s-rf-selfloop"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"; ln -s receipts "$d/vol/.woow-maintenance/receipts"
  refusal_case "[$s] receipts is a link to itself" "$d" "is a symbolic link"
  d="$T/$s-rf-fifo"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"; mkfifo "$d/vol/.woow-maintenance/receipts"
  refusal_case "[$s] receipts is a FIFO" "$d" "is not a regular file"
  eq "[$s] receipts FIFO: still the FIFO" "$([ -p "$d/vol/.woow-maintenance/receipts" ] && echo fifo)" fifo
  d="$T/$s-rf-dir"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance/receipts"
  refusal_case "[$s] receipts is a directory" "$d" "is not a regular file"
  d="$T/$s-rf-maintfile"; mk_rf "$d"; echo occupied >"$d/vol/.woow-maintenance"
  refusal_case "[$s] .woow-maintenance is a regular file" "$d" "is not a directory"
  d="$T/$s-rf-maintfifo"; mk_rf "$d"; mkfifo "$d/vol/.woow-maintenance"
  refusal_case "[$s] .woow-maintenance is a FIFO" "$d" "is not a directory"
  d="$T/$s-rf-device"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"
  if mknod "$d/vol/.woow-maintenance/receipts" c 1 3 2>/dev/null; then
    refusal_case "[$s] receipts is a device node" "$d" "is not a regular file"
  else
    echo "  skip [$s] receipts is a device node: mknod is not permitted here (the same 'exists and is not a regular file' check is covered by the FIFO and directory cases)"
  fi
  # a receipts file this user cannot read (made write-only) hides its "done" line: before the guard the request ran
  # AGAIN at every start while it stayed in the pod template (appending started/done each time); now it is refused
  d="$T/$s-rf-unreadable"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"
  printf 'resetPiState %s started\nresetPiState %s done\n' "$REQ" "$REQ" >"$d/vol/.woow-maintenance/receipts"
  chmod 200 "$d/vol/.woow-maintenance/receipts"
  if [ -r "$d/vol/.woow-maintenance/receipts" ]; then
    echo "  skip [$s] receipts cannot be read: readable anyway (running as root?)"
  else
    refusal_case "[$s] receipts cannot be read (write-only; its done line is invisible)" "$d" "cannot be read"
    eq "[$s] unreadable receipts: a second start is refused the same way (no repeat run, nothing appended)" \
      "$(run "$s" "$d" "$REQ") $(grep -c 'cannot be read (refused; nothing was changed)$' "$d/log") $(stat -c %s "$d/vol/.woow-maintenance/receipts")" \
      "0 1 $((2 * ${#REQ} + 41))"
  fi
  # the guard refuses only those shapes: a real directory with a regular receipts file (or none yet) works as before
  d="$T/$s-rf-control"; mk_rf "$d"; mkdir -p "$d/vol/.woow-maintenance"; : >"$d/vol/.woow-maintenance/receipts"
  eq "[$s] control: a real .woow-maintenance with an empty regular receipts file runs the request" "$(run "$s" "$d" "$REQ") $(gone "$d/vol" "${REMOVED[@]}")" "0 "
  eq "[$s] control: ... and records started + done" "$(receipts "$d")" "$(printf 'resetPiState %s started\nresetPiState %s done' "$REQ" "$REQ")"

  # I: interrupted (started, no done) → finished at the next start
  d="$T/$s-resume"; mk_vol "$d"; mkdir -p "$d/vol/.woow-maintenance"
  printf 'resetPiState %s started\n' "$REQ" >"$d/vol/.woow-maintenance/receipts"
  rm -rf "$d/vol/claude" "$d/vol/auth.json"   # killed half-way through
  eq "[$s] interrupted: rc 0" "$(run "$s" "$d" "$REQ")" 0
  eq "[$s] interrupted: the rest removed" "$(gone "$d/vol" "${REMOVED[@]}")" ""
  eq "[$s] interrupted: done recorded" "$(receipts "$d" | tail -n 1)" "resetPiState $REQ done"
  eq "[$s] interrupted: says so" "$(grep -c 'interrupted' "$d/log")" 1

  # J: a path that cannot be removed → logged, the rest removed, failed recorded, rc 0
  #    (the rm shim refuses .../stuck; a shell that runs rm without PATH skips this)
  d="$T/$s-stuck"; mk_vol "$d"; mkdir -p "$d/vol/stuck"; echo x >"$d/vol/stuck/f"
  r=$(run "$s" "$d" "$REQ" PATH="$T/shim:$PATH")
  if [ -e "$d/vol/stuck" ]; then
    eq "[$s] unremovable path: rc 0" "$r" 0
    eq "[$s] unremovable path: logged" "$(grep -c 'stuck: could not remove it completely' "$d/log")" 1
    eq "[$s] unremovable path: the rest removed" "$(gone "$d/vol" "${REMOVED[@]}")" ""
    eq "[$s] unremovable path: failed recorded (no wipe at every start)" "$(receipts "$d" | tail -n 1)" "resetPiState $REQ failed"
    eq "[$s] unremovable path: logs failure" "$(grep -c 'resetPiState failed' "$d/log")" 1
  else
    echo "  skip [$s] unremovable path: this shell runs rm without PATH (no shim)"
  fi

  # K: no volume → rc 0, nothing created
  d="$T/$s-novol"; mkdir -p "$d"
  eq "[$s] no volume: rc 0" "$(run "$s" "$d" "$REQ")" 0
  eq "[$s] no volume: nothing created" "$([ -e "$d/vol" ] && echo created)" ""

  # L: home/ is a symbolic link → home/.pi is not removed through it
  d="$T/$s-homelink"; mk_vol "$d"; mv "$d/vol/home" "$d/realhome"; ln -s "$d/realhome" "$d/vol/home"
  run "$s" "$d" "$REQ" >/dev/null
  eq "[$s] home is a link: home/.pi behind it kept" "$([ -d "$d/realhome/.pi" ] && echo kept)" kept
  eq "[$s] home is a link: the link kept" "$([ -L "$d/vol/home" ] && echo kept)" kept

  # M: a fresh volume (nothing but what a first start leaves) → nothing to remove, receipts written
  d="$T/$s-fresh"; mkdir -p "$d/vol/ide-user" "$d/vol/extensions" "$d/vol/home"
  eq "[$s] fresh volume: rc 0" "$(run "$s" "$d" "$REQ")" 0
  eq "[$s] fresh volume: removed nothing" "$(grep -c 'resetPiState: removed: nothing' "$d/log")" 1
  eq "[$s] fresh volume: done recorded" "$(receipts "$d" | tail -n 1)" "resetPiState $REQ done"

  # N: the documented limit. The receipts live on the volume; a volume restored from a backup
  #    that does not have them has no record of the request. The SAME request, still in the
  #    release values and younger than 24 h, runs AGAIN. This is why the platform sends a request
  #    in ONE deploy and takes it out afterwards (README「平台怎麼用」); older than 24 h is ignored.
  d="$T/$s-restore"; mk_vol "$d"
  run "$s" "$d" "$REQ" >/dev/null
  rm -rf "$d/vol/.woow-maintenance"; mkdir -p "$d/vol/claude" "$d/vol/sessions"
  echo restored-login >"$d/vol/auth.json"; echo restored-login >"$d/vol/claude/.credentials.json"
  eq "[$s] restored volume (no receipts): the same request < 24 h old runs AGAIN" "$(run "$s" "$d" "$REQ")" 0
  eq "[$s] restored volume (no receipts): the restored agent state is removed again" "$(gone "$d/vol" auth.json claude sessions)" ""
  eq "[$s] restored volume (no receipts): receipts started + done again" "$(receipts "$d")" "$(printf 'resetPiState %s started\nresetPiState %s done' "$REQ" "$REQ")"
  rm -rf "$d/vol/.woow-maintenance"; mkdir -p "$d/vol/claude"; echo restored-login >"$d/vol/auth.json"; B=$(all "$d/vol")
  run "$s" "$d" "$REQ" MAINT_NOW=$((1765267200 + 86401)) >/dev/null
  untouched "[$s] restored volume, request older than 24 h" "$d" "$B"

  # O: only an EXACT "<id> <request> done" line counts as done. Near misses (a longer line that
  #    merely contains it, another id with the same request) leave the request to run.
  d="$T/$s-nearmiss"; mk_vol "$d"; mkdir -p "$d/vol/.woow-maintenance"
  printf 'resetPiState %s done-not\nx resetPiState %s done\nresetPiState %s done extra\notherId %s done\n' "$REQ" "$REQ" "$REQ" "$REQ" >"$d/vol/.woow-maintenance/receipts"
  printf 'resetPiState %s failed-later\notherId %s failed\n' "$REQ" "$REQ" >>"$d/vol/.woow-maintenance/receipts"
  eq "[$s] near-miss receipts: rc 0" "$(run "$s" "$d" "$REQ")" 0
  eq "[$s] near-miss receipts: the request runs (only an exact done line counts)" "$(gone "$d/vol" "${REMOVED[@]}")" ""
  eq "[$s] near-miss receipts: done recorded" "$(receipts "$d" | tail -n 1)" "resetPiState $REQ done"
done

if [ "$rc" = 0 ]; then
  echo "PASS (maintenance): render (no request = nothing; request = pi-seed env + checksum/maintenance only; taking it out = the default again), reset pi state removes the agent state and keeps home/ (but .pi), ide-user/, extensions/, omnigent/, lost+found/ byte-for-byte and never touches the workspace, runs once (receipts), rollback / malformed / non-string / expired / future / unwritable receipts / unreadable clock = untouched (only exact terminal receipts count), a receipts location that is a link, FIFO, device, directory, file where a directory belongs or an unreadable receipts file = refused with one log line and no hang (nothing touched, also outside the volume), interrupted = finished, fail-soft, a restored volume without receipts replays a request younger than 24 h (documented limit)"
else
  echo "FAIL (maintenance)"
fi
exit $rc
