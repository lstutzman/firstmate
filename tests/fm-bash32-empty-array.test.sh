#!/usr/bin/env bash
# Empty-array expansion under `set -u` (FLEET-480). Bash 3.2, the stock macOS
# /bin/bash, aborts on "${arr[@]}" of an empty array; bash 4.4+ does not, so
# only a real bash 3.x can see the bug at run time. The check runs
# fm_treehouse_slot_lease with an empty pool root under bash 3.x
# (FM_TEST_BASH32, else /bin/bash when it is 3.x). Without one it reports a
# skip, except under FM_TEST_STOCK_BASH=1 (CI's stock macOS Bash lane), where a
# missing bash 3.x fails; it never passes by running another bash.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP=$(fm_test_tmproot fm-bash32-empty-array)

test_slot_lease_empty_pool_root() {
  local b32=${FM_TEST_BASH32:-/bin/bash} out
  # shellcheck disable=SC2016 # Expanded by the candidate interpreter.
  if ! [ -x "$b32" ] || [ "$("$b32" -c 'echo "${BASH_VERSINFO[0]}"' 2>/dev/null)" != 3 ]; then
    [ -z "${FM_TEST_STOCK_BASH:-}" ] || fail "FM_TEST_STOCK_BASH is set but $b32 is not bash 3.x"
    pass "slot lease with an empty pool root under bash 3.x # SKIP no bash 3.x (set FM_TEST_BASH32 or run on macOS)"
    return 0
  fi
  mkdir -p "$TMP/bin" "$TMP/pool/slot1/repo" "$TMP/project"
  cat > "$TMP/bin/treehouse" <<SH
#!/bin/sh
for a in "\$@"; do printf '[%s]' "\$a"; done >> "$TMP/log"
echo >> "$TMP/log"
SH
  chmod +x "$TMP/bin/treehouse"
  : > "$TMP/log"
  # shellcheck disable=SC2016 # Expanded by the bash 3.x interpreter.
  out=$(PATH="$TMP/bin:$PATH" "$b32" -c '
    set -u
    . "$1/bin/fm-wake-lib.sh"
    fm_treehouse_slot_lease "$2" "$3" holder1
    echo "rc=$? err=$FM_TREEHOUSE_SLOT_LEASE_ERROR"
  ' _ "$ROOT" "$TMP/project" "$TMP/pool/slot1/repo" 2>&1)
  case "$out" in *"rc=0 err="*) ;; *) fail "slot lease under $b32 with empty pool root: $out" ;; esac
  [ "$(cat "$TMP/log")" = '[lease][slot1][--lease-holder][holder1]' ] ||
    fail "treehouse lease argv under $b32: $(cat "$TMP/log")"
  pass "slot lease with an empty pool root under $b32 passes no stray argument and does not abort"
}

fm_test_run test_slot_lease_empty_pool_root
