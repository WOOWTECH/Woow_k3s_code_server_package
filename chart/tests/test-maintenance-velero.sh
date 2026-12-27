#!/bin/bash
# A volume restored by Velero has a top-level .velero directory. The reset
# must never attempt to remove it, even when the volume is writable.
set -euo pipefail
unset PI_AGENT_HOME PI_AGENT_DATA_DIR
base=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export WOOW_MAINT_RESETPISTATE=0123456789abcdef0123456789abcdef.1765267200 MAINT_NOW=1765267201
mkdir "$tmp/bin"
cat > "$tmp/bin/rm" <<'EOF'
#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = "$PI_DATA/$DENY" ]; then
    echo attempted >> "$PI_DATA/../denied"
    exit 1
  fi
done
exec /bin/rm "$@"
EOF
chmod +x "$tmp/bin/rm"
for scenario in protected writable genuine-error; do
  export PI_DATA="$tmp/$scenario/volume"
  v=$PI_DATA
  mkdir -p "$v/.velero" "$v/home/.pi" "$v/npm-global" "$v/home/.local"
  mark="$v/.velero/11111111-1111-1111-1111-111111111111"
  : > "$mark"
  echo keep > "$v/home/.local/data"
  echo remove > "$v/npm-global/data"
  export DENY=none
  case "$scenario" in
    protected) DENY=.velero ;;
    genuine-error) DENY=broken; mkdir "$v/broken" ;;
  esac
  log="$tmp/$scenario/log"
  PATH="$tmp/bin:$PATH" sh "$base/files/maintenance.sh" >"$log" 2>&1
  if [ "$scenario" = genuine-error ]; then
    grep -q 'resetPiState failed' "$log"
    test -f "$tmp/$scenario/denied"
    test -d "$v/broken"
    grep -Fxq "resetPiState $WOOW_MAINT_RESETPISTATE failed" "$v/.woow-maintenance/receipts"
    if grep -Fq ' done' "$v/.woow-maintenance/receipts"; then exit 1; fi
  else
    if [ -f "$tmp/$scenario/denied" ]; then echo "FAIL $scenario: attempted to remove Velero metadata"; exit 1; fi
    grep -Fxq '[maintenance] resetPiState done' "$log"
  fi
  test -f "$mark" && test ! -s "$mark" || exit 1
  test -f "$v/home/.local/data"
  test ! -e "$v/npm-global"
  test ! -e "$v/home/.pi"
  echo 'new state' > "$v/new"
  sh "$base/files/maintenance.sh" > "$log-again" 2>&1
  test -f "$v/new"
  if [ "$scenario" = genuine-error ]; then
    grep -q 'previously failed' "$log-again"
    test -d "$v/broken"
  else
    grep -q 'already done' "$log-again"
  fi
  test "$(wc -l < "$v/.woow-maintenance/receipts")" -eq 2
  echo "PASS $scenario"
done
