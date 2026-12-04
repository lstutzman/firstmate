#!/usr/bin/env bash
# Empty-array expansion under `set -u` (FLEET-480). Bash 3.2, the stock macOS
# /bin/bash, aborts on "${arr[@]}" of an empty array; bash 4.4+ does not, so a
# Linux run cannot see the bug at run time. Two checks:
#  1. static (every host): the treehouse lease/status callers whose `--root`
#     array is empty for a default pool use the 3.2-safe form.
#  2. dynamic: fm_treehouse_slot_lease with an empty pool root, run under a
#     real bash 3.x (FM_TEST_BASH32, else /bin/bash when it is 3.x). Without
#     one this check reports a skip; it never passes by running another bash.
set -u

ROOT=$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
TMP=$(mktemp -d "${TMPDIR:-/tmp}/fm-bash32.XXXXXX") || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
fail() { echo "FAIL: $*" >&2; fails=$((fails + 1)); }

# 1. static: no unguarded "${root[@]}" in the treehouse callers.
for f in bin/fm-wake-lib.sh bin/fm-park.sh; do
  if grep -n '[ ]"${root\[@\]}"' "$ROOT/$f" >&2; then
    fail "$f expands the possibly-empty root array unguarded (bash 3.2 set -u aborts)"
  fi
done

# 2. dynamic, under bash 3.x.
b32=${FM_TEST_BASH32:-/bin/bash}
if [ -x "$b32" ] && [ "$("$b32" -c 'echo "${BASH_VERSINFO[0]}"' 2>/dev/null)" = 3 ]; then
  mkdir -p "$TMP/bin" "$TMP/pool/slot1/repo" "$TMP/project"
  cat > "$TMP/bin/treehouse" <<SH
#!/bin/sh
echo "\$*" >> "$TMP/log"
SH
  chmod +x "$TMP/bin/treehouse"
  : > "$TMP/log"
  out=$(PATH="$TMP/bin:$PATH" "$b32" -c '
    set -u
    . "$1/bin/fm-wake-lib.sh"
    fm_treehouse_slot_lease "$2" "$3" holder1
    echo "rc=$? err=$FM_TREEHOUSE_SLOT_LEASE_ERROR"
  ' _ "$ROOT" "$TMP/project" "$TMP/pool/slot1/repo" 2>&1)
  case "$out" in *"rc=0 err="*) ;; *) fail "slot lease under $b32 with empty pool root: $out" ;; esac
  grep -q '^lease slot1 --lease-holder holder1$' "$TMP/log" || fail "treehouse lease not called as expected: $(cat "$TMP/log")"
else
  echo "SKIP: no bash 3.x (set FM_TEST_BASH32 or run on macOS); dynamic lease check not run"
fi

[ "$fails" -eq 0 ] || exit 1
echo "# all fm-bash32-empty-array tests passed"
