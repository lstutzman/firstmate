#!/usr/bin/env bash
# Behavior tests for bin/fm-nm-run-lib.sh's polling probes: every wrapper that
# runs `no-mistakes` for a frequent automated read launches it exactly once
# with NO_MISTAKES_NO_UPDATE_CHECK=1 (no background update-check child), keeps
# stdout and the exit status, and leaves the caller's environment unchanged.
set -u

# shellcheck source=tests/lib.sh disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-nm-run-lib-tests)

test_probe_wrappers_suppress_update_checks() {
  local stub=$TMP_ROOT/stub record=$TMP_ROOT/calls wrapper out rc count
  mkdir -p "$stub"
  cat > "$stub/no-mistakes" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${NO_MISTAKES_NO_UPDATE_CHECK-unset}" >> "$NM_STUB_RECORD"
printf 'run: r1\n'
exit 17
STUB
  chmod +x "$stub/no-mistakes"
  for wrapper in fm_nm_run_bounded fm_nm_run_checked fm_nm_run; do
    : > "$record"
    rc=0
    out=$(
      # shellcheck source=bin/fm-nm-run-lib.sh disable=SC1091
      . "$ROOT/bin/fm-nm-run-lib.sh"
      NO_MISTAKES_NO_UPDATE_CHECK=0 PATH="$stub:$PATH" NM_STUB_RECORD="$record" NM_HOME=$TMP_ROOT \
        "$wrapper" "$TMP_ROOT" 10 axi status
    ) || rc=$?
    if [ "$wrapper" = fm_nm_run ]; then
      assert_equals 0 "$rc" "$wrapper must keep its fail-open status"
    else
      assert_equals 17 "$rc" "$wrapper must preserve the probe failure"
    fi
    assert_equals 'run: r1' "$out" "$wrapper lost stdout"
    count=$(wc -l < "$record" | tr -d ' ')
    assert_equals 1 "$count" "$wrapper exceeded its one-command probe budget"
    assert_equals 1 "$(cat "$record")" "$wrapper allowed a background update check"
  done
  pass 'all probe wrappers launch once with update checks disabled, keeping output and status'
}

test_probe_leaves_the_callers_environment_unchanged() {
  local stub=$TMP_ROOT/stub2
  mkdir -p "$stub"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$stub/no-mistakes"
  chmod +x "$stub/no-mistakes"
  (
    # shellcheck source=bin/fm-nm-run-lib.sh disable=SC1091
    . "$ROOT/bin/fm-nm-run-lib.sh"
    export NO_MISTAKES_NO_UPDATE_CHECK=0
    PATH="$stub:$PATH" fm_nm_run_bounded "$TMP_ROOT" 10 axi status >/dev/null
    assert_equals 0 "$NO_MISTAKES_NO_UPDATE_CHECK" 'the probe changed its caller environment'
    unset NO_MISTAKES_NO_UPDATE_CHECK
    PATH="$stub:$PATH" fm_nm_run_bounded "$TMP_ROOT" 10 axi status >/dev/null
    [ "${NO_MISTAKES_NO_UPDATE_CHECK+set}" != set ] || fail 'the probe leaked the variable into its caller'
  ) || exit 1
  pass 'the probe leaves the caller environment unchanged'
}

fm_test_run test_probe_wrappers_suppress_update_checks \
  test_probe_leaves_the_callers_environment_unchanged
