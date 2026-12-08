#!/usr/bin/env bash
# Tests for bin/fm-herdr-journal-repair.sh (FLEET-531): dry run by default, a
# rewrite only from a task record that a live read confirms, no Herdr mutation,
# no file deleted, and a repaired journal that session cleanup then matches.
# Canned/stateful fakes only - never a real herdr session.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-herdr-journal-repair)
FM_TEST_CLEANUP_DIRS+=("$TMP_ROOT")
trap fm_test_cleanup EXIT

FAKE="$ROOT/tests/fixtures/herdr-projection-fake.py"
HOME_DIR="$TMP_ROOT/home"
mkdir -p "$HOME_DIR/state" "$HOME_DIR/config" "$TMP_ROOT/fakebin" "$TMP_ROOT/fake"
HOME_DIR=$(cd "$HOME_DIR" && pwd -P)
cat > "$TMP_ROOT/fakebin/herdr" <<SH
#!/usr/bin/env bash
FM_FAKE_DIR="$TMP_ROOT/fake" exec python3 "$FAKE" "\$@"
SH
chmod +x "$TMP_ROOT/fakebin/herdr"
export PATH="$TMP_ROOT/fakebin:$PATH"
export FM_HOME="$HOME_DIR" FM_STATE_OVERRIDE="$HOME_DIR/state" FM_CONFIG_OVERRIDE="$HOME_DIR/config"
STATE="$HOME_DIR/state"

fake() { FM_FAKE_DIR="$TMP_ROOT/fake" python3 "$FAKE" "$@"; }

# A task whose journal and record agree (seeded by the fake). Seeding leaves its
# old workspace in place; relaunch_task's caller removes it where a park would have.
seed_task() { fake seed "$1" "$HOME_DIR" "$HOME_DIR" "$2" >/dev/null; }

# Move a seeded task to a fresh workspace under a new token, the way a relaunch
# did: the record follows, the journal does not.
relaunch_task() {  # <id> <new-token>
  local id=$1 token=$2 ws pane tab
  ws=$(fake workspace create --cwd "$HOME_DIR" --label "└ $id · p:$token" --no-focus \
    | jq -r '.result.workspace.workspace_id')
  tab=$(fake tab create --workspace "$ws" --label "fm-$id" --cwd "$HOME_DIR" | jq -r '.result.tab.tab_id')
  pane=$(fake pane list --workspace "$ws" | jq -r --arg tab "$tab" '.result.panes[] | select(.tab_id == $tab) | .pane_id')
  sed -i -e "s|^window=.*|window=default:$pane|" -e "s|^herdr_workspace_id=.*|herdr_workspace_id=$ws|" \
    -e "s|^herdr_tab_id=.*|herdr_tab_id=$tab|" -e "s|^herdr_pane_id=.*|herdr_pane_id=$pane|" "$STATE/$id.meta"
  printf '%s %s %s\n' "$ws" "$tab" "$pane"
}

repair() { "$ROOT/bin/fm-herdr-journal-repair.sh" "$@" 2>&1; }

OLD_TOKEN=aaaaaaaaaaaaaaaaaaaaaa
NEW_TOKEN=bbbbbbbbbbbbbbbbbbbbbb
seed_task stale "$OLD_TOKEN"
read -r NEW_WS NEW_TAB NEW_PANE < <(relaunch_task stale "$NEW_TOKEN")
# The park closed stale's old workspace.
python3 - "$TMP_ROOT/fake/model.json" <<'PYEOF'
import json, sys
path = sys.argv[1]
state = json.load(open(path))
for key in ("workspaces", "tabs", "panes"):
    state[key] = [item for item in state[key] if item["workspace_id"] != "husk-stale"]
json.dump(state, open(path, "w"))
PYEOF
seed_task survivor eeeeeeeeeeeeeeeeeeeeee
relaunch_task survivor ffffffffffffffffffffff >/dev/null
seed_task fine cccccccccccccccccccccc
seed_task unreadable dddddddddddddddddddddd
# Its record names a workspace that is not live, so nothing can be read for it.
sed -i -e 's|^window=.*|window=default:gone-pane|' -e 's|^herdr_workspace_id=.*|herdr_workspace_id=gone-ws|' \
  -e 's|^herdr_tab_id=.*|herdr_tab_id=gone-tab|' -e 's|^herdr_pane_id=.*|herdr_pane_id=gone-pane|' "$STATE/unreadable.meta"

