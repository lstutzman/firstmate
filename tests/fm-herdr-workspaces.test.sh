#!/usr/bin/env bash
# Stubbed-herdr test for bin/fm-herdr-workspaces.sh: it prints the workspaces and agents
# the fleet alarm needs whatever the home's backend, exits 4 without herdr, exits 5 on unreadable Herdr
# output, and never asks Herdr to create, close, move or rename anything.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
command -v jq >/dev/null 2>&1 || { echo 'skip: jq not found'; exit 0; }
TMP=$(mktemp -d "$(cd "${TMPDIR:-/tmp}" && pwd -P)/fm-herdr-workspaces.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/home/state" "$TMP/home/config"
cat > "$TMP/bin/herdr" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/calls"
case "$*" in
  "workspace list"*) cat "$STUB_DIR/workspaces.json" ;;
  "agent list"*) cat "$STUB_DIR/agents.json" ;;
  *) exit 9 ;;
esac
SH
chmod +x "$TMP/bin/herdr"
fail() { printf 'not ok - %s\n' "$1" >&2; exit 1; }
run() { # -> OUT, RC
  OUT=$(STUB_DIR=$TMP FM_HOME="$TMP/home" FM_BACKEND=${BACKEND:-herdr} HERDR_SESSION=stub PATH="$TMP/bin:$PATH" \
    "$ROOT/bin/fm-herdr-workspaces.sh" 2>/dev/null); RC=$?
}
printf '%s' '{"result":{"workspaces":[{"workspace_id":"w1","label":"Skipper","tab_count":1,"pane_count":2,"focused":true},{"workspace_id":"w2","label":"[2] Terminal","tab_count":1,"pane_count":1}]}}' > "$TMP/workspaces.json"
printf '%s' '{"result":{"agents":[{"agent":"claude","workspace_id":"w1","pane_id":"w1:p1","cwd":"/home/x","foreground_cwd":"/home/y","tokens":{"secret":"no"}}]}}' > "$TMP/agents.json"
run
[ "$RC" -eq 0 ] || fail "healthy herdr exited $RC"
[ "$(printf '%s' "$OUT" | jq -r '.workspaces[0] | "\(.workspace_id) \(.label) \(.tab_count) \(.pane_count)"')" = 'w1 Skipper 1 2' ] || fail "workspaces not printed: $OUT"
[ "$(printf '%s' "$OUT" | jq -r '.agents[0] | "\(.workspace_id) \(.cwd) \(.foreground_cwd)"')" = 'w1 /home/x /home/y' ] || fail "agents not printed: $OUT"
[ "$(printf '%s' "$OUT" | jq -r '.agents[0] | has("tokens")')" = false ] || fail "unrelated agent fields leaked: $OUT"
echo 'ok - workspaces and agents print as one JSON object with only the fields the alarm reads'
if grep -Eq '^(workspace (create|close|rename)|tab |pane )' "$TMP/calls"; then fail "a changing herdr call was made: $(cat "$TMP/calls")"; fi
echo 'ok - only list calls reach herdr'
BACKEND=tmux run
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r '.workspaces[0].label')" = Skipper ] || fail "another backend must still read Herdr: rc=$RC out=$OUT"
echo 'ok - a home on another backend still reads Herdr'
OUT=$(STUB_DIR=$TMP FM_HOME="$TMP/home" FM_BACKEND=herdr HERDR_SESSION=stub PATH="$TMP/nobin:/usr/bin:/bin" \
  "$ROOT/bin/fm-herdr-workspaces.sh" 2>/dev/null); RC=$?
[ "$RC" -eq 4 ] && [ -z "$OUT" ] || fail "a machine without herdr must exit 4: rc=$RC out=$OUT"
echo 'ok - a machine without herdr exits 4'
printf '%s' 'not json' > "$TMP/workspaces.json"
run
[ "$RC" -eq 5 ] || fail "unreadable workspace list must exit 5: rc=$RC"
echo 'ok - unreadable Herdr output exits 5'
