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
  OUT=$(STUB_DIR=$TMP HOME="$TMP/uhome" FM_HOME="$TMP/home" FM_BACKEND=${BACKEND:-herdr} HERDR_SESSION=stub PATH="$TMP/bin:$PATH" \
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
[ "$(printf '%s' "$OUT" | jq -c '.children')" = '[]' ] || fail "no journals must give no children: $OUT"
# FLEET-531: child ownership rides the same read: this home's journals and those of every home under $HOME/fm-homes.
mkdir -p "$TMP/uhome/fm-homes/other/state"
printf 'version=2\nprojection_id=AAAAAAAAAAAAAAAAAAAAAA\n' > "$TMP/home/state/live.herdr-presentation"
printf 'projection_id=BBBBBBBBBBBBBBBBBBBBBB\n' > "$TMP/home/state/gone.herdr-presentation"
printf 'projection_id=CCCCCCCCCCCCCCCCCCCCCC\n' > "$TMP/uhome/fm-homes/other/state/merged.herdr-presentation"
: > "$TMP/home/state/live.meta"
: > "$TMP/uhome/fm-homes/other/state/merged.meta"
printf '%s' '{"landed":[{"id":"merged"}]}' > "$TMP/uhome/fm-homes/other/state/home-summary.json"
run
[ "$RC" -eq 0 ] || fail "children read exited $RC"
[ "$(printf '%s' "$OUT" | jq -r '.children | map("\(.task) \(.token) \(.record) \(.landed)") | sort | join(",")')" = \
  'gone BBBBBBBBBBBBBBBBBBBBBB false false,live AAAAAAAAAAAAAAAAAAAAAA true false,merged CCCCCCCCCCCCCCCCCCCCCC true true' ] \
  || fail "children not read from both homes: $OUT"
[ "$(printf '%s' "$OUT" | jq -r '.children | map(.home) | unique | length')" = 2 ] || fail "home path missing: $OUT"
echo 'ok - child ownership (token, record, landed) comes from this home and the homes under fm-homes, one row each'
printf '%s\n' 'paused [wait=steer] [dep=task/PC-7099]: Waiting for the dependency' \
  'resolved [key=other]: An unrelated decision was answered' > "$TMP/home/state/live.status"
printf '%s\n' 'paused [wait=job]: Waiting for validation' > "$TMP/uhome/fm-homes/other/state/merged.status"
printf '%s\n' 'paused [wait=steer]: Old wait' > "$TMP/home/state/gone.status"
run
[ "$RC" -eq 0 ] || fail "paused children read exited $RC"
[ "$(printf '%s' "$OUT" | jq -c '[.children[] | select(.paused == true) | .task] | sort')" = '["live","merged"]' ] \
  || fail "only recorded children in an open paused wait should be marked paused: $OUT"
printf '%s\n' 'resolved: Dependency cleared' 'done: Task finished' >> "$TMP/home/state/live.status"
printf '%s\n' 'resolved: Validation finished' >> "$TMP/uhome/fm-homes/other/state/merged.status"
run
[ "$RC" -eq 0 ] || fail "resolved children read exited $RC"
[ "$(printf '%s' "$OUT" | jq -c '[.children[].paused]')" = '[false,false,false]' ] \
  || fail "resolved and finished children should no longer be paused: $OUT"
echo 'ok - classified pauses follow the current wait and require a task record'
printf '%s' '{"result":{"workspaces":[{"workspace_id":"w9","label":"└ awaiting-merge · p:DDDDDDDDDDDDDDDDDDDDDD","agent_status":"unknown"}]}}' > "$TMP/workspaces.json"
record="$TMP/uhome/fm-homes/other/state/awaiting-merge.meta"
printf 'backend=herdr\nwindow=other-session:w9:p2\n' > "$record"
printf '%s\n' 'paused [wait=steer]: Waiting on merge' > "${record%.meta}.status"
run
[ "$RC" -eq 0 ] || fail "workspace read exited $RC"
jq -e '[.children[] | select(.workspace_id == "w9" and .label_wait != true)] == []' <<< "$OUT" >/dev/null \
  || fail "a record in another session claimed w9: $OUT"
printf 'backend=herdr\nwindow=stub:w9:p2\n' > "$record"
run
[ "$RC" -eq 0 ] || fail "workspace read exited $RC"
jq -e --arg home "$TMP/uhome/fm-homes/other" '
  [.children[] | select(.workspace_id == "w9" and .label_wait != true)] |
  length == 1 and (.[0] | .home == $home and .task == "awaiting-merge" and .record and .paused)
' <<< "$OUT" >/dev/null || fail "the current record must claim its workspace and carry the open pause: $OUT"
echo 'ok - a journal-free child carries its recorded ownership and wait only in the matching session'
# FLEET-577: a child-labelled workspace that nothing owns, whose label names exactly one paused task record, gets a
# suppression-only label_wait row: no home, no record, no token. A done wait, no task and two tasks give no row.
rm -f "$TMP"/home/state/* "$TMP"/uhome/fm-homes/other/state/*
printf '%s' '{"result":{"workspaces":[{"workspace_id":"w5","label":"└ relaunched · p:EEEEEEEEEEEEEEEEEEEEEE","agent_status":"unknown"}]}}' > "$TMP/workspaces.json"
label_wait_rows() { printf '%s' "$OUT" | jq -c '[.children[] | select(.label_wait == true)]'; }
printf 'backend=herdr\n' > "$TMP/home/state/relaunched.meta"
printf '%s\n' 'paused [cause=external]: waiting' > "$TMP/home/state/relaunched.status"
run
[ "$RC" -eq 0 ] || fail "label_wait read exited $RC"
[ "$(label_wait_rows)" = '[{"home":"","task":"","token":"","record":false,"landed":false,"paused":false,"workspace_id":"w5","label_task":"relaunched","label_wait":true}]' ] \
  || fail "one paused task record must give one label_wait row and no owner: $OUT"
printf '%s\n' 'done: finished' >> "$TMP/home/state/relaunched.status"
run
[ "$(label_wait_rows)" = '[]' ] || fail "a done wait must give no label_wait: $OUT"
printf '%s\n' 'paused [cause=external]: waiting again' >> "$TMP/home/state/relaunched.status"
printf 'backend=herdr\n' > "$TMP/uhome/fm-homes/other/state/fm-relaunched.meta"
run
[ "$(label_wait_rows)" = '[]' ] || fail "two matching tasks must give no label_wait: $OUT"
rm -f "$TMP/uhome/fm-homes/other/state/fm-relaunched.meta"
run
[ "$(label_wait_rows | jq -c '[.[].workspace_id]')" = '["w5"]' ] || fail "one paused task record must give w5 a label_wait: $OUT"
printf '%s' '{"result":{"workspaces":[{"workspace_id":"w5","label":"└ relaunched · p:EEEEEEEEEEEEEEEEEEEEEE","agent_status":"unknown"},{"workspace_id":"w6","label":"└ relaunched · p:FFFFFFFFFFFFFFFFFFFFFF","agent_status":"unknown"}]}}' > "$TMP/workspaces.json"
printf 'backend=herdr\nwindow=stub:w6:p2\n' > "$TMP/home/state/relaunched.meta"
run
[ "$(label_wait_rows)" = '[]' ] || fail "a leftover workspace of a task already placed in w6 must give no label_wait: $OUT"
printf 'backend=herdr\n' > "$TMP/home/state/relaunched.meta"
printf '%s' '{"result":{"workspaces":[{"workspace_id":"w5","label":"└ relaunched · p:EEEEEEEEEEEEEEEEEEEEEE","agent_status":"unknown"}]}}' > "$TMP/workspaces.json"
printf 'projection_id=EEEEEEEEEEEEEEEEEEEEEE\n' > "$TMP/home/state/relaunched.herdr-presentation"
run
[ "$(label_wait_rows)" = '[]' ] || fail "an owned workspace must give no label_wait: $OUT"
echo 'ok - label_wait marks only an unowned child whose label names exactly one paused task record'
printf '%s' '{"result":{"workspaces":[{"workspace_id":"w1","label":"Skipper","tab_count":1,"pane_count":2}]}}' > "$TMP/workspaces.json"
rm -f "$TMP/home/state/"*.herdr-presentation "$TMP/home/state/live.meta"; rm -rf "$TMP/uhome"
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

# A remote secondmate home (route=remote) reads the session its code root's mates run in, not default.
# The stub answers only for the session named on --session, and a stopped default session fails.
cat > "$TMP/bin/herdr" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_DIR/calls"
session=default
prev=
for a in "$@"; do [ "$prev" = --session ] && session=$a; prev=$a; done
[ -f "$STUB_DIR/sessions/$session" ] || { echo "session $session is stopped" >&2; exit 1; }
case "$1 $2" in
  "workspace list") cat "$STUB_DIR/sessions/$session/workspaces.json" ;;
  "agent list") cat "$STUB_DIR/sessions/$session/agents.json" ;;
  *) exit 9 ;;
esac
SH
mkdir -p "$TMP/sessions" "$TMP/rhome/state" "$TMP/rhome/config" "$TMP/hdir"
rm -f "$TMP/calls"
mk_session() { mkdir -p "$TMP/sessions/$1.d"; : > "$TMP/sessions/$1"; }
# stub checks "$STUB_DIR/sessions/<name>" as a file marker and reads <name>.d/*.json
# shellcheck disable=SC2016 # $session is literal stub text, not expanded here.
sed -i 's#sessions/\$session/workspaces.json#sessions/$session.d/workspaces.json#; s#sessions/\$session/agents.json#sessions/$session.d/agents.json#' "$TMP/bin/herdr"
mk_session fm-remote
printf '%s' '{"result":{"workspaces":[{"workspace_id":"r1","label":"deepthought","tab_count":1,"pane_count":1}]}}' > "$TMP/sessions/fm-remote.d/workspaces.json"
printf '%s' '{"result":{"agents":[{"agent":"claude","workspace_id":"r1","pane_id":"r1:p1","cwd":"/home/lee/fm-homes/deepthought","foreground_cwd":"/home/lee/fm-homes/deepthought"}]}}' > "$TMP/sessions/fm-remote.d/agents.json"
printf 'schema=fm-secondmate-parent.v1\nroute=remote\nparent_host=deepthought\n' > "$TMP/rhome/.fm-secondmate-parent"
rrun() { # -> OUT, RC; env: FM_HOME is the remote mate home, HOME holds ~/.firstmate
  OUT=$(env -u HERDR_SESSION STUB_DIR="$TMP" HOME="$TMP/hdir" FM_HOME="$TMP/rhome" FM_BACKEND=herdr PATH="$TMP/bin:$PATH" \
    "$ROOT/bin/fm-herdr-workspaces.sh" 2>/dev/null); RC=$?
}
rrun
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r '.workspaces[0].workspace_id')" = r1 ] || fail "remote mate home must read the fm-remote session while default is stopped: rc=$RC out=$OUT"
grep -q -- '--session fm-remote' "$TMP/calls" || fail "remote mate home did not target fm-remote: $(cat "$TMP/calls")"
echo 'ok - a remote mate home reads the fm-remote session when default is stopped'
# A selected session (~/.firstmate/remote-herdr-session) is the one the mates use.
mkdir -p "$TMP/hdir/.firstmate"; printf 'default\n' > "$TMP/hdir/.firstmate/remote-herdr-session"
mk_session default
printf '%s' '{"result":{"workspaces":[{"workspace_id":"d1","label":"x","tab_count":1,"pane_count":1}]}}' > "$TMP/sessions/default.d/workspaces.json"
printf '%s' '{"result":{"agents":[]}}' > "$TMP/sessions/default.d/agents.json"
rrun
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r '.workspaces[0].workspace_id')" = d1 ] || fail "a selected session must win over fm-remote: rc=$RC out=$OUT"
echo 'ok - a selected remote session wins over fm-remote'
rm -f "$TMP/hdir/.firstmate/remote-herdr-session" "$TMP/sessions/fm-remote"
rrun
[ "$RC" -eq 5 ] && [ -z "$OUT" ] || fail "a stopped mate session must still exit 5: rc=$RC out=$OUT"
echo 'ok - a stopped mate session still exits 5'
# A local home keeps its own session even when fm-remote exists.
mk_session fm-remote
OUT=$(STUB_DIR=$TMP HOME="$TMP/hdir" FM_HOME="$TMP/home" FM_BACKEND=herdr HERDR_SESSION=default PATH="$TMP/bin:$PATH" \
  "$ROOT/bin/fm-herdr-workspaces.sh" 2>/dev/null); RC=$?
[ "$RC" -eq 0 ] && [ "$(printf '%s' "$OUT" | jq -r '.workspaces[0].workspace_id')" = d1 ] || fail "a local home must keep its ambient session: rc=$RC out=$OUT"
echo 'ok - a local home keeps its ambient session'