cp "$STATE/stale.herdr-presentation" "$TMP_ROOT/stale.before"
cp "$STATE/fine.herdr-presentation" "$TMP_ROOT/fine.before"
cp "$STATE/survivor.herdr-presentation" "$TMP_ROOT/survivor.before"
cp "$STATE/unreadable.herdr-presentation" "$TMP_ROOT/unreadable.before"
: > "$TMP_ROOT/fake/herdr-log"
ls "$STATE" > "$TMP_ROOT/files.before"

out=$(repair); status=$?
[ "$status" -eq 0 ] || fail "dry run failed ($status): $out"
case "$out" in *"would rewrite stale: workspace_id husk-stale -> $NEW_WS"*) ;; *) fail "dry run did not report the stale journal: $out" ;; esac
case "$out" in *"skip unreadable:"*) ;; *) fail "dry run did not skip the task with no live window: $out" ;; esac
case "$out" in *"skip survivor:"*"old token"*) ;; *) fail "dry run did not skip the task whose old workspace survives: $out" ;; esac
case "$out" in *fine*) fail "dry run mentioned the journal that already agrees: $out" ;; esac
cmp "$TMP_ROOT/stale.before" "$STATE/stale.herdr-presentation" || fail "dry run changed a journal"
pass "dry run reports the stale journal, skips the unreadable task, and changes nothing"

out=$(repair --apply); status=$?
[ "$status" -eq 0 ] || fail "apply failed ($status): $out"
case "$out" in *"rewrote stale:"*) ;; *) fail "apply did not rewrite the stale journal: $out" ;; esac
grep -Fxq "workspace_id=$NEW_WS" "$STATE/stale.herdr-presentation" || fail "journal workspace_id not repaired"
grep -Fxq "tab_id=$NEW_TAB" "$STATE/stale.herdr-presentation" || fail "journal tab_id not repaired"
grep -Fxq "pane_id=$NEW_PANE" "$STATE/stale.herdr-presentation" || fail "journal pane_id not repaired"
grep -Fxq "projection_id=$NEW_TOKEN" "$STATE/stale.herdr-presentation" || fail "journal projection_id not repaired"
cmp "$TMP_ROOT/fine.before" "$STATE/fine.herdr-presentation" || fail "apply changed a journal that already agreed"
cmp "$TMP_ROOT/unreadable.before" "$STATE/unreadable.herdr-presentation" || fail "apply changed a task whose live window cannot be read"
cmp "$TMP_ROOT/survivor.before" "$STATE/survivor.herdr-presentation" || fail "apply rewrote a journal whose old workspace survives"
pass "apply rewrites only the confirmed stale journal"

# Session cleanup now matches the finished task's workspace to its journal.
(
  export FM_HERDR_SESSION_CLEANUP_SOURCE_ONLY=1
  # shellcheck source=/dev/null
  . "$ROOT/bin/fm-herdr-session-cleanup.sh"
  home_real=$(fm_herdr_cleanup_home_identity) || exit 1
  fm_herdr_cleanup_unique_match "└ stale · p:$NEW_TOKEN" default "$home_real" || exit 1
  [ "$FM_HERDR_CLEANUP_ID" = stale ] && [ "$FM_HERDR_CLEANUP_BOUND_WORKSPACE" = "$NEW_WS" ]
) || fail "session cleanup does not match the repaired journal"
pass "session cleanup matches the repaired journal"

out=$(repair --apply)
case "$out" in *"rewrote"*|*"would rewrite"*) fail "a second apply rewrote again: $out" ;; esac
pass "a second apply has nothing left to rewrite"

# Reads only: no workspace, tab or pane is created, closed, moved or renamed,
# and no state file was removed.
if grep -E '^(workspace|tab|pane) (create|close|move|rename|run|send)' "$TMP_ROOT/fake/herdr-log"; then
  fail "repair mutated Herdr"
fi
while IFS= read -r name; do
  [ -e "$STATE/$name" ] || fail "repair removed state file $name"
done < "$TMP_ROOT/files.before"
pass "repair only reads Herdr and removes no file"

out=$(repair --bogus); status=$?
[ "$status" -eq 2 ] || fail "an unknown flag exits $status, not 2: $out"
pass "an unknown flag is refused"

echo "# all fm-herdr-journal-repair tests passed"
