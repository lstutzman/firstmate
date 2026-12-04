#!/usr/bin/env bash
# tests/fm-term-in-command-substitution.test.sh - a TERM that lands inside one
# command substitution must still run the caller's TERM trap.
#
# The failure this suite pins: bash 5.2 holds a TERM that arrives while a
# command substitution runs until it next parses one. When the same command
# holds a second command substitution, the trap fires inside that parse, fails
# with "unexpected EOF while looking for matching `)'", and its exit never
# runs, so the process keeps going (the supervision host did, in CI). The
# helpers in bin/ that a process with a TERM trap runs must therefore never put
# two command substitutions in one command. Each case sources one such helper
# into a shell that traps TERM as the host does, and a stub of the first tool
# the first substitution runs sends that TERM from inside it, so the delivery
# point is fixed by the helper's own call, not by timing. The supervision
# host's own case lives in tests/fm-supervision-host.test.sh.
#
# On a bash that is not 5.2 these cases pass with or without the helpers'
# sequential form; they bite on the bash 5.2 the Ubuntu CI runners ship.
# shellcheck disable=SC2016 # single-quoted scripts expand inside their own shells
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-term-in-subst)

# make_term_stub <dir> <tool> [argument-substring]: a <tool> that, the first time
# it is called with an argument list containing the substring, sends TERM to
# $FM_TEST_TERM_TARGET and records that it did, then runs the real tool.
make_term_stub() {
  local dir=$1 tool=$2 match=${3:-} real
  real=$(command -v "$tool") || fail "fixture: $tool is not installed"
  mkdir -p "$dir/stub"
  cat > "$dir/stub/$tool" <<SH
#!/usr/bin/env bash
if [ ! -e "$dir/$tool.fired" ] && [ -n "\${FM_TEST_TERM_TARGET:-}" ]; then
  case "\$*" in
    *'$match'*) : > "$dir/$tool.fired"; kill -TERM "\$FM_TEST_TERM_TARGET" ;;
  esac
fi
exec "$real" "\$@"
SH
  chmod +x "$dir/stub/$tool"
}

# run_probe <dir> <label> <script> [arg...]: runs <script> in a shell that traps
# TERM with `exit 143` and has the stubs in <dir>/stub first on PATH, then
# asserts the stub fired and the shell ended on 143 without the trap failing to
# parse or the script running on.
run_probe() {
  local dir=$1 label=$2 script=$3 rc
  shift 3
  PATH="$dir/stub:$PATH" bash -c 'trap "exit 143" TERM; export FM_TEST_TERM_TARGET=$$; '"$script"'; echo survived' _ "$@" \
    > "$dir/out" 2> "$dir/err"
  rc=$?
  compgen -G "$dir/*.fired" >/dev/null \
    || fail "$label: the stub never sent TERM, so the case proved nothing"
  assert_no_regex 'unexpected EOF' "$dir/err" "$label: the TERM trap failed to parse"
  assert_no_regex 'survived' "$dir/out" "$label: the shell ran on after TERM"
  [ "$rc" -eq 143 ] || fail "$label: the shell ended with status $rc, not 143: $(cat "$dir/err")"
}

test_secondmate_parent_record_parse_ends_on_term_inside_its_nul_check() {
  local dir="$TMP_ROOT/parent-record"
  mkdir -p "$dir"
  printf 'schema=1\nroute=local\nparent_home=/nonexistent\n' > "$dir/.fm-secondmate-parent"
  make_term_stub "$dir" wc
  run_probe "$dir" parent-record '. "$1/bin/fm-secondmate-parent-lib.sh"; fm_secondmate_parent_record_parse "$2"' \
    "$ROOT" "$dir/.fm-secondmate-parent"
  pass "term in a helper: the secondmate parent record parse ends on TERM inside its NUL check"
}

test_parent_channel_home_id_ends_on_term_inside_its_nul_check() {
  local dir="$TMP_ROOT/channel-id" home
  home="$dir/home"
  mkdir -p "$home"
  printf 'abcdef123456\n' > "$home/.fm-secondmate-home"
  make_term_stub "$dir" wc
  run_probe "$dir" channel-id '. "$1/bin/fm-parent-channel-lib.sh"; fm_parent_channel_home_id "$2"' \
    "$ROOT" "$home"
  pass "term in a helper: the parent channel home id lookup ends on TERM inside its NUL check"
}

test_afk_announcement_ends_on_term_inside_its_first_field_read() {
  local dir="$TMP_ROOT/afk-announce" home
  home="$dir/home"
  mkdir -p "$home/state"
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" "$ROOT/bin/fm-afk-contract.sh" enter --words 'hold everything' \
    >/dev/null 2>&1 || fail "fixture: could not record the away posture"
  make_term_stub "$dir" sed '^confirmed: '
  run_probe "$dir" afk-announce '. "$1/bin/fm-afk-contract.sh"; fm_afk_contract_render_announcement "$2"' \
    "$ROOT" "$home/state/.afk-contract"
  pass "term in a helper: the away announcement render ends on TERM inside its first field read"
}

fm_test_run \
  test_secondmate_parent_record_parse_ends_on_term_inside_its_nul_check \
  test_parent_channel_home_id_ends_on_term_inside_its_nul_check \
  test_afk_announcement_ends_on_term_inside_its_first_field_read
