#!/usr/bin/env bash
# Offline executable fixtures: quota, stale reads, secondmate work, independent
# timer delivery, reset-window dedupe, configuration and scheduler generation.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

assert_match() { printf '%s' "$1" | grep -Eq -- "$2" || fail "${3:-no match}: wanted /$2/ in: $1"; }
TMP_ROOT=$(fm_test_tmproot fm-fleet-alarm)
HOME_FIX="$TMP_ROOT/home"
# HOME points at a fixture so the alarm reads a synthetic proxy config, never the real one.
USER_FIX="$TMP_ROOT/user"
PROXY_FIX="$USER_FIX/.config/cli-proxy-api/config.yaml"
BIN_FIX="$TMP_ROOT/bin"
mkdir -p "$HOME_FIX/state" "$HOME_FIX/config" "$HOME_FIX/data" "$TMP_ROOT/mate/state" "$BIN_FIX" "${PROXY_FIX%/*}"
cp "$ROOT/bin/fm-fleet-alarm.py" "$ROOT/bin/fm_build_procs.py" "$ROOT/bin/fm-timeout-lib.sh" "$ROOT/bin/fm-env-lib.sh" "$ROOT/bin/fm-classify-lib.sh" "$ROOT/bin/fm-secondmate-registry-lib.sh" "$BIN_FIX/"
cat > "$BIN_FIX/cpa-usage-axi" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_HOME/quota-calls"
[ ! -f "$FM_HOME/quota-fail" ] || exit 1
if [ "$1" = models ]; then
  if [ "$3" = 0.25 ] && [ -f "$FM_HOME/models-recent" ]; then cat "$FM_HOME/models-recent"; else cat "$FM_HOME/models"; fi
else
  cat "$FM_HOME/accounts"
fi
SH
# A full fleet snapshot is deliberately unavailable: the alarm must not call it.
cat > "$BIN_FIX/fm-fleet-snapshot.sh" <<'SH'
#!/usr/bin/env bash
exit 99
SH
cat > "$BIN_FIX/fm-on.sh" <<'SH'
#!/usr/bin/env bash
[ ! -f "$FM_HOME/remote-slow" ] || sleep 10
# FLEET-292: only this mate's summary read hangs; its detached refresh still answers.
[ "$2" != fm-remote-file.sh ] || [ ! -f "$FM_HOME/get-slow.$1" ] || sleep 10
[ ! -f "$FM_HOME/remote-delay" ] || sleep "$(cat "$FM_HOME/remote-delay")"
if [ -f "$FM_HOME/unreachable.$1" ]; then
  # An unreachable host: the read fails at once, and a refresh spends its whole cap before failing.
  [ "$2" != fm-home-summary-refresh.sh ] || { printf '%s\n' "$*" >> "$FM_HOME/refresh-calls"; sleep 5; }
  exit 255
fi
# FLEET-325: the Herdr mate-workspace probe. herdr-missing.<id> means Herdr is not installed there (exit 4);
# with no fixture, the registered mate runs alone in a one-tab workspace.
if [ "$2" = fm-herdr-workspaces.sh ]; then
  [ ! -f "$FM_HOME/herdr-broken.$1" ] || { echo 'not json'; exit 0; }
  [ ! -f "$FM_HOME/herdr-missing.$1" ] || exit 4
  [ ! -f "$FM_HOME/herdr-ws.$1" ] || { cat "$FM_HOME/herdr-ws.$1"; exit 0; }
  home=$(sed -n "s/^- $1 - .*home: \([^;)]*\).*/\1/p" "$FM_HOME/data/secondmates.md")
  printf '{"workspaces":[{"workspace_id":"w1","label":"mate","tab_count":1}],"agents":[{"workspace_id":"w1","cwd":"%s"}]}\n' "$home"
  exit 0
fi
[ ! -f "$FM_HOME/remote-refused" ] || exit 1
[ -f "$FM_HOME/remote-summary" ] || exit 255
if [ "$2" = fm-home-summary-refresh.sh ]; then
  # The mate's own refresh: its producer takes refresh-delay seconds (default 0), then publishes the
  # staged summary, if any. --detach returns at once and leaves the producer running; any other form waits.
  printf '%s\n' "$*" >> "$FM_HOME/refresh-calls"
  [ ! -f "$FM_HOME/refresh-fails" ] || exit 1
  # refresh-cost: seconds the fm-on call itself spends (ssh and remote staging) before the job starts.
  [ ! -f "$FM_HOME/refresh-cost" ] || sleep "$(cat "$FM_HOME/refresh-cost")"
  [ -f "$FM_HOME/refresh-summary.$1" ] || exit 0
  delay=$(cat "$FM_HOME/refresh-delay" 2>/dev/null || echo 0)
  publish='sleep "$1"; cp "$2" "$3.tmp" && mv "$3.tmp" "$3"'
  if [ "$3" = --detach ]; then
    ( set -m; nohup bash -c "$publish" _ "$delay" "$FM_HOME/refresh-summary.$1" "$FM_HOME/remote-summary.$1" \
        </dev/null >/dev/null 2>&1 & )
  else
    bash -c "$publish" _ "$delay" "$FM_HOME/refresh-summary.$1" "$FM_HOME/remote-summary.$1"
  fi
  exit 0
fi
if [ -f "$FM_HOME/remote-summary.$1" ]; then cat "$FM_HOME/remote-summary.$1"; else cat "$FM_HOME/remote-summary"; fi
SH
# FLEET-331: a local home's own refresh producer. It logs the home it ran for, then publishes the staged summary.
cat > "$BIN_FIX/fm-home-summary-refresh.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$FM_HOME $*" >> "$FM_HOME/state/local-refresh-calls"
[ ! -f "$FM_HOME/local-refresh-summary" ] || cp "$FM_HOME/local-refresh-summary" "$FM_HOME/state/home-summary.json"
SH
# The local Herdr probe reads the same kind of fixtures; with none, the firstmate instance runs alone in one tab.
cat > "$BIN_FIX/fm-herdr-workspaces.sh" <<'SH'
#!/usr/bin/env bash
[ ! -f "$FM_HOME/herdr-missing.local" ] || exit 4
[ ! -f "$FM_HOME/herdr-ws.local" ] || { cat "$FM_HOME/herdr-ws.local"; exit 0; }
printf '{"workspaces":[{"workspace_id":"w1","label":"Skipper","tab_count":1}],"agents":[{"workspace_id":"w1","cwd":"%s"}]}\n' "$FM_HOME"
SH
# Exercise the real ledger publisher against the fixture home, without a watcher.
cat > "$BIN_FIX/fm-fleet-ledger.sh" <<'SH'
#!/usr/bin/env bash
exec "$ROOT/bin/fm-fleet-ledger.sh" "$@"
SH
chmod +x "$BIN_FIX/"*.sh "$BIN_FIX/cpa-usage-axi"

quota() {
  local used=$1 age=${2:-1} reset=${3:-window1}
  printf '%s\n' 'accounts[1]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:' \
    "  member@example.invalid,claude,0.2,,$used,$reset,,$age,0" > "$HOME_FIX/accounts"

}
# The watcher summary and main's own last line are always fresh here; only the
# mate's own event age and its spawn time may prove it awake.
mate() {
  local active=$1 decisions=$2 agent=$3 spawn=${4:-}
  printf -- '- mate - test domain (home: %s; scope: test; projects: alpha; added 2026-10-26)\n' "$TMP_ROOT/mate" > "$HOME_FIX/data/secondmates.md"
  python3 - "$HOME_FIX" "$TMP_ROOT/mate" "$active" "$decisions" "$agent" "$spawn" <<'PY_MATE'
from pathlib import Path
import json,sys,time
home,mate=map(Path,sys.argv[1:3])
active,decisions=map(int,sys.argv[3:5])
age=json.loads(sys.argv[5])
now=int(time.time())
summary=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',home=str(mate),generated_epoch=now,valid=True,counts=dict(in_flight=0,active_children=active,decisions_open=decisions,holds=0))
(mate/'state/home-summary.json').write_text(json.dumps(summary))
verb=__import__('os').environ.get('MATE_LINE','done')
(home/'state/mate.status').write_text(f'{verb}: no timestamp\n' if age is None else f'{verb} [at={now-age}]: agent event\n')
(home/'state/mate.meta').write_text('spawn_gen='+sys.argv[6]+'\n')
PY_MATE
}

# The orphan scan reads a fixture table, never this machine's real processes, so
# no case below depends on what happens to be running; ORPHAN_PS=ps reads the real one.
cat > "$BIN_FIX/ps-fixture" <<'SH'
#!/usr/bin/env bash
[ ! -f "$FM_HOME/ps-fixture" ] || cat "$FM_HOME/ps-fixture"
SH
chmod +x "$BIN_FIX/ps-fixture"
run_alarm() {
  local uptime=("FM_ORPHAN_UPTIME=${ORPHAN_UPTIME:-1000000}")
  [ "${ORPHAN_UPTIME:-}" != host ] || uptime=(-u FM_ORPHAN_UPTIME)
  env "${uptime[@]}" ROOT="$ROOT" FM_HOME="$HOME_FIX" HOME="$USER_FIX" PATH="$BIN_FIX:$PATH" TMPDIR="$TMP_ROOT" \
    FM_ORPHAN_PS="${ORPHAN_PS:-$BIN_FIX/ps-fixture}" python3 "${ALARM_ENTRY:-$BIN_FIX/fm-fleet-alarm.py}" "$@"
}
cat > "$HOME_FIX/models" <<'ROWS'
models[1]{account,model,requests,failed}:
  member@example.invalid,claude-opus-5-5,5,0
ROWS
# Most fixtures below test one poll, so inventory findings alarm at once here;
# the race and persistence cases near the end restore the default of two polls.
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
# Existing cases run on the seven_day fallback: the fixture HOME has no proxy config yet.
quota 0.2
mate 0 0 9000
out=$(run_alarm check)
[ -z "$out" ] || fail "idle mates and healthy quota must be silent: $out"
pass 'idle secondmate never alarms, regardless of silence'

# A home that only holds a deep or old queue still alarms: the summary's untruncated counts decide,
# not the bounded queued rows, and a queue of held rows is nothing to reconcile.
set_mate_queue() { # queued_unheld oldest_since_days_ago|none
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$@" <<'PY_QUEUE'
from pathlib import Path
import datetime,json,sys
path=Path(sys.argv[1])
value=json.loads(path.read_text())
value['counts']['queued']=int(sys.argv[2])
value['counts']['queued_unheld']=int(sys.argv[2])
value['counts'].pop('queued_oldest_since',None)
if sys.argv[3] != 'none':
    day=datetime.date.today()-datetime.timedelta(days=int(sys.argv[3]))
    value['counts']['queued_oldest_since']=day.isoformat()
path.write_text(json.dumps(value))
PY_QUEUE
}
mate 0 0 9000
set_mate_queue 30 14
[ -z "$(run_alarm check)" ] || fail 'a queue at the depth and age limits is not yet an alarm'
set_mate_queue 31 2
out=$(run_alarm check)
assert_contains "$out" 'Queue depth 31' 'a queue deeper than 30 unheld rows alarms on an otherwise idle home'
assert_contains "$out" 'mate' 'the queue-depth alarm names the home'
set_mate_queue 3 15
assert_contains "$(run_alarm check)" 'Oldest unheld queued item 15 days' 'a queued item older than 14 days alarms'
set_mate_queue 3 none
[ -z "$(run_alarm check)" ] || fail 'a summary without queue fields (older producer) raises nothing'
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_HELD'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
value=json.loads(path.read_text())
value['counts'].update(queued=260,queued_unheld=0)
path.write_text(json.dumps(value))
PY_HELD
[ -z "$(run_alarm check)" ] || fail 'a deep queue of held rows (queued_unheld 0) is not an alarm'
mate 0 0 9000
pass 'queue depth and age alarm from the summary counts, held rows excepted'

# A home can carry its own queue-depth limit (queue_depth_homes); a home without one keeps queue_depth.
mate 0 0 9000
printf '%s\n' '{"persist_polls":1,"queue_depth_homes":{"mate":300}}' > "$HOME_FIX/config/fleet-alarm.json"
set_mate_queue 253 2
[ -z "$(run_alarm check)" ] || fail 'a home queue below its own limit raises no queue-depth finding'
set_mate_queue 301 2
out=$(run_alarm check)
assert_contains "$out" 'Queue depth 301' 'a home queue above its own limit alarms'
assert_contains "$out" '(limit 300)' 'the finding names the per-home limit'
set_mate_queue 3 none; run_alarm check >/dev/null
printf '%s\n' '{"persist_polls":1,"queue_depth_homes":{"other":300}}' > "$HOME_FIX/config/fleet-alarm.json"
set_mate_queue 253 2
out=$(run_alarm check)
assert_contains "$out" '(limit 30)' 'a home without its own limit keeps queue_depth'
for bad in '[]' '{"mate":0}' '{"mate":"300"}' '{"mate":true}' '{"bad/home":5}' '{"mate":-1}'; do
  rm -f "$HOME_FIX/state/.fleet-alarm.json"
  printf '{"persist_polls":1,"queue_depth_homes":%s}\n' "$bad" > "$HOME_FIX/config/fleet-alarm.json"
  assert_contains "$(run_alarm check)" 'Fleet alarm configuration invalid' "a malformed queue_depth_homes is a configuration alarm: $bad"
done
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
set_mate_queue 3 none
pass 'queue depth: a per-home limit overrides queue_depth for that home only; a malformed one is a configuration alarm'

# A queue finding is a report for the owning home (fleet rules section 2), never a question for the captain:
# the timer sends one keyed working line per home, again only when its depth or age band is worse, and never
# lets the fleet-alarm needs-decision line carry it.
cat > "$BIN_FIX/fm-send.sh" <<'SH'
#!/usr/bin/env bash
[ "$2" = --fire-and-forget ] && printf '%s' "$3" | grep -Eq '^[a-f0-9]{16}$' || exit 1
! grep -qxF "$3" "$FM_HOME/send-ids" 2>/dev/null || exit 0
printf '%s\n' "$3" >> "$FM_HOME/send-ids"
printf '%s\n' "$*" >> "$FM_HOME/send-calls"
SH
chmod +x "$BIN_FIX/fm-send.sh"
touch "$HOME_FIX/config/fleet-ledger"
status="$HOME_FIX/state/fleet-alarm.status"
: > "$status"; rm -f "$HOME_FIX/send-calls" "$HOME_FIX/send-ids"
queue_lines() { grep -c 'key=queue-' "$status" || true; }
mate 0 0 9000
set_mate_queue 31 2
run_alarm timer
[ "$(queue_lines)" = 1 ] || fail 'a new queue finding writes exactly one line'
assert_contains "$(cat "$status")" 'working [at=' 'a queue finding is a working line'
assert_contains "$(cat "$status")" '[key=queue-depth-mate]' 'the working line is keyed per home'
assert_contains "$(cat "$status")" 'Queue depth 31' 'the working line carries the finding'
assert_not_contains "$(cat "$status")" 'needs-decision' 'a queue finding is never a needs-decision'
assert_not_contains "$(cat "$status")" 'key=fleet-alarm' 'a queue finding never uses the fleet-alarm key'
assert_contains "$(cat "$HOME_FIX/send-calls")" 'fm-mate' 'the finding is delivered to the named home'
assert_contains "$(cat "$HOME_FIX/send-calls")" 'Queue depth 31' 'the delivery carries the finding'
run_alarm timer; run_alarm timer
set_mate_queue 33 2
run_alarm timer
[ "$(queue_lines)" = 1 ] || fail 'an unchanged or same-band queue does not re-fire'
[ "$(wc -l < "$HOME_FIX/send-calls")" = 1 ] || fail 'an unchanged queue is not delivered again'
set_mate_queue 45 2
run_alarm timer
[ "$(queue_lines)" = 2 ] || fail 'a queue in a higher depth band fires once'
assert_contains "$(tail -n 1 "$status")" 'Queue depth 45' 'the worsened line carries the new depth'
run_alarm timer
[ "$(queue_lines)" = 2 ] || fail 'the worsened queue does not re-fire'
set_mate_queue 35 2
run_alarm timer
[ "$(queue_lines)" = 2 ] || fail 'an improved queue sends nothing'
set_mate_queue 45 2
run_alarm timer
[ "$(queue_lines)" = 2 ] || fail 'a queue that returns to its peak band after improving does not re-fire'
set_mate_queue 39 2; run_alarm timer; set_mate_queue 41 2; run_alarm timer
set_mate_queue 39 2; run_alarm timer; set_mate_queue 41 2; run_alarm timer
[ "$(queue_lines)" = 2 ] || fail 'a queue hovering at a band boundary below its peak does not re-fire'
saved="$TMP_ROOT/before-config"; mkdir -p "$saved"
for file in fleet-alarm.status fleet-ledger.jsonl .fleet-alarm.fleet-ledger-offset; do
  [ ! -e "$HOME_FIX/state/$file" ] || cp "$HOME_FIX/state/$file" "$saved/$file"
done
printf '%s\n' '{"persist_polls":' > "$HOME_FIX/config/fleet-alarm.json"
run_alarm timer >/dev/null 2>&1 || true
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
[ "$(queue_lines)" = 2 ] || fail 'an invalid configuration neither resolves nor re-fires an open queue finding'
run_alarm timer
[ "$(queue_lines)" = 2 ] || fail 'a queue finding open across an invalid configuration does not re-fire'
for file in fleet-alarm.status fleet-ledger.jsonl .fleet-alarm.fleet-ledger-offset; do
  if [ -e "$saved/$file" ]; then cp "$saved/$file" "$HOME_FIX/state/$file"; else rm -f "$HOME_FIX/state/$file"; fi
done
set_mate_queue 3 none
run_alarm timer
assert_contains "$(tail -n 1 "$status")" 'resolved' 'a cleared queue finding resolves its key'
assert_contains "$(tail -n 1 "$status")" '[key=queue-depth-mate]' 'the resolved line names the same key'
calls=$(wc -l < "$HOME_FIX/send-calls")
set_mate_queue 31 2
run_alarm timer
assert_contains "$(tail -n 1 "$status")" 'Queue depth 31' 'a queue that crosses again after clearing fires'
[ "$(wc -l < "$HOME_FIX/send-calls")" = $((calls + 1)) ] || fail 'a queue that crosses again after clearing is delivered once'
run_alarm timer
[ "$(wc -l < "$HOME_FIX/send-calls")" = $((calls + 1)) ] || fail 'a queue that crossed again does not re-fire'
set_mate_queue 3 none
run_alarm timer
assert_not_contains "$(cat "$status")" 'needs-decision' 'a queue finding never filed a needs-decision across its life'
set_mate_queue 3 15
run_alarm timer
assert_contains "$(tail -n 1 "$status")" 'Oldest unheld queued item 15 days' 'an old queue fires its own keyed line'
assert_contains "$(tail -n 1 "$status")" '[key=queue-age-mate]' 'the age line is keyed per home'
lines=$(wc -l < "$status")
set_mate_queue 3 16
run_alarm timer
[ "$(wc -l < "$status")" = "$lines" ] || fail 'a day more of age in the same band does not re-fire'
set_mate_queue 3 22
run_alarm timer
assert_contains "$(tail -n 1 "$status")" 'Oldest unheld queued item 22 days' 'an oldest item a week older fires once'
set_mate_queue 3 none
run_alarm timer >/dev/null
mate 0 0 9000
rm -f "$HOME_FIX/config/fleet-ledger" "$status" "$BIN_FIX/fm-send.sh" "$HOME_FIX/send-calls" "$HOME_FIX/send-ids"
pass 'a queue finding is one keyed working line per home, again only when worse, never a needs-decision'

# Child liveness can be unknown while the structured in-flight count is complete.
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_PARTIAL'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
value=json.loads(path.read_text())
value.update(valid=False, state='unknown',
             invalidity=dict(kind='child_current_unavailable', ids=['worker']),
             reason='child current state unavailable: worker')
value['counts']['in_flight']=1
path.write_text(json.dumps(value))
PY_PARTIAL
out=$(run_alarm check)
assert_contains "$out" 'holding work silent' 'partial observations retain the independent in-flight work signal'
assert_not_contains "$out" 'inventory unavailable' 'unknown child liveness does not invalidate structured work counts'
mate 0 0 0
run_alarm check >/dev/null
pass 'partial child observations retain independently trustworthy work counts'

python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_CONTRADICTION'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
value=json.loads(path.read_text())
value.update(valid=False, invalidity=dict(kind='orphan_in_flight'),
             reason='in-flight backlog item has no child metadata: worker')
path.write_text(json.dumps(value))
PY_CONTRADICTION
assert_contains "$(run_alarm check)" 'home inventory incomplete: in-flight backlog item has no child metadata: worker' 'reachable inventory contradictions retain their actual diagnostic'
mate 0 0 0
run_alarm check >/dev/null
pass 'inventory contradictions remain loud on reachable homes'

# A valid summary whose only in-flight work is done children waiting on merge is healthy.
mate 0 0 9000
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_WAITING'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
value=json.loads(path.read_text())
value['counts'].update(in_flight=1, waiting_on_merge=1)
path.write_text(json.dumps(value))
PY_WAITING
out=$(run_alarm check)
[ -z "$out" ] || fail "a done child waiting on merge must not alarm: $out"
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_WAITING_MORE'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
value=json.loads(path.read_text())
value['counts'].update(in_flight=2, waiting_on_merge=1)
path.write_text(json.dumps(value))
PY_WAITING_MORE
assert_contains "$(run_alarm check)" 'holding work silent' 'other in-flight work beside a waiting child still alarms'
mate 0 0 0
run_alarm check >/dev/null
pass 'done children waiting on merge are healthy waiting'

# A held in-flight item that declares an external wait is waiting, not silent work.
mate 0 0 9000
edit_mate_summary() { # python statements over value
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$1" <<'PY_EDIT0'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text())
exec(sys.argv[2])
path.write_text(json.dumps(value))
PY_EDIT0
}
edit_mate_summary "value['counts'].update(in_flight=1, external_wait_in_flight=1)"
out=$(run_alarm check)
[ -z "$out" ] || fail "a held in-flight item with a declared external wait must not alarm: $out"
edit_mate_summary "value['counts'].update(in_flight=2, external_wait_in_flight=1)"
assert_contains "$(run_alarm check)" 'holding work silent' 'other in-flight work beside an external wait still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 9000
edit_mate_summary "value['counts'].update(in_flight=1); value['counts'].pop('external_wait_in_flight', None)"
assert_contains "$(run_alarm check)" 'holding work silent' 'in-flight work with no declared wait still alarms'
mate 0 0 0
run_alarm check >/dev/null
pass 'a declared external wait is not silent held work'

# A home whose every in-flight item is a declared wait with its until time still ahead is waiting, not
# silent (the librarian shape: two items held until future dates, the mate quiet far past the window).
# The snapshot counts only waits whose time is ahead, so a past until time leaves the counts out and the
# finding fires as before; a wait beside other in-flight work, or an older summary, still alarms.
mate 0 0 9000
edit_mate_summary "value['counts'].update(in_flight=2, holds=0, dated_wait_in_flight=2, dated_wait_child_holds=0)"
out=$(run_alarm check)
[ -z "$out" ] || fail "in-flight items all in a dated wait must not alarm: $out"
edit_mate_summary "value['counts'].update(in_flight=2, holds=0, dated_wait_in_flight=0, dated_wait_child_holds=0)"
assert_contains "$(run_alarm check)" 'holding work silent' 'dated waits whose time has passed still alarm'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 9000
edit_mate_summary "value['counts'].update(in_flight=3, holds=0, dated_wait_in_flight=2, dated_wait_child_holds=0)"
assert_contains "$(run_alarm check)" 'holding work silent' 'other in-flight work beside dated waits still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 9000
edit_mate_summary "value['counts'].update(in_flight=2, holds=0, dated_wait_in_flight=2, dated_wait_child_holds=0, active_children=1)"
assert_contains "$(run_alarm check)" 'holding work silent' 'a working child beside dated waits still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 9000
edit_mate_summary "value['counts'].update(active_children=0, in_flight=1, holds=1, child_holds=1, dated_wait_in_flight=1, dated_wait_child_holds=1)"
out=$(run_alarm check)
[ -z "$out" ] || fail "a child paused until a future time must not alarm: $out"
edit_mate_summary "value['counts'].update(dated_wait_in_flight=1, dated_wait_child_holds=0)"
assert_contains "$(run_alarm check)" 'holding work silent' 'a paused child with no dated wait still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 9000
edit_mate_summary "value['counts'].update(in_flight=1, holds=1, child_holds=1, dated_wait_in_flight=2, dated_wait_child_holds=1)"
assert_contains "$(run_alarm check)" 'invalid work counts' 'dated waits above the in-flight count are invalid, not hidden'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 9000
edit_mate_summary "value['counts'].update(in_flight=2, holds=0, waiting_on_merge=1, external_wait_in_flight=1, dated_wait_in_flight=1, dated_wait_child_holds=0)"
assert_contains "$(run_alarm check)" 'invalid work counts' 'wait counts that together exceed the in-flight count are invalid, not hidden'
mate 0 0 0
run_alarm check >/dev/null
pass 'a dated declared wait is not silent held work'

# An offline laptop has no collected inventory, rather than a broken document.
printf -- '- gilligan - laptop (host: macbook.invalid; root: /remote/code; home: /remote/gilligan; scope: test; projects: alpha; added 2026-10-26)\n' \
  > "$HOME_FIX/data/secondmates.md"
out=$(run_alarm check)
assert_not_contains "$out" 'inventory unavailable' 'offline Gilligan without a cache does not alarm'
jq -e '.not_collected.gilligan | startswith("remote summary not collected:")' \
  "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'offline Gilligan must remain visible as not collected'
# A reachable laptop returning a malformed document must still alarm.
printf '{}\n' > "$HOME_FIX/remote-summary"
assert_contains "$(run_alarm check)" "inventory unavailable: gilligan: 'schema'" 'reachable Gilligan with a malformed inventory alarms'
mv "$HOME_FIX/remote-summary" "$HOME_FIX/offline-summary-cleared"
mate 0 0 0
run_alarm check >/dev/null
pass 'offline laptops are not collected while reachable inventory failures alarm'

quota 0.9
out=$(run_alarm check)
[ -z "$out" ] || fail "exactly 90% carrying use and exactly 10% remaining are not past either threshold: $out"
quota 0.2
run_alarm check >/dev/null
pass 'quota alarm thresholds are strict at the configured boundaries'

mkdir -p "$HOME_FIX/data" "$TMP_ROOT/mate/state"
printf -- '- mate - test domain (home: %s; scope: test; projects: alpha; added 2026-10-26)\n' "$TMP_ROOT/mate" > "$HOME_FIX/data/secondmates.md"
python3 - "$HOME_FIX" "$TMP_ROOT/mate" <<'PY_STATUS'
from pathlib import Path
import json,sys,time
home, mate = map(Path, sys.argv[1:])
now=int(time.time())
summary=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',home=str(mate),generated_epoch=now,valid=True,counts=dict(in_flight=1,active_children=0,decisions_open=0,holds=0))
(mate/'state/home-summary.json').write_text(json.dumps(summary))
with (home/'state/mate.status').open('w') as file:
    for i in range(10000):
        file.write(f'note [at={now-4000}]: ' + 'x'*512 + '\n')
    file.write(f'done [at={now-3601}]: ' + 'z'*200000 + '\n')
PY_STATUS
SECONDS=0
out=$(run_alarm check)
[ "$SECONDS" -lt 24 ] || fail 'alarm exceeded its 24-second budget with large status history'
assert_contains "$out" 'holding work silent' 'cached work inventory and actual agent events bypass fleet snapshot'
assert_not_contains "$out" 'inventory unavailable' 'large status history is readable without a full decision fold'
# Reset the alarm input for subsequent cases.
mate 0 0 0
pass 'cached summary reader completes inside budget with oversized status history'

run_alarm check >/dev/null
mate 1 0 3601
bash -c '. "$1/bin/fm-wake-lib.sh"; . "$1/bin/fm-classify-lib.sh"; f="$2/state/mate.status"; before=$(_fm_status_file_size "$f"); printf "note [at=%s]: parent answer\n" "$(date +%s)" >> "$f"; status_home_appends_record "$f" "$before" "$(_fm_status_file_size "$f")"' fleet-alarm-test "$ROOT" "$HOME_FIX"
printf 'blocked [key=pending-reply-test] [at=%s]: parent escalation\n' "$(date +%s)" >> "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'parent answer and continuity escalation cannot count as agent speech'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 3601
python3 - "$HOME_FIX" "$TMP_ROOT/mate" <<'PY_CACHE'
from pathlib import Path
import hashlib,json,sys
home,mate=map(Path,sys.argv[1:])
name,host,remote='mate','unreachable.invalid','/remote/mate'
(home/'data/secondmates.md').write_text(f'- {name} - test domain (host: {host}; root: /remote/code; home: {remote}; scope: test; projects: alpha; added 2026-10-26)\n')
summary=json.loads((mate/'state/home-summary.json').read_text())
summary['home']=remote
summary.update(valid=False, invalidity=dict(kind='child_current_unavailable'),
               reason='child current state unavailable: worker')
summary['counts'].update(in_flight=1, active_children=0)
cache=home/'state/secondmate-summary-cache'
cache.mkdir(exist_ok=True)
key=hashlib.sha256(f'{name}\n{host}\n{remote}\n'.encode()).hexdigest()
(cache/(key+'.json')).write_text(json.dumps(summary))
PY_CACHE
assert_contains "$(run_alarm check)" 'holding work silent' 'remote mate uses route-keyed cache without contacting the host'
: > "$HOME_FIX/remote-refused"
assert_contains "$(run_alarm check)" 'remote summary reader failed with exit 1' 'a reachable command failure cannot be hidden by a usable cache'
mv "$HOME_FIX/remote-refused" "$HOME_FIX/remote-refused-cleared"
python3 - "$HOME_FIX" <<'PY_SKEW'
from pathlib import Path
import json,sys,time
for path in (Path(sys.argv[1])/'state/secondmate-summary-cache').glob('*.json'):
    value=json.loads(path.read_text())
    value['generated_epoch']=int(time.time())+5
    path.write_text(json.dumps(value))
PY_SKEW
assert_not_contains "$(run_alarm check)" 'inventory unavailable' 'a cached summary from a remote clock a few seconds ahead is fresh'
python3 - "$HOME_FIX" <<'PY_CACHE'
from pathlib import Path
import json,sys
for path in (Path(sys.argv[1])/'state/secondmate-summary-cache').glob('*.json'):
    value=json.loads(path.read_text())
    value['generated_epoch']-=121*60
    path.write_text(json.dumps(value))
PY_CACHE
assert_not_contains "$(run_alarm check)" 'inventory unavailable' 'offline home with only a stale cache is not collected'
jq -e '.not_collected.mate | contains("stale")' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'offline stale cache was not recorded as not collected'
python3 - "$HOME_FIX" <<'PY_STALE_REMOTE'
from pathlib import Path
import sys
home=Path(sys.argv[1])
(home/'remote-summary').write_text(next((home/'state/secondmate-summary-cache').glob('*.json')).read_text())
PY_STALE_REMOTE
: > "$HOME_FIX/refresh-calls"
assert_contains "$(run_alarm check)" 'cached home summary is stale' 'stale inventory from a reachable home still alarms'
[ ! -s "$HOME_FIX/refresh-calls" ] || fail 'a stale summary from a home with work in flight must not be refreshed'
# FLEET-288: an idle remote home runs no watcher cycle, so the alarm asks it to republish its own
# summary, detached, and the next poll reads the fresh one before persist_polls lets the finding alarm.
remote_summary() { # <age minutes> <in_flight> <path> [decisions_open] [holds] [child_holds]
  python3 - "$1" "$2" "$3" "${4:-0}" "${5:-0}" "${6:-0}" <<'PY_RS'
import json,sys,time
summary=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',home='/remote/mate',
             generated_epoch=int(time.time())-int(sys.argv[1])*60,valid=True,
             counts=dict(in_flight=int(sys.argv[2]),active_children=0,decisions_open=int(sys.argv[4]),holds=int(sys.argv[5]),
                         child_holds=int(sys.argv[6])))
open(sys.argv[3],'w').write(json.dumps(summary))
PY_RS
}
wait_published() { # <name> <source>; the fixture's detached refresh has published <source>
  # shellcheck disable=SC2016 # The single-quoted script expands its own arguments.
  timeout 20 bash -c 'until cmp -s "$1" "$2"; do sleep 0.1; done' _ "$HOME_FIX/refresh-summary.$1" "$HOME_FIX/remote-summary.$1" \
    || fail "the detached refresh never published $1's summary"
}
remote_summary 0 0 "$HOME_FIX/remote-summary.mate"
run_alarm check >/dev/null
printf '%s\n' '{"persist_polls":2}' > "$HOME_FIX/config/fleet-alarm.json"
: > "$HOME_FIX/refresh-calls"
remote_summary 130 0 "$HOME_FIX/remote-summary.mate"
remote_summary 0 0 "$HOME_FIX/refresh-summary.mate"
assert_not_contains "$(run_alarm check)" 'cached home summary is stale' 'the first poll of an idle home with an old summary does not alarm'
[ "$(cat "$HOME_FIX/refresh-calls")" = 'mate fm-home-summary-refresh.sh --detach' ] || fail 'the idle home was asked once for a detached refresh'
jq -e '.suspect.check["mate-read:mate"] == 1' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'the first poll keeps the old summary and counts its stale finding'
wait_published mate
: > "$HOME_FIX/refresh-calls"
assert_not_contains "$(run_alarm check)" 'cached home summary is stale' 'the next poll reads the refreshed summary and the finding clears'
jq -e '.suspect.check["mate-read:mate"] == null' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'a fresh summary on the next poll must clear the stale finding'
[ ! -s "$HOME_FIX/refresh-calls" ] || fail 'a fresh remote summary must not trigger a refresh'
# FLEET-292: the refresh fm-on call itself measured about 3 s (ssh and remote staging); a cap of 3 s
# killed it before the detached job started, so the summary was never republished.
remote_summary 130 0 "$HOME_FIX/remote-summary.mate"
remote_summary 0 0 "$HOME_FIX/refresh-summary.mate"
printf '3\n' > "$HOME_FIX/refresh-cost"
run_alarm check >/dev/null
grep -qx 'mate fm-home-summary-refresh.sh --detach' "$HOME_FIX/refresh-calls" || fail 'the idle home was not asked for a refresh'
wait_published mate
mv "$HOME_FIX/refresh-cost" "$HOME_FIX/refresh-cost-cleared"
: > "$HOME_FIX/refresh-calls"
assert_not_contains "$(run_alarm check)" 'cached home summary is stale' 'a refresh call that takes 3 s completes and is read on the next poll'
# A home with work in flight still alarms on a stale summary and is never refreshed.
remote_summary 130 1 "$HOME_FIX/remote-summary.mate"
remote_summary 0 1 "$HOME_FIX/refresh-summary.mate"
run_alarm check >/dev/null
assert_contains "$(run_alarm check)" 'cached home summary is stale' 'a stale summary from a home with work in flight alarms'
[ ! -s "$HOME_FIX/refresh-calls" ] || fail 'a home with work in flight must not be refreshed'
remote_summary 0 0 "$HOME_FIX/remote-summary.mate"
run_alarm check >/dev/null
# FLEET-331: open decisions and standing captain holds do not make a home busy, so an idle home that
# only waits on the captain (the Librarian under a no-new-work order) is refreshed like any other.
remote_summary 130 0 "$HOME_FIX/remote-summary.mate" 1 1 0
remote_summary 0 0 "$HOME_FIX/refresh-summary.mate" 1 1 0
assert_not_contains "$(run_alarm check)" 'cached home summary is stale' 'the first poll of an idle home holding a captain decision does not alarm'
[ "$(cat "$HOME_FIX/refresh-calls")" = 'mate fm-home-summary-refresh.sh --detach' ] || fail 'an idle home with an open decision and a hold must be refreshed'
wait_published mate
: > "$HOME_FIX/refresh-calls"
assert_not_contains "$(run_alarm check)" 'cached home summary is stale' 'the refreshed summary of a home holding a captain decision clears the finding'
remote_summary 0 0 "$HOME_FIX/remote-summary.mate"
run_alarm check >/dev/null
# A held child (parked, paused or blocked) is work the home still holds, so its stale summary alarms and is never refreshed.
remote_summary 130 0 "$HOME_FIX/remote-summary.mate" 0 1 1
remote_summary 0 0 "$HOME_FIX/refresh-summary.mate" 0 1 1
run_alarm check >/dev/null
assert_contains "$(run_alarm check)" 'cached home summary is stale' 'a stale summary from a home with a held child alarms'
[ ! -s "$HOME_FIX/refresh-calls" ] || fail 'a home with a held child must not be refreshed'
remote_summary 0 0 "$HOME_FIX/remote-summary.mate"
run_alarm check >/dev/null
# FLEET-331: a home with no host is read from its own state directory, so the alarm refreshes it in place.
cp "$HOME_FIX/data/secondmates.md" "$HOME_FIX/data/secondmates.md.remote"
mate 0 1 9000
python3 - "$TMP_ROOT/mate" <<'PY_LOCAL'
from pathlib import Path
import json,sys
mate=Path(sys.argv[1])
fresh=json.loads((mate/'state/home-summary.json').read_text())
(mate/'local-refresh-summary').write_text(json.dumps(fresh))
fresh['generated_epoch']-=130*60
(mate/'state/home-summary.json').write_text(json.dumps(fresh))
PY_LOCAL
rm -f "$TMP_ROOT/mate/state/local-refresh-calls"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
run_alarm check >/dev/null
[ "$(cat "$TMP_ROOT/mate/state/local-refresh-calls")" = "$TMP_ROOT/mate --detach" ] || fail 'a stale idle local home must be asked to republish its own summary'
assert_not_contains "$(run_alarm check)" 'cached home summary is stale' 'a refreshed local home stops alarming'
: > "$TMP_ROOT/mate/state/local-refresh-calls"
mate 1 0 9000
python3 - "$TMP_ROOT/mate" <<'PY_LOCAL_BUSY'
from pathlib import Path
import json,sys
mate=Path(sys.argv[1])
value=json.loads((mate/'state/home-summary.json').read_text())
value['generated_epoch']-=130*60
(mate/'state/home-summary.json').write_text(json.dumps(value))
PY_LOCAL_BUSY
assert_contains "$(run_alarm check)" 'cached home summary is stale' 'a stale local home with live work still alarms'
[ ! -s "$TMP_ROOT/mate/state/local-refresh-calls" ] || fail 'a local home with live work must not be refreshed'
mate 0 0 0
rm -f "$TMP_ROOT/mate/local-refresh-summary"
mv "$HOME_FIX/data/secondmates.md.remote" "$HOME_FIX/data/secondmates.md"
printf '%s\n' '{"persist_polls":2}' > "$HOME_FIX/config/fleet-alarm.json"
run_alarm check >/dev/null
# A failed refresh leaves an idle home's stale summary alarming once persist_polls is reached.
remote_summary 130 0 "$HOME_FIX/remote-summary.mate"
mv "$HOME_FIX/refresh-summary.mate" "$HOME_FIX/refresh-summary.mate-cleared"
: > "$HOME_FIX/refresh-fails"
run_alarm check >/dev/null
assert_contains "$(run_alarm check)" 'cached home summary is stale' 'a failed refresh leaves a stale summary alarming'
mv "$HOME_FIX/refresh-fails" "$HOME_FIX/refresh-fails-cleared"
mv "$HOME_FIX/remote-summary.mate" "$HOME_FIX/remote-summary.mate-cleared"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
: > "$HOME_FIX/refresh-calls"
python3 - "$HOME_FIX" <<'PY_REMOTE'
from pathlib import Path
import json,sys,time
home=Path(sys.argv[1])
value=json.loads(next((home/'state/secondmate-summary-cache').glob('*.json')).read_text())
value['generated_epoch']=int(time.time())+5
(home/'remote-summary').write_text(json.dumps(value))
PY_REMOTE
mv "$HOME_FIX/state/secondmate-summary-cache" "$HOME_FIX/parent-cache-disabled"
# Clearing the prior read failure must not rearm the existing silence alarm.
assert_not_contains "$(run_alarm check)" 'inventory unavailable' 'published remote summary is read even without a fresh parent copy'
mv "$HOME_FIX/remote-summary" "$HOME_FIX/remote-summary-cleared"
mate 0 0 0
run_alarm check >/dev/null
pass 'cached remote inventory and parent-channel silence preserve source and freshness boundaries'

# One slow remote must leave enough budget to evaluate another mate locally.
mate 1 0 3601
printf -- '- slow - test domain (host: unreachable.invalid; root: /remote/code; home: /remote/slow; scope: test; projects: alpha; added 2026-10-26)\n' > "$HOME_FIX/slow-registry"
cat "$HOME_FIX/data/secondmates.md" >> "$HOME_FIX/slow-registry"
mv "$HOME_FIX/slow-registry" "$HOME_FIX/data/secondmates.md"
: > "$HOME_FIX/remote-slow"
printf '%s\n' '{"budget_seconds":3,"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
SECONDS=0
out=$(run_alarm check)
[ "$SECONDS" -lt 3 ] || fail 'slow remote starved the alarm budget'
assert_contains "$out" 'holding work silent' 'local mate is checked despite a slow remote'
assert_not_contains "$out" 'inventory unavailable: slow' 'a remote collection timeout without a cache does not alarm'
jq -e '.not_collected.slow != null' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'timed-out remote collection was not recorded'
mv "$HOME_FIX/remote-slow" "$HOME_FIX/remote-slow-cleared"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
mate 0 0 0
run_alarm check >/dev/null
pass 'slow remote summary reads do not starve the silent-mate check'

# A remote read that takes a few seconds must not be cut short because many local mates are registered:
# the budget is shared among the remote reads still to come, not among every mate (FLEET-142).
python3 - "$HOME_FIX" "$TMP_ROOT" <<'PY_MANY'
from pathlib import Path
import json,sys,time
home,root=map(Path,sys.argv[1:])
rows=['- far - test domain (host: far.invalid; root: /remote/code; home: /remote/far; scope: test; projects: alpha; added 2026-10-26)']
base=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',valid=True)
for n in range(9):
    mate=root/f'idle{n}'
    (mate/'state').mkdir(parents=True,exist_ok=True)
    (mate/'state/home-summary.json').write_text(json.dumps(dict(base,home=str(mate),generated_epoch=int(time.time()),
        counts=dict(in_flight=0,active_children=0,decisions_open=0,holds=0))))
    rows.append(f'- idle{n} - test domain (home: {mate}; scope: test; projects: alpha; added 2026-10-26)')
(home/'data/secondmates.md').write_text('\n'.join(rows)+'\n')
(home/'remote-summary').write_text(json.dumps(dict(base,home='/remote/far',generated_epoch=int(time.time()),
    counts=dict(in_flight=1,active_children=1,decisions_open=0,holds=0))))
now=int(time.time())
(home/'state/far.status').write_text(f'done [at={now-7200}]: old line\n')
(home/'state/far.meta').write_text('spawn_gen=s1\n')
PY_MANY
printf '3\n' > "$HOME_FIX/remote-delay"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
out=$(run_alarm check)
assert_contains "$out" 'holding work silent over 60 minutes: far' 'a 3-second remote read finishes among many registered mates'
assert_not_contains "$out" 'inventory unavailable' 'a slow remote read is read, not cached or dropped'
jq -e '(.not_collected.far // null) == null' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'remote read was cut short by the shared budget'
rm -f "$HOME_FIX/remote-delay" "$HOME_FIX/remote-summary"
pass 'remote reads share the budget among remote reads, not among every registered mate'

# A remote-registered mate (slarti's shape): its own line is old and it holds work, but its summary shows a
# held child that wrote its status within the silence window, so it is not silent. Each mate has its own
# poll state, so the fresh and the old child cases use different mates.
python3 - "$HOME_FIX" <<'PY_REMOTE_KID'
from pathlib import Path
import json,sys,time
home=Path(sys.argv[1])
now=int(time.time())
names=('kidfresh','kidold','kidnone')
(home/'data/secondmates.md').write_text(''.join(
    f'- {n} - test domain (host: {n}.invalid; root: /remote/code; home: /remote/{n}; scope: test; projects: alpha; added 2026-10-26)\n' for n in names))
base=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',valid=True)
def summary(name,write):
    row=dict(id='child',kind='ship',state='working',source='pane',endpoint=dict(exists=True))
    if write is not None:
        row['status_write_epoch']=now-write
    return json.dumps(dict(base,home=f'/remote/{name}',generated_epoch=now,endpoints=[row],
        counts=dict(in_flight=1,active_children=1,decisions_open=0,holds=0)))
for name,write in (('kidfresh',600),('kidold',3*3600),('kidnone',None)):
    (home/f'remote-summary.{name}').write_text(summary(name,write))
    (home/f'state/{name}.status').write_text(f'done [at={now-7200}]: old line\n')
    (home/f'state/{name}.meta').write_text('spawn_gen=s1\n')
PY_REMOTE_KID
: > "$HOME_FIX/remote-summary"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
out=$(run_alarm check)
assert_not_contains "$out" 'silent over 60 minutes: kidfresh' 'a remote mate whose held child wrote its status within the window is not silent'
assert_contains "$out" 'silent over 60 minutes: kidold' 'a remote mate whose held child status is old still alarms'
assert_contains "$out" 'silent over 60 minutes: kidnone' 'an older remote summary without child status times keeps the ordinary check'
rm -f "$HOME_FIX"/remote-summary*
pass 'a remote mate with a recently written child status is not silent'

# FLEET-288: an idle home's refresh runs detached, so a producer slower than the whole budget does not
# take the share of the remote home read after it.
python3 - "$HOME_FIX" <<'PY_SLOW_REFRESH'
from pathlib import Path
import json,sys,time
home=Path(sys.argv[1])
rows=[f'- {n} - test domain (host: {n}.invalid; root: /remote/code; home: /remote/{n}; scope: test; projects: alpha; added 2026-10-26)'
      for n in ('quiet','distant')]
(home/'data/secondmates.md').write_text('\n'.join(rows)+'\n')
base=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',valid=True)
now=int(time.time())
def summary(name,age,in_flight):
    return json.dumps(dict(base,home=f'/remote/{name}',generated_epoch=now-age,
        counts=dict(in_flight=in_flight,active_children=in_flight,decisions_open=0,holds=0)))
(home/'remote-summary.quiet').write_text(summary('quiet',130*60,0))
(home/'refresh-summary.quiet').write_text(summary('quiet',0,0))
(home/'remote-summary.distant').write_text(summary('distant',0,1))
(home/'state/distant.status').write_text(f'done [at={now-7200}]: old line\n')
(home/'state/distant.meta').write_text('spawn_gen=s1\n')
PY_SLOW_REFRESH
: > "$HOME_FIX/remote-summary"
: > "$HOME_FIX/refresh-calls"
printf '6\n' > "$HOME_FIX/refresh-delay"
# A blocking refresh would hold its share, about 3 of the 12 seconds, so the poll must finish well inside it.
printf '%s\n' '{"budget_seconds":12,"persist_polls":2}' > "$HOME_FIX/config/fleet-alarm.json"
SECONDS=0
out=$(run_alarm check)
[ "$SECONDS" -lt 3 ] || fail "the alarm waited $SECONDS seconds on a slow idle-home refresh"
grep -qx 'quiet fm-home-summary-refresh.sh --detach' "$HOME_FIX/refresh-calls" || fail 'the idle home was not asked for a detached refresh'
assert_contains "$out" 'holding work silent over 60 minutes: distant' 'the home read after a slow refresh keeps its budget share'
jq -e '(.not_collected.distant // null) == null' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'a slow refresh cut the later remote read short'
wait_published quiet
assert_not_contains "$(run_alarm check)" 'cached home summary is stale' 'the slow refresh is read on the next poll'
mv "$HOME_FIX/refresh-delay" "$HOME_FIX/refresh-delay-cleared"
for n in quiet distant; do mv "$HOME_FIX/remote-summary.$n" "$HOME_FIX/remote-summary.$n-cleared"; done
mv "$HOME_FIX/refresh-summary.quiet" "$HOME_FIX/refresh-summary.quiet-cleared"
rm -f "$HOME_FIX/remote-summary"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'a slow idle-home refresh runs detached and is read on the next poll'

# FLEET-292: a remote read that times out leaves the stale parent cache standing in for it. An idle home
# with no open decision is still asked to republish; a busy one is not.
python3 - "$HOME_FIX" <<'PY_FALLBACK'
from pathlib import Path
import hashlib,json,sys,time
home=Path(sys.argv[1])
rows=[f'- {n} - test domain (host: {n}.invalid; root: /remote/code; home: /remote/{n}; scope: test; projects: alpha; added 2026-10-26)'
      for n in ('coldidle','coldbusy')]
(home/'data/secondmates.md').write_text('\n'.join(rows)+'\n')
cache=home/'state/secondmate-summary-cache'
cache.mkdir(parents=True,exist_ok=True)
base=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',valid=True)
for name,in_flight in (('coldidle',0),('coldbusy',1)):
    digest=hashlib.sha256(f'{name}\n{name}.invalid\n/remote/{name}\n'.encode()).hexdigest()
    (cache/(digest+'.json')).write_text(json.dumps(dict(base,home=f'/remote/{name}',generated_epoch=int(time.time())-130*60,
        counts=dict(in_flight=in_flight,active_children=in_flight,decisions_open=0,holds=0))))
    (home/f'get-slow.{name}').write_text('')
(home/'remote-summary').write_text('{}')
PY_FALLBACK
: > "$HOME_FIX/refresh-calls"
printf '%s\n' '{"budget_seconds":12,"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
run_alarm check >/dev/null
grep -qx 'coldidle fm-home-summary-refresh.sh --detach' "$HOME_FIX/refresh-calls" \
  || fail 'a timed-out read with a stale idle cache must still ask the home to republish'
if grep -q coldbusy "$HOME_FIX/refresh-calls"; then fail 'a stale cache from a busy home must not trigger a refresh'; fi
[ "$(wc -l < "$HOME_FIX/refresh-calls")" -eq 1 ] || fail 'only the idle home was asked to republish'
rm -f "$HOME_FIX/get-slow.coldidle" "$HOME_FIX/get-slow.coldbusy" "$HOME_FIX/remote-summary"
rm -rf "$HOME_FIX/state/secondmate-summary-cache"
pass 'a remote read that times out still refreshes an idle home with a stale cache, never a busy one'

# FLEET-292: an unreachable home (exit 255) is not asked to republish, so two of them listed first cannot
# spend the shared refresh allowance that a reachable stale idle home after them needs.
python3 - "$HOME_FIX" <<'PY_UNREACHABLE'
from pathlib import Path
import hashlib,json,sys,time
home=Path(sys.argv[1])
names=('down1','down2','upidle')
rows=[f'- {n} - test domain (host: {n}.invalid; root: /remote/code; home: /remote/{n}; scope: test; projects: alpha; added 2026-10-26)'
      for n in names]
(home/'data/secondmates.md').write_text('\n'.join(rows)+'\n')
cache=home/'state/secondmate-summary-cache'
cache.mkdir(parents=True,exist_ok=True)
base=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',valid=True,
          counts=dict(in_flight=0,active_children=0,decisions_open=0,holds=0))
for name in names:
    stale=json.dumps(dict(base,home=f'/remote/{name}',generated_epoch=int(time.time())-130*60))
    if name.startswith('down'):
        digest=hashlib.sha256(f'{name}\n{name}.invalid\n/remote/{name}\n'.encode()).hexdigest()
        (cache/(digest+'.json')).write_text(stale)
        (home/f'unreachable.{name}').write_text('')
    else:
        (home/f'remote-summary.{name}').write_text(stale)
(home/'remote-summary').write_text('{}')
PY_UNREACHABLE
: > "$HOME_FIX/refresh-calls"
printf '%s\n' '{"budget_seconds":12,"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
run_alarm check >/dev/null
grep -qx 'upidle fm-home-summary-refresh.sh --detach' "$HOME_FIX/refresh-calls" \
  || fail 'unreachable homes ahead of a reachable stale idle home must not starve its refresh'
if grep -q '^down' "$HOME_FIX/refresh-calls"; then fail 'an unreachable home must not be asked to republish'; fi
rm -f "$HOME_FIX"/unreachable.down* "$HOME_FIX/remote-summary.upidle" "$HOME_FIX/remote-summary"
rm -rf "$HOME_FIX/state/secondmate-summary-cache"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'unreachable homes are not refreshed and leave the refresh allowance for a reachable idle home'

# FLEET-292: remote reads run together, so five homes at 3 seconds each fit a 12-second budget that
# serial reads (15 seconds) could not, and every home is collected.
python3 - "$HOME_FIX" <<'PY_PARALLEL'
from pathlib import Path
import json,sys,time
home=Path(sys.argv[1])
names=[f'par{n}' for n in range(5)]
rows=[f'- {n} - test domain (host: {n}.invalid; root: /remote/code; home: /remote/{n}; scope: test; projects: alpha; added 2026-10-26)' for n in names]
(home/'data/secondmates.md').write_text('\n'.join(rows)+'\n')
base=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',valid=True)
for n in names:
    (home/f'remote-summary.{n}').write_text(json.dumps(dict(base,home=f'/remote/{n}',generated_epoch=int(time.time()),
        counts=dict(in_flight=0,active_children=0,decisions_open=0,holds=0))))
(home/'remote-summary').write_text('{}')
PY_PARALLEL
printf '3\n' > "$HOME_FIX/remote-delay"
SECONDS=0
out=$(run_alarm check)
[ "$SECONDS" -lt 9 ] || fail "five 3-second remote reads took $SECONDS seconds: they ran one after another"
assert_not_contains "$out" 'inventory unavailable' 'every home is read inside the budget'
jq -e '(.not_collected // {}) == {}' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'a remote home was left uncollected inside the budget'
rm -f "$HOME_FIX/remote-delay" "$HOME_FIX/remote-summary" "$HOME_FIX"/remote-summary.par*
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'remote summary reads run in parallel and leave budget for the readers after them'

cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[2]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  exhausted@example.invalid,claude,0.1,,1.0,window1,,1,0
  member@example.invalid,claude,0.1,,0.2,window1,,1,0
ROWS
out=$(run_alarm check)
[ -z "$out" ] || fail "exhausted idle account with pool headroom must not alarm: $out"
mate 1 0 3601
out=$(run_alarm check)
assert_contains "$out" 'holding work silent' 'silent mate alarms'
case "$out" in *'7d 100%'*|*'account pressure'*|*'Serving Claude accounts'*) fail "a non-quota alarm must not carry per-account quota text: $out" ;; esac
mate 0 0 0
quota 0.2

# A child task status written within the silence window is mate activity: the mate holds work and its
# own last line is old, but one of its children posted recently, so it is not silent.
run_alarm check >/dev/null
mate 1 0 3601
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_KID'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text())
value['active_children']=[dict(id='kid-fresh',kind='ship',state='working',source='pane')]
value['ships']=[dict(id='kid-old',kind='scout')]
path.write_text(json.dumps(value))
PY_KID
printf 'working: still going\n' > "$TMP_ROOT/mate/state/kid-fresh.status"
printf 'working: old\n' > "$TMP_ROOT/mate/state/kid-old.status"
TZ=UTC touch -t "$(date -u -r "$(( $(date +%s) - 10800 ))" +%Y%m%d%H%M.%S 2>/dev/null || date -u -d "@$(( $(date +%s) - 10800 ))" +%Y%m%d%H%M.%S)" "$TMP_ROOT/mate/state/kid-old.status"
printf 'working: not a held child\n' > "$TMP_ROOT/mate/state/stranger.status"
[ -z "$(run_alarm check)" ] || fail 'a child status written within the silence window is activity, not silence'
TZ=UTC touch -t "$(date -u -r "$(( $(date +%s) - 10800 ))" +%Y%m%d%H%M.%S 2>/dev/null || date -u -d "@$(( $(date +%s) - 10800 ))" +%Y%m%d%H%M.%S)" "$TMP_ROOT/mate/state/kid-fresh.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a mate whose own line and every held child status are old still alarms (an unlisted status file does not count)'
rm -f "$TMP_ROOT"/mate/state/kid-*.status "$TMP_ROOT/mate/state/stranger.status"
mate 0 0 0
quota 0.2
run_alarm check >/dev/null
pass 'a recent child task status counts as mate activity'
run_alarm check >/dev/null
pass 'idle exhausted account does not alarm while the pool has headroom'

# Several carrying accounts: failed-only requests and other providers do not qualify.
cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[3]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  first@example.invalid,claude,0.1,,0.91,window1,,1,0
  second@example.invalid,claude,0.1,,0.92,window1,,1,0
  failed@example.invalid,claude,0.1,,1.0,window1,,1,0
ROWS
cat > "$HOME_FIX/models" <<'ROWS'
models[4]{account,model,requests,failed}:
  first@example.invalid,claude-opus-5-5,5,0
  second@example.invalid,claude-sonnet-5-5,5,4
  failed@example.invalid,claude-opus-5-5,2,2
  foreign@example.invalid,gpt-6.1-sol,5,0
ROWS
out=$(run_alarm check)
assert_contains "$out" 'Carrying Claude account first@example.invalid 7d 91%' 'first carrying account alarms'
assert_contains "$out" 'Carrying Claude account second@example.invalid 7d 92%' 'second carrying account alarms'
assert_contains "$out" 'Serving Claude accounts (successful traffic in last 15 minutes): first@example.invalid 7d 91%' 'serving account named'
assert_not_contains "$out" 'Carrying Claude account failed@example.invalid' 'failed-only traffic does not carry'
assert_not_contains "$out" 'foreign@example.invalid' 'other provider traffic does not carry'
# Clear previous conditions before testing no carrying traffic.
quota 0.2
run_alarm check >/dev/null
cat > "$HOME_FIX/models" <<'ROWS'
models[1]{account,model,requests,failed}:
  member@example.invalid,claude-opus-5-5,3,3
ROWS
quota 0.91
out=$(run_alarm check)
assert_contains "$out" 'pool near empty' 'pool alarms without a carrying account'
assert_contains "$out" 'Serving Claude accounts (successful traffic in last 15 minutes): none (no successful Claude traffic in last 15 minutes)' 'no carrying account explained'
assert_not_contains "$out" 'Carrying Claude account member@example.invalid' 'failed-only traffic skips carrying condition'
quota 0.2
run_alarm check >/dev/null
mate 1 0 3601
out=$(run_alarm check)
assert_contains "$out" 'holding work silent' 'silent-mate alarm survives no recent successful traffic'
assert_not_contains "$out" 'Serving Claude accounts' 'a silent-mate alarm carries no quota context'
mate 0 0 0
cat > "$HOME_FIX/models" <<'ROWS'
models[1]{account,model,requests,failed}:
  member@example.invalid,claude-opus-5-5,5,0
ROWS
quota 0.2
run_alarm check >/dev/null
pass 'one, several, and no carrying accounts use successful Claude traffic only'

cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[2]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  low@example.invalid,claude,0.1,,0.95,window1,,1,0
  stale@example.invalid,claude,0.1,,0.0,window1,,121,0
ROWS
out=$(run_alarm check)
assert_contains "$out" 'pool near empty' 'stale headroom cannot inflate live pool mean'
assert_contains "$out" 'reading stale: stale@example.invalid' 'stale alarm retained'
quota 0.2
run_alarm check >/dev/null
pass 'pool mean excludes stale readings'

printf '  # Quota reader host\n\n \t \n \tlocal \t\r\nignored-host\n' > "$HOME_FIX/config/cpa-usage-host"
quota 0.91
out=$(run_alarm check)
assert_contains "$out" '7d 91%' 'commented host config reaches the quota reader'
assert_not_contains "$out" 'configuration invalid' 'comments and whitespace are accepted'
mv "$HOME_FIX/config/cpa-usage-host" "$HOME_FIX/host-config-cleared"
quota 0.2
run_alarm check >/dev/null
pass 'host config uses the first non-comment non-blank line with surrounding whitespace trimmed'

printf '%s\n' 'invalid host contents' > "$HOME_FIX/config/cpa-usage-host"
out=$(run_alarm check)
assert_contains "$out" 'Fleet alarm configuration invalid: invalid cpa-usage-host' 'collection error reason reaches output'
assert_not_contains "$out" 'invalid host contents' 'invalid config contents are not exposed'
mv "$HOME_FIX/config/cpa-usage-host" "$HOME_FIX/invalid-host-config-cleared"
run_alarm check >/dev/null
pass 'collection errors report the actual reason without echoing config contents'

quota 0.91
out=$(run_alarm check)
assert_contains "$out" '7d 91%' 'account threshold'
assert_contains "$(cat "$HOME_FIX/quota-calls")" 'models --hours 1 --limit 1000' 'carrying uses a bounded traffic window'
[ -z "$(run_alarm check)" ] || fail 'threshold alert must deduplicate'
quota 0.92
[ -z "$(run_alarm check)" ] || fail 'changed pressure text must not re-fire an active condition'
quota 0.91 1 window2
assert_contains "$(run_alarm check)" 'window2' 'new reset window rearms'
quota 0.2
run_alarm check >/dev/null
quota 0.91
assert_contains "$(run_alarm check)" '7d 91%' 'clear rearms threshold'
pass 'carrying threshold deduplicates per reset window'

# A mate parked only on captain holds is healthy idle; real silent work still alarms.
set_mate_work() { # in_flight active captain_holds child_parked [held_in_flight|none]
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$@" <<'PY_WORK'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
in_flight,active,captain,parked=map(int,sys.argv[2:6])
held=sys.argv[6] if len(sys.argv) > 6 else str(captain)
value=json.loads(path.read_text())
value['counts'].update(in_flight=in_flight,active_children=active,decisions_open=captain,holds=parked)
value['counts'].pop('held_in_flight',None)
if held != 'none':
    value['counts']['held_in_flight']=int(held)
value['decisions_open']=[dict(id=f'held-{n}',key=f'held-{n}',verb='captain-hold',source='backlog') for n in range(captain)]
value['queued']=[dict(id=f'held-{n}',captain_actionable=True,hold_kind='captain') for n in range(captain)]
value['holds']=[dict(id=f'child-{n}',source='child-state',state='parked') for n in range(parked)]
path.write_text(json.dumps(value))
PY_WORK
}
mate 0 0 3601
set_mate_work 2 0 2 0
[ -z "$(run_alarm check)" ] || fail 'a mate parked only on captain holds is healthy idle'
set_mate_work 1 0 1 1 0
[ -z "$(run_alarm check)" ] || fail 'captain holds plus a parked child is still healthy idle'
set_mate_work 0 0 3 0 0
[ -z "$(run_alarm check)" ] || fail 'queued captain holds with nothing in flight are healthy idle'
set_mate_work 3 0 2 0 0
[ -z "$(run_alarm check)" ] || fail 'in-flight work beside an open captain decision is healthy waiting'
set_mate_work 3 0 0 0
assert_contains "$(run_alarm check)" 'holding work silent' 'in-flight work with no open captain decision still alarms'
# A queued backlog item that is merely held (the Librarian shape) is not held work.
set_mate_backlog_hold() { # in_flight parked_children
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$@" <<'PY_BH'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
in_flight,parked=map(int,sys.argv[2:4])
value=json.loads(path.read_text())
rows=[dict(id='queued-0',source='backlog')]+[dict(id=f'child-{n}',source='child-state',state='parked') for n in range(parked)]
value['counts'].update(in_flight=in_flight,active_children=0,decisions_open=0,holds=len(rows))
value['counts'].pop('held_in_flight',None)
value['decisions_open']=[]
value['holds']=rows
value['queued']=[dict(id='queued-0',hold_kind='external',captain_actionable=False)]
path.write_text(json.dumps(value))
PY_BH
}
mate 0 0 3601
set_mate_backlog_hold 0 0
[ -z "$(run_alarm check)" ] || fail 'one queued backlog hold with nothing in flight is idle, not silent'
set_mate_backlog_hold 1 0
assert_contains "$(run_alarm check)" 'holding work silent' 'in-flight work beside a queued backlog hold still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
set_mate_backlog_hold 0 1
assert_contains "$(run_alarm check)" 'holding work silent' 'a parked child beside a queued backlog hold still counts'
mate 0 0 0
run_alarm check >/dev/null
# The holds array is capped below counts.holds. Truncated backlog rows are not held work, but a
# child-state hold past the cap still is; counts.child_holds carries the untruncated child count.
set_mate_truncated_holds() { # child_holds [omit_child_holds]
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$@" <<'PY_TH'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
child=int(sys.argv[2])
value=json.loads(path.read_text())
rows=[dict(id=f'queued-{n}',source='backlog') for n in range(20)]
value['counts'].update(in_flight=0,active_children=0,decisions_open=0,holds=20+23+child,child_holds=child)
if len(sys.argv) > 3:
    value['counts'].pop('child_holds')
value['counts'].pop('held_in_flight',None)
value['decisions_open']=[]
value['holds']=rows
value['queued']=[]
path.write_text(json.dumps(value))
PY_TH
}
mate 0 0 3601
set_mate_truncated_holds 0
[ -z "$(run_alarm check)" ] || fail 'more backlog holds than the row cap and no child hold is idle, not silent'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
set_mate_truncated_holds 1
assert_contains "$(run_alarm check)" 'holding work silent' 'a child-state hold past the row cap still counts'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
set_mate_truncated_holds 0 legacy
assert_contains "$(run_alarm check)" 'holding work silent' 'an older summary without child_holds keeps the conservative truncated-row rule'
mate 0 0 0
run_alarm check >/dev/null
edit_mate_summary() { # python statements over value
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$1" <<'PY_EDIT'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text())
exec(sys.argv[2])
path.write_text(json.dumps(value))
PY_EDIT
}
# A long task that reports sparingly: the mate's own latest line is working or paused, with work held.
MATE_LINE="working" mate 1 0 7200
[ -z "$(run_alarm check)" ] || fail 'a mate whose latest line is working on in-flight work is healthy'
MATE_LINE="paused" mate 1 0 7200
[ -z "$(run_alarm check)" ] || fail 'a mate whose latest line is paused on in-flight work is healthy'
MATE_LINE="done" mate 1 0 7200
assert_contains "$(run_alarm check)" 'holding work silent' 'a mate whose latest line is neither working nor paused still alarms'
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
mate 1 0 7200
printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 7200))" "$(date -u -d "@$((now - 3000))" +%Y-%m-%dT%H:%MZ)" > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a declared pause that cleared under the silence window ago is healthy'
printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 9000))" "$(date -u -d "@$((now - 7200))" +%Y-%m-%dT%H:%MZ)" > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a declared pause whose clearing time is long past still alarms'
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
mate 1 0 7200
printf 'paused [corr=8afb4eff68548715] [at=%s] [cause=external]: no work in flight. Waiting until 2026-11-13: the watch checks after the next run\n' "$((now - 30000))" > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'an undated paused [cause=external] wait past the 6h ceiling but under 24h is a live declared wait'
printf 'paused [at=%s]: waiting on something\n' "$((now - 30000))" > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'an undated pause without cause=external past the ceiling still alarms'
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
mate 1 0 7200
printf 'paused [at=%s] [cause=external]: waiting on vendor\n' "$((now - 90000))" > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'an undated paused [cause=external] wait older than 24 hours alarms again'
mate 0 0 0
run_alarm check >/dev/null
# The Librarian's shape: the recheck time is a [until=...] tag, not prose.
now=$(date +%s)
mate 1 0 90000
printf 'paused [until=%s] [cause=external] [key=lib-pool-full] [at=%s]: pool full\n' "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)" "$((now - 90000))" > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a paused [until=] tag in the future suppresses the silence alarm past every undated ceiling'
mate 1 0 7200
{
  printf 'paused [until=%s] [cause=external] [key=lib-pool-full] [at=%s]: pool full\n' "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)" "$((now - 90000))"
  printf 'done [at=%s]: relay noted\n' "$((now - 7000))"
} > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a plain done line after a paused [until=] tag in the future keeps the wait in force'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 20000
printf 'paused [until=%s] [cause=external] [key=lib-pool-full] [at=%s]: pool full\n' "$(date -u -d "@$((now - 7200))" +%Y-%m-%dT%H:%MZ)" "$((now - 20000))" > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a paused [until=] tag long past alarms again'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 90000
printf 'paused [cause=external] [key=lib-pool-full] [at=%s]: pool full\n' "$((now - 90000))" > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a paused line with no until keeps the ordinary check'
mate 0 0 0
run_alarm check >/dev/null
# A plain done line after a declared pause does not end the pause.
now=$(date +%s)
mate 1 0 7200
{
  printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
  printf 'done [at=%s]: relay noted\n' "$((now - 7000))"
} > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a done line after a paused wait with a future until keeps the wait in force'
{
  printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 20000))" "$(date -u -d "@$((now - 7200))" +%Y-%m-%dT%H:%MZ)"
  printf 'done [at=%s]: relay noted\n' "$((now - 7000))"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a done line after a paused wait whose until is long past still alarms'
# Librarian shape: an open external merge handoff on the channel, then a dated pause.
mate 0 0 0
run_alarm check >/dev/null
handoff_line() { printf 'needs-decision [at=%s] [key=merge-handoff-5948] [cause=external]: [handoff=slarti] https://example.invalid/pr/5948 is ready to merge\n' "$1"; }
now=$(date +%s)
mate 1 0 7200
{
  handoff_line "$((now - 9000))"
  printf 'paused [at=%s] [cause=external] [key=merge-wait-5948] [dep=pr/o/r/5948]: waiting on merge until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a dated pause that has not cleared is healthy beside an open external merge handoff'
{
  handoff_line "$((now - 20000))"
  printf 'paused [at=%s] [cause=external] [key=merge-wait-5948] [dep=pr/o/r/5948]: waiting on merge until %s\n' "$((now - 19000))" "$(date -u -d "@$((now - 7200))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'the same pause past its until plus the silence window alarms despite the handoff'
# FLEET-539: the handoff line is now an open blocked line; it is not an unanswered decision either.
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 7200
{
  printf 'blocked [at=%s] [key=merge-handoff-5948] [cause=external] [dep=pr/o/r/5948]: [handoff=slarti] https://github.com/o/r/pull/5948 is ready to merge\n' "$((now - 9000))"
  printf 'paused [at=%s] [cause=external] [key=merge-wait-5948] [dep=pr/o/r/5948]: waiting on merge until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a dated pause that has not cleared is healthy beside an open blocked merge handoff'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 7200
{
  printf 'blocked [at=%s] [key=merge-handoff-5948]: [handoff=slarti] cannot reach the merger\n' "$((now - 9000))"
  printf 'paused [at=%s] [cause=external]: waiting on merge until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a blocked line whose text starts with [handoff= still blocks the paused exemption'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 7200
{
  printf 'needs-decision [at=%s] [key=pick-one]: [handoff=slarti] which option\n' "$((now - 9000))"
  printf 'paused [at=%s] [cause=external]: waiting on merge until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a [handoff= needs-decision under any other key still blocks the paused exemption'
# FLEET-415: a later paused line does not resolve a blocked key in the fold, so a pause carrying the
# same key covers that blocked line, for as long as its until holds.
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 7200
{
  printf 'blocked [at=%s] [cause=external] [key=rosetta-step]: Lee must enable Rosetta\n' "$((now - 20000))"
  printf 'paused [at=%s] [cause=external] [key=rosetta-step]: waiting on the step; until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a dated pause ahead is healthy beside an earlier blocked line with the same key'
{
  printf 'blocked [at=%s] [cause=external] [key=rosetta-step]: Lee must enable Rosetta\n' "$((now - 30000))"
  printf 'paused [at=%s] [cause=external] [key=rosetta-step]: waiting on the step; until %s\n' "$((now - 19000))" "$(date -u -d "@$((now - 7200))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'the same-key pause past its until plus the silence window alarms again'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 7200
{
  printf 'blocked [at=%s] [cause=external] [key=other-step]: a different blocked step\n' "$((now - 20000))"
  printf 'paused [at=%s] [cause=external] [key=rosetta-step]: waiting on the step; until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a blocked line under a different key than the pause still counts as waiting'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 7200
{
  printf 'blocked [at=%s] [cause=external] [key=rosetta-step]: Lee must enable Rosetta\n' "$((now - 20000))"
  printf 'paused [at=%s] [cause=external] [key=rosetta-step]: waiting on the step\n' "$((now - 7200))"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'an undated same-key pause does not cover the blocked line'
# FLEET-415b: the same pause on a mate that holds no work must not fall through the early skip.
no_work_covered() { # blocked key, until offset in seconds
  mate 0 0 0
  run_alarm check >/dev/null
  MATE_LINE="paused" mate 0 0 7200
  {
    printf 'blocked [at=%s] [cause=external] [key=%s]: Lee must enable Rosetta\n' "$((now - 30000))" "$1"
    printf 'paused [at=%s] [cause=external] [key=rosetta-step]: waiting on the step; until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + $2))" +%Y-%m-%dT%H:%MZ)"
  } > "$HOME_FIX/state/mate.status"
}
no_work_covered rosetta-step 3000
[ -z "$(run_alarm check)" ] || fail 'a no-work mate behind a same-key dated pause ahead is healthy'
no_work_covered rosetta-step -7200
assert_contains "$(run_alarm check)" 'holding work silent' 'a no-work mate whose same-key pause is past its until plus the window alarms'
no_work_covered other-step 3000
assert_contains "$(run_alarm check)" 'holding work silent' 'a no-work mate with a blocked line under a different key alarms'
# FLEET-652: work declared by a blocked [cause=external] [dep=pr/...] line is waiting while that PR is open. gh is a fixture.
mkdir -p "$TMP_ROOT/dep-bin"
cat > "$TMP_ROOT/dep-bin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_HOME/state/gh-calls"
[ ! -f "$FM_HOME/gh-fail" ] || exit 1
cat "$FM_HOME/gh-state"
SH
chmod +x "$TMP_ROOT/dep-bin/gh"
run_dep() { PATH="$TMP_ROOT/dep-bin:$PATH" run_alarm check; }
dep_blocked() { # status line tags, gh state
  mate 0 0 0
  run_alarm check >/dev/null
  mate 1 0 7200
  printf 'blocked [at=%s] %s: waiting on review\n' "$((now - 7200))" "$1" > "$HOME_FIX/state/mate.status"
  printf '%s\n' "$2" > "$HOME_FIX/gh-state"
  rm -f "$HOME_FIX/gh-fail" "$HOME_FIX/state/gh-calls"
}
dep_blocked '[cause=external] [dep=pr/o/r/109]' CLOSED
assert_contains "$(run_dep)" 'holding work silent' 'a blocked external line on a closed PR still alarms'
dep_blocked '[cause=external] [dep=pr/o/r/109]' MERGED
assert_contains "$(run_dep)" 'holding work silent' 'a blocked external line on a merged PR still alarms'
dep_blocked '[cause=external] [dep=pr/o/r/109]' OPEN
touch "$HOME_FIX/gh-fail"
assert_contains "$(run_dep)" 'holding work silent' 'an unreadable PR state keeps the ordinary check'
dep_blocked '[cause=external] [dep=pr/o/r/109]' OPEN
[ -z "$(run_dep)" ] || fail 'a blocked external line on an open PR is waiting, not silent'
assert_contains "$(cat "$HOME_FIX/state/gh-calls")" 'pr view 109 --repo o/r' 'the PR is read through gh'
[ "$(wc -l < "$HOME_FIX/state/gh-calls")" = 1 ] || fail 'one gh read per PR per poll'
dep_blocked '[cause=external] [dep=pr/o/r/109]' OPEN
mkdir -p "$TMP_ROOT/mate2/state"
python3 -c 'import json,sys; v=json.load(open(sys.argv[1])); v["home"]=sys.argv[3]; json.dump(v, open(sys.argv[2], "w"))' \
  "$TMP_ROOT/mate/state/home-summary.json" "$TMP_ROOT/mate2/state/home-summary.json" "$TMP_ROOT/mate2"
cp "$HOME_FIX/state/mate.status" "$HOME_FIX/state/mate2.status"
cp "$HOME_FIX/state/mate.meta" "$HOME_FIX/state/mate2.meta"
printf -- '- mate2 - test domain (home: %s; scope: test; projects: alpha; added 2026-10-26)\n' "$TMP_ROOT/mate2" >> "$HOME_FIX/data/secondmates.md"
[ -z "$(run_dep)" ] || fail 'two mates blocked on the same open PR are waiting, not silent'
[ "$(wc -l < "$HOME_FIX/state/gh-calls")" = 1 ] || fail 'two mates on the same PR share one gh read per poll'
rm -f "$HOME_FIX/state/mate2.status" "$HOME_FIX/state/mate2.meta"
dep_blocked '[cause=external] [dep=pr/o/r/109]' OPEN
edit_mate_summary "value['counts']['decisions_open']=1; value['decisions_open']=[dict(id='ask',key='ask',verb='needs-decision',source='status')]"
assert_contains "$(run_dep)" 'holding work silent' 'a child asking the mate beside an open-PR wait still alarms'
dep_blocked '[cause=external] [dep=pr/o/r/109]' OPEN
{
  printf 'blocked [at=%s] [key=other-step]: a different blocked step\n' "$((now - 9000))"
  printf 'blocked [at=%s] [cause=external] [dep=pr/o/r/109]: waiting on review\n' "$((now - 7200))"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_dep)" 'holding work silent' 'another open blocked line beside an open-PR wait still alarms'
dep_blocked '[cause=external]' OPEN
assert_contains "$(run_dep)" 'holding work silent' 'a blocked external line with no dep tag still alarms'
dep_blocked '[cause=tool] [dep=pr/o/r/109]' OPEN
assert_contains "$(run_dep)" 'holding work silent' 'a blocked line that is not cause=external still alarms'
dep_blocked '[cause=external] [dep=task/abc]' OPEN
assert_contains "$(run_dep)" 'holding work silent' 'a non-PR dep still alarms'
rm -f "$HOME_FIX/gh-fail" "$HOME_FIX/gh-state"
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
# A real open captain decision with no pause still keeps the mate out of the working exemption.
mate 1 0 7200
{
  printf 'needs-decision [at=%s] [key=pick-one] [cause=decision]: which option\n' "$((now - 7000))"
  printf 'working [at=%s]: carrying on\n' "$((now - 6000))"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'an open captain decision still blocks the working exemption'
mate 0 0 0
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
mate 1 0 7200
{
  printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 20000))" "$(date -u -d "@$((now - 7200))" +%Y-%m-%dT%H:%MZ)"
  printf 'done [at=%s]: relay noted\n' "$((now - 600))"
} > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'a recent done line after an expired paused wait is not silence'
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
mate 1 0 7200
{
  printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
  printf 'done [at=%s]: relay noted\n' "$((now - 7000))"
  printf 'working [at=%s]: resumed\n' "$((now - 6800))"
} > "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail 'paused then done then a fresh working line follows the working line'
{
  printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 30000))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
  printf 'done [at=%s]: relay noted\n' "$((now - 7000))"
  printf 'working [at=%s]: resumed\n' "$((now - 25000))"
  printf 'done [at=%s]: relay noted again\n' "$((now - 6900))"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'a done line after a stale working line does not revive an earlier superseded pause'
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
mate 1 0 7200
{
  printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + 3000))" +%Y-%m-%dT%H:%MZ)"
  printf 'blocked [at=%s] [cause=tool]: stuck\n' "$((now - 5000))"
  printf 'done [at=%s]: relay noted\n' "$((now - 7000))"
} > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' 'paused then blocked then done is not a live pause'
mate 0 0 0
run_alarm check >/dev/null
MATE_LINE="working" mate 1 0 7200
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_IDLE'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text()); value['counts'].update(in_flight=0,active_children=0)
path.write_text(json.dumps(value))
PY_IDLE
[ -z "$(run_alarm check)" ] || fail 'a mate with no held work is idle, not silent'
mate 0 0 0
run_alarm check >/dev/null
# The working ceiling defaults to 6 silence windows: 6 hours at the default 60 minutes.
MATE_LINE="working" mate 1 0 19800
[ -z "$(run_alarm check)" ] || fail 'a working line five and a half hours old is still a long task'
MATE_LINE="working" mate 1 0 22200
assert_contains "$(run_alarm check)" 'holding work silent' 'a working line past the six-hour ceiling still alarms'
mate 0 0 0
run_alarm check >/dev/null
MATE_LINE="working" mate 1 0 7200
edit_mate_summary "value['counts']['decisions_open']=1; value['decisions_open']=[dict(id='ask',key='ask',verb='needs-decision',source='status')]"
assert_contains "$(run_alarm check)" 'holding work silent' 'a working mate with a child asking it something still alarms'
mate 0 0 0
run_alarm check >/dev/null
MATE_LINE="working" mate 1 0 7200
edit_mate_summary "value['counts']['decisions_open']=2; value['decisions_open']=[]"
assert_contains "$(run_alarm check)" 'holding work silent' 'a working mate with a truncated decision list still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 7200
printf 'working\tx [at=%s]: agent event\n' "$(($(date +%s) - 7200))" > "$HOME_FIX/state/mate.status"
out=$(run_alarm check)
assert_contains "$out" 'holding work silent' 'a tab inside the latest line verb is just another verb'
case "$out" in *'inventory unavailable'*) fail "a tab inside the latest line verb must not break the roster: $out" ;; esac
mate 0 0 0
run_alarm check >/dev/null
pass 'a mate working or paused on in-progress work is healthy; a quiet or long-expired one still alarms'

mate 0 0 3601
set_mate_work 2 0 1 1 1
edit_mate_summary "value['decisions_open'].append(dict(id='child-0',key='child-0',verb='needs-decision',source='status'))"
assert_contains "$(run_alarm check)" 'holding work silent' 'a child asking its mate an open question still alarms'
mate 0 0 0
run_alarm check >/dev/null
# The navigator state: a parked child's status-source ask on a task the mate also holds as a
# captain-hold row is the mate waiting on the captain, not the child asking the mate.
mate 0 0 3601
set_mate_work 2 0 4 1 1
edit_mate_summary "value['decisions_open'][0]['id']='child-0'; value['counts']['decisions_open']=5; value['decisions_open'].append(dict(id='child-0',key='child-0',verb='needs-decision',source='status'))"
[ -z "$(run_alarm check)" ] || fail 'a child ask on a task the mate holds as a captain hold is the mate waiting on the captain'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
set_mate_work 2 0 4 1 1
edit_mate_summary "value['counts']['decisions_open']=5; value['decisions_open'].append(dict(id='child-0',key='child-0',verb='needs-decision',source='status'))"
assert_contains "$(run_alarm check)" 'holding work silent' 'a child ask on a task with no captain hold still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
set_mate_work 2 0 1 1 1
edit_mate_summary "value['holds'][0]['state']='blocked'; value['decisions_open'].append(dict(id='child-0',key='child-0',verb='blocked',source='status'))"
assert_contains "$(run_alarm check)" 'holding work silent' 'a blocked child with an open status decision still alarms'
mate 0 0 0
run_alarm check >/dev/null
# FLEET-217, Deep Thought's shape: a declared pause with its until time ahead, and a parked child
# whose status-source asks the mate holds for the captain under another task id.
pause_shape() { # until-offset-seconds child-state
  mate 0 0 3601
  set_mate_work 2 0 1 1 1
  edit_mate_summary "value['counts']['decisions_open']=5; value['holds']=[dict(id='pc-1468-mobile-rest',source='child-state',state='parked')]; value['endpoints']=[dict(id='pc-1468-mobile-rest',kind='ship',state='$2')]; value['counts']['endpoints']=1; value['decisions_open']=[dict(id='pc1468-native-calls-call',key='pc1468-native-calls-call',verb='captain-hold',source='backlog')]+[dict(id='pc-1468-mobile-rest',key=k,verb=v,source='status') for k,v in (('pc1468-native-bearer-access','needs-decision'),('pc1468-auth0-native-changes','needs-decision'),('pc1468-device-token-privacy','needs-decision'),('pc1468-apns-signing-key','blocked'))]"
  printf 'paused [cause=external] [at=%s]: waiting on vendor; until %s\n' "$((now - 36000))" "$(date -u -d "@$((now + $1))" +%Y-%m-%dT%H:%MZ)" > "$HOME_FIX/state/mate.status"
}
pause_shape 3000 parked
[ -z "$(run_alarm check)" ] || fail 'a parked child asking under a declared pause with a future until is not silent'
pause_shape -7200 parked
assert_contains "$(run_alarm check)" 'holding work silent' 'the same pause with its until more than the window past alarms'
mate 0 0 0
run_alarm check >/dev/null
pause_shape 3000 working
assert_contains "$(run_alarm check)" 'holding work silent' 'a live child asking under a future-until pause still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
set_mate_work 2 0 20 1 1
edit_mate_summary "value['counts']['decisions_open']=21; value['omitted']=[dict(surface='decisions_open',count=1)]"
assert_contains "$(run_alarm check)" 'holding work silent' 'a truncated decision list that may hide a child question still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 1 0 3601
set_mate_work 2 1 2 0
[ -z "$(run_alarm check)" ] || fail 'a live worker beside an open captain hold is healthy waiting'
mate 0 0 0
run_alarm check >/dev/null
# Deep Thought's home summary at 2026-11-04T06:19Z, trimmed to the fields the alarm reads.
dt_summary() {
  python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_DT'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text())
value.update(valid=False,
             invalidity=dict(kind='child_current_unavailable', ids=['pc-23-override-delete', 'pc-23-override-restack']),
             reason='child current state unavailable: pc-23-override-delete, pc-23-override-restack',
             counts=dict(in_flight=10, held_in_flight=0, active_children=0, decisions_open=3, holds=0, endpoints=10),
             decisions_open=[dict(id=item, key=item, verb='captain-hold', source='backlog')
                             for item in ('licensed-listings-next-step', 'pc-4557-restack-word', 'dt-reboot-stranded-sessions')],
             holds=[])
path.write_text(json.dumps(value))
PY_DT
}
mate 0 0 3601
dt_summary
[ -z "$(run_alarm check)" ] || fail 'Deep Thought waiting on open captain decisions is healthy, not silent'
edit_mate_summary "value['counts']['active_children']=1"
[ -z "$(run_alarm check)" ] || fail 'a live worker beside Deep Thought captain decisions is healthy'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
dt_summary
edit_mate_summary "value['counts']['decisions_open']=4; value['decisions_open'].append(dict(id='pc-23-override-delete',key='pc-23-override-delete',verb='needs-decision',source='status'))"
assert_contains "$(run_alarm check)" 'holding work silent' 'a status-source ask beside captain decisions still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
dt_summary
edit_mate_summary "[row.update(verb='needs-decision') for row in value['decisions_open']]"
assert_contains "$(run_alarm check)" 'holding work silent' 'in-flight work with no captain-hold row still alarms'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
dt_summary
edit_mate_summary "value['invalidity']['kind']='summary_truncated'; value['reason']='summary truncated'"
assert_contains "$(run_alarm check)" 'home inventory incomplete: summary truncated' 'another invalidity kind still alarms'
mate 0 0 0
run_alarm check >/dev/null
pass 'captain-held mates are healthy idle while stuck or un-held work still alarms'

# The navigator's top10-title-panel-boundary-wording: an in-flight item whose child finished and
# which the mate holds for a captain call is complete, not an inventory contradiction.
navigator_held_done() {
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$1" "$2" <<'PY_NAV'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text())
item='top10-title-panel-boundary-wording'
child_state,hold=sys.argv[2],sys.argv[3]
value.update(valid=False, state='unknown',
             invalidity=dict(kind='terminal_in_flight', ids=[item]),
             reason=f'in-flight backlog item has terminal child state: {item}={child_state}',
             counts=dict(in_flight=1, held_in_flight=1, active_children=0, decisions_open=1, holds=0, endpoints=1),
             decisions_open=[dict(id=item if hold == 'held' else 'other-card', key=item, verb='captain-hold', source='backlog')],
             endpoints=[dict(id=item, state=child_state)], holds=[])
path.write_text(json.dumps(value))
PY_NAV
}
mate 0 0 3601
navigator_held_done 'done' held
[ -z "$(run_alarm check)" ] || fail 'a done child held for a captain call is complete, not an incomplete inventory'
mate 0 0 3601
navigator_held_done 'done' unheld
assert_not_contains "$(run_alarm check)" 'inventory' 'a done child with no captain hold and no known done time is normal in-flight work'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
navigator_held_done failed held
assert_contains "$(run_alarm check)" 'home inventory incomplete' 'a failed child is not a done child and still alarms as incomplete'
mate 0 0 0
run_alarm check >/dev/null
pass 'a captain-held in-flight item with a done child counts as complete; other terminal items still alarm'

# FLEET-171: a done child reports before its merge and clean-up; that is normal in-flight work until
# it stays uncleaned past done_grace_hours (default 2), when the finding names the task and its age.
done_in_flight() { # <done age seconds or null> [task] [summary age seconds] [failed task]
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$1" "${2:-d1-ci-slots-code}" "${3:-0}" "${4:-}" <<'PY_DONE'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text())
age,item,since,failed=json.loads(sys.argv[2]),sys.argv[3],int(sys.argv[4]),sys.argv[5]
ids=[item]+([failed] if failed else [])
endpoints=[dict(id=item, kind='ship', state='done', age_seconds=age)]
endpoints+=[dict(id=failed, kind='ship', state='failed', age_seconds=age)] if failed else []
value.update(valid=False, state='unknown', generated_epoch=value['generated_epoch']-since,
             invalidity=dict(kind='terminal_in_flight', ids=ids),
             reason=f'in-flight backlog item has terminal child state: {item}=done',
             counts=dict(in_flight=len(ids), held_in_flight=0, active_children=0, decisions_open=0, holds=0,
                         endpoints=len(endpoints)),
             decisions_open=[], holds=[], endpoints=endpoints)
path.write_text(json.dumps(value))
PY_DONE
}
mate 0 0 0
done_in_flight 600
out=$(run_alarm check)
assert_not_contains "$out" 'inventory unavailable' 'a freshly done child is not an inventory fault'
assert_not_contains "$out" 'inventory incomplete' 'a freshly done child is not an incomplete inventory'
assert_not_contains "$out" 'not merged and cleaned up' 'a freshly done child is inside the grace period'
mate 0 0 0
done_in_flight 3600
out=$(run_alarm check)
assert_not_contains "$out" 'inventory' 'a done child inside the grace period is normal in-flight work'
assert_not_contains "$out" 'not merged and cleaned up' 'a done child inside the grace period raises no finding'
mate 0 0 3601
done_in_flight 7201
out=$(run_alarm check)
assert_contains "$out" 'Done task not merged and cleaned up: mate: d1-ci-slots-code done 2h0m ago' 'a done child past the grace period names the task and its age'
assert_not_contains "$out" 'inventory incomplete' 'an overdue done child is not called an inventory fault'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
done_in_flight 5400
printf '%s\n' '{"persist_polls":1,"done_grace_hours":1}' > "$HOME_FIX/config/fleet-alarm.json"
assert_contains "$(run_alarm check)" 'not merged and cleaned up: mate: d1-ci-slots-code' 'done_grace_hours moves the grace period'
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
done_in_flight 3600 d1-ci-slots-code 6000
assert_contains "$(run_alarm check)" 'Done task not merged and cleaned up: mate: d1-ci-slots-code done 2h40m ago' 'the summary age counts toward the done age'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
done_in_flight null d1-ci-slots-code 6000
out=$(run_alarm check)
assert_not_contains "$out" 'inventory' 'a done child with no known done time is normal in-flight work'
assert_not_contains "$out" 'not merged and cleaned up' 'a done child with no known done time is inside the grace period'
mate 0 0 0
done_in_flight null d1-ci-slots-code 0 f8-mac-paths
assert_contains "$(run_alarm check)" 'home inventory incomplete' 'an undated done child beside a failed child still alarms as incomplete'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 0
done_in_flight 600 d1-ci-slots-code 0 f8-mac-paths
assert_contains "$(run_alarm check)" 'home inventory incomplete' 'a done child beside a failed child still alarms as incomplete'
mate 0 0 0
run_alarm check >/dev/null
pass 'a done child is normal in-flight work inside done_grace_hours and an uncleaned-task finding past it'

# cl-keeper and Deep Thought: every in-flight item waits on the mate's own needs-decision for Lee.
open_ask_mate() { # status lines (one per argument, each stamped 3601 seconds ago)
  mate 0 0 3601
  set_mate_work 3 0 0 0 none
  edit_mate_summary "value['counts']['endpoints']=3; value['endpoints']=[dict(id=i,kind='worker',state='working') for i in ('item-a','item-b','item-c')]"
  local at=$(($(date +%s) - 3601)) line
  : > "$HOME_FIX/state/mate.status"
  for line in "$@"; do printf '%s\n' "${line//@AT@/$at}" >> "$HOME_FIX/state/mate.status"; done
  # The coverage checks below need a latest line that is not an open needs-decision, which exempts on its own.
  [ -z "${ASK_TAIL:-}" ] || printf 'blocked [at=%s] [key=zz-tail]: tail\n' "$at" >> "$HOME_FIX/state/mate.status"
}
ASK_TAIL=1
open_ask_mate 'needs-decision [at=@AT@] [key=item-a]: waiting on the card for item a'
assert_contains "$(run_alarm check)" 'holding work silent' 'one ask covering one of three in-flight items leaves the other two silent'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=item-a]: card a' 'needs-decision [at=@AT@] [key=item-b]: card b' \
  'needs-decision [at=@AT@] [key=captain-hold-item-c-2]: card c'
[ -z "$(run_alarm check)" ] || fail 'a mate whose every in-flight item waits on its own needs-decision is waiting, not silent'
edit_mate_summary "value['counts']['endpoints']=4"
assert_contains "$(run_alarm check)" 'holding work silent' 'a truncated endpoint list cannot prove every item is covered'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=item-a]: card a' 'needs-decision [at=@AT@] [key=item-b]: card b' \
  'needs-decision [at=@AT@] [key=captain-hold-item-c-2]: card c'
edit_mate_summary "value['counts']['decisions_open']=1; value['decisions_open']=[dict(id='item-b',key='ask',verb='needs-decision',source='status')]"
assert_contains "$(run_alarm check)" 'holding work silent' 'open needs-decisions beside a child asking the mate still alarm'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=captain-hold-item-a-1]: card a' 'needs-decision [at=@AT@] [key=item-b]: card b'
edit_mate_summary "value['counts']['held_in_flight']=1"
assert_contains "$(run_alarm check)" 'holding work silent' 'a held item with no hold row named by an ask is not counted twice; the third item still alarms'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=item-a]: card a' 'needs-decision [at=@AT@] [key=item-b]: card b' \
  'needs-decision [at=@AT@] [key=nested-mate]: card for the nested mate'
edit_mate_summary "value['counts']['endpoints']=4; value['endpoints'].append(dict(id='nested-mate',kind='secondmate',state='working'))"
assert_contains "$(run_alarm check)" 'holding work silent' 'an ask naming a nested secondmate child covers no in-flight item'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=unrelated]: card' 'blocked [at=@AT@] [key=x]: stuck'
edit_mate_summary "value['counts'].update(in_flight=1, waiting_on_merge=1, holds=1)"
assert_contains "$(run_alarm check)" 'holding work silent' 'an ask covering nothing never exempts when every in-flight item is waiting on merge'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=item-a]: card a' 'needs-decision [at=@AT@] [key=item-b]: card b'
edit_mate_summary "value['counts'].update(endpoints=2, external_wait_in_flight=1); value['endpoints']=value['endpoints'][:2]"
[ -z "$(run_alarm check)" ] || fail 'asks covering every child item beside a declared external wait are waiting, not silent'
edit_mate_summary "value['counts'].pop('external_wait_in_flight')"
assert_contains "$(run_alarm check)" 'holding work silent' 'an in-flight item with no child, no ask and no declared wait still alarms'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=item-a]: card a' 'blocked [at=@AT@] [key=item-b]: stuck b' 'blocked [at=@AT@] [key=item-c]: stuck c'
assert_contains "$(run_alarm check)" 'holding work silent' 'a blocked line is not a needs-decision and never exempts its item'
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
set_mate_work 1 0 0 0 none
assert_contains "$(run_alarm check)" 'holding work silent' 'work with no open needs-decision and no hold still alarms'
mate 0 0 0
run_alarm check >/dev/null
ASK_TAIL=
pass 'work is not silent only when every in-flight item waits on a needs-decision naming it'

# Deep Thought (FLEET-153): the latest line is an open needs-decision whose key names no in-flight item.
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=pc1468-native-calls]: waiting on the captain'
[ -z "$(run_alarm check)" ] || fail 'a mate whose latest line is an open needs-decision with an unmatched key is waiting, not silent'
edit_mate_summary "value['counts']['decisions_open']=1; value['decisions_open']=[dict(id='item-b',key='ask',verb='needs-decision',source='status')]"
assert_contains "$(run_alarm check)" 'holding work silent' 'an open latest needs-decision beside a child asking the mate still alarms'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=pc1468-native-calls]: waiting on the captain' 'resolved [at=@AT@] [key=pc1468-native-calls]: answered'
assert_contains "$(run_alarm check)" 'holding work silent' 'a resolved needs-decision is not a wait'
mate 0 0 0
run_alarm check >/dev/null
now=$(date +%s)
paused_mate() { # until offset in seconds
  mate 1 0 7200
  printf 'paused [at=%s]: waiting on ci until %s\n' "$((now - 7200))" "$(date -u -d "@$((now + $1))" +%Y-%m-%dT%H:%MZ)" > "$HOME_FIX/state/mate.status"
}
paused_mate 3000
[ -z "$(run_alarm check)" ] || fail 'a paused line whose until has not passed is waiting, not silent'
mate 0 0 0
run_alarm check >/dev/null
paused_mate -7200
assert_contains "$(run_alarm check)" 'holding work silent' 'a paused line past its until falls back to the ordinary check'
mate 0 0 0
run_alarm check >/dev/null
open_ask_mate 'needs-decision [at=@AT@] [key=ask-a]: first call' 'needs-decision [at=@AT@] [key=pc1468-native-calls]: waiting on the captain'
bash -c '. "$1/bin/fm-wake-lib.sh"; . "$1/bin/fm-classify-lib.sh"; f="$2/state/mate.status"; before=$(_fm_status_file_size "$f"); printf "resolved [at=%s] [key=ask-a]: answered\n" "$(date +%s)" >> "$f"; status_home_appends_record "$f" "$before" "$(_fm_status_file_size "$f")"' fleet-alarm-test "$ROOT" "$HOME_FIX"
[ -z "$(run_alarm check)" ] || fail 'an answer to another key after the open latest needs-decision leaves the mate waiting, not silent'
mate 0 0 0
run_alarm check >/dev/null
paused_ask_mate() { # until offset in seconds
  paused_mate "$1"
  { printf 'needs-decision [at=%s] [key=ask-x]: waiting on the captain\n' "$((now - 7300))"; cat "$HOME_FIX/state/mate.status"; } > "$HOME_FIX/state/mate.status.new"
  mv "$HOME_FIX/state/mate.status.new" "$HOME_FIX/state/mate.status"
}
paused_ask_mate 3000
[ -z "$(run_alarm check)" ] || fail 'a pause whose until has not passed behind an open needs-decision is waiting, not silent'
mate 0 0 0
run_alarm check >/dev/null
paused_ask_mate -7200
assert_contains "$(run_alarm check)" 'holding work silent' 'a pause past its until behind an open needs-decision falls back to the ordinary check'
mate 0 0 0
run_alarm check >/dev/null
undated_paused_ask_mate() { # pause age in seconds
  mate 1 0 7200
  printf 'needs-decision [at=%s] [key=ask-x]: waiting on the captain\npaused [at=%s]: waiting on the captain\n' "$((now - $1 - 100))" "$((now - $1))" > "$HOME_FIX/state/mate.status"
}
undated_paused_ask_mate 7200
[ -z "$(run_alarm check)" ] || fail 'an undated pause behind an open needs-decision inside six silence windows is waiting, not silent'
mate 0 0 0
run_alarm check >/dev/null
undated_paused_ask_mate 25200
assert_contains "$(run_alarm check)" 'holding work silent' 'an undated pause behind an open needs-decision older than six silence windows alarms'
mate 0 0 0
run_alarm check >/dev/null
pass 'an open latest needs-decision or an unexpired pause is not silent'

# Proxy view (a stale account supplies the quota card that carries the context line): a rotated-away exhausted account raises no decision while a headroom account serves.
rotation_accounts() { # rotated_used serving_used
  printf '%s\n' 'accounts[4]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:' \
    "  rotated@example.invalid,claude,0.0,,$1,window9,,1,0" \
    "  serving@example.invalid,claude,0.1,,$2,window9,,1,0" \
    "  idle@example.invalid,claude,0.0,,0.0,window9,,1,0" \
    "  old@example.invalid,claude,0.0,,0.5,window9,,200,0" > "$HOME_FIX/accounts"
}
printf '%s\n' 'models[2]{account,model,requests,failed}:' \
  '  rotated@example.invalid,claude-opus-5-5,9,0' '  serving@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models"
printf '%s\n' 'models[1]{account,model,requests,failed}:' '  serving@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models-recent"
rotation_accounts 1.0 0.13
out=$(run_alarm check)
assert_not_contains "$out" 'Carrying Claude account rotated@example.invalid' 'a rotated exhausted account raises no decision'
assert_contains "$out" 'Serving Claude accounts (successful traffic in last 15 minutes): serving@example.invalid 7d 13%' 'context names the serving account'
assert_contains "$out" 'rotated out (over 90% 7d): rotated@example.invalid 7d 100%' 'context labels the exhausted account rotated out'
assert_contains "$out" 'pooled: 62% mean 7d headroom across 3 non-stale accounts' 'context shows pooled headroom'
assert_contains "$(cat "$HOME_FIX/quota-calls")" 'models --hours 0.25' 'the serving window is the recent 15 minutes'
printf '%s\n' 'models[1]{account,model,requests,failed}:' '  old@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models-recent"
assert_contains "$(run_alarm check)" 'Serving Claude accounts (successful traffic in last 15 minutes): old@example.invalid reading stale/unknown;' 'a serving account with a stale reading is still named as serving'
rotation_accounts 0.2 0.2
run_alarm check >/dev/null
# Every serving account exhausted: the decision is still raised.
rotation_accounts 1.0 0.95
printf '%s\n' 'models[2]{account,model,requests,failed}:' \
  '  rotated@example.invalid,claude-opus-5-5,9,0' '  serving@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models-recent"
out=$(run_alarm check)
assert_contains "$out" 'Carrying Claude account rotated@example.invalid 7d 100%' 'exhausted serving accounts still raise a decision'
assert_contains "$out" 'Carrying Claude account serving@example.invalid 7d 95%' 'every exhausted serving account is named'
rm -f "$HOME_FIX/models-recent"
rotation_accounts 0.2 0.2
run_alarm check >/dev/null
pass 'quota alarm follows the proxy view: rotated accounts raise nothing, all-exhausted serving still does'

# Proxy thresholds (synthetic config; only the routing keys are ever extracted): 91% under a 100 threshold is not rotated out.
cat > "$TMP_ROOT/proxy.yaml" <<'YAML'
api-keys:
  - "synthetic-secret-must-never-appear"
routing:
  strategy: quota-aware
  quota-threshold: 100
  quota-thresholds:
    "Reserve95@example.invalid": 95
    reserve80@example.invalid: 80 # reserve
YAML
cp "$TMP_ROOT/proxy.yaml" "$PROXY_FIX"
proxy_stale=0
proxy_accounts() { # primary_used reserve95_used reserve80_used; a fresh stale account each call keeps a card coming
  proxy_stale=$((proxy_stale + 1))
  printf '%s\n' 'accounts[4]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:' \
    "  primary@example.invalid,claude,0.0,,$1,window9,,1,0" \
    "  reserve95@example.invalid,claude,0.0,,$2,window9,,1,0" \
    "  reserve80@example.invalid,claude,0.0,,$3,window9,,1,0" \
    "  old$proxy_stale@example.invalid,claude,0.0,,0.5,window9,,200,0" > "$HOME_FIX/accounts"
}
printf '%s\n' 'models[1]{account,model,requests,failed}:' '  primary@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models"
proxy_accounts 0.91 0.5 0.5
out=$(run_alarm check)
assert_not_contains "$out" 'Carrying Claude account' '91% under a 100 threshold raises no finding'
assert_contains "$out" 'rotated out (at or above own proxy threshold): none' '91% under a 100 threshold is not rotated out'
assert_not_contains "$out" 'synthetic-secret' 'the proxy config secrets never reach output'
# Reserve accounts use their own thresholds: 95% is below 100 but a reserve at 95 is rotated out, 94% is not.
proxy_accounts 0.2 0.95 0.8
out=$(run_alarm check)
assert_contains "$out" 'reserve95@example.invalid 7d 95% (threshold 95%)' 'a reserve at its 95 threshold is rotated out (emails compared lower-case)'
assert_contains "$out" 'reserve80@example.invalid 7d 80% (threshold 80%)' 'a reserve at its 80 threshold is rotated out'
proxy_accounts 0.2 0.94 0.79
assert_contains "$(run_alarm check)" 'rotated out (at or above own proxy threshold): none' 'reserves just below their thresholds are not rotated out'
# Past its own threshold and still serving: a finding that names the source (reserve80 is the only server).
printf '%s\n' 'models[1]{account,model,requests,failed}:' '  reserve80@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models"
proxy_accounts 0.2 0.5 0.85
out=$(run_alarm check)
assert_contains "$out" 'Carrying Claude account reserve80@example.invalid 7d 85% (resets window9; threshold 80% from proxy config)' 'past its own threshold and still serving raises a finding'
# The proxy moved: an account below its threshold also serves, so nothing is raised.
printf '%s\n' 'models[2]{account,model,requests,failed}:' '  reserve80@example.invalid,claude-opus-5-5,9,0' '  primary@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models"
proxy_accounts 0.2 0.5 0.85
assert_not_contains "$(run_alarm check)" 'Carrying Claude account' 'a below-threshold account serving means the proxy moved'
# Traffic that fails to move must persist for persist_polls polls before it alarms.
printf '%s\n' '{"persist_polls":2}' > "$HOME_FIX/config/fleet-alarm.json"
printf '%s\n' 'models[1]{account,model,requests,failed}:' '  reserve80@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models"
assert_not_contains "$(run_alarm check)" 'Carrying Claude account' 'a first poll past the threshold waits for persistence'
assert_contains "$(run_alarm check)" 'Carrying Claude account reserve80@example.invalid' 'the second consecutive poll alarms'
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
proxy_accounts 0.2 0.5 0.5
run_alarm check >/dev/null
# Over SSH the reader runs on the cpa-usage-host, whose HOME holds the proxy config.
SSH_BIN="$TMP_ROOT/ssh-bin"
mkdir -p "$SSH_BIN"
cat > "$SSH_BIN/ssh" <<'SH'
#!/usr/bin/env bash
while [ "$1" != -- ]; do shift; done
printf '%s\n' "$2" >> "$FM_HOME/ssh-hosts"
shift 2
exec sh -c "$*"
SH
chmod +x "$SSH_BIN/ssh"
printf '%s\n' quota-host > "$HOME_FIX/config/cpa-usage-host"
proxy_accounts 0.2 0.5 0.8
out=$(PATH="$SSH_BIN:$PATH" run_alarm check)
grep -qx quota-host "$HOME_FIX/ssh-hosts" || fail 'the quota and proxy reads go to the cpa-usage-host'
assert_contains "$out" 'rotated out (at or above own proxy threshold): reserve80@example.invalid 7d 80% (threshold 80%)' 'the remote proxy read applies per-account thresholds'
assert_not_contains "$out" 'synthetic-secret' 'the remote proxy read returns no config secrets'
mv "$HOME_FIX/config/cpa-usage-host" "$HOME_FIX/ssh-host-config-cleared"
proxy_accounts 0.2 0.5 0.5
run_alarm check >/dev/null
# Threshold forms the reader does not parse fall back visibly instead of defaulting every account to 100.
printf '%s\n' 'models[1]{account,model,requests,failed}:' '  reserve80@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models"
printf '%s\n' 'routing:' '  quota-threshold: 100' '  quota-thresholds: {reserve80@example.invalid: 80}' > "$PROXY_FIX"
proxy_accounts 0.2 0.5 0.91
assert_contains "$(run_alarm check)" 'threshold 90% from seven_day fallback' 'an inline threshold map falls back'
proxy_accounts 0.2 0.5 0.5
run_alarm check >/dev/null
printf '%s\n' 'routing:' '  quota-thresholds:' '    reserve80@example.invalid:' '      80' > "$PROXY_FIX"
proxy_accounts 0.2 0.5 0.91
assert_contains "$(run_alarm check)" 'threshold 90% from seven_day fallback' 'an account value on its own line falls back'
proxy_accounts 0.2 0.5 0.5
run_alarm check >/dev/null
# Unreadable proxy config: seven_day is the fallback and the text says so.
mv "$PROXY_FIX" "$TMP_ROOT/proxy-off.yaml"
printf '%s\n' 'models[1]{account,model,requests,failed}:' '  primary@example.invalid,claude-opus-5-5,9,0' > "$HOME_FIX/models"
proxy_accounts 0.91 0.5 0.5
out=$(run_alarm check)
assert_contains "$out" 'Carrying Claude account primary@example.invalid 7d 91% (resets window9; threshold 90% from seven_day fallback 90%: proxy config unreadable)' 'fallback finding names its source'
assert_contains "$out" 'threshold source: seven_day fallback 90%: proxy config unreadable' 'fallback context names its source'
printf '%s\n' 'routing: [' > "$PROXY_FIX"
proxy_accounts 0.2 0.5 0.5
run_alarm check >/dev/null
proxy_accounts 0.91 0.5 0.5
assert_contains "$(run_alarm check)" 'seven_day fallback' 'a config without a routing block falls back'
mv "$PROXY_FIX" "$TMP_ROOT/proxy-bad-off.yaml"
proxy_accounts 0.2 0.5 0.5
run_alarm check >/dev/null
pass 'quota alarm uses the proxy per-account thresholds and falls back to seven_day when unreadable'

# Carrying-account repeats are suppressed while the reset is near and the pool has headroom.
soon=$(date -u -d '+2 hours' +%Y-%m-%dT%H:%M:%SZ)
far=$(date -u -d '+30 hours' +%Y-%m-%dT%H:%M:%SZ)
pool_quota() { # carrying_used other_used carrying_reset
  printf '%s\n' 'accounts[2]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:' \
    "  member@example.invalid,claude,0.2,,$1,$3,,1,0" \
    "  other@example.invalid,claude,0.0,,$2,$3,,1,0" > "$HOME_FIX/accounts"
}
cat > "$HOME_FIX/models" <<'ROWS'
models[1]{account,model,requests,failed}:
  member@example.invalid,claude-opus-5-5,5,0
ROWS
pool_quota 0.2 0.0 "$soon"
run_alarm check >/dev/null
pool_quota 0.91 0.0 "$soon"
assert_contains "$(run_alarm check)" 'Carrying Claude account member@example.invalid 7d 91%' 'first carrying firing is visible'
[ -z "$(run_alarm check)" ] || fail 'check channel must not repeat'
# The timer channel must neither repeat it nor list it beside another alarm.
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
touch "$HOME_FIX/config/fleet-ledger"
run_alarm timer
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'Carrying Claude account member@example.invalid' 'timer reports the first firing once'
lines=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
run_alarm timer
mate 1 0 3601
run_alarm timer
assert_not_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'Carrying Claude account member@example.invalid 7d' 'eased carrying finding is not listed on other alarms'
assert_not_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'Claude quota context' 'an eased carrying finding does not add quota context to other alarms'
assert_not_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" '7d 91%' 'a non-quota card carries no per-account percent'
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'holding work silent' 'a real silent mate still alarms beside an eased carrying account'
[ "$(wc -l < "$HOME_FIX/state/fleet-alarm.status")" -gt "$lines" ] || fail 'silent mate must write its line'
mate 0 0 0
run_alarm timer
# Tight pooled headroom re-alerts the same account and reset window.
pool_quota 0.91 0.8 "$soon"
assert_contains "$(run_alarm check)" 'Carrying Claude account member@example.invalid' 'tight pool re-alerts an eased carrying account'
pool_quota 0.91 0.0 "$soon"
[ -z "$(run_alarm check)" ] || fail 'eased again after headroom returns'
# A failed quota read does not prove an eased alarm cleared.
touch "$HOME_FIX/quota-fail"
run_alarm check >/dev/null
rm -f "$HOME_FIX/quota-fail"
[ -z "$(run_alarm check)" ] || fail 'an eased carrying alarm stays quiet after a failed quota read'
touch "$HOME_FIX/quota-fail"
run_alarm check >/dev/null
rm -f "$HOME_FIX/quota-fail"
pool_quota 0.91 0.8 "$soon"
assert_contains "$(run_alarm check)" 'Carrying Claude account member@example.invalid' 'a pool that tightens after a failed quota read re-alerts'
pool_quota 0.91 0.0 "$soon"
run_alarm check >/dev/null
# A reset beyond the window is never eased.
pool_quota 0.2 0.0 "$far"
run_alarm check >/dev/null
pool_quota 0.91 0.0 "$far"
assert_contains "$(run_alarm check)" 'Carrying Claude account member@example.invalid' 'a distant reset is not eased'
pool_quota 0.2 0.0 window1
run_alarm check >/dev/null
rm -f "$HOME_FIX/config/fleet-ledger" "$HOME_FIX/state/fleet-alarm.status"
pass 'eased carrying alarms stay quiet while headroom is ample and re-alert when it tightens'

quota 0.2
run_alarm check >/dev/null
quota 1 1 2026-10-30T15:00Z
assert_contains "$(run_alarm check)" 'member@example.invalid 7d 100%' 'first exhausted account reading alerts'
quota 1 1 2026-10-30T14:59Z
[ -z "$(run_alarm check)" ] || fail 'one-minute backwards reset drift must not re-alert'
quota 1 1 2026-11-06T14:59Z
assert_contains "$(run_alarm check)" 'member@example.invalid 7d 100%' 'a different weekly reset window rearms'
quota 0.2
run_alarm check >/dev/null
quota 1 1 2026-10-27T05:59Z
assert_contains "$(run_alarm check)" 'member@example.invalid 7d 100%' 'first reading before the hour alerts'
quota 1 1 2026-10-27T06:00Z
[ -z "$(run_alarm check)" ] || fail 'one-minute forwards reset drift must not re-alert'
pass 'minute-level reset drift deduplicates within the hour while new weekly windows rearm'

quota 0.2
run_alarm check >/dev/null
quota 0.99
assert_contains "$(run_alarm check)" 'pool near empty' 'pool threshold'
quota 0.2 121
assert_contains "$(run_alarm check)" 'reading stale' 'stale account snapshot'
[ -z "$(run_alarm check)" ] || fail 'stale reading must deduplicate'
# FLEET-345: a stale reading whose newest reads were rejected (401 or 403) is a Lee re-login call, not "stale".
# The fixture usage.db sits under the fixture HOME; the live one is never read.
QUOTA_DB="$USER_FIX/.local/share/cpa-usage/usage.db"
quota_reads() {  # <account> <status>... (oldest first; status 200 is an ok read)
  local account=$1; shift
  mkdir -p "${QUOTA_DB%/*}"
  rm -f "$QUOTA_DB"
  python3 -I - "$QUOTA_DB" "$account" "$@" <<'PY_DB'
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
db.execute('CREATE TABLE quota(ts REAL, account TEXT, auth_index TEXT, provider TEXT, ok INT, status INT, '
           'u5h REAL, r5h INT, u7d REAL, r7d INT, fable_u7d REAL, fable_r7d INT, x_enabled INT, x_reason TEXT, '
           'x_limit REAL, x_used REAL, x_currency TEXT, x_places INT, PRIMARY KEY(account, ts))')
for n, status in enumerate(sys.argv[3:]):
    db.execute('INSERT INTO quota(ts, account, provider, ok, status) VALUES (?, ?, ?, ?, ?)',
               (1000 + n, sys.argv[2], 'claude', int(status == '200'), int(status)))
db.commit()
PY_DB
}
quota 0.2
run_alarm check >/dev/null
quota 0.2 121
quota_reads member@example.invalid 200 401 401
out=$(run_alarm check)
assert_contains "$out" 'sign-in token rejected: member@example.invalid needs a re-login (a Lee step)' '401 reads word the re-login call'
assert_not_contains "$out" 'quota reading stale' '401 reads are not worded stale'
[ -z "$(run_alarm check)" ] || fail 'the re-login call is one stable key, not re-raised each run'
printf '%s\n' 'not a database' > "$QUOTA_DB"
[ -z "$(run_alarm check)" ] || fail 'an unreadable status table keeps the re-login call, not a fresh stale alarm'
quota_reads member@example.invalid 200 401 401
[ -z "$(run_alarm check)" ] || fail 'the re-login call survives a failed status read without re-alarming'
quota 0.2
run_alarm check >/dev/null
quota 0.2 121
quota_reads member@example.invalid 200 403 401
assert_contains "$(run_alarm check)" 'sign-in token rejected: member@example.invalid needs a re-login (a Lee step)' '403 reads word the re-login call'
quota 0.2
run_alarm check >/dev/null
quota 0.2 121
quota_reads member@example.invalid 401 401 500
assert_contains "$(run_alarm check)" 'reading stale: member@example.invalid' 'a newest read that is neither 401 nor 403 stays stale'
quota 0.2
run_alarm check >/dev/null
quota 0.2 121
rm -f "$QUOTA_DB"
out=$(run_alarm check)
assert_contains "$out" 'reading stale: member@example.invalid' 'missing reads keep the stale wording'
assert_not_contains "$out" 're-login' 'missing reads never ask for a re-login'
quota 0.2
run_alarm check >/dev/null
quota 0.2 121
quota_reads member@example.invalid 401 401 200
assert_contains "$(run_alarm check)" 'reading stale: member@example.invalid' 'a later ok read ends the re-login call'
quota 0.2
quota_reads member@example.invalid 401 401 200
out=$(run_alarm check)
assert_not_contains "$out" 're-login' 'a fresh reading with an ok read raises no re-login'
rm -f "$QUOTA_DB"
pass 'FLEET-345: rejected sign-in reads word a keyed re-login call; missing reads stay stale'

quota 0.2
run_alarm check >/dev/null
printf '%s\n' bad > "$HOME_FIX/accounts"
assert_contains "$(run_alarm check)" 'Claude quota unavailable; reading may be stale: ValueError: no accounts header in quota reading' 'malformed data is unknown, not healthy, and names its cause'
quota 0.2
run_alarm check >/dev/null
pass 'pool exhaustion, stale readings and malformed data alert'

mate 1 0 3599
[ -z "$(run_alarm check)" ] || fail 'a mate heard from 59 minutes ago is awake'
mate 1 0 3601
assert_contains "$(run_alarm check)" 'holding work silent' 'silent in-flight work'
[ -z "$(run_alarm check)" ] || fail 'silent mate must deduplicate'
mate 1 0 1
[ -z "$(run_alarm check)" ] || fail 'recent agent event proves communication'
mate 1 0 3660
assert_contains "$(run_alarm check)" 'holding work silent' 'fresh summary and parent answer are not agent communication'
mate 0 0 0
run_alarm check >/dev/null
mate 0 1 3601
assert_contains "$(run_alarm check)" 'holding work silent' 'open decisions count as work'
mate 0 0 3601
[ -z "$(run_alarm check)" ] || fail 'idle must clear silent condition'
pass 'in-flight and decision work alarm after 60 minutes of agent silence; agent communication clears'

mate 0 0 0
printf '%s\n' 'ack [corr=b559459f0d62214e] [at=1796749193]: drain ON noted.' >> "$HOME_FIX/state/mate.status"
assert_not_contains "$(run_alarm check)" 'Malformed status line' 'a correlated parent-channel acknowledgment is valid'
mate 0 0 0
printf '%s\n' 'reply [corr=b559459f0d62214e] [at=1796749193]: drain ON noted.' >> "$HOME_FIX/state/mate.status"
assert_not_contains "$(run_alarm check)" 'Malformed status line' 'a correlated parent-channel reply is valid'
mate 0 0 0
printf '%s\n' 'resolved [corr=b559459f0d62214e] [at=1796749193]: request complete.' >> "$HOME_FIX/state/mate.status"
assert_not_contains "$(run_alarm check)" 'Malformed status line' 'a correlated parent-channel resolution is valid'

mate 1 0 3601
old_bad_at=$(python3 -c 'from datetime import datetime, timedelta, timezone; print((datetime.now(timezone.utc) - timedelta(hours=2)).strftime("%Y-%m-%dT%H:%M:%SZ"))')
bad_at=$(python3 -c 'from datetime import datetime, timezone; print(datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))')
printf '%s\n' "$old_bad_at working: older agent event" >> "$HOME_FIX/state/mate.status"
out=$(run_alarm check)
assert_contains "$out" 'holding work silent' 'an old malformed event does not become recent when its log is read'
assert_contains "$out" "Malformed status line in mate: mate at $old_bad_at (does not start with a state word)" 'the finding identifies the first malformed line'
printf '%s\n' "$bad_at working: agent event" >> "$HOME_FIX/state/mate.status"
out=$(run_alarm check)
assert_not_contains "$out" 'holding work silent' 'a timestamp-prefixed line is recent communication'
assert_not_contains "$out" 'Malformed status line' 'subsequent malformed lines do not repeat the finding'
printf 'done [at=%s]: corrected format\n' "$(date +%s)" >> "$HOME_FIX/state/mate.status"
printf '%s\n' "$bad_at done: malformed again" >> "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" "Malformed status line in mate: mate at $bad_at (does not start with a state word)" 'a corrected line starts a new episode even between polls'
printf 'done [at=%s]: corrected format\n' "$(date +%s)" >> "$HOME_FIX/state/mate.status"
run_alarm check >/dev/null
jq -e '.conditions | keys | all(startswith("malformed-status:") | not)' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null ||
  fail 'a corrected line clears the format finding'
mate 1 0 3601
printf '%s\n' 'untimed malformed status' >> "$HOME_FIX/state/mate.status"
out=$(run_alarm check)
assert_not_contains "$out" 'holding work silent' 'an untimed malformed append shows activity'
assert_contains "$out" 'Malformed status line in mate: mate at unknown time' 'an untimed line has unknown emission time'
mate 0 0 0
run_alarm check >/dev/null
pass 'malformed mate communication alerts once until the line format is corrected'
mate 1 0 3601
printf '%s\n' "$old_bad_at working: agent event" >> "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" "Malformed status line in mate: mate at $old_bad_at" 'a malformed run opens before the home appends'
start=$(wc -c < "$HOME_FIX/state/mate.status")
printf 'resolved [key=k1] [at=%s]: answered by the captain\n' "$(date +%s)" >> "$HOME_FIX/state/mate.status"
bash -c '. "$1/bin/fm-wake-lib.sh" && . "$1/bin/fm-classify-lib.sh" && status_home_appends_record "$2" "$3" "$4"' _ \
  "$ROOT" "$HOME_FIX/state/mate.status" "$start" "$(wc -c < "$HOME_FIX/state/mate.status")" || fail 'record the home append'
printf 'blocked [key=pending-reply-k2] [at=%s]: mate stopped answering\n' "$(date +%s)" >> "$HOME_FIX/state/mate.status"
assert_not_contains "$(run_alarm check)" 'Malformed status line' 'lines this home appended do not restart the malformed run'
jq -e '.conditions | has("silent:mate")' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null ||
  fail 'lines this home appended are not the mate communicating'
jq -e '.conditions | has("malformed-status:mate:2")' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null ||
  fail 'lines this home appended do not correct the mate format'
printf '%s\n' "$bad_at working: agent event" >> "$HOME_FIX/state/mate.status"
assert_not_contains "$(run_alarm check)" 'Malformed status line' 'the malformed run continues across lines this home appended'
printf '%s\n' '- malformed registry entry' > "$HOME_FIX/data/secondmates.md"
assert_contains "$(run_alarm check)" 'inventory unavailable' 'a failed roster read alerts'
jq -e '.conditions | has("malformed-status:mate:2")' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null ||
  fail 'a failed roster read does not clear the format finding'
rm -f "$HOME_FIX/state/.mate.home-appends" "$HOME_FIX/state/.mate.home-appends.lock"
mate 0 0 0
run_alarm check >/dev/null
pass 'lines this home appends and a failed roster read neither start, end nor clear a malformed run'
home_append() {
  local start
  start=$(wc -c < "$HOME_FIX/state/mate.status")
  printf 'resolved [key=k1] [at=%s]: answered by the captain\n' "$(date +%s)" >> "$HOME_FIX/state/mate.status"
  bash -c '. "$1/bin/fm-wake-lib.sh" && . "$1/bin/fm-classify-lib.sh" && status_home_appends_record "$2" "$3" "$4"' _ \
    "$ROOT" "$HOME_FIX/state/mate.status" "$start" "$(wc -c < "$HOME_FIX/state/mate.status")" || fail 'record the home append'
}
mate 1 0 3601
printf '%s\n' 'untimed malformed status' >> "$HOME_FIX/state/mate.status"
home_append
out=$(run_alarm check)
assert_not_contains "$out" 'holding work silent' 'an untimed malformed line is the mate communicating even when this home appended after it'
assert_contains "$out" 'Malformed status line in mate: mate at unknown time' 'the untimed line raises its own finding'
# .fleet-alarm.json is the alarm's persisted state; moving the first sighting back stands in for two hours passing.
jq '.malformed_seen.mate[1] -= 7200' "$HOME_FIX/state/.fleet-alarm.json" > "$HOME_FIX/aged-alarm.json"
mv "$HOME_FIX/aged-alarm.json" "$HOME_FIX/state/.fleet-alarm.json"
home_append
assert_contains "$(run_alarm check)" 'holding work silent' 'a later home append does not make an old untimed line recent'
rm -f "$HOME_FIX/state/.mate.home-appends" "$HOME_FIX/state/.mate.home-appends.lock"
mate 0 0 0
run_alarm check >/dev/null
pass 'an untimed malformed line counts from its first sighting, never from a later home append'

mate 0 0 3601
jq '.counts.in_flight=1' "$TMP_ROOT/mate/state/home-summary.json" > "$HOME_FIX/next-snapshot"
mv "$HOME_FIX/next-snapshot" "$TMP_ROOT/mate/state/home-summary.json"
assert_contains "$(run_alarm check)" 'holding work silent' 'program in flight also counts as work'
mate 0 0 0
run_alarm check >/dev/null
pass 'in-flight programs count even without an active worker'
now=$(date +%s)
mate 1 0 null "s$((now - 300)).1.1"
[ -z "$(run_alarm check)" ] || fail 'a mate spawned five minutes ago without an event is not silent'
mate 1 0 9000 "s$((now - 300)).1.1"
[ -z "$(run_alarm check)" ] || fail 'a relaunched mate gets a fresh silence window'
mate 1 0 null "s$((now - 3700)).1.1"
assert_contains "$(run_alarm check)" 'holding work silent' 'silence counts from spawn when the mate never reported'
mate 0 0 0
run_alarm check >/dev/null
pass 'silence without an agent event is measured from spawn'
now=$(date +%s)
mate 0 0 3601
printf '%s\n' "needs-decision [at=$((now - 4000))] [key=raised-to-main]: which way?" \
  "working [at=$((now - 3601))]: agent event" > "$HOME_FIX/state/mate.status"
assert_contains "$(run_alarm check)" 'holding work silent' "a decision raised in main's channel counts as work"
printf '%s\n' "resolved [at=$((now - 3700))] [key=raised-to-main]: answered" >> "$HOME_FIX/state/mate.status"
[ -z "$(run_alarm check)" ] || fail "a resolved decision in main's channel is not work"
mate 0 0 0
run_alarm check >/dev/null
mate 0 0 3601
python3 - "$HOME_FIX/state/mate.status" "$now" <<'PY_OLD'
import sys
path, now = sys.argv[1], int(sys.argv[2])
with open(path, 'w') as status:
    status.write(f'blocked [at={now - 9000}] [key=ancient]: outside the window\n')
    status.write(''.join(f'note [at={now - 8000}]: {"x" * 200} {i}\n' for i in range(400)))
    status.write(f'working [at={now - 3601}]: agent event\n')
PY_OLD
[ -z "$(run_alarm check)" ] || fail "only a bounded tail of main's channel is folded"
mate 0 0 0
run_alarm check >/dev/null
pass "open needs-decision and blocked lines in main's bounded channel tail count as work"


mate 0 0 0
quota 0.99
run_alarm check >/dev/null
: > "$HOME_FIX/config/fleet-ledger"
out=$(run_alarm timer)
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] || fail 'timer prints only its run result'
printf '%s\n' "${out#RUN-RESULT }" | jq -e '.counts.alerts >= 1 and (.summary | test("^[0-9]+ alert\\(s\\) open; ")) and (.summary | length <= 200)' >/dev/null || fail 'timer run result counts alerts'
printf '%s\n' "${out#RUN-RESULT }" | jq -e '.summary | test("open; Serving Claude accounts ")' >/dev/null || fail 'timer run result drops the quota context boilerplate'
assert_contains "$(cat "$HOME_FIX/state/fleet-ledger.jsonl")" 'needs-decision' 'timer publishes without a watcher'
jq -e -s 'map(select(.state == "needs-decision")) | length > 0 and all(.[]; .cause == "decision")' \
  "$HOME_FIX/state/fleet-ledger.jsonl" >/dev/null || fail 'a quota alarm line must state cause decision'
before=$(wc -l < "$HOME_FIX/state/fleet-ledger.jsonl")
run_alarm timer
[ "$(wc -l < "$HOME_FIX/state/fleet-ledger.jsonl")" = "$before" ] || fail 'timer must deduplicate'
pass 'independent timer delivery survives prior check receipt and deduplicates'
: > "$HOME_FIX/quota-fail"
assert_contains "$(run_alarm check)" 'quota unavailable' 'read failure alerts separately'
# A failed read must preserve known active conditions, not rearm them.
mv "$HOME_FIX/quota-fail" "$HOME_FIX/quota-fail-cleared"
[ -z "$(run_alarm check)" ] || fail 'unknown read must not rearm an uncleared threshold'
quota 0.2
run_alarm check >/dev/null
printf -- '- gilligan - laptop (host: macbook.invalid; root: /remote/code; home: /remote/gilligan; scope: test; projects: alpha; added 2026-10-26)\n' \
  > "$HOME_FIX/data/secondmates.md"
run_alarm timer
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-ledger.jsonl")" 'resolved' 'quota timer alert clears while Gilligan is offline with no receipt of its own'
quota 0.99
printf '{}\n' > "$HOME_FIX/remote-summary"
run_alarm timer
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-ledger.jsonl")" "inventory unavailable: gilligan: 'schema'" 'reachable Gilligan inventory failure reaches the timer'
quota 0.2
mv "$HOME_FIX/remote-summary" "$HOME_FIX/remote-summary-offline"
before=$(wc -l < "$HOME_FIX/state/fleet-ledger.jsonl")
run_alarm timer
[ "$(wc -l < "$HOME_FIX/state/fleet-ledger.jsonl")" = "$before" ] \
  || fail "an offline home's own open receipt incorrectly resolved the timer alert"
mv "$HOME_FIX/remote-summary-offline" "$HOME_FIX/remote-summary"
run_alarm timer
[ "$(wc -l < "$HOME_FIX/state/fleet-ledger.jsonl")" = "$before" ] \
  || fail 'an inventory failure kept while offline re-alerted when the home returned'
mv "$HOME_FIX/remote-summary" "$HOME_FIX/remote-summary-timer-cleared"
mate 0 0 0
run_alarm timer
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-ledger.jsonl")" 'resolved' 'cleared timer alert closes its log decision'
quota 0.99
run_alarm timer
cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[2]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  live@example.invalid,claude,0.1,,0.2,window1,,1,0
  retired@example.invalid,claude,0.1,,0.1,window1,,20000,0
ROWS
run_alarm timer
[ "$(tail -n 1 "$HOME_FIX/state/fleet-ledger.jsonl" | grep -c resolved)" = 1 ] || fail 'ignored accounts must not keep the card open'
before=$(wc -l < "$HOME_FIX/state/fleet-ledger.jsonl")
run_alarm timer
[ "$(wc -l < "$HOME_FIX/state/fleet-ledger.jsonl")" = "$before" ] || fail 'ignored accounts alone must not reopen the card'
pass 'read failures retain dedupe history and healthy timer reads close alerts'


run_alarm timer-files linux "$TMP_ROOT/units"
assert_contains "$(cat "$TMP_ROOT/units/firstmate-fleet-alarm.service")" 'timer' 'systemd runs timer action'
assert_contains "$(cat "$TMP_ROOT/units/firstmate-fleet-alarm.timer")" 'OnUnitActiveSec=5min' 'systemd cadence'
run_alarm timer-files darwin "$TMP_ROOT/plists"
python3 - "$TMP_ROOT/plists/com.firstmate.fleet-alarm.plist" "$HOME_FIX" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as file:
    value = plistlib.load(file)
assert value['ProgramArguments'][-1] == 'timer'
assert value['EnvironmentVariables']['FM_HOME'] == sys.argv[2]
assert value['StartInterval'] == 300
PY
pass 'launchd and systemd timer files target the primary home'

quota 0.2
run_alarm check >/dev/null
cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[3]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  busy@example.invalid,claude,0.1,,0.95,window1,,1,0
  reserve@example.invalid,claude,0.1,,0.2,window1,,1,0
  codex@example.invalid,codex,0.1,,0.99,window1,,1,0
ROWS
cat > "$HOME_FIX/models" <<'ROWS'
models[2]{account,model,requests,failed}:
  busy@example.invalid,claude-opus-5-5,5,0
  codex@example.invalid,gpt-6.1-sol,5,0
ROWS
out=$(run_alarm check)
assert_contains "$out" 'busy@example.invalid' 'every Claude account is checked'
assert_not_contains "$out" 'codex@example.invalid' 'Codex account is outside Claude pool'
assert_not_contains "$out" 'pool near empty' 'healthy reserve prevents pool alarm'
pass 'carrying account alerts preserve healthy pool reserves and exclude other providers'
cat > "$HOME_FIX/models" <<'ROWS'
models[1]{account,model,requests,failed}:
  member@example.invalid,claude-opus-5-5,5,0
ROWS
quota 0.2
run_alarm check >/dev/null

cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[2]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  busy@example.invalid,claude,0.1,,0.95,window1,,1,0
  new@example.invalid,claude,,,,,,,0
ROWS
out=$(run_alarm check)
assert_contains "$out" 'busy@example.invalid 7d 95%' 'a blank account cannot hide another account threshold'
assert_contains "$out" 'reading unknown: new@example.invalid' 'blank reading is unknown'
assert_contains "$out" 'pool near empty' 'blank account is excluded from the pool mean'
assert_not_contains "$out" 'quota unavailable' 'one blank row is not a failed read'
pass 'one account without a reading does not blind the others'
quota 0.2
run_alarm check >/dev/null

# 10080 minutes is seven days: the retired account is old enough to ignore.
cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[2]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  live@example.invalid,claude,0.1,,0.2,window1,,1,0
  retired@example.invalid,claude,0.1,,0.1,window1,,10080,0
ROWS
out=$(run_alarm check)
assert_contains "$out" '1 ignored stale Claude accounts' 'retired account is counted once'
assert_not_contains "$out" 'retired@example.invalid' 'retired account raises no stale alarm'
[ -z "$(run_alarm check)" ] || fail 'ignored-account note must deduplicate'
cat > "$HOME_FIX/accounts" <<'ROWS'
accounts[2]{account,provider,used_5h,reset_5h,used_7d,reset_7d,observed,age_min,tokens_this_5h}:
  live@example.invalid,claude,0.1,,0.95,window1,,1,0
  retired@example.invalid,claude,0.1,,0.1,window1,,10080,0
ROWS
assert_contains "$(run_alarm check)" 'pool near empty' 'retired account is excluded from the pool mean'
pass 'accounts without a reading for seven days are ignored and counted'

printf '%s\n' '{"budget_seconds":999}' > "$HOME_FIX/config/fleet-alarm.json"
assert_contains "$(run_alarm check)" 'configuration invalid' 'invalid timeout budget refused'
pass 'configuration cannot exceed the registered check deadline'

printf '%s\n' '{"budget_seconds":20,"silent_minutes":1,"stale_minutes":2,"seven_day":0.8,"pool_remaining":0.05,"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
quota 0.91 3
mate 1 0 59
out=$(run_alarm check)
assert_contains "$out" 'reading stale' 'configured stale age'
assert_not_contains "$out" 'holding work silent' 'configured silence age not yet reached'
mate 1 0 61
assert_contains "$(run_alarm check)" 'over 1 minutes' 'configured silence age'
assert_contains "$out" 'Carrying Claude account member@example.invalid' 'configured carrying threshold'
pass 'operator thresholds control quota, staleness and silence'

mate 0 0 0
printf '%s\n' '- malformed registry entry' > "$HOME_FIX/data/secondmates.md"
assert_contains "$(run_alarm check)" 'inventory unavailable' 'malformed registry alerts'
pass 'registry read failures cannot appear healthy'

mate 0 0 0
run_alarm check >/dev/null
printf '%s\n' '{}' > "$TMP_ROOT/mate/state/home-summary.json"
assert_contains "$(run_alarm check)" "Secondmate work inventory unavailable: mate: 'schema'" 'inventory failure names its cause'
mate 0 0 0
run_alarm check >/dev/null
: > "$HOME_FIX/quota-fail"
assert_contains "$(run_alarm check)" 'Claude quota unavailable; reading may be stale: ReaderUnavailable: reader unavailable or timed out' 'quota failure names its cause'
mv "$HOME_FIX/quota-fail" "$HOME_FIX/quota-fail-cleared"
run_alarm check >/dev/null
pass 'reader failures report the exception type and reason'

cat > "$BIN_FIX/fm-check-register.sh" <<'SH'
#!/usr/bin/env bash
exec "$ROOT/bin/fm-check-register.sh" "$@"
SH
chmod +x "$BIN_FIX/fm-check-register.sh"
assert_contains "$(run_alarm arm)" 'registered: state/fleet-alarm.check.sh' 'check is registered'
[ -x "$HOME_FIX/state/fleet-alarm.check.sh" ] || fail 'shim must be executable'
if run_alarm arm >/dev/null 2>&1; then fail 'arming cannot overwrite an existing check'; fi
pass 'arming uses the existing trust registration and refuses replacement'

# Inventory races: the default asks for two consecutive polls before alarming.
rm -f "$HOME_FIX/config/fleet-alarm.json" "$HOME_FIX/state/.fleet-alarm.json" "$HOME_FIX/remote-summary"
rm -f "$HOME_FIX/state/fleet-alarm.status" "$HOME_FIX/state/fleet-ledger.jsonl"
quota 0.2
mate 0 0 0
run_alarm check >/dev/null
printf '%s\n' '{}' > "$TMP_ROOT/mate/state/home-summary.json"
[ -z "$(run_alarm check)" ] || fail 'an inventory finding seen on one poll must not alarm'
mate 0 0 0
[ -z "$(run_alarm check)" ] || fail 'a recovered inventory must stay silent'
printf '%s\n' '{}' > "$TMP_ROOT/mate/state/home-summary.json"
[ -z "$(run_alarm check)" ] || fail 'the count must restart after the finding cleared'
mate 0 0 0
run_alarm check >/dev/null
pass 'a transient inventory race raises nothing'

printf '%s\n' '{}' > "$TMP_ROOT/mate/state/home-summary.json"
[ -z "$(run_alarm check)" ] || fail 'first poll of a real inventory failure is held back'
assert_contains "$(run_alarm check)" "Secondmate work inventory unavailable: mate: 'schema'" 'a persistent inventory failure alarms on the second poll'
[ -z "$(run_alarm check)" ] || fail 'a persistent inventory failure alarms once'
pass 'an inventory failure that persists still alarms once'

run_alarm timer
[ -z "$(run_alarm check)" ] || fail 'a timer poll that holds the finding back must keep the check receipt'
pass 'a held-back poll on one channel keeps the receipts of another'

# The timer line names its cause, and a timer poll counts separately from check polls.
: > "$HOME_FIX/config/fleet-ledger"
run_alarm timer
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^needs-decision \[at=[0-9]*\] \[cause=tool\] \[key=fleet-alarm\]: ' \
  || fail "an unreadable inventory alarm must state cause tool: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
mate 0 0 0
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=fleet-alarm\]: ' \
  || fail 'the cleared line carries no cause'
pass 'the timer states a cause on its needs-decision line'

# A silent secondmate is an external wait: the timer declares a pause that names the secondmate,
# when it should recover and an `until` recheck, instead of asking the captain a question.
mate 1 0 3601
run_alarm timer
paused_line=$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")
case "$paused_line" in
  'paused [at='*'] [cause=external] [key=fleet-alarm]: '*'silent over'*'mate'*'expected back'*' until 20'*Z) ;;
  *) fail "a silent secondmate must be a paused external wait with a recheck time: $paused_line" ;;
esac
(
  # shellcheck source=bin/fm-classify-lib.sh
  . "$ROOT/bin/fm-classify-lib.sh"
  [ "$(status_line_cause "$paused_line")" = external ] || exit 1
  until_epoch=$(status_paused_until "$paused_line") || exit 1
  [ "$until_epoch" -gt "$(date +%s)" ]
) || fail "the paused wait line must read as an external cause with a future recheck time: $paused_line"
mate 0 0 0
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=fleet-alarm\]: ' \
  || fail 'the external wait must still resolve when the secondmate speaks again'
pass 'a silent secondmate is a paused external wait with a recheck time'

# A silent secondmate next to a tool alarm is still a question: the stale reading needs firstmate.
quota 0.2 3601
mate 1 0 3601
run_alarm timer
last=$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")
case "$last" in
  'needs-decision [at='*'] [cause=tool] [key=fleet-alarm]: '*'reading stale'*) ;;
  *) fail "a silent mate plus a stale reading must stay a needs-decision with cause tool: $last" ;;
esac
assert_not_contains "$last" 'expected back' 'a tool alarm carries no external-wait suffix'
quota 0.2
mate 0 0 0
run_alarm timer
pass 'a silent secondmate with a tool alarm in one poll stays a needs-decision'

# A tool alarm that gives way to a silent mate alone closes its question before the wait.
quota 0.2 3601
mate 0 0 0
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^needs-decision \[at=[0-9]*\] \[cause=tool\] \[key=fleet-alarm\]: .*reading stale' \
  || fail "a stale reading alone must open a tool question: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
quota 0.2
mate 1 0 3601
run_alarm timer
tail -n 2 "$HOME_FIX/state/fleet-alarm.status" > "$TMP_ROOT/last-two"
sed -n 1p "$TMP_ROOT/last-two" | grep -q '^resolved \[at=[0-9]*\] \[key=fleet-alarm\]: ' \
  || fail "the open tool question must be resolved before the wait: $(cat "$TMP_ROOT/last-two")"
sed -n 2p "$TMP_ROOT/last-two" | grep -q '^paused \[at=[0-9]*\] \[cause=external\] \[key=fleet-alarm\]: ' \
  || fail "the silent mate must then be a paused external wait: $(cat "$TMP_ROOT/last-two")"
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
mate 1 0 3602
run_alarm timer
[ "$(grep -c '^resolved' <(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status"))" -eq 0 ] \
  || fail 'a wait that is already declared writes no further resolved line'
mate 0 0 0
run_alarm timer
pass 'a tool question that gives way to an external wait is resolved first'

# A tool question that loses its tool alarm while the same mate stays silent becomes the wait.
quota 0.2 3601
mate 1 0 3601
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^needs-decision \[at=[0-9]*\] \[cause=tool\] ' \
  || fail "a silent mate plus a stale reading must open a tool question: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
quota 0.2
mate 1 0 3602
run_alarm timer
tail -n 2 "$HOME_FIX/state/fleet-alarm.status" > "$TMP_ROOT/last-two"
sed -n 1p "$TMP_ROOT/last-two" | grep -q '^resolved \[at=[0-9]*\] \[key=fleet-alarm\]: ' \
  || fail "the outdated tool question must be resolved when only the silent mate remains: $(cat "$TMP_ROOT/last-two")"
sed -n 2p "$TMP_ROOT/last-two" | grep -q '^paused \[at=[0-9]*\] \[cause=external\] \[key=fleet-alarm\]: .*silent over' \
  || fail "the remaining silent mate must become the paused wait: $(cat "$TMP_ROOT/last-two")"
pass 'a tool question left with only a silent mate becomes the external wait'

# A declared wait whose recheck time passes with the mate still silent reaches the captain once.
python3 - "$HOME_FIX/state/.fleet-alarm.json" <<'PY_BACKDATE'
import json, sys, time
path = sys.argv[1]
record = json.load(open(path))
record['wait'] = {'since': time.time() - 7200, 'until': time.time() - 60}
json.dump(record, open(path, 'w'))
PY_BACKDATE
mate 1 0 3603
run_alarm timer
last=$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")
case "$last" in
  'needs-decision [at='*'] [cause=external] [key=fleet-alarm]: '*'silent over'*'down since 20'*'(120 minutes)'*'expected back by 20'*) ;;
  *) fail "an expired wait must become one needs-decision naming the outage and expected recovery: $last" ;;
esac
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
mate 1 0 3604
run_alarm timer
run_alarm timer
[ "$(wc -l < "$HOME_FIX/state/fleet-alarm.status")" -eq "$before" ] \
  || fail "the expired wait must be raised once, not on every poll: $(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status")"
mate 0 0 0
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=fleet-alarm\]: ' \
  || fail 'the expired wait must resolve when the secondmate speaks again'
pass 'an external wait past its recheck time reaches the captain once and resolves on recovery'

# FLEET-653: a mate that holds only queued backlog items (nothing in flight, no child) is not silent work, even
# when its status log still folds an older captain-hold needs-decision as open and its latest line is done. A
# silent key stored by an earlier poll then clears, and a genuinely silent mate still re-emits as expired.
librarian_mate() {
  local in_flight=$1 pause=${2:-1} ask=${3:-captain-hold-lib-a-1} blocked=${4:-0} landed=${5:-} truncated=${6:-0} merging=${7:-}
  printf -- '- mate - test domain (home: %s; scope: test; projects: alpha; added 2026-10-26)\n' "$TMP_ROOT/mate" > "$HOME_FIX/data/secondmates.md"
  python3 - "$HOME_FIX" "$TMP_ROOT/mate" "$in_flight" "$pause" "$ask" "$blocked" "$landed" "$truncated" "$merging" <<'PY_LIBRARIAN'
from pathlib import Path
import json,sys,time
home,mate=map(Path,sys.argv[1:3])
in_flight=int(sys.argv[3])
pause=sys.argv[4]=='1'
ask=sys.argv[5]
blocked=sys.argv[6]=='1'
landed=[dict(id=i,kind='docs',completion=dict(date='2026-12-04',verb='done')) for i in sys.argv[7].split()]
truncated=sys.argv[8]=='1'
merging=[dict(id=i,pr=None) for i in sys.argv[9].split()]
now=int(time.time())
counts=dict(in_flight=in_flight+len(merging),held_in_flight=0,active_children=0,decisions_open=0,holds=2,child_holds=0,
            waiting_on_merge=len(merging),external_wait_in_flight=0,dated_wait_in_flight=0,dated_wait_child_holds=0,
            queued=1 if truncated else 0,queued_unheld=0,landed=9,endpoints=0)
rows=[dict(id=i,source='backlog') for i in ('lib-a','lib-b')]
summary=dict(schema='fm-secondmate-home-summary.v1',hold_classifier_schema='fm-captain-hold-buckets.v1',home=str(mate),
             generated_epoch=now,valid=True,invalidity=dict(kind=None,ids=[]),counts=counts,holds=rows,queued=[],landed=landed,decisions_open=[],active_children=[],
             endpoints=[],waiting_on_merge=merging)
(mate/'state/home-summary.json').write_text(json.dumps(summary))
old=now-10800
lines=[f'needs-decision [key={ask}] [cause=decision] [at={old}]: captain hold lib-a: standing order, re-held',
       f'paused [key=lib-a] [at={old + 60}] [cause=external]: waiting on the Navigator; until {time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime(now + 604800))}',
       f'done [corr=0123456789abcdef] [at={old + 120}]: nothing in flight']
if not pause:
    del lines[1]
if blocked:
    lines.insert(1, f'blocked [key=lib-c] [cause=decision] [at={old + 30}]: needs the captain on lib-c')
(home/'state/mate.status').write_text('\n'.join(lines) + '\n')
(home/'state/mate.meta').write_text('spawn_gen=\n')
PY_LIBRARIAN
}
backdate_wait() {
  python3 - "$HOME_FIX/state/.fleet-alarm.json" <<'PY_BACKDATE_LIB'
import json, sys, time
path = sys.argv[1]
record = json.load(open(path))
record['wait'] = {'since': time.time() - 7200, 'until': time.time() - 60}
json.dump(record, open(path, 'w'))
PY_BACKDATE_LIB
}
quota 0.2
mate 0 0 0
run_alarm timer
librarian_mate 1 0
run_alarm timer
backdate_wait
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^needs-decision .*\[key=fleet-alarm\]: .*down since' \
  || fail "a genuinely silent mate must still re-emit as expired: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
jq -e '.conditions | has("silent:mate")' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null || fail 'the silent mate stays recorded'
librarian_mate 0
assert_not_contains "$(run_alarm check)" 'holding work silent' 'queued held items only, behind an older open captain hold, are not silent work'
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=fleet-alarm\]: ' \
  || fail "a silent key stored by an earlier poll must clear, not re-emit: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
jq -e '.wait == null and (.conditions | has("silent:mate") | not)' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail "the stored wait record and silent key must be cleared: $(jq -c '{wait, conditions}' "$HOME_FIX/state/.fleet-alarm.json")"
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
run_alarm timer
[ "$(wc -l < "$HOME_FIX/state/fleet-alarm.status")" -eq "$before" ] || fail 'a cleared wait writes nothing further'
mate 0 0 0
run_alarm timer
pass 'a mate holding only queued items raises no silent finding and clears a stored silent wait; a silent mate still expires'

# Only the mate's own re-held captain hold on an id it still holds is skipped; any other open line still counts.
librarian_mate 0 0 needs-captain-lib-a
assert_contains "$(run_alarm check)" 'holding work silent' 'an open needs-decision with another key is still silent work'
mate 0 0 0
run_alarm check >/dev/null
librarian_mate 0 0 captain-hold-lib-a-1 1
assert_contains "$(run_alarm check)" 'holding work silent' 'an open blocked line beside the captain hold is still silent work'
mate 0 0 0
run_alarm timer
pass 'a mate with no work and any open line other than a re-held captain hold is still silent'

# FLEET-659: librarian's real log (its status log, copied 2026-12-11T18:29Z) still folded the captain-hold ask for
# lib-no-tmp-trash-order as open after the item was released and closed on 2026-12-04, with no resolved line. The summary
# lists that id in no live row (lib-gone stands for it here), and its capped landed list may not list it either. With
# every live list complete, such a mate holds only queued items and is not silent.
librarian_mate 0 0 captain-hold-lib-gone-1
assert_not_contains "$(run_alarm check)" 'holding work silent' 'a captain hold on an id in no live row, lists complete, is not silent work'
mate 0 0 0
run_alarm check >/dev/null
librarian_mate 0 0 captain-hold-lib-gone-1 0 lib-gone 1
assert_not_contains "$(run_alarm check)" 'holding work silent' 'a captain hold on an id the summary lists as landed is not silent work'
mate 0 0 0
run_alarm check >/dev/null
librarian_mate 0 0 captain-hold-lib-a-1 0 '' 1
assert_not_contains "$(run_alarm check)" 'holding work silent' 'a captain hold on an id still held is not silent work, even with truncated lists'
mate 0 0 0
run_alarm check >/dev/null
librarian_mate 0 0 captain-hold-lib-gone-1 0 lib-other 1
assert_contains "$(run_alarm check)" 'holding work silent' 'an id absent from a truncated list is still silent work'
mate 0 0 0
run_alarm check >/dev/null
librarian_mate 0 0 captain-hold-lib-gone-1 0 '' 0 lib-gone
assert_contains "$(run_alarm check)" 'holding work silent' 'a captain hold on an id still waiting on merge is still silent work'
mate 0 0 0
run_alarm check >/dev/null
librarian_mate 1 0 captain-hold-lib-gone-1
assert_contains "$(run_alarm check)" 'holding work silent' 'a mate with work in flight behind a settled captain hold is still silent'
mate 0 0 0
run_alarm timer
pass 'a settled captain hold is skipped only for a mate with no work, only with complete lists, and only for that id'

# A silent mate whose home then goes unreachable still reaches the captain at the recheck time.
mate 1 0 3601
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^paused \[at=[0-9]*\] \[cause=external\] ' \
  || fail "a silent mate must open a paused wait: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
python3 - "$HOME_FIX" "$TMP_ROOT/mate" <<'PY_OFFLINE'
from pathlib import Path
import hashlib, json, sys, time
home, mate = map(Path, sys.argv[1:])
name, host, remote = 'mate', 'unreachable.invalid', '/remote/mate'
(home/'data/secondmates.md').write_text(f'- {name} - test domain (host: {host}; root: /remote/code; home: {remote}; scope: test; projects: alpha; added 2026-10-26)\n')
summary = json.loads((mate/'state/home-summary.json').read_text())
summary['home'] = remote
summary['generated_epoch'] -= 121 * 60
cache = home/'state/secondmate-summary-cache'
cache.mkdir(exist_ok=True)
key = hashlib.sha256(f'{name}\n{host}\n{remote}\n'.encode()).hexdigest()
(cache/(key + '.json')).write_text(json.dumps(summary))
path = home/'state/.fleet-alarm.json'
record = json.loads(path.read_text())
record['wait'] = {'since': time.time() - 7200, 'until': time.time() - 60}
path.write_text(json.dumps(record))
PY_OFFLINE
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
run_alarm timer
jq -e '.not_collected.mate != null' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'the offline home must be recorded as not collected'
last=$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")
case "$last" in
  'needs-decision [at='*'] [cause=external] [key=fleet-alarm]: '*'silent'*'mate'*'down since 20'*) ;;
  *) fail "a silent mate on an unreachable home must still escalate at its recheck time: $last" ;;
esac
run_alarm timer
[ "$(wc -l < "$HOME_FIX/state/fleet-alarm.status")" -eq "$((before + 1))" ] \
  || fail "the escalation of an unreachable silent mate must be written once: $(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status")"
mate 0 0 0
run_alarm timer
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=fleet-alarm\]: ' \
  || fail 'the escalated wait must resolve when the secondmate is readable and speaks again'
pass 'a silent mate whose home goes unreachable still escalates at its recheck time'
mate 0 0 0
quota 0.2
out=$(run_alarm timer)
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] || fail 'timer prints only its run result'
assert_contains "$out" 'RUN-RESULT {"summary": "no alerts;' 'timer run result says no alerts'
printf '%s\n' "${out#RUN-RESULT }" | jq -e '.counts.alerts == 0' >/dev/null || fail 'timer run result counts zero alerts'
pass 'timer prints one RUN-RESULT line with no alerts'
out=$(python3 -c 'import fcntl, subprocess, sys
lock = open(sys.argv[1], "a")
fcntl.flock(lock, fcntl.LOCK_EX)
subprocess.run(sys.argv[2:], check=True)' "$HOME_FIX/state/.fleet-alarm.lock" \
  env ROOT="$ROOT" FM_HOME="$HOME_FIX" HOME="$USER_FIX" PATH="$BIN_FIX:$PATH" TMPDIR="$TMP_ROOT" FM_ORPHAN_PS="$BIN_FIX/ps-fixture" \
  python3 "$BIN_FIX/fm-fleet-alarm.py" timer)
printf '%s\n' "${out#RUN-RESULT }" | jq -e '.outcome == "skipped" and .counts.alerts == 0' >/dev/null \
  || fail 'a timer run blocked by the lock reports a skipped run result'
pass 'a timer run blocked by the lock prints a skipped RUN-RESULT line'

# PR drain: a stubbed bin/fm-pr-drain.py answers from drain-state, so each poll's
# state is set directly; the alarm announces only changes, once per channel.
mkdir -p "$HOME_FIX/projects/r"
cat > "$BIN_FIX/fm-pr-drain.py" <<'PY'
import os, sys
if sys.argv[1:] == ['thresholds']:
    print('start 8 lift 6')
elif sys.argv[1:2] == ['crossing']:
    path = os.path.join(os.environ['FM_HOME'], 'crossing-state')
    print(open(path).read().strip() if os.path.exists(path) else f'unrecorded {sys.argv[2]} no crossing record')
else:
    print(open(os.path.join(os.environ['FM_HOME'], 'drain-state')).read().strip())
PY
drain() { printf '%s\n' "$1" > "$HOME_FIX/drain-state"; }
crossing() { if [ -n "$1" ]; then printf '%s\n' "$1" > "$HOME_FIX/crossing-state"; else rm -f "$HOME_FIX/crossing-state"; fi; }
drain 'off o/r 3'
[ -z "$(run_alarm check)" ] || fail 'a repository out of drain must be silent'
drain 'on o/r 8'
assert_match "$(run_alarm check)" 'PR drain on, since [0-9][0-9]:[0-9][0-9]Z: o/r has 8 eligible open PRs \(on at 8 or more\); only exempt work and PR landing may run there until it is 6 or fewer' \
  'reaching 8 eligible open PRs must announce drain-on with both bounds'
for state in 'on o/r 19' 'on o/r 1' 'unknown o/r GitHub unreadable: HTTP 502'; do
  drain "$state"
  out=$(run_alarm check)
  [ -z "$out" ] || fail "a poll in the same drain state must be quiet ($state): $out"
done
drain 'off o/r 6'
out=$(run_alarm check)
assert_contains "$out" 'PR drain off: o/r released at 6 or fewer eligible open PRs (count not recorded); now 6; ordinary ship work may resume there' \
  'a drain-off with no crossing record must name the lift point, not a release count it never saw'
case "$out" in *'(6 or fewer)'*) fail "a drain-off notice must not tag the count now with the lift point: $out" ;; esac
drain 'off o/r 0'
[ -z "$(run_alarm check)" ] || fail 'a second poll out of drain must be quiet'
pass 'check announces drain-on and drain-off once each, and an unknown read keeps the state'
drain 'on o/r 96'
run_alarm check >/dev/null
drain 'off o/r 96 (drain off by config/pr-drain-off)'
out=$(run_alarm check)
assert_contains "$out" 'PR drain off: o/r has 96 eligible open PRs (switched off by config/pr-drain-off); ordinary ship work may resume there' \
  'a drain switched off by config must say so and keep the count a bare number'
case "$out" in *'(6 or fewer)'*) fail "a config-off drain must not claim the count fell: $out" ;; esac
drain 'off o/r 0'
[ -z "$(run_alarm check)" ] || fail 'a config-off drain falling to 0 must stay quiet'
pass 'a drain switched off by config/pr-drain-off is announced as switched off, not as 6 or fewer'
drain 'on o/r 96'
run_alarm check >/dev/null
drain 'off o/r 96 (not in config/pr-drain-projects: o/r)'
out=$(run_alarm check)
assert_contains "$out" 'PR drain off: o/r has 96 eligible open PRs (no longer in config/pr-drain-projects); ordinary ship work may resume there' \
  'a project dropped from config/pr-drain-projects must be announced as no longer listed'
case "$out" in *'(6 or fewer)'*) fail "an unlisted project must not be announced as 6 or fewer: $out" ;; esac
drain 'off o/r 0'
[ -z "$(run_alarm check)" ] || fail 'an unlisted project falling to 0 must stay quiet'
pass 'a project dropped from config/pr-drain-projects is announced as no longer listed, not as 6 or fewer'
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
drain 'on o/r 25'
run_alarm timer >/dev/null
run_alarm timer >/dev/null
lines=$(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status")
[ "$(printf '%s\n' "$lines" | wc -l)" -eq 1 ] || fail "the timer must write one drain-on line: $lines"
case "$lines" in
  'working [at='*'] [key=pr-drain-o-r]: PR drain on, '*': o/r has 25 eligible open PRs'*'main: relay drain-on to every home as a notice with no corr and no reply expected, by running fm-send.sh <home> --notice "PR drain ON, '*': o/r has 25 eligible open PRs; the latch holds it on until the count is 6 or fewer. Only exempt work and PR landing run there until then. No reply needed; homes with parked o/r branches act on it."') ;;
  *) fail "the drain-on line must be keyed and name the repository and count: $lines" ;;
esac
drain 'off o/r 0'
run_alarm timer >/dev/null
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -Fq 'PR drain off: o/r released at 6 or fewer eligible open PRs (count not recorded); now 0' \
  || fail 'the timer must resolve the drain key with one drain-off line'
pass 'timer writes one keyed line per drain transition, independent of the check channel'
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'as a notice with no corr and no reply expected, by running fm-send.sh <home> --notice "PR drain OFF: o/r released at 6 or fewer eligible open PRs (count not recorded); now 0. Ordinary ship work may resume there. No reply needed."' \
  'the drain-off line must carry the no-reply relay text'
pass 'drain lines ask main for a relay notice with no corr and no reply expected'

# The drain-on notice names the count that turned the drain on: the timer sees 8, then the check channel announces at 7.
drain 'off o/r 0'
run_alarm timer >/dev/null
run_alarm check >/dev/null
drain 'on o/r 8'
run_alarm timer >/dev/null
drain 'on o/r 7'
out=$(run_alarm check)
assert_match "$out" 'PR drain on, since [0-9][0-9]:[0-9][0-9]Z: o/r reached 8 eligible open PRs \(7 now\) \(on at 8 or more\)' \
  'a drain-on notice sent after the count fell must name the count that tripped it'
assert_match "$out" 'PR drain ON, since [0-9][0-9]:[0-9][0-9]Z: o/r reached 8 eligible open PRs \(7 now\); the latch holds it on until the count is 6 or fewer\. Only exempt work' \
  'the drain-on relay text must name the tripping count'
drain 'off o/r 6'
run_alarm timer >/dev/null
out=$(run_alarm check)
assert_contains "$out" 'PR drain off: o/r released at 6 or fewer eligible open PRs (count not recorded); now 6' 'the drain-off text changed'
pass 'the drain-on notice names the tripping count when it differs from the count now'

# FLEET-789: the drain-off notice names the count that released the latch and the count now, separately. The latch
# released at 6 between polls and the count is back at 7 when the alarm reads it.
drain 'on o/r 9'
run_alarm timer >/dev/null
run_alarm check >/dev/null
jq --argjson day "$(( $(date +%s) / 86400 * 86400 ))" '.drain_first_on["o/r"][0] = $day' "$HOME_FIX/state/.fleet-alarm.json" \
  > "$HOME_FIX/state/.fleet-alarm.json.new" && mv "$HOME_FIX/state/.fleet-alarm.json.new" "$HOME_FIX/state/.fleet-alarm.json"
crossing "crossing o/r off 6 $(date -u +%Y-%m-%d)T12:12:01Z"
drain 'off o/r 7'
out=$(run_alarm check)
assert_contains "$out" 'PR drain off: o/r released at 6 eligible open PRs (12:12Z); now 7; ordinary ship work may resume there' \
  'a drain-off notice must name the release count and the count now'
assert_contains "$out" '--notice "PR drain OFF: o/r released at 6 eligible open PRs (12:12Z); now 7. Ordinary ship work may resume there. No reply needed."' \
  'the drain-off relay text must name the release count and the count now'
case "$out" in *'has 7 eligible'*|*'(6 or fewer)'*) fail "a drain-off notice at 7 must not read as a release at 7: $out" ;; esac
run_alarm timer >/dev/null
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'PR drain off: o/r released at 6 eligible open PRs (12:12Z); now 7' \
  'the timer drain-off line must name the release count and the count now'
# A crossing record from another day carries its date. The alarm's first on read is backdated before it.
drain 'on o/r 9'
run_alarm check >/dev/null
jq '.drain_first_on["o/r"][0] = 1767225600' "$HOME_FIX/state/.fleet-alarm.json" > "$HOME_FIX/state/.fleet-alarm.json.new" \
  && mv "$HOME_FIX/state/.fleet-alarm.json.new" "$HOME_FIX/state/.fleet-alarm.json"
crossing 'crossing o/r off 5 2026-01-02T03:04:05Z'
drain 'off o/r 7'
assert_contains "$(run_alarm check)" 'PR drain off: o/r released at 5 eligible open PRs (2026-01-02 03:04Z); now 7' \
  'a release recorded on another day must carry its date'
# A crossing record whose side is on (an older reader wrote off without it) is not a release count.
drain 'on o/r 9'
run_alarm check >/dev/null
crossing "crossing o/r on 9 $(date -u +%Y-%m-%d)T10:07:00Z"
drain 'off o/r 7'
assert_contains "$(run_alarm check)" 'PR drain off: o/r released at 6 or fewer eligible open PRs (count not recorded); now 7' \
  'an on crossing record was read as the release count'
# An off crossing older than the alarm's first on read closed an earlier drain (a reader that wrote no crossing turned
# this one off), so it is not this release's count.
drain 'on o/r 9'
run_alarm check >/dev/null
run_alarm timer >/dev/null
crossing 'crossing o/r off 6 2026-01-02T03:04:05Z'
drain 'off o/r 7'
assert_contains "$(run_alarm check)" 'PR drain off: o/r released at 6 or fewer eligible open PRs (count not recorded); now 7' \
  'an off crossing older than the drain-on was read as the release count'
run_alarm timer >/dev/null
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'PR drain off: o/r released at 6 or fewer eligible open PRs (count not recorded); now 7' \
  'the second channel to announce the drain off read an off crossing older than the drain-on as the release count'
jq -e '.drain_first_on["o/r"] == null' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'the first on read must be dropped once every channel has announced the drain off'
crossing ''
pass 'the drain-off notice names the count that released the latch and the count now, and names a missing release count as not recorded'
# A new drain-on cycle starts its own first on read, even while a channel that lagged still has the last cycle announced on.
drain 'on o/r 9'
run_alarm check >/dev/null
run_alarm timer >/dev/null
jq '.drain_first_on["o/r"][0] = 1767230580' "$HOME_FIX/state/.fleet-alarm.json" > "$HOME_FIX/state/.fleet-alarm.json.new" \
  && mv "$HOME_FIX/state/.fleet-alarm.json.new" "$HOME_FIX/state/.fleet-alarm.json"
drain 'off o/r 5'
run_alarm check >/dev/null
drain 'on o/r 9'
out=$(run_alarm check)
assert_match "$out" 'PR drain on, since [0-9][0-9]:[0-9][0-9]Z: o/r has 9 eligible open PRs' 'a second drain-on cycle must be announced'
case "$out" in *'since 01:23Z'*) fail "a second drain-on cycle carried the first cycle's on time: $out" ;; esac
drain 'off o/r 5'
run_alarm check >/dev/null
run_alarm timer >/dev/null
jq -e '.drain_first_on["o/r"] == null' "$HOME_FIX/state/.fleet-alarm.json" >/dev/null \
  || fail 'the first on read must be dropped once every channel has announced the second cycle off'
pass 'a drain-on cycle after one a channel never saw end starts its own first on read'

# Another reader latched the drain on at 8 between polls; the alarm's first on read is 7, so it names the start point.
drain 'on o/r 7'
out=$(run_alarm check)
assert_match "$out" 'PR drain on, seen ON at [0-9][0-9]:[0-9][0-9]Z: o/r reached 8 or more eligible open PRs \(7 now\) \(on at 8 or more\)' \
  'a drain-on notice the alarm never saw the peak for must name the start point it crossed'
assert_match "$out" 'PR drain ON, seen ON at [0-9][0-9]:[0-9][0-9]Z: o/r reached 8 or more eligible open PRs \(7 now\); the latch holds it on until the count is 6 or fewer\. Only exempt work' \
  'the drain-on relay text must name the start point it crossed'
drain 'off o/r 6'
run_alarm timer >/dev/null
run_alarm check >/dev/null
pass 'the drain-on notice names the start point when the alarm never saw the tripping count'

# The ON time is the alarm's persisted first on read, not the time a later poll sends the notice: seed it at 01:00Z.
seed_first_on() {
  jq --argjson seen "$1" '.drain_first_on["o/r"] = $seen' "$HOME_FIX/state/.fleet-alarm.json" > "$TMP_ROOT/alarm-seed.json"
  mv "$TMP_ROOT/alarm-seed.json" "$HOME_FIX/state/.fleet-alarm.json"
}
drain 'on o/r 8'
run_alarm timer >/dev/null
seed_first_on '[3600, 8]'
drain 'on o/r 7'
out=$(run_alarm check)
assert_contains "$out" 'PR drain on, since 01:00Z: o/r reached 8 eligible open PRs (7 now)' \
  'a later channel must print the first on time the alarm persisted'
drain 'off o/r 6'
run_alarm timer >/dev/null
run_alarm check >/dev/null
pass 'the drain-on notice prints the persisted first on time'

# The timer first sees the drain on at 7 (latched by another reader); the count then rises to 9 before the check channel
# announces. The alarm never saw the crossing, so the notice must say 'seen ON at', not 'since'.
drain 'on o/r 7'
run_alarm timer >/dev/null
seed_first_on '[3600, 7]'
drain 'on o/r 9'
run_alarm timer >/dev/null
out=$(run_alarm check)
assert_contains "$out" 'PR drain on, seen ON at 01:00Z: o/r has 9 eligible open PRs' \
  'a peak seen after the first on read must not turn seen ON into since'
case "$out" in *'since 01:00Z'*) fail "a later peak must not claim the alarm saw the crossing: $out" ;; esac
drain 'off o/r 6'
run_alarm timer >/dev/null
run_alarm check >/dev/null
pass 'since is chosen from the first on read, not a later peak'

# FLEET-662: per-machine /tmp file quota, read with df -i (stubbed), announced as a change only.
drain 'off o/r 0'
cat > "$BIN_FIX/df-fixture" <<'SH'
#!/usr/bin/env bash
[ "$*" = '--output=iused /tmp' ] || exit 2
[ ! -f "$FM_HOME/df-fail" ] || exit 1
printf 'IUsed\n%s\n' "$(cat "$FM_HOME/df-used")"
SH
chmod +x "$BIN_FIX/df-fixture"
tmpdf() { printf '%s\n' "$1" > "$HOME_FIX/df-used"; }
tmp_alarm() { FM_TMP_DF="$BIN_FIX/df-fixture" run_alarm "$@"; }
tmpdf 700000
[ -z "$(tmp_alarm check)" ] || fail 'without config/tmp-quota-limit the /tmp quota check must be off'
printf '%s\n' 800000 > "$HOME_FIX/config/tmp-quota-limit"
tmpdf 479999
[ -z "$(tmp_alarm check)" ] || fail 'just under 60% of the /tmp limit must be quiet'
tmpdf 480000
out=$(tmp_alarm check)
assert_contains "$out" '/tmp file quota on' 'reaching 60% of the /tmp limit must announce'
assert_contains "$out" '480000 files, 60% of the 800000-file per-user limit' 'the notice must name the count and limit'
tmpdf 800000
[ -z "$(tmp_alarm check)" ] || fail 'a machine at the limit must not be re-announced every poll'
touch "$HOME_FIX/df-fail"
[ -z "$(tmp_alarm check)" ] || fail 'an unreadable df must stay quiet'
tmpdf 100
[ -z "$(tmp_alarm check)" ] || fail 'an unreadable df must keep the previous state, not report a fall'
rm "$HOME_FIX/df-fail"
out=$(tmp_alarm check)
assert_contains "$out" 'back under 60%' 'falling back below 60% must announce once'
tmpdf 90
[ -z "$(tmp_alarm check)" ] || fail 'a second poll under 60% must be quiet'
pass 'the /tmp quota check announces crossing 60% and falling back once each, and an unreadable df keeps the state'
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
tmpdf 700000
tmp_alarm timer >/dev/null
tmp_alarm timer >/dev/null
lines=$(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status")
[ "$(printf '%s\n' "$lines" | wc -l)" -eq 1 ] || fail "the timer must write one /tmp quota line: $lines"
case "$lines" in 'working [at='*'] [key=tmp-quota-'*']: /tmp file quota on '*) ;; *) fail "the /tmp quota line must be keyed: $lines" ;; esac
tmpdf 10
tmp_alarm timer >/dev/null
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=tmp-quota-.*back under 60%' \
  || fail 'the timer must resolve the /tmp quota key once use falls back'
printf '%s\n' abc > "$HOME_FIX/config/tmp-quota-limit"
assert_contains "$(tmp_alarm check)" 'invalid tmp-quota-limit' 'a malformed limit file must raise the config alarm'
rm -f "$HOME_FIX/config/tmp-quota-limit"
pass 'the timer writes one keyed /tmp quota line per transition and a bad limit file is reported'

# FLEET-570: the real bin/fm-pr-drain.py behind the alarm, with a fake gh. A 6, 7, 8, 7, 7, 6, 7 run of eligible counts
# switches the drain once each way, so the timer writes exactly one working line and one resolved line.
cp "$ROOT/bin/fm-pr-drain.py" "$BIN_FIX/fm-pr-drain.py"
mkdir -p "$TMP_ROOT/hyst-bin"
cat > "$TMP_ROOT/hyst-bin/gh" <<'SH'
#!/usr/bin/env bash
# The drain record (label fm-pr-drain) and the crossing record (label fm-pr-drain-crossing) that GitHub holds, one file per
# label: written by `label create`, read by `api repos/o/h/labels/<name>`.
case "$1 $2" in
  'label create') label="$(dirname "$FAKE_HYST_COUNT")/hyst-label-$3.json" ;;
  'api repos/'*) label="$(dirname "$FAKE_HYST_COUNT")/hyst-label-${2##*/}.json" ;;
esac
case "$1 $2" in
  'label create')
    shift 3
    while [ $# -gt 0 ]; do [ "$1" != --description ] || printf '{"description": "%s"}\n' "$2" > "$label"; shift; done
    exit 0 ;;
  'api repos/'*)
    [ -e "$label" ] || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; }
    cat "$label"
    exit 0 ;;
esac
python3 -I -c 'import json, sys
print(json.dumps([{"number": n, "isDraft": False, "url": f"https://github.com/o/h/pull/{n}", "headRefName": f"fm/b{n}"}
                  for n in range(1, int(sys.argv[1]) + 1)]))' "$(cat "$FAKE_HYST_COUNT")"
SH
cat > "$BIN_FIX/fm-project-mode.sh" <<'SH'
#!/usr/bin/env bash
case $1 in --pr-drain-projects) [ "$2" = h ] && echo listed || echo unlisted ;; --pr-drain-off) echo on ;; *) exit 1 ;; esac
SH
chmod +x "$TMP_ROOT/hyst-bin/gh" "$BIN_FIX/fm-project-mode.sh"
mv "$HOME_FIX/projects/r" "$TMP_ROOT/projects-r-aside"
fm_git_init_commit "$HOME_FIX/projects/h" >/dev/null 2>&1
git -C "$HOME_FIX/projects/h" remote add origin git@github.com:o/h.git
export FAKE_HYST_COUNT="$TMP_ROOT/hyst-count"
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
for n in 6 7 8 7 7 6 7; do
  printf '%s\n' "$n" > "$FAKE_HYST_COUNT"
  PATH="$TMP_ROOT/hyst-bin:$PATH" run_alarm timer >/dev/null
done
lines=$(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status" | grep 'key=pr-drain-o-h' || true)
[ "$(printf '%s\n' "$lines" | grep -c '^working ')" -eq 1 ] || fail "6, 7, 8, 7, 7, 6, 7 must write one drain-on line: $lines"
[ "$(printf '%s\n' "$lines" | grep -c '^resolved ')" -eq 1 ] || fail "6, 7, 8, 7, 7, 6, 7 must write one drain-off line: $lines"
case "$lines" in
  *'working '*'PR drain on, since '*'Z: o/h has 8 eligible open PRs (on at 8 or more)'*'until it is 6 or fewer'*'resolved '*'PR drain off: o/h released at 6 eligible open PRs ('[0-9][0-9]:[0-9][0-9]'Z); now 6;'*) ;;
  *) fail "the drain lines must switch on at 8 and off at 6: $lines" ;;
esac
mv "$HOME_FIX/projects/h" "$TMP_ROOT/projects-h-done"
mv "$TMP_ROOT/projects-r-aside" "$HOME_FIX/projects/r"
pass 'the real drain state behind the timer switches once on at 8 and once off at 6, with no notice at 7'

# One hung drain read must not starve the clones after it: each clone gets an equal
# share of the budget left, and the clone that could not be read is named.
mkdir -p "$HOME_FIX/projects/a" "$HOME_FIX/projects/b" "$HOME_FIX/projects/c"
mv "$HOME_FIX/projects/r" "$TMP_ROOT/projects-r"
cat > "$BIN_FIX/fm-pr-drain.py" <<'PY'
import os, sys, time
name = os.path.basename(sys.argv[2])
if name == 'a':
    time.sleep(60)
print('on o/b 22' if name == 'b' else 'unknown o/c open count stayed between 1 and 19 for 14 days')
PY
printf '%s\n' '{"budget_seconds":4,"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
out=$(run_alarm timer)
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^working \[at=[0-9]*\] \[key=pr-drain-o-b\]: PR drain on, seen ON at [0-9:]*Z: o/b has 22 eligible open PRs' \
  || fail "a hung drain read on one clone starved the next clone: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
printf '%s\n' "${out##*RUN-RESULT }" | jq -e '.summary | (length <= 200) and test("; Serving Claude accounts ") and endswith("; PR drain unread: a")' >/dev/null \
  || fail "the run result must keep the quota and end by naming only the clone whose drain read timed out: $out"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'drain reads share the budget, and only a failed read, not an undecided one, is named after the quota'

# CI slots: the real bin/fm-project-mode.sh --ci-slots reads config/ci-slots, and a stubbed
# bin/fm-pr-drain.py answers `open` from open-state. The alarm announces only a change between
# open PRs above the slots (over) and at or under them, keyed per repository, with P and S.
rm -rf "$HOME_FIX/projects"
mkdir -p "$HOME_FIX/projects/r" "$HOME_FIX/projects/free"
cp "$ROOT/bin/fm-project-mode.sh" "$ROOT/bin/fm-project-capacity-lib.sh" "$BIN_FIX/"
cat > "$BIN_FIX/fm-pr-drain.py" <<'PY'
import os, sys
def answer(name, default):
    path = os.path.join(os.environ['FM_HOME'], name)
    return open(path).read().strip() if os.path.exists(path) else default
if sys.argv[1] == 'open':
    print(answer('open-state', ''))
elif sys.argv[1] == 'branches-ahead':
    print(answer('ahead-state', 'ahead o/r 0'))
else:
    project = os.path.basename(sys.argv[2])
    if os.environ.get('BRANCH_BUDGET_FIXTURE'):
        with open(os.path.join(os.environ['FM_HOME'], 'clock'), 'a') as clock:
            clock.write('0.55\n')
    if project == 'r':
        print(answer('state-line', 'off o/r 0'))
    else:
        print(f'off o/{project} 0 (not in config/pr-drain-projects)')
PY
slots_open() { printf '%s\n' "$1" > "$HOME_FIX/open-state"; }
printf '%s\n' 'r 4' > "$HOME_FIX/config/ci-slots"
slots_open 'open o/r 4'
[ -z "$(run_alarm check)" ] || fail 'open PRs equal to the slots must be silent'
slots_open 'open o/r 5'
assert_contains "$(run_alarm check)" 'CI slots over: o/r has 5 open PRs against 4 CI slots' 'open PRs above the slots must announce over, with P and S'
for state in 'open o/r 9' 'open o/r 5' 'unknown o/r GitHub unreadable: HTTP 502' 'none'; do
  slots_open "$state"
  out=$(run_alarm check)
  [ -z "$out" ] || fail "a poll in the same over state, or an unreadable count, must be quiet ($state): $out"
done
slots_open 'open o/r 4'
assert_contains "$(run_alarm check)" 'CI slots back within: o/r has 4 open PRs against 4 CI slots' 'open PRs back at the slots must announce within'
[ -z "$(run_alarm check)" ] || fail 'a second poll within the slots must be quiet'
pass 'check announces over and back-within once each, and an unreadable count keeps the state'
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
slots_open 'open o/r 6'
run_alarm timer >/dev/null
run_alarm timer >/dev/null
lines=$(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status")
[ "$(printf '%s\n' "$lines" | wc -l)" -eq 1 ] || fail "the timer must write one over line: $lines"
case "$lines" in
  'working [at='*'] [key=ci-slots-over-o-r]: CI slots over: o/r has 6 open PRs against 4 CI slots'*) ;;
  *) fail "the over line must be a keyed working line naming P and S: $lines" ;;
esac
slots_open 'open o/r 3'
run_alarm timer >/dev/null
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=ci-slots-over-o-r\]: CI slots back within: o/r has 3 open PRs against 4 CI slots' \
  || fail 'the timer must resolve the ci-slots key with one back-within line'
pass 'timer writes one keyed working line when P exceeds S and one resolved line when it is back'
rm "$HOME_FIX/config/ci-slots"
slots_open 'open o/r 40'
out=$(run_alarm check)
[ -z "$out" ] || fail "a clone with no declared slots must never alarm: $out"
printf '%s\n' 'r four' > "$HOME_FIX/config/ci-slots"
out=$(run_alarm check)
[ -z "$out" ] || fail "a malformed ci-slots file must be skipped quietly by the alarm: $out"
rm "$HOME_FIX/config/ci-slots"
pass 'a clone with no slots, or a malformed declaration, is skipped quietly'

# Branch cap: a stubbed bin/fm-branch-cap.sh prints the line the real one prints, from branch-state. The alarm
# announces only a change between at the cap (working branches at or above it) and under it, keyed per
# repository, naming the count, its three parts and the cap; an unread source below the cap keeps the state.
# The real script's --rows answer follows its line with `row <part> <branch> <label>` lines and ends with rows-end.
cat > "$BIN_FIX/fm-branch-cap.sh" <<'SH'
#!/usr/bin/env bash
[ "$1" = --rows ] || exit 64
if [ -n "${BRANCH_BUDGET_FIXTURE:-}" ]; then
  printf '%s\n' "${2##*/}" >> "$FM_HOME/branch-reader-calls"
  [ "${2##*/}" = r ] || exit 0
  if [ "$FM_READER_SECONDS" -lt 2 ]; then
    printf '%s\n' "$FM_READER_SECONDS" >> "$FM_HOME/clock"
    exit 124
  fi
  printf '%s\n' 1.5 >> "$FM_HOME/clock"
fi
cat "$FM_HOME/branch-state" || exit 1
[ ! -f "$FM_HOME/branch-rows" ] || cat "$FM_HOME/branch-rows"
[ -f "$FM_HOME/no-rows-end" ] || echo rows-end
SH
chmod +x "$BIN_FIX/fm-branch-cap.sh"
branch_state() { printf '%s\n' "$1" > "$HOME_FIX/branch-state"; }
branch_state 'branches o/r 15/16 open=9 parked=3 in_flight=3'
# The budget case runs the unchanged CLI on a virtual monotonic clock that only the fixtures advance:
# each drain-state read costs 0.55 s, and the listed branch reader needs 1.5 s, so a bound under 2 s times out.
cat > "$BIN_FIX/fake-clock-alarm.py" <<'PY'
import os, runpy, subprocess, sys, time
alarm = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'fm-fleet-alarm.py')
clock = os.path.join(os.environ['FM_HOME'], 'clock')
def monotonic():
    if not os.path.exists(clock):
        return 0.0
    with open(clock) as spent:
        return sum(float(cost) for cost in spent.read().split())
real_run = subprocess.run
def bounded_run(argv, *args, **kwargs):
    if argv[:2] == ['bash', '-c'] and 'fm_run_timed' in argv[2]:
        os.environ['FM_READER_SECONDS'] = argv[5]
    return real_run(argv, *args, **kwargs)
if os.environ.get('BRANCH_BUDGET_FIXTURE'):
    time.monotonic = monotonic
    subprocess.run = bounded_run
if os.environ.get('ALARM_NOW'):
    time.time = lambda: int(os.environ['ALARM_NOW'])
sys.argv = [alarm, *sys.argv[1:]]
runpy.run_path(alarm, run_name='__main__')
PY
rm -f "$HOME_FIX/clock" "$HOME_FIX/branch-reader-calls"
extra_projects=("$HOME_FIX/projects/z"{1,2,3,4,5,6})
mkdir "${extra_projects[@]}"
printf '%s\n' '{"budget_seconds":10,"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
out=$(BRANCH_BUDGET_FIXTURE=1 ALARM_ENTRY="$BIN_FIX/fake-clock-alarm.py" run_alarm timer)
lines=$(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status")
assert_not_contains "$lines" 'Stuck-branch reader failed for o/r' 'earlier drain reads and unlisted clones must not starve the listed branch reader'
assert_contains "$out" 'branch cap o/r 15/16' 'the timer must report the listed branch count'
[ "$(cat "$HOME_FIX/branch-reader-calls")" = r ] || fail 'unlisted clones must not invoke the branch reader'
rmdir "${extra_projects[@]}"
rm -f "$HOME_FIX/clock"
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'the listed branch reader keeps its budget even when earlier reads are slow and most clones are unlisted'
[ -z "$(run_alarm check)" ] || fail 'working branches under the cap must be silent'
branch_state 'branches o/r 16/16 open=9 parked=3 in_flight=4'
assert_contains "$(run_alarm check)" 'Branch cap reached: o/r has 16 working branches against a cap of 16 (2 x the PR cap; open=9 parked=3 in_flight=4)' 'the cap reached must announce the count, its parts and the cap'
for state in 'branches o/r 18/16 open=9 parked=3 in_flight=6' 'unknown r the cap cannot be derived' 'not-applicable r (not in config/pr-drain-projects)' 'branches o/r 4/16 open=3 parked=0 in_flight=4 unread: other homes task records (parent on another machine)'; do
  branch_state "$state"
  out=$(run_alarm check | { grep -v '^Stuck-branch reader failed for o/r: fm-branch-cap.sh --rows: unknown r ' || true; })
  [ -z "$out" ] || fail "a poll in the same state, an unreadable count, or a partial count under the cap must be quiet ($state): $out"
done
branch_state 'branches o/r 15/16 open=9 parked=3 in_flight=3'
assert_contains "$(run_alarm check)" 'Branch cap clear: o/r has 15 working branches against a cap of 16' 'back under the cap must announce clear'
[ -z "$(run_alarm check)" ] || fail 'a second poll under the cap must be quiet'
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
branch_state 'branches o/r 17/16 open=9 parked=3 in_flight=5'
out=$(run_alarm timer)
printf '%s\n' "${out##*RUN-RESULT }" | jq -e '.summary | (length <= 200) and test("; branch cap o/r 17/16 \\(open=9 parked=3 in_flight=5\\)$")' >/dev/null \
  || fail "the run result must carry the branch count, its parts and the cap on every poll: $out"
run_alarm timer >/dev/null
lines=$(tail -n +"$((before + 1))" "$HOME_FIX/state/fleet-alarm.status")
[ "$(printf '%s\n' "$lines" | wc -l)" -eq 1 ] || fail "the timer must write one branch-cap line: $lines"
case "$lines" in
  'working [at='*'] [key=branch-cap-o-r]: Branch cap reached: o/r has 17 working branches against a cap of 16'*) ;;
  *) fail "the reached line must be a keyed working line naming the count and the cap: $lines" ;;
esac
branch_state 'branches o/r 3/16 open=1 parked=1 in_flight=1'
out=$(run_alarm timer)
printf '%s\n' "${out##*RUN-RESULT }" | jq -e '.summary | test("; branch cap o/r 3/16 \\(open=1 parked=1 in_flight=1\\)$")' >/dev/null \
  || fail "the run result must keep the branch count below the cap: $out"
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -q '^resolved \[at=[0-9]*\] \[key=branch-cap-o-r\]: Branch cap clear: o/r has 3 working branches against a cap of 16' \
  || fail 'the timer must resolve the branch-cap key with one clear line'
pass 'check and timer announce the branch cap reached and clear once each, and an unreadable or partial count keeps the state'

# A project with a stream reservation: the line adds the stream split, and the report shows it beside the count.
# Change-only behaviour is unchanged: the split alone never announces.
branch_state 'branches o/r 15/16 open=9 parked=3 in_flight=3 stream=3 nonstream=12 reserve=4'
out=$(run_alarm timer)
printf '%s\n' "${out##*RUN-RESULT }" | jq -e '.summary | test("; branch cap o/r 15/16, 3 stream, 12 non-stream \\(open=9 parked=3 in_flight=3\\)$")' >/dev/null \
  || fail "the run result must show the stream split beside the count: $out"
branch_state 'branches o/r 16/16 open=9 parked=3 in_flight=4 stream=4 nonstream=12 reserve=4'
assert_contains "$(run_alarm check)" 'Branch cap reached: o/r has 16 working branches against a cap of 16 (2 x the PR cap; open=9 parked=3 in_flight=4; 4 stream, 12 non-stream)' 'the cap reached must announce the stream split'
branch_state 'branches o/r 16/16 open=9 parked=3 in_flight=4 stream=1 nonstream=15 reserve=4'
[ -z "$(run_alarm check)" ] || fail 'a changed split at the same side must stay quiet'
branch_state 'branches o/r 15/16 open=9 parked=3 in_flight=3 stream=3+ nonstream=12 reserve=4'
assert_contains "$(run_alarm check)" 'Branch cap clear: o/r has 15 working branches against a cap of 16 (open=9 parked=3 in_flight=3; 3+ stream, 12 non-stream)' 'a lower-bound stream count must say so'
branch_state 'branches o/r 15/16 open=9 parked=3 in_flight=3'
pass 'a reserved project shows its stream and non-stream split in the run result and the announcements, and the split alone never announces'

# Stuck branches (FLEET-547): the timer runs against branch-cap, PR drain and Navigator fixtures.
cat > "$BIN_FIX/fm-send.sh" <<'SH'
#!/usr/bin/env bash
printf '%s %s %s\n' "$1" "$2" "$3" >> "$FM_HOME/send-calls"
printf '%s\n' "$4" >> "$FM_HOME/send-$1"
SH
chmod +x "$BIN_FIX/fm-send.sh"
rm -f "$HOME_FIX/send-calls"
export FM_PARKED_RELEASE_RECORD="$TMP_ROOT/releases.tsv"
status="$HOME_FIX/state/fleet-alarm.status"
alarm_state="$HOME_FIX/state/.fleet-alarm.json"
# The virtual clock advances several days. Restore the other alarm receipts before returning to wall time.
cp "$alarm_state" "$TMP_ROOT/pre-stuck-alarm.json"
cp "$status" "$TMP_ROOT/pre-stuck-alarm.status"
at=$(date +%s)
stuck_poll() { ALARM_NOW="$at" ALARM_ENTRY="$BIN_FIX/fake-clock-alarm.py" run_alarm timer; }
stuck_tick() { at=$((at + $1)); stuck_poll >/dev/null; }
stuck_rows() { printf '%s\n' "$@" > "$HOME_FIX/branch-rows"; }
stuck_ahead() {
  printf '%s\n' "$@" > "$HOME_FIX/ahead-state"
  # Force the next poll to refresh its cached ahead inventory without advancing the vacancy clock.
  if [ -f "$alarm_state" ]; then
    jq '(.stuck_ahead[]?.at) -= 600' "$alarm_state" > "$alarm_state.next"
    mv "$alarm_state.next" "$alarm_state"
  fi
}
stuck_count() {
  local side=off
  if [ "$1" -ge 8 ]; then side=on; fi
  printf '%s\n' "$side o/r $1" > "$HOME_FIX/state-line"
}
stuck_events() { grep -c "^$1 .*key=$2" "$status" || true; }
stuck_record() {  # <epoch> <task> <branch> <action> [detail]
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" 2026-12-08T00:00:00Z "$2" "$3" "$4" "${5:-}" >> "$FM_PARKED_RELEASE_RECORD"
}
stuck_count 8
branch_state 'branches o/r 4/16 open=1 parked=3 in_flight=0'
stuck_ahead 'ahead o/r 0'
stuck_rows 'row parked fm/rates pc-118-rates-remainder on navigator'   'row parked fm/mixed pc-4284-mixed-use-exit on navigator'   'row parked feature/pc6586-p7-maxprice pc6586-p7-maxprice on slarti'

# An upgrade resolves the open status keys, including ones absent from the remembered clocks.
jq 'del(.stuck_parked_retired)' "$alarm_state" > "$alarm_state.next"
mv "$alarm_state.next" "$alarm_state"
printf '%s\n' 'working [at=1] [key=stuck-parked-o-r-fm-old]: old'   'working [at=2] [key=stuck-parked-o-r-fm-retired-repo]: old'   'working [at=3] [key=stuck-parked-o-r-fm-cleared]: old'   'resolved [at=4] [key=stuck-parked-o-r-fm-cleared]: cleared' >> "$status"
touch "$HOME_FIX/no-rows-end"
stuck_tick 1
stuck_tick 1
rm "$HOME_FIX/no-rows-end"
for key in old retired-repo cleared; do
  [ "$(stuck_events resolved "stuck-parked-o-r-fm-$key\]")" -eq 1 ] || fail "legacy key $key must resolve exactly once"
done
[ ! -e "$HOME_FIX/send-calls" ] || fail 'legacy cleanup must send no new branch reports'
pass 'the first timer poll resolves open legacy keys once, even with an unread branch inventory'

# At 15:55Z one place frees and is used at 15:56Z. A second place frees at 16:19Z
# and is used at 16:20Z. The alarm sees each count drop after the release.
for i in {1..35}; do
  printf 'row parked fm/other-%s task-other-%s on slarti\n' "$i" "$i"
done >> "$HOME_FIX/branch-rows"
branch_state 'branches o/r 39/16 open=1 parked=38 in_flight=0'
before=$(stuck_events working stuck-)
stuck_tick 1
first_place="$((at + 60))"
stuck_record "$((first_place + 60))" pc-118-rates-remainder fm/rates released 'free 1 eligible 7'
stuck_count 7
stuck_tick 180
stuck_record "$((first_place + 1500))" pc-4284-mixed-use-exit fm/mixed released 'free 2 eligible 6'
stuck_count 6
stuck_tick 1440
stuck_tick 480
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'the 16:29Z poll must be quiet when both free places were used within minutes'
[ ! -e "$HOME_FIX/send-calls" ] || fail 'the 16:29Z poll must not send reports about parked branches'
stuck_tick 1800
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'a release between polls must cover the place it confirms was free'
pass 'two releases between polls keep all 38 parked branches quiet at 16:29Z and after both clocks expire'

# One PR uses a previously released place, then another PR closes. The old releases can't
# fill the newly free place. Additional vacancies have their own clocks.
branch_state 'branches o/r 4/16 open=1 parked=3 in_flight=0'
stuck_count 7
stuck_tick 1
stuck_count 6
stuck_tick 1
stuck_tick 1740
stuck_count 5
stuck_tick 60
free_key='stuck-free-place-o-r\]'
[ "$(stuck_events working "$free_key")" -eq 0 ] || fail 'a place at the 30-minute boundary must be quiet'
stuck_tick 1
[ "$(stuck_events working "$free_key")" -eq 1 ] || fail 'one overdue place must raise one repository alert'
assert_contains "$(cat "$HOME_FIX/send-fm-navigator")" 'Unused PR places: o/r has 1 overdue' 'the repository alert goes to the Navigator and names the overdue place count'
stuck_tick 60
[ "$(stuck_events working "$free_key")" -eq 1 ] || fail 'an open repository alert must not send again'
stuck_record "$at" task-other fm/other released
stuck_tick 1
[ "$(stuck_events resolved "$free_key")" -eq 1 ] || fail 'a release must clear the overdue place while a newer place can still be used in time'
stuck_tick 1740
[ "$(stuck_events working "$free_key")" -eq 2 ] || fail 'the remaining place must alarm when its own clock exceeds 30 minutes'
stuck_count 8
stuck_tick 1
[ "$(stuck_events resolved "$free_key")" -eq 2 ] || fail 'returning to the drain threshold must clear the repository alert'
pass 'each vacancy ages independently, one release uses one place, and a repository change sends once'

# FLEET-570: at 7 with the drain still on (it lifts only at 6), no place is free, so no place ages.
printf '%s\n' 'on o/r 7' > "$HOME_FIX/state-line"
stuck_tick 1
stuck_tick 1860
[ "$(stuck_events working "$free_key")" -eq 2 ] || fail 'a count of 7 while the drain is on must free no PR place'
stuck_count 8
stuck_tick 1
pass 'no PR place is free while the drain is on, whatever the count'

# FLEET-681: the opener holds at threshold - 1 (pc-parked-release.py OPEN_CEILING), so 7 eligible at threshold 8 leaves no free
# place, and an inflight row fills one: 6 eligible plus one inflight row is also full. A releasable parked branch waits throughout.
stuck_rows 'row parked fm/waiting task-waiting on slarti'
before=$(stuck_events working "$free_key")
stuck_count 7
stuck_tick 1
stuck_tick 3600
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail '7 eligible at threshold 8 must raise no free-place finding'
stuck_count 6
stuck_rows 'row parked fm/waiting task-waiting on slarti' 'row inflight fm/busy task-busy on slarti'
stuck_tick 1
stuck_tick 3600
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'an inflight row must fill a free place'
stuck_rows 'row parked fm/waiting task-waiting on slarti'
stuck_tick 1
stuck_tick 1860
[ "$(stuck_events working "$free_key")" -eq "$((before + 1))" ] || fail '6 eligible with no inflight row must still leave one overdue place'
stuck_count 8
stuck_tick 1
pass 'free places use the opener ceiling (threshold - 1) and inflight rows fill places'

# A branch the Navigator released that is still running pre-PR checks (no PR, not pushed, no home row) takes its place until its
# PR opens or the release ends: 6 eligible plus 1 released branch is the opener ceiling of 7, so nothing is overdue. With 6 eligible
# and nothing released, the place is still overdue.
stuck_rows 'row parked fm/waiting task-waiting on slarti'
stuck_ahead 'ahead o/r 0'
before=$(stuck_events working "$free_key")
stuck_count 6
stuck_tick 1
stuck_record "$((at + 60))" task-prepr fm/prepr released 'free 1 eligible 6'
stuck_tick 120
stuck_ahead 'ahead o/r 0'
stuck_tick 1
stuck_tick 3600
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'a released branch still running pre-PR checks must keep its place taken'
stuck_record "$at" task-prepr fm/prepr opened 'https://example.test/o/r/pull/1'
stuck_tick 1
stuck_tick 1
stuck_tick 1860
[ "$(stuck_events working "$free_key")" -eq "$((before + 1))" ] || fail 'a branch whose PR opened must free its place when the count did not rise'
stuck_count 8
stuck_tick 1
pass 'a released branch with no PR yet keeps its place taken until its PR opens or the release ends'

# A release that never opens a PR and is never returned ends after stuck_released_hours (3): its place frees then and alarms on
# its own clock once the 30-minute window passes.
stuck_rows 'row parked fm/waiting task-waiting on slarti'
stuck_ahead 'ahead o/r 0'
before=$(stuck_events working "$free_key")
stuck_count 6
stuck_tick 1
released_at=$((at + 60))
stuck_record "$released_at" task-stale fm/stale released 'free 1 eligible 6'
stuck_tick 120
stuck_ahead 'ahead o/r 0'
stuck_tick 1
stuck_tick $((released_at + 10800 - at))
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'a release younger than 3 hours must keep its place taken'
stuck_tick 1
stuck_tick 1800
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'a place freed by an ended release must be quiet at the 30-minute boundary'
stuck_tick 1
[ "$(stuck_events working "$free_key")" -eq "$((before + 1))" ] || fail 'a release older than 3 hours with no PR must free its place'
stuck_count 8
stuck_tick 1
pass 'a released branch with no PR frees its place after stuck_released_hours'

# Free places with no parked branch left to release stay quiet: only excluded or in-flight work, then an empty queue.
stuck_rows 'row parked fm/excluded-parked pc-6360-osm-credit on slarti' 'row inflight fm/busy task-busy on slarti'
printf 'pc-6360-osm-credit\tsuperseded by the spec-locator fix\n' > "$TMP_ROOT/exclude.tsv"
rm -f "$HOME_FIX/send-fm-navigator"
before=$(stuck_events working "$free_key")
stuck_count 6
stuck_tick 1
stuck_tick 3600
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'free places with only excluded or in-flight work must stay quiet'
stuck_rows
stuck_tick 1
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'free places with an empty parked queue must stay quiet'
stuck_rows 'row parked fm/waiting task-waiting on slarti' 'row parked fm/excluded-parked pc-6360-osm-credit on slarti'
stuck_tick 1
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'a branch parked into a drained queue must not alert on the first poll'
stuck_tick 1800
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'a branch parked into a drained queue must be quiet at the 30-minute boundary'
stuck_tick 1
[ "$(stuck_events working "$free_key")" -eq "$((before + 1))" ] || fail 'a releasable branch unreleased for over 30 minutes must alert'
assert_contains "$(cat "$HOME_FIX/send-fm-navigator")" 'Unused PR places: o/r has 1 overdue' 'two overdue places with one releasable branch must count one'
rm "$TMP_ROOT/exclude.tsv"
stuck_count 8
stuck_tick 1
pass 'free places count as overdue only up to the parked branches that can still be released'

# A release that returns frees its place again from the return, with the eligible count unchanged (6 against the opener ceiling of 7).
# fm/next is parked locally, so no branch list names it.
stuck_rows 'row parked fm/back task-back on slarti' 'row parked fm/next task-next on slarti'
stuck_ahead 'ahead o/r 1' 'branch fm/back 1'
before=$(stuck_events working "$free_key")
stuck_count 6
stuck_tick 1
stuck_record "$((at + 60))" task-back fm/back released
stuck_tick 120
stuck_tick 1800
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'a place used by a release must stay quiet'
stuck_record "$at" task-back fm/back returned
stuck_tick 1800
[ "$(stuck_events working "$free_key")" -eq "$before" ] || fail 'a returned place at the 30-minute boundary must be quiet'
stuck_tick 1
[ "$(stuck_events working "$free_key")" -eq "$((before + 1))" ] || fail 'a returned release must free its place with a clock from the return'
stuck_record "$at" task-next fm/next released
stuck_tick 1
[ "$(stuck_events resolved "$free_key")" -eq "$((before + 1))" ] || fail 'a new release must use the returned place'

# fm/next opens its PR while another PR merges, so the count stays 6. The cached branch list was read
# before the release, so its absence proves nothing until the next read retires the used place.
# The next read lists fm/next as an open PR head, with no opened record in the journal.
stuck_rows 'row parked fm/back task-back on slarti'
printf '%s\n' 'ahead o/r 1' 'branch fm/back 1' 'open fm/next' > "$HOME_FIX/ahead-state"
stuck_tick 2
stuck_tick 1801
[ "$(stuck_events working "$free_key")" -eq "$((before + 1))" ] || fail 'a branch list read before the release must not free its place'
stuck_tick 1800
[ "$(stuck_events working "$free_key")" -eq "$((before + 1))" ] || fail 'a turned-over place at the 30-minute boundary must be quiet'
stuck_tick 1
[ "$(stuck_events working "$free_key")" -eq "$((before + 2))" ] || fail 'a place freed by count-stable turnover must alarm on its own clock'
stuck_count 8
stuck_tick 1
pass 'a returned or turned-over release frees its place with a new clock while the eligible count is unchanged'

# Source records are resolved through the registered Navigator home unless a fixture override is set.
nav_data="$TMP_ROOT/nav-data"
nav_record="$TMP_ROOT/nav-home/data/parked-release/releases.tsv"
mkdir -p "$nav_data" "${nav_record%/*}"
printf -- '- navigator - auto-open (home:%s; scope: drain; projects: r; added 2026-12-08)\n- local-owner - alternate path (home:%s; scope: fixture; projects: r; added 2026-12-08)\n' "$TMP_ROOT/nav-home" "$TMP_ROOT/other-name" > "$nav_data/secondmates.md"
task=pc6586-p7-maxprice
branch=feature/pc6586-p7-maxprice
stuck_rows "row inflight $branch $task on slarti" "row parked fm/local task-local in $TMP_ROOT/other-name"
stuck_ahead 'ahead o/r 2' "branch $branch 2" 'branch fm/local 1'
fm_record="$FM_PARKED_RELEASE_RECORD"
export FM_PARKED_RELEASE_RECORD="$nav_record"
stuck_record "$((at - 10800))" "$task" "$branch" released
stuck_record "$((at - 10801))" task-local fm/local released
unset FM_PARKED_RELEASE_RECORD
remote_key='stuck-released-o-r-feature-pc6586-p7-maxprice\]'
local_key='stuck-released-o-r-fm-local\]'
FM_DATA_OVERRIDE="$nav_data" stuck_poll >/dev/null
[ "$(stuck_events working "$remote_key")" -eq 0 ] || fail 'a branch released exactly 3 hours ago must be quiet'
[ "$(stuck_events working "$local_key")" -eq 1 ] || fail 'a released branch over 3 hours with no PR must alarm'
assert_contains "$(cat "$HOME_FIX/send-fm-local-owner")" 'fm/local (task-local, local-owner)' 'the registry ID routes a local holder even when its directory has another name'
FM_DATA_OVERRIDE="$nav_data" stuck_tick 1
[ "$(stuck_events working "$remote_key")" -eq 1 ] || fail 'the Slarti-held branch must alarm after 3 hours'
assert_contains "$(cat "$HOME_FIX/send-fm-slarti")" "$branch ($task, slarti)" 'the Slarti alarm must name Slarti and go to Slarti'
assert_not_contains "$(cat "$HOME_FIX/send-fm-navigator")" "$branch" 'the Slarti alarm must not be sent to the Navigator'
FM_DATA_OVERRIDE="$nav_data" stuck_tick 1
[ "$(stuck_events working "$remote_key")" -eq 1 ] || fail 'the released branch must alarm once'
# Keep the task row to model ownership that hasn't caught up to the forge.
stuck_ahead 'ahead o/r 1' 'branch fm/local 1'
FM_DATA_OVERRIDE="$nav_data" stuck_tick 1
[ "$(stuck_events resolved "$remote_key")" -eq 1 ] || fail 'a branch gone from the no-PR ahead inventory must clear'
export FM_PARKED_RELEASE_RECORD="$nav_record"
stuck_record "$at" task-local fm/local returned
unset FM_PARKED_RELEASE_RECORD
FM_DATA_OVERRIDE="$nav_data" stuck_tick 1
[ "$(stuck_events resolved "$local_key")" -eq 1 ] || fail 'a returned release must clear even while the branch is still ahead'
export FM_PARKED_RELEASE_RECORD="$fm_record"
pass 'a branch released over 3 hours ago alarms once, routes to its home, and clears when it opens a PR or returns'

# Only the latest journal action can make a branch a released-branch candidate.
stuck_rows 'row parked fm/returned task-returned on slarti' 'row parked fm/opened task-opened on slarti'   'row parked fm/expired task-expired on slarti' 'row parked fm/skipped task-skipped on slarti'   'row parked fm/excluded pc-6360-osm-credit on slarti'
stuck_ahead 'ahead o/r 6' 'branch fm/returned 1' 'branch fm/opened 1' 'branch fm/expired 1' 'branch fm/skipped 1'   'branch fm/excluded 1' 'branch fm/excluded-orphan 1'
for action in returned opened expired skipped; do
  stuck_record "$((at - 10900))" "task-$action" "fm/$action" released
  stuck_record "$((at - 10860))" "task-$action" "fm/$action" "$action"
done
stuck_record "$((at - 10900))" pc-6360-osm-credit fm/excluded released
stuck_record "$((at - 10900))" pc-6360-osm-credit fm/excluded-orphan skipped
printf 'pc-6360-osm-credit\tsuperseded by the spec-locator fix\n' > "${fm_record%/*}/exclude.tsv"
before=$(stuck_events working stuck-released-)
stuck_tick 1
stuck_tick $((25 * 3600))
[ "$(stuck_events working stuck-released-)" -eq "$before" ] || fail 'later actions and excluded tasks must never raise a release finding'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-excluded-orphan\]')" -eq 0 ] || fail 'an excluded orphan must never fire'
printf '\377' > "${fm_record%/*}/exclude.tsv"
stuck_tick 1
[ "$(stuck_events working 'stuck-released-o-r-fm-excluded\]')" -eq 1 ] || fail 'an unreadable exclude file must exclude nothing'
rm "${fm_record%/*}/exclude.tsv"
pass 'excluded tasks and superseded releases stay quiet and an unreadable exclude file is ignored'

# A later release refreshes the branch's release age even if no poll saw its intervening return.
stuck_record "$at" pc-6360-osm-credit fm/excluded returned
stuck_record "$((at + 1))" pc-6360-osm-credit fm/excluded released
stuck_tick 1
[ "$(stuck_events resolved 'stuck-released-o-r-fm-excluded\]')" -eq 1 ] || fail 'a new release must clear the previous overdue release'
stuck_tick 10801
[ "$(stuck_events working 'stuck-released-o-r-fm-excluded\]')" -eq 2 ] || fail 'a new release must alarm if its own clock expires'

# An ownerless branch ahead of staging alarms once after 24 hours. An owned branch never does.
stuck_rows 'row inflight fm/owned task-o in home-y'
stuck_ahead 'ahead o/r 2' 'branch fm/orph 3' 'branch fm/owned 4'
orphan_key='stuck-orphan-o-r-fm-orph\]'
stuck_tick 1
stuck_tick $((24 * 3600))
[ "$(stuck_events working "$orphan_key")" -eq 0 ] || fail 'an orphan at the 24-hour boundary must be quiet'
stuck_tick 1
stuck_tick 1
[ "$(stuck_events working "$orphan_key")" -eq 1 ] || fail 'an ownerless branch must alarm once after 24 hours'
assert_contains "$(cat "$HOME_FIX/send-fm-navigator")" 'Stuck orphan branch: o/r fm/orph has 3 commits ahead of staging, no owning home and no PR' 'the orphan line names its commits and goes to the Navigator'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-owned\]')" -eq 0 ] || fail 'an owning home must prevent an orphan alarm'
stuck_ahead 'ahead o/r 1' 'branch fm/owned 4'
stuck_tick 1
[ "$(stuck_events resolved "$orphan_key")" -eq 1 ] || fail 'the orphan finding must clear when the branch is no longer ahead'
pass 'the 24-hour orphan alarm keeps its clock, ownership check, and clear behavior'

# A branch whose latest Navigator action is skipped (triaged and kept) is handled: no orphan finding.
# A later returned row supersedes the skip, so that branch alarms again.
stuck_rows 'row inflight fm/owned task-o in home-y'
stuck_ahead 'ahead o/r 3' 'branch fm/triaged 2' 'branch fm/unskipped 2' 'branch fm/owned 4'
stuck_record "$((at - 100))" pc-7361-alert-queue-red fm/triaged skipped 'class 2 (superseded, kept)'
stuck_record "$((at - 100))" pc-7361-alert-queue-red fm/unskipped skipped 'class 2 (superseded, kept)'
stuck_record "$((at - 50))" pc-7361-alert-queue-red fm/unskipped returned
stuck_tick 1
stuck_tick $((25 * 3600))
stuck_tick 1
[ "$(stuck_events working 'stuck-orphan-o-r-fm-triaged\]')" -eq 0 ] || fail 'an orphan whose latest Navigator action is skipped must never fire'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-unskipped\]')" -eq 1 ] || fail 'a returned row after the skip must let the orphan alarm fire'
pass 'a skipped Navigator row handles an orphan branch until a later row supersedes it'

# A stack child listed in the Navigator's stacks.tsv is owned while its parent is owned or the head of an open PR (the open lines
# of branches-ahead are never ahead branches). A parent that is neither, a missing row, or an unreadable file leaves it an orphan.
stacks="${fm_record%/*}/stacks.tsv"
stuck_rows 'row inflight fm/parent-owned task-p in home-y'
stuck_ahead 'ahead o/r 7' 'branch fm/kid-owned 1' 'branch fm/kid-pr 1' 'branch fm/kid-landed 1' 'branch fm/kid-norow 1' 'branch fm/parent-owned 2' 'branch fm/chain-a 1' 'branch fm/chain-b 1' 'open fm/parent-pr' 'open fm/kid-pr'
printf 'q-b\tfm/chain-b\tfm/chain-a\nq-a\tfm/chain-a\tfm/parent-pr\nq-1\tfm/kid-owned\tfm/parent-owned\nq-2\tfm/kid-pr\tfm/parent-pr\nq-3\tfm/kid-landed\tfm/parent-landed\n' > "$stacks"
stuck_tick 1
stuck_tick $((25 * 3600))
stuck_tick 1
[ "$(stuck_events working 'stuck-orphan-o-r-fm-kid-owned\]')" -eq 0 ] || fail 'a stack child of an owned parent must not alarm'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-kid-pr\]')" -eq 0 ] || fail 'a stack child of an open-PR head must not alarm'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-kid-landed\]')" -eq 1 ] || fail 'a stack child whose parent is neither owned nor an open PR head must alarm'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-kid-norow\]')" -eq 1 ] || fail 'a child with no stacks.tsv row must alarm'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-parent-pr\]')" -eq 0 ] || fail 'an open-PR head listed by an open line must never count as an ahead branch'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-chain-a\]')" -eq 0 ] || fail 'a stack child of an open-PR head must not alarm'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-chain-b\]')" -eq 0 ] || fail 'a grandchild listed before its parent child must not alarm'
printf '\377' > "$stacks"
stuck_tick 1
stuck_tick $((25 * 3600))
[ "$(stuck_events working 'stuck-orphan-o-r-fm-kid-owned\]')" -eq 1 ] || fail 'an unreadable stacks.tsv must supply no records, so an owned-parent child alarms'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-chain-b\]')" -eq 1 ] || fail 'an unreadable stacks.tsv must supply no records, so a grandchild alarms'
rm "$stacks"
pass 'a stacks.tsv child of an owned parent or an open-PR head is owned; a landed parent, a missing row or an unreadable file leaves it an orphan'

# A released stack child with no PR routes like its parent: to the parent's owning home, or to the Navigator for an open-PR head.
printf 'q-s\tfm/stack-slarti\tfm/parent-slarti\nq-n\tfm/stack-nav\tfm/parent-open\n' > "$stacks"
stuck_rows 'row inflight fm/parent-slarti task-ps on slarti'
stuck_ahead 'ahead o/r 3' 'branch fm/parent-slarti 2' 'branch fm/stack-slarti 1' 'branch fm/stack-nav 1' 'open fm/parent-open'
stuck_record "$at" q-s fm/stack-slarti released
stuck_record "$at" q-n fm/stack-nav released
stuck_tick 1
stuck_tick $((3 * 3600))
[ "$(stuck_events working 'stuck-released-o-r-fm-stack-slarti\]')" -eq 1 ] || fail 'a released stack child must alarm after 3 hours'
[ "$(stuck_events working 'stuck-released-o-r-fm-stack-nav\]')" -eq 1 ] || fail 'a released child of an open-PR head must alarm after 3 hours'
assert_contains "$(cat "$HOME_FIX/send-fm-slarti")" 'fm/stack-slarti (q-s, slarti)' 'a stack child of a Slarti-held parent routes to Slarti'
assert_contains "$(cat "$HOME_FIX/send-fm-navigator")" 'fm/stack-nav (q-n, no owning home)' 'a stack child of an open-PR head routes to the Navigator'
[ "$(stuck_events working 'stuck-orphan-o-r-fm-stack-\(slarti\|nav\)\]')" -eq 0 ] || fail 'a released stack child must not be an orphan'
rm "$stacks"
pass 'a released stack child routes like its parent, or to the Navigator when the parent is only an open PR head'

# Failed and partial reads preserve the previous findings and clocks.
read_failures() { grep -c 'Stuck-branch reader failed' "$status" || true; }
stuck_count 7
stuck_rows 'row parked fm/far task-far on far'
stuck_ahead 'ahead o/r 2' 'branch fm/late 2' 'branch fm/far 2'
stuck_tick 1
stuck_record "$at" task-far fm/far released
stuck_ahead 'unknown o/r GitHub unreadable: HTTP 502'
read_before=$(read_failures)
stuck_tick 1
[ "$(read_failures)" -eq "$read_before" ] || fail 'a failed refresh inside the cache window must not be a finding'
before=$(stuck_events working stuck-)
stuck_tick $((25 * 3600))
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'an expired ahead cache must freeze all stuck findings'
[ "$(read_failures)" -eq "$((read_before + 1))" ] || fail 'an ahead list unavailable past the cache window must raise an inventory finding'
grep 'Stuck-branch reader failed' "$status" | grep -q 'needs-decision .*\[cause=tool\].*Stuck-branch reader failed for o/r' || fail 'an inventory finding must name the repository and the tool cause'
stuck_ahead 'ahead o/r 3' 'branch fm/late 2' 'branch fm/far 2'
stuck_tick 1
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'a cut-short ahead answer must not become a valid inventory'
stuck_ahead 'ahead o/r 2' 'branch fm/late 2' 'branch fm/far 2'
stuck_tick 1
[ "$(stuck_events working 'stuck-orphan-o-r-fm-late\]')" -eq 1 ] || fail 'the orphan clock must survive a failed reader'
far_key='stuck-released-o-r-fm-far\]'
[ "$(stuck_events working "$far_key")" -eq 1 ] || fail 'the old release must alarm once the reader recovers'

stuck_rows
stuck_ahead 'ahead o/r 1' 'branch fm/far 2'
stuck_count 6
before=$(stuck_events working stuck-)
touch "$HOME_FIX/no-rows-end"
stuck_tick 1
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'cut-short branch-cap rows must raise no stuck finding'
grep -q 'Stuck-branch reader failed for o/r: no complete answer from fm-branch-cap.sh' "$status" || fail 'cut-short branch-cap rows must raise an inventory finding'
rm "$HOME_FIX/no-rows-end"
stuck_rows 'row parked fm/cut-short'
stuck_tick 1
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'a malformed branch-cap row must freeze stuck findings'
stuck_rows
branch_state 'branches o/r 1/16 open=unread parked=0 in_flight=0 unread: open PRs of o/r'
stuck_tick 1
branch_state "branches o/r 1/16 open=1 parked=0 in_flight=0 unread: remote homes' ships (far (summary is older than 7200 seconds))"
stuck_tick $((25 * 3600))
out=$(stuck_poll)
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'partial ownership and unread PRs must freeze stuck findings'
[ "$(stuck_events resolved "$far_key")" -eq 0 ] || fail 'a stale remote home must not clear its released branch'
printf '%s\n' "${out##*RUN-RESULT }" | jq -e '.summary | test("; stuck-branch unread: o/r$")' >/dev/null || fail "a partial read must be named in the run result: $out"
stuck_rows 'row parked fm/far task-far on far'
branch_state 'branches o/r 2/16 open=1 parked=1 in_flight=0'
stuck_tick 1
[ "$(stuck_events working stuck-)" -eq "$before" ] || fail 'an unread poll must not start a new vacancy clock or orphan an owned branch'
[ "$(stuck_events working "$far_key")" -eq 1 ] || fail 'recovery must not send an already open release finding again'
pass 'failed and partial inventory reads preserve branch findings and vacancy clocks'

# fm-branch-cap.sh answering unknown or failing is an inventory finding. Not-applicable is quiet.
reader_unknown() { grep -c 'Stuck-branch reader failed.*fm-branch-cap.sh --rows' "$status" || true; }
before=$(reader_unknown)
branch_state 'unknown r head-config is unreadable'
stuck_tick 1
stuck_tick 1
[ "$(reader_unknown)" -eq "$((before + 1))" ] || fail 'unknown on a drain-listed project must raise one reader finding'
branch_state 'not-applicable r (not in config/pr-drain-projects)'
stuck_tick 1
stuck_tick 1
[ "$(reader_unknown)" -eq "$((before + 1))" ] || fail 'not-applicable must not raise a reader finding'
mv "$HOME_FIX/branch-state" "$HOME_FIX/saved-branch-state"
stuck_tick 1
stuck_tick 1
[ "$(reader_unknown)" -eq "$((before + 2))" ] || fail 'a failed branch-cap reader must raise an inventory finding'
rm "$HOME_FIX/saved-branch-state"
branch_state 'branches o/r 2/16 open=1 parked=1 in_flight=0'
stuck_tick 1
pass 'unknown or failed branch-cap reads raise an inventory finding and not-applicable stays quiet'

# Scratch and screenshot branches can neither alarm as released nor as orphaned.
stuck_count 8
non_code_names=(pr-assets/a shots/b screenshots/c pr-screenshots/d scratch/e tmp/f throwaway/g trial/h
  evidence/i ablation/j fm-scratch/k fm/pc-1-screenshots fm/pc-2-shots)
stuck_rows
stuck_ahead 'ahead o/r 14' 'branch fm/real 2' "$(printf 'branch %s 1\n' "${non_code_names[@]}")"
for name in "${non_code_names[@]}"; do
  stuck_record "$((at - 10900))" task-x "$name" released
done
stuck_tick 1
stuck_tick $((25 * 3600))
for name in "${non_code_names[@]}"; do
  slug=${name//\//-}
  [ "$(stuck_events working "stuck-\(released\|orphan\)-o-r-$slug\]")" -eq 0 ] || fail "scratch branch $name must not alarm"
done
[ "$(stuck_events working 'stuck-orphan-o-r-fm-real\]')" -eq 1 ] || fail 'a real orphan alongside scratch branches must still alarm'
pass 'screenshot and scratch branches never raise released or orphan findings'

rm -f "$HOME_FIX/state-line" "$HOME_FIX/ahead-state" "$HOME_FIX/branch-rows" "$BIN_FIX/fm-send.sh" "$HOME_FIX/send-calls"
unset FM_PARKED_RELEASE_RECORD
rm "$BIN_FIX/fm-branch-cap.sh"
mv "$TMP_ROOT/pre-stuck-alarm.json" "$alarm_state"
mv "$TMP_ROOT/pre-stuck-alarm.status" "$status"

# Orphaned build and test processes: a fixture process table (pid ppid sid etime rss args)
# drives the scan. Row 1 is a 4-hour-old MSBuild node whose parent is init; row 2 a 5-hour-old
# vitest worker whose session leader (pid 999) is not in the table; row 3 a 2-hour-old
# Playwright browser, orphaned but under the default 3 hours.
# The rows after them must never count: a live parent and live session, a plain dotnet service
# under init, and an unrelated old process under init.
ps_rows() { printf '%s\n' "$@" > "$HOME_FIX/ps-fixture"; }
ps_rows \
  '  500     1   500    04:00:10   150000 /home/u/.dotnet/dotnet /home/u/.dotnet/sdk/10/MSBuild.dll /nodemode:1' \
  '  501   800   999  0-05:00:00    90000 node /w/node_modules/vitest/vitest.mjs run' \
  '  502     1   502    02:00:00    60000 /home/u/.cache/ms-playwright/chromium-1/chrome --headless' \
  '  503   800   800  0-09:00:00   100000 node /w/node_modules/vitest/vitest.mjs run' \
  '  504     1   504  3-00:00:00   100000 /usr/bin/dotnet /srv/app/App.dll' \
  '  505     1   505  3-00:00:00   100000 /usr/sbin/cron -f' \
  '  800   700   800  1-00:00:00     5000 bash' \
  '  700     1   700  1-00:00:00     5000 sshd: lee'
out=$(run_alarm check)
assert_contains "$out" ': 2 older than 3h' 'the orphan alarm counts the init-parented and dead-session processes older than the age setting'
assert_contains "$out" '0.2 GiB resident, oldest 5h 0m' 'the orphan line names total memory and the oldest age'
case "$out" in *'read-only, nothing was stopped'*) ;; *) fail "the orphan line must say it stops nothing: $out" ;; esac
[ -z "$(run_alarm check)" ] || fail 'a poll with an unchanged orphan count must be quiet'
printf '%s\n' '{"persist_polls":1,"orphan_proc_hours":1}' > "$HOME_FIX/config/fleet-alarm.json"
assert_contains "$(run_alarm check)" ': 3 older than 1h' 'a lower orphan_proc_hours counts the younger orphan too'
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
assert_contains "$(run_alarm check)" ': 2 older than 3h' 'the default age setting is three hours'
pass 'check announces an orphan count change once, applies the age setting, and ignores live or unrelated processes'

# A row whose etime underflowed (an unreadable start time prints about 441 million days) is
# unknown: it neither counts nor sets the oldest age. The 4-hour orphan still counts.
ps_rows \
  '  500     1   500    04:00:10   150000 /home/u/.dotnet/dotnet /home/u/.dotnet/sdk/10/MSBuild.dll /nodemode:1' \
  '  510     1   510  441077234-00:18:40  90000 node /w/node_modules/vitest/vitest.mjs run'
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
out=$(run_alarm check)
assert_contains "$out" ': 1 older than 3h' 'an underflowed etime is not counted as an orphan'
assert_contains "$out" 'oldest 4h 0m' 'an underflowed etime does not set the oldest age'
case "$out" in *441077234*|*'d 0h'*) fail "the orphan line must not show an ancient age: $out" ;; esac
pass 'an orphan row with an etime beyond the host uptime is skipped, an ordinary 4 hour orphan still counts'
# The same row against this host's real uptime (ORPHAN_UPTIME=host) is skipped too, so the count
# clears; an unreadable uptime override leaves the scan unfiltered and the row counts again.
ps_rows '  510     1   510  441077234-00:18:40  90000 node /w/node_modules/vitest/vitest.mjs run'
assert_contains "$(ORPHAN_UPTIME=host run_alarm check)" 'cleared' 'the real host uptime bounds an underflowed etime'
assert_contains "$(ORPHAN_UPTIME=not-a-number run_alarm check)" 'oldest 441077234d 0h' 'an unreadable uptime leaves the orphan scan unfiltered'
pass 'the orphan scan reads the real host uptime, and an unreadable one disables the bound'
ps_rows \
  '  500     1   500    04:00:10   150000 /home/u/.dotnet/dotnet /home/u/.dotnet/sdk/10/MSBuild.dll /nodemode:1' \
  '  501   800   999  0-05:00:00    90000 node /w/node_modules/vitest/vitest.mjs run' \
  '  502     1   502    02:00:00    60000 /home/u/.cache/ms-playwright/chromium-1/chrome --headless' \
  '  503   800   800  0-09:00:00   100000 node /w/node_modules/vitest/vitest.mjs run' \
  '  504     1   504  3-00:00:00   100000 /usr/bin/dotnet /srv/app/App.dll' \
  '  505     1   505  3-00:00:00   100000 /usr/sbin/cron -f' \
  '  800   700   800  1-00:00:00     5000 bash' \
  '  700     1   700  1-00:00:00     5000 sshd: lee'
run_alarm check >/dev/null

# The timer keeps its own receipt: one keyed working line for the count, a resolved line for zero.
before=$(wc -l < "$HOME_FIX/state/fleet-alarm.status")
run_alarm timer >/dev/null
line=$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")
printf '%s\n' "$line" | grep -Eq '^working \[at=[0-9]+\] \[key=orphan-procs-[a-z0-9-]+\]: Orphaned build or test processes on .*: 2 older than 3h' \
  || fail "the timer must write one keyed working line with the orphan count: $line"
[ "$(( $(wc -l < "$HOME_FIX/state/fleet-alarm.status") - before ))" -eq 1 ] || fail 'the timer must write exactly one orphan line'
run_alarm timer >/dev/null
[ "$(wc -l < "$HOME_FIX/state/fleet-alarm.status")" -eq "$((before + 1))" ] || fail 'an unchanged orphan count must not write a second line'
key=$(printf '%s\n' "$line" | sed -n 's/.*\[key=\(orphan-procs-[a-z0-9-]*\)\].*/\1/p')
: > "$HOME_FIX/ps-fixture"
run_alarm timer >/dev/null
tail -n 1 "$HOME_FIX/state/fleet-alarm.status" | grep -Eq "^resolved \[at=[0-9]+\] \[key=$key\]: Orphaned build or test processes on .* cleared" \
  || fail "the timer must resolve the orphan key when the count drops to zero: $(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")"
assert_contains "$(run_alarm check)" 'cleared' 'the check announces the drop to zero on its own channel'
pass 'timer writes one keyed working line per orphan count change and a resolved line at zero'

# The real ps output parses: a real process whose session leader exited is counted once it is
# older than the setting, and not before. Only the count's change is asserted, so any orphan
# already on this machine cannot affect the result.
cat > "$TMP_ROOT/orphan-inner.sh" <<'SH'
#!/usr/bin/env bash
echo $$ > "$1"
exec -a 'chromium --user-data-dir=/x/ms-playwright/fixture' sleep 120
SH
cat > "$TMP_ROOT/orphan-outer.sh" <<'SH'
#!/usr/bin/env bash
bash "$2" "$1" &
exit 0
SH
scan_count() {
  FM_ORPHAN_PS="ps" python3 -I -c 'import importlib.util, sys
spec = importlib.util.spec_from_file_location("alarm", sys.argv[1])
alarm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(alarm)
print(alarm.orphan_scan(float(sys.argv[2]))[0])' "$BIN_FIX/fm-fleet-alarm.py" "$1"
}
young_before=$(scan_count 0.0003)
old_before=$(scan_count 3)
setsid bash "$TMP_ROOT/orphan-outer.sh" "$TMP_ROOT/orphan.pid" "$TMP_ROOT/orphan-inner.sh" >/dev/null 2>&1
for _ in $(seq 50); do [ -s "$TMP_ROOT/orphan.pid" ] && break; sleep 0.1; done
[ -s "$TMP_ROOT/orphan.pid" ] || fail "the fixture orphan never started"
sleep 2
orphan_pid=$(cat "$TMP_ROOT/orphan.pid")
young_after=$(scan_count 0.0003)
old_after=$(scan_count 3)
kill "$orphan_pid" 2>/dev/null || true
[ "$young_after" -eq "$((young_before + 1))" ] || fail "a real orphan older than the setting must be counted once ($young_before -> $young_after)"
[ "$old_after" -eq "$old_before" ] || fail "a real orphan younger than the setting must not be counted ($old_before -> $old_after)"
pass 'the scan counts a real process whose session leader exited, and only once it is older than the setting'

# An office feed that cannot be built is recorded by bin/fm-office.sh as state/office-feed.<id>.error;
# the alarm raises it, and drops it once the record is gone.
printf 'its line in data/offices.md is missing, repeated or malformed\n' > "$HOME_FIX/state/office-feed.nav.error"
assert_contains "$(run_alarm check)" 'Office feed not built for nav: its line in data/offices.md is missing, repeated or malformed' \
  'a recorded feed build failure must raise an alarm naming the office and the reason'
rm -f "$HOME_FIX/state/office-feed.nav.error"
assert_not_contains "$(run_alarm check)" 'Office feed not built for nav' \
  'a cleared feed build failure must not be raised again'
pass 'the alarm raises an office feed build failure and drops it once cleared'

# FLEET-325: every fleet machine keeps a visible Herdr workspace running its mate (the firstmate instance
# here, a 2ndmate elsewhere), in one tab. Fake Herdr output stands in for each machine; the mate
# is the workspace holding an agent whose working directory is the mate's home.
mate 0 0 9000
NODE=$(uname -n | cut -d. -f1)
# The Deep Thought machine of the fixture is a remote one; on a host that is itself named deepthought, a literal would make it local.
DTH=deepthought; [ "$DTH" != "$NODE" ] || DTH=$NODE-remote
GIL=/Users/lee/firstmate-gilligan DT=/home/lee/fm-homes/deepthought DT2=/home/lee/fm-homes/deepthought-b MM=/Users/lee/firstmate-macmini LIB=/home/lee/fm-homes/librarian
cat > "$HOME_FIX/data/secondmates.md" <<EOF
- local-mate - lives here, has no host (home: $TMP_ROOT/mate; scope: test; projects: alpha; added 2026-10-26)
- slarti - on the local machine (host: $NODE; root: /r; home: /home/lee/fm-homes/slarti; scope: test; projects: alpha; added 2026-10-26)
- gilligan - the MacBook mate (host: macbook; root: /r; home: $GIL; scope: test; projects: alpha; added 2026-10-26)
- deepthought - the Deep Thought mate (host: $DTH; root: /r; home: $DT; scope: test; projects: alpha; added 2026-10-26)
- deepthought-b - a second Deep Thought mate (host: $DTH; root: /r; home: $DT2; scope: test; projects: alpha; added 2026-10-26)
- librarian - an office, not its machine's mate (host: $DTH; root: /r; home: $LIB; scope: test; projects: alpha; added 2026-10-26)
- macmini - the Mac mini mate (host: mac-mini-herdr; root: /r; home: $MM; scope: test; projects: alpha; added 2026-10-26)
EOF
printf '%s\n' '# Offices' '' "- librarian - an office (role: librarian; runs-on: $DTH; dispatch: x)" > "$HOME_FIX/data/offices.md"
herdr_ws() { # <fixture-id> <home-of-agent|-> <tabs> [label]
  local agents='[]'
  [ "$2" = - ] || agents=$(printf '[{"agent":"claude","workspace_id":"w1","pane_id":"w1:p1","cwd":"%s","foreground_cwd":"%s"},{"agent":"claude","workspace_id":"w9","pane_id":"w9:p1","cwd":"%s/projects/x"}]' "$2" "$2" "$2")
  printf '{"workspaces":[{"workspace_id":"w0","label":"Terminal","tab_count":1,"pane_count":1},{"workspace_id":"w1","label":"%s","tab_count":%s,"pane_count":1},{"workspace_id":"w9","label":"worker","tab_count":1,"pane_count":1}],"agents":%s}\n' \
    "${4:-mate}" "$3" "$agents" > "$HOME_FIX/herdr-ws.$1"
}
herdr_fleet() { # healthy fleet; tests then break one machine
  herdr_ws local "$HOME_FIX" 1 Skipper
  herdr_ws gilligan "$GIL" 1 Gilligan
  herdr_ws deepthought "$DT" 1 2ndmate-deepthought
  herdr_ws macmini "$MM" 1 2ndmate-macmini
}
herdr_reset() { rm -f "$HOME_FIX"/herdr-ws.* "$HOME_FIX"/herdr-broken.* "$HOME_FIX"/herdr-missing.* "$HOME_FIX"/unreachable.* "$HOME_FIX/state/.fleet-alarm.json"; }
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
herdr_reset
herdr_fleet
out=$(run_alarm check)
assert_not_contains "$out" 'Herdr' 'a machine whose mate has its own one-tab workspace raises nothing'
pass 'a healthy fleet raises no Herdr alarm: the local firstmate, and each remote 2ndmate found by its home, whatever the label'

herdr_ws deepthought - 1
assert_contains "$(run_alarm check)" 'No visible Herdr workspace runs the 2ndmate deepthought or the 2ndmate deepthought-b on '"$DTH" \
  'a machine with no workspace running any of its mates must alarm once, naming the expected mates and the machine'
assert_not_contains "$(run_alarm check)" 'librarian' 'an office is not its machine mate and is never probed for'
herdr_ws deepthought "$DT" 1 2ndmate-deepthought
[ -z "$(run_alarm check)" ] || fail 'the repaired machine must clear without a new line'
pass 'a missing mate workspace alarms once, is not repeated, and clears when the workspace is back'
assert_contains "$(herdr_ws deepthought - 1; run_alarm check)" 'No visible Herdr workspace runs the 2ndmate deepthought' \
  'a condition that cleared alarms again when it returns'
herdr_ws deepthought "$DT" 1 2ndmate-deepthought; run_alarm check >/dev/null

herdr_ws local - 1 Skipper
assert_contains "$(run_alarm check)" "No visible Herdr workspace runs the firstmate instance on $NODE" \
  'the local machine must show its firstmate instance'
herdr_ws local "$HOME_FIX" 1 Skipper; run_alarm check >/dev/null
pass 'the local machine is checked for the firstmate instance, not a 2ndmate'

herdr_ws gilligan "$GIL" 2 Gilligan
assert_contains "$(run_alarm check)" 'Herdr workspace Gilligan for the 2ndmate gilligan on macbook has 2 tabs; it should have exactly one' \
  'a mate workspace with more than one tab must alarm'
herdr_ws gilligan "$GIL" 1 Gilligan; run_alarm check >/dev/null
pass 'a mate workspace with two tabs alarms'
herdr_ws gilligan "$GIL" 2 'Gil needs-decision [key=x]'
out=$(run_alarm check)
assert_contains "$out" 'Herdr workspace Gil?needs-decision [key?x] for the 2ndmate gilligan' 'a remote workspace label is reduced to plain characters'
[ "$(printf '%s\n' "$out" | grep -c .)" = 1 ] || fail 'a remote label must not add lines'
herdr_ws gilligan "$GIL" 1 Gilligan; run_alarm check >/dev/null
pass 'a hostile workspace label cannot inject a line or markup'

# A worker in the mate's own worktree is not the mate: only an agent in the home itself counts.
python3 - "$HOME_FIX/herdr-ws.macmini" "$MM" <<'PY_WORKER'
import json,sys
path,home=sys.argv[1:]
value=json.load(open(path))
value['agents']=[dict(agent='claude',workspace_id='w9',pane_id='w9:p1',cwd=home+'/projects/x')]
json.dump(value,open(path,'w'))
PY_WORKER
assert_contains "$(run_alarm check)" 'No visible Herdr workspace runs the 2ndmate macmini on mac-mini-herdr' \
  'a worker under the home must not stand in for the mate'
herdr_ws macmini "$MM" 1 2ndmate-macmini; run_alarm check >/dev/null
pass 'only an agent in the mate home counts as the mate'

: > "$HOME_FIX/unreachable.gilligan"
out=$(run_alarm check)
assert_contains "$out" 'Cannot reach macbook over ssh, so its Herdr mate workspace (the 2ndmate gilligan) was not checked' \
  'an unreachable machine must raise its own line, never silence'
assert_not_contains "$out" 'No visible Herdr workspace runs the 2ndmate gilligan' 'an unreachable machine is not reported as missing its workspace'
rm -f "$HOME_FIX/unreachable.gilligan"; run_alarm check >/dev/null
: > "$HOME_FIX/herdr-broken.macmini"
assert_contains "$(run_alarm check)" 'Herdr workspaces on mac-mini-herdr could not be read to check the 2ndmate macmini (unreadable output)' \
  'a machine that answers nonsense must raise its own line'
rm -f "$HOME_FIX/herdr-broken.macmini"; run_alarm check >/dev/null
pass 'an unreachable or unreadable machine has its own alarm line'

# A machine without Herdr is never skipped: it raises its own line.
: > "$HOME_FIX/herdr-missing.deepthought"
assert_contains "$(run_alarm check)" "Herdr is not installed on $DTH (herdr or jq missing), so no visible workspace runs the 2ndmate deepthought or the 2ndmate deepthought-b" \
  'a machine without Herdr must alarm'
rm -f "$HOME_FIX/herdr-missing.deepthought"; run_alarm check >/dev/null
: > "$HOME_FIX/herdr-missing.local"
assert_contains "$(run_alarm check)" "Herdr is not installed on $NODE (herdr or jq missing), so no visible workspace runs the firstmate instance" \
  'the local machine without Herdr must alarm'
rm -f "$HOME_FIX/herdr-missing.local"; run_alarm check >/dev/null
pass 'a machine without Herdr raises its own line'

# On a host with two registered mates, one running mate is enough, and which one does not matter.
herdr_ws deepthought "$DT2" 1 2ndmate-deepthought-b
assert_not_contains "$(run_alarm check)" 'Herdr' 'the second mate alone satisfies its machine'
herdr_ws deepthought "$DT2" 2 2ndmate-deepthought-b
assert_contains "$(run_alarm check)" "Herdr workspace 2ndmate-deepthought-b for the 2ndmate deepthought-b on $DTH has 2 tabs" \
  'the only running mate with two tabs alarms'
herdr_fleet; run_alarm check >/dev/null
pass 'a machine passes when at least one of its mates has a one-tab workspace'

# A single failed poll raises nothing once persist_polls is the default two.
printf '%s\n' '{"persist_polls":2}' > "$HOME_FIX/config/fleet-alarm.json"
herdr_reset; herdr_fleet; run_alarm check >/dev/null
herdr_ws deepthought - 1
[ -z "$(run_alarm check)" ] || fail 'one poll of a missing workspace must stay quiet'
assert_contains "$(run_alarm check)" 'No visible Herdr workspace runs the 2ndmate deepthought' 'the second consecutive poll alarms'
herdr_ws deepthought "$DT" 1 2ndmate-deepthought; run_alarm check >/dev/null
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'a missing workspace alarms only when it persists for persist_polls polls'

# The timer files the finding on the status line with the cause: external when a machine is unreachable.
: > "$HOME_FIX/state/fleet-alarm.status"
herdr_reset; herdr_fleet; : > "$HOME_FIX/unreachable.gilligan"
run_alarm timer >/dev/null
assert_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" '[cause=external] [key=fleet-alarm]' 'an unreachable machine is an external cause'
assert_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" 'Cannot reach macbook over ssh' 'the status line names the unreachable machine'
rm -f "$HOME_FIX/unreachable.gilligan"
run_alarm timer >/dev/null
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'resolved' 'the status line resolves once the machine answers again'
herdr_ws deepthought - 1
run_alarm timer >/dev/null
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" '[cause=tool] [key=fleet-alarm]' 'a missing workspace is a tool cause'
herdr_reset
pass 'the timer raises the Herdr findings with their cause and resolves them'

# FLEET-531: a finished child workspace that is still open is reported once per change, to main (the check line, or the
# timer's status line) and to the owning home (fm-send). A fixture workspace is "└ <task> · p:<token>"; the alarm's own
# clock starts when it first sees the agent exited, so the tests age that clock in the stored state.
herdr_reset; herdr_fleet
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
cat > "$BIN_FIX/fm-send.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_HOME/send-calls"
SH
chmod +x "$BIN_FIX/fm-send.sh"
TOK_A=AAAAAAAAAAAAAAAAAAAAAA TOK_B=BBBBBBBBBBBBBBBBBBBBBB TOK_C=CCCCCCCCCCCCCCCCCCCCCC TOK_D=DDDDDDDDDDDDDDDDDDDDDD
stray_ws() { # <fixture-id> <mate-home> <agent_status> <has-agent yes|no> <task> <token> [children-json]
  python3 - "$HOME_FIX/herdr-ws.$1" "$2" "$3" "$4" "$5" "$6" "${7:-[]}" <<'PY_STRAY'
import json, sys
path, home, status, has_agent, task, token, children = sys.argv[1:8]
ws = [{"workspace_id": "w1", "label": "mate", "tab_count": 1, "pane_count": 1, "agent_status": "working"},
      {"workspace_id": "w7", "label": f"└ {task} · p:{token}", "tab_count": 1, "pane_count": 1, "agent_status": status}]
agents = [{"agent": "claude", "workspace_id": "w1", "pane_id": "w1:p1", "cwd": home, "foreground_cwd": home}]
if has_agent == "yes":
    agents.append({"agent": "claude", "workspace_id": "w7", "pane_id": "w7:p1", "cwd": "/x", "foreground_cwd": "/x"})
json.dump({"workspaces": ws, "agents": agents, "children": json.loads(children)}, open(path, "w"))
PY_STRAY
}
child() {
  printf '[{"home":"%s","task":"%s","token":"%s","record":%s,"landed":%s,"paused":%s}]' "$1" "$2" "$3" "$4" "$5" "${6:-false}"
}
age_exit() { # <minutes>: move every recorded first sighting that far into the past
  python3 - "$HOME_FIX/state/.fleet-alarm.json" "$1" <<'PY_AGE'
import json, sys
path, minutes = sys.argv[1], int(sys.argv[2])
data = json.load(open(path))
data['stray_first'] = {k: v - minutes * 60 for k, v in data.get('stray_first', {}).items()}
json.dump(data, open(path, 'w'))
PY_AGE
}
SLARTI=/home/lee/fm-homes/slarti

# Exited under the threshold: nothing, whatever the owner; a done agent is alive and never exited.
stray_ws local "$HOME_FIX" unknown yes fix-a "$TOK_A" "$(child "$SLARTI" fix-a "$TOK_A" true false)"
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'a child exited for under 30 minutes raises nothing'
age_exit 29
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'a child exited for 29 minutes still raises nothing'
pass 'an exited child under the threshold is not reported'
# Exited over the threshold: reported once, naming the task, owner and time; the second poll is quiet.
age_exit 2
out=$(run_alarm check)
assert_contains "$out" 'Finished Herdr workspace still open on' 'a child exited for over 30 minutes is reported'
assert_contains "$out" 'task fix-a, owned by slarti' 'the report names the task and its owning home'
assert_contains "$out" 'agent has exited for 3' 'the report says how long the agent has been gone'
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'an unchanged second poll repeats nothing'
pass 'an exited child over the threshold is reported once, and not again on an unchanged poll'
# Seen alive again clears the clock: a later exit starts over.
stray_ws local "$HOME_FIX" working yes fix-a "$TOK_A" "$(child "$SLARTI" fix-a "$TOK_A" true false)"
run_alarm check >/dev/null
assert_equals '{}' "$(python3 -c 'import json,sys;print(json.dumps(json.load(open(sys.argv[1]))["stray_first"]))' "$HOME_FIX/state/.fleet-alarm.json")" 'a poll that sees the agent alive clears its exit record'
stray_ws local "$HOME_FIX" unknown yes fix-a "$TOK_A" "$(child "$SLARTI" fix-a "$TOK_A" true false)"
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'a re-exit restarts the 30 minutes'
pass 'an agent seen alive again clears the record'
# A bare shell (no agent in the workspace) counts as exited; done with a live agent does not.
herdr_reset; herdr_fleet
stray_ws local "$HOME_FIX" idle no fix-a "$TOK_A" "$(child "$SLARTI" fix-a "$TOK_A" true false)"
run_alarm check >/dev/null; age_exit 31
assert_contains "$(run_alarm check)" 'task fix-a' 'a workspace with no agent (a bare shell) counts as exited'
herdr_reset; herdr_fleet
stray_ws local "$HOME_FIX" "done" yes fix-a "$TOK_A" "$(child "$SLARTI" fix-a "$TOK_A" true false)"
run_alarm check >/dev/null; age_exit 600
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'agent_status done with a live agent is not exited'
pass 'a bare shell is exited and a done agent is not'
# Both kinds of declared wait use the same classified flag, even when the agent has exited.
herdr_reset; herdr_fleet
stray_ws local "$HOME_FIX" unknown no steer-wait "$TOK_A" "$(child "$SLARTI" steer-wait "$TOK_A" true false true)"
stray_ws deepthought "$DT" unknown no job-wait "$TOK_B" "$(child "$DT" job-wait "$TOK_B" true false true)"
run_alarm check >/dev/null; age_exit 31
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'paused steer and job waits stay quiet after the exit threshold'
stray_ws local "$HOME_FIX" unknown no steer-wait "$TOK_A" "$(child "$SLARTI" steer-wait "$TOK_A" true false)"
assert_contains "$(run_alarm check)" 'task steer-wait' 'a finished task with its wait closed is reported'
pass 'open declared waits suppress finished-workspace reports until the wait closes'
# Torn down (no task record) and landed, with a live agent, are reported at once (persist_polls=1 here).
herdr_reset; herdr_fleet
stray_ws local "$HOME_FIX" working yes fix-b "$TOK_B" "$(child "$SLARTI" fix-b "$TOK_B" false false)"
assert_contains "$(run_alarm check)" 'its task record is gone from its home (torn down)' 'a child whose task record is gone is reported'
herdr_reset; herdr_fleet
stray_ws local "$HOME_FIX" working yes fix-c "$TOK_C" "$(child "$SLARTI" fix-c "$TOK_C" true true)"
assert_contains "$(run_alarm check)" 'its task landed' 'a child whose task landed is reported'
pass 'torn-down and landed children are reported'
# A paused task record must match the workspace ID and task label when there is no journal token.
herdr_reset; herdr_fleet; : > "$HOME_FIX/state/fleet-alarm.status"
record_child() { # <label-task> <paused>
  printf '[{"home":"/home/lee/fm-homes/navigator","record":true,"landed":false,"paused":%s,"workspace_id":"w7","label_task":"%s"}]' "$2" "$1"
}
stray_ws local "$HOME_FIX" unknown no fix-d "$TOK_D" "$(record_child other-task true)"
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'an unowned child under the threshold raises nothing'
age_exit 31
out=$(run_alarm check)
assert_contains "$out" 'unowned leftover' 'an exited child whose only record names another task remains unowned'
assert_not_contains "$out" 'owned by' 'no owner is guessed'
run_alarm timer >/dev/null
stray_ws local "$HOME_FIX" unknown no fix-d "$TOK_D" "$(record_child fix-d true)"
run_alarm timer >/dev/null
assert_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" 'Finished Herdr workspace cleared' 'a matching paused task record clears the exit report without a journal'
stray_ws local "$HOME_FIX" unknown no fix-d "$TOK_D" "$(record_child fix-d false)"
assert_contains "$(run_alarm check)" 'task fix-d, owned by navigator' 'when the pause clears the report still names the owning home'
pass 'a stale task record leaves the child unowned and a current task record supplies ownership and pause'
# FLEET-577: a label_wait row (no journal, no window match, one paused task record) suppresses the report and names no owner.
herdr_reset; herdr_fleet; : > "$HOME_FIX/state/fleet-alarm.status"
label_wait_child() { printf '[{"home":"","task":"","token":"","record":false,"landed":false,"paused":false,"workspace_id":"%s","label_task":"%s","label_wait":true}]' "$1" "$2"; }
stray_ws local "$HOME_FIX" unknown no fix-e "$TOK_D" '[]'
run_alarm check >/dev/null; age_exit 31
assert_contains "$(run_alarm check)" 'unowned leftover' 'with no label_wait row an exited unowned child is an unowned leftover'
stray_ws local "$HOME_FIX" unknown no fix-e "$TOK_D" "$(label_wait_child w7 fix-e)"
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'a label_wait row keeps a paused unowned child quiet'
stray_ws local "$HOME_FIX" unknown no fix-e "$TOK_D" "$(label_wait_child w7 other-task)"
assert_contains "$(run_alarm check)" 'unowned leftover' 'a label_wait row for another task label suppresses nothing'
pass 'a label_wait row suppresses the finished report only for its own workspace and label'
# Remote host (deepthought): its read carries its own children; the timer files the status line and wakes the owner.
herdr_reset; herdr_fleet; : > "$HOME_FIX/state/fleet-alarm.status"; rm -f "$HOME_FIX/send-calls"
stray_ws deepthought "$DT" working yes dt-job "$TOK_B" "$(child "$DT" dt-job "$TOK_B" true true)"
run_alarm timer >/dev/null
assert_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" "working [at=" 'the timer appends a working line for a remote child'
assert_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" "on $DTH: task dt-job, owned by deepthought;" 'the remote report names the host and owner'
assert_contains "$(cat "$HOME_FIX/send-calls")" 'fm-deepthought ' 'the owning home is woken through fm-send, matched by its registered home'
n=$(wc -l < "$HOME_FIX/send-calls")
run_alarm timer >/dev/null
assert_equals "$n" "$(wc -l < "$HOME_FIX/send-calls")" 'an unchanged second timer poll sends nothing more'
: > "$HOME_FIX/herdr-broken.deepthought"
run_alarm timer >/dev/null
assert_not_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" 'Finished Herdr workspace cleared' \
  'an unreadable host must preserve its outstanding workspace report'
rm -f "$HOME_FIX/herdr-broken.deepthought"
stray_ws deepthought "$DT" working yes dt-job "$TOK_B" '[]'
run_alarm timer >/dev/null
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'resolved' 'a child that is gone resolves its line'
pass 'a remote child is reported to main and its owning home once, and resolved when it is gone'
# An office (the librarian on deepthought) owns child workspaces too: its home is woken, though it is not the mate.
herdr_reset; herdr_fleet; rm -f "$HOME_FIX/send-calls"
stray_ws deepthought "$DT" working yes lib-job "$TOK_C" "$(child "$LIB" lib-job "$TOK_C" false false)"
out=$(run_alarm timer; cat "$HOME_FIX/state/fleet-alarm.status")
assert_contains "$out" 'task lib-job, owned by librarian;' 'the report names the office as the owning home'
assert_contains "$(cat "$HOME_FIX/send-calls")" 'fm-librarian ' 'an office that owns the child is woken through fm-send'
herdr_ws deepthought "$LIB" 1 librarian
assert_contains "$(run_alarm check)" 'No visible Herdr workspace runs the 2ndmate deepthought or the 2ndmate deepthought-b on '"$DTH" \
  'an office workspace still does not count as its machine mate'
pass 'an office-owned child wakes the office, and the mate check still ignores offices'
# With persist_polls 2 a torn-down child is quiet on its first poll and reported on the second.
herdr_reset; herdr_fleet
printf '%s\n' '{"persist_polls":2}' > "$HOME_FIX/config/fleet-alarm.json"
stray_ws local "$HOME_FIX" working yes fix-b "$TOK_B" "$(child "$SLARTI" fix-b "$TOK_B" false false)"
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'a torn-down child is not reported on its first poll'
assert_contains "$(run_alarm check)" 'its task record is gone from its home (torn down)' 'a torn-down child is reported on its second poll'
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'a torn-down child waits persist_polls polls'
# A host whose reader predates ownership (no children list) is not judged: nothing is called unowned there.
herdr_reset; herdr_fleet
stray_ws deepthought "$DT" unknown no old-reader "$TOK_A" '[]'
python3 -c 'import json,sys;p=sys.argv[1];d=json.load(open(p));del d["children"];json.dump(d,open(p,"w"))' "$HOME_FIX/herdr-ws.deepthought"
run_alarm check >/dev/null; age_exit 600
assert_not_contains "$(run_alarm check)" 'Finished Herdr workspace' 'a host with no children list is not judged'
pass 'a remote reader without child ownership raises no unowned report'
herdr_reset; rm -f "$HOME_FIX/send-calls" "$BIN_FIX/fm-send.sh"

# Top stream (FLEET-697): the configured number-one stream must have a live worker or a queued row in its owning
# home, and a row outside it must not start while a startable top row waits. Rows come from the home summary's
# stream surface; config absent means off.
TOP_CFG='{"persist_polls":1,"top_stream":{"name":"Wolverine","home":"mate","id_prefixes":["wolv-"],"band_pattern":"(?i)wolverine"}}'
rm -f "$HOME_FIX/state/.fleet-alarm.json" "$HOME_FIX/state/fleet-alarm.status" "$HOME_FIX/send-calls"
mate 0 0 9000
set_stream() { # rows as "id:state:band:startable:live[:kind[:drain_class]]" words, band "-" for none, "_" a space, "~" a colon
  python3 - "$TMP_ROOT/mate/state/home-summary.json" "$@" <<'PY_STREAM'
from pathlib import Path
import json,sys
path=Path(sys.argv[1])
value=json.loads(path.read_text())
rows=[]
for word in sys.argv[2:]:
    ident,state,band,startable,live,*extra=word.split(':')
    kind=extra[0] if extra else 'ship'
    drain=extra[1] if len(extra)>1 else None
    rows.append(dict(id=ident,state=state,band=None if band=='-' else band.replace('_',' ').replace('~',':'),startable=startable=='1',live=live=='1',kind=kind,drain_class=drain))
value['stream']=dict(total=len(rows),truncated=False,rows=rows)
path.write_text(json.dumps(value))
PY_STREAM
}
reset_top() { rm -f "$HOME_FIX/state/.fleet-alarm.json"; }
# Config absent: even an idle top stream raises nothing.
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
set_stream other-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'without top_stream configured the alarm is off'
printf '%s\n' "$TOP_CFG" > "$HOME_FIX/config/fleet-alarm.json"
# Healthy: a live top worker, then a queued startable top row with other work already running.
set_stream wolv-1:in_flight:-:0:1 other-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'a live top worker is healthy'
set_stream wolv-2:queued:-:1:0 other-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'a queued top row with no non-top start is healthy'
[ -z "$(run_alarm check)" ] || fail 'a queued top row stays healthy on a later poll'
pass 'top stream: config absent, a live top worker and a waiting top row raise nothing'
# Empty: only non-top rows, then a top row that is in flight with no live endpoint.
reset_top
set_stream other-1:in_flight:-:0:1 other-2:queued:-:1:0
out=$(run_alarm check)
assert_contains "$out" 'Top stream Wolverine has no live worker and no queued row in mate' 'an empty top stream alarms'
set_stream wolv-1:in_flight:-:0:0 other-1:in_flight:-:0:1
reset_top
assert_contains "$(run_alarm check)" 'no live worker and no queued row' 'a top row in flight with no live endpoint is not a live worker'
# The band matcher recognises a row whose id has no prefix; a held top row still counts as queued.
reset_top
set_stream plain-1:queued:0_Wolverine,_number_one:0:0
[ -z "$(run_alarm check)" ] || fail 'a held top row matched by band still counts as a queued row'
set_stream plain-1:in_flight:0_Wolverine:0:1
reset_top
[ -z "$(run_alarm check)" ] || fail 'a live top worker matched by band is healthy'
pass 'top stream: empty fires, matching is by id prefix or band, held rows count as queued'
# Persistence and resolve: with persist_polls 2 one missing poll raises nothing; a cleared condition rearms.
printf '%s\n' '{"persist_polls":2,"top_stream":{"name":"Wolverine","home":"mate","id_prefixes":["wolv-"]}}' > "$HOME_FIX/config/fleet-alarm.json"
reset_top
set_stream other-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'one poll of an empty top stream raises nothing'
set_stream wolv-1:queued:-:1:0
[ -z "$(run_alarm check)" ] || fail 'a stream that recovers between polls raises nothing'
set_stream other-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'the persistence count restarts after a recovery'
assert_contains "$(run_alarm check)" 'no live worker and no queued row' 'an empty stream seen on two polls alarms'
printf '%s\n' "$TOP_CFG" > "$HOME_FIX/config/fleet-alarm.json"
: > "$HOME_FIX/state/fleet-alarm.status"
run_alarm timer >/dev/null
assert_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" 'needs-decision' 'the empty stream reaches main on the status channel'
assert_contains "$(cat "$HOME_FIX/state/fleet-alarm.status")" '[cause=decision]' 'the empty-stream finding is a decision for main'
set_stream wolv-1:in_flight:-:0:1
run_alarm timer >/dev/null
assert_contains "$(tail -n 1 "$HOME_FIX/state/fleet-alarm.status")" 'resolved' 'a cleared empty stream resolves'
pass 'top stream: persists across polls, reaches main and resolves when cleared'
# Jumped: the first poll is a baseline only; a non-top row that enters in flight while a startable top row stays queued alarms.
reset_top
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'the first poll has no baseline and raises no jump'
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1 other-2:in_flight:-:0:1
out=$(run_alarm check)
assert_contains "$out" 'Queue jumped in mate: other-2 started while top stream Wolverine row(s) wolv-1 wait queued and startable' 'a non-top start past a waiting top row alarms'
assert_not_contains "$out" 'other-1' 'a row already in flight before is not a jump'
# Held, blocked or dated top rows are not startable, so a non-top start passes them quietly.
reset_top
set_stream wolv-1:queued:-:0:0 other-1:in_flight:-:0:1
run_alarm check >/dev/null
set_stream wolv-1:queued:-:0:0 other-1:in_flight:-:0:1 other-2:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'a top row that is not startable does not make a non-top start a jump'
# A top row that starts in the same poll as the non-top row was not left waiting.
reset_top
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1
run_alarm check >/dev/null
set_stream wolv-1:in_flight:-:0:1 other-1:in_flight:-:0:1 other-2:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'a top row that started with the other row is not left waiting'
# The jump stays open while its row runs and the top row waits, then resolves; a fresh jump alarms again.
reset_top
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1
run_alarm check >/dev/null
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1 other-2:in_flight:-:0:1
run_alarm check >/dev/null
[ -z "$(run_alarm check)" ] || fail 'an open jump alarms once on the check channel'
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'the jump clears when its row leaves flight'
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1 other-3:in_flight:-:0:1
assert_contains "$(run_alarm check)" 'other-3 started while top stream Wolverine' 'a new jump after a clear alarms again'
pass 'top stream: a jump needs a startable top row left waiting, alarms once and rearms'
# Exempt starts (FLEET-706): a scout, a secondmate or a ship declaring a class the start guard exempts is not a jump; a
# ship with no class, or with a class the guard does not exempt, still is.
for exempt in scout secondmate ship:security ship:cve ship:restack ship:red-gate-fix ship:returned-pr-fix ship:review ship:lee-explicit ship:production-outage; do
  reset_top
  set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1
  run_alarm check >/dev/null
  set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1 "other-2:in_flight:-:0:1:$exempt"
  out=$(run_alarm check)
  [ -z "$out" ] || fail "an exempt start ($exempt) must raise no jump: $out"
done
for plain in ship:sdlc-fix ship:brittle-test ship:gate-speed ship ship:not-a-class; do
  reset_top
  set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1
  run_alarm check >/dev/null
  set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1 "other-2:in_flight:-:0:1:$plain"
  assert_contains "$(run_alarm check)" 'other-2 started while top stream Wolverine' "a non-exempt start ($plain) is still a jump"
done
# An exempt row beside a non-exempt one: only the non-exempt row is named.
reset_top
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1
run_alarm check >/dev/null
set_stream wolv-1:queued:-:1:0 other-1:in_flight:-:0:1 other-2:in_flight:-:0:1:scout other-3:in_flight:-:0:1:ship
out=$(run_alarm check)
assert_contains "$out" 'other-3 started while' 'the non-exempt start is named'
assert_not_contains "$out" 'other-2' 'the scout start is not named'
pass 'top stream: scouts, secondmates and exempt PR-drain classes never count as a jump'
# Membership (FLEET-706): the documented band_pattern's lookbehinds exclude "behind", "after" and "above Wolverine",
# so a stream parked next to the top stream is not a member, while every real Wolverine band still is.
printf '%s\n' '{"persist_polls":1,"top_stream":{"name":"Wolverine","home":"mate","id_prefixes":["wolv-"],"band_pattern":"(?i)(?<!behind )(?<!after )(?<!above )(?<!ahead of )(?<!before )wolverine"}}' > "$HOME_FIX/config/fleet-alarm.json"
for band in '0_(Lee_stream,_behind_Wolverine)' "0_(Lee's_stream,_One_Ring_after_Wolverine)" '1_(above_Wolverine)'; do
  reset_top
  set_stream "behind-1:queued:$band:1:0" other-1:in_flight:-:0:1
  assert_contains "$(run_alarm check)" 'no live worker and no queued row' "a band '$band' is not top-stream membership"
done
for band in "0~_Wolverine,_Lee's_number_one" '0_(Wolverine)' "0_(Lee's_pushed_ask,_stream_1_Wolverine)"; do
  reset_top
  set_stream "member-1:queued:$band:1:0" other-1:in_flight:-:0:1
  [ -z "$(run_alarm check)" ] || fail "a band '$band' must stay top-stream membership"
done
reset_top
set_stream 'wolv-9:queued:0_(Lee_stream,_behind_Wolverine):1:0'
[ -z "$(run_alarm check)" ] || fail 'a wolv- id is a member whatever its band says'
printf '%s\n' "$TOP_CFG" > "$HOME_FIX/config/fleet-alarm.json"
pass 'top stream: the documented band_pattern keeps "behind", "after" and "above Wolverine" rows out of the stream'
# Unreadable input never reads as empty: a summary without stream rows, or cut short, is a read finding that
# keeps an open empty finding rather than resolving it.
reset_top
set_stream other-1:in_flight:-:0:1
assert_contains "$(run_alarm check)" 'no live worker and no queued row' 'empty fixture alarms before the producer regresses'
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_OLD'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text()); value.pop('stream'); path.write_text(json.dumps(value))
PY_OLD
out=$(run_alarm check)
assert_contains "$out" 'Top stream Wolverine cannot be checked in mate' 'a summary without stream rows is a read finding'
assert_not_contains "$out" 'no live worker' 'an unreadable stream is never called empty'
set_stream wolv-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'a readable healthy summary clears the read finding'
python3 - "$TMP_ROOT/mate/state/home-summary.json" <<'PY_CUT'
from pathlib import Path
import json,sys
path=Path(sys.argv[1]); value=json.loads(path.read_text()); value['stream']['truncated']=True; path.write_text(json.dumps(value))
PY_CUT
assert_contains "$(run_alarm check)" 'stream rows are truncated' 'truncated stream rows are a read finding'
set_stream wolv-1:in_flight:-:0:1
[ -z "$(run_alarm check)" ] || fail 'a readable healthy summary clears the read finding'
printf '%s\n' '{"persist_polls":1,"top_stream":{"name":"Wolverine","home":"nowhere","id_prefixes":["wolv-"]}}' > "$HOME_FIX/config/fleet-alarm.json"
assert_contains "$(run_alarm check)" 'Top stream Wolverine cannot be checked: no secondmate registry lists its home nowhere' 'a top home that is not registered is a read finding'
for bad in '{"name":"W","home":"mate"}' '{"name":"W","home":"mate","id_prefixes":["a"],"extra":1}' '{"name":"W","home":"mate","band_pattern":"("}'; do
  reset_top
  printf '{"persist_polls":1,"top_stream":%s}\n' "$bad" > "$HOME_FIX/config/fleet-alarm.json"
  assert_contains "$(run_alarm check)" 'Fleet alarm configuration invalid' "an invalid top_stream is a configuration alarm: $bad"
done
printf '%s\n' '{"persist_polls":1}' > "$HOME_FIX/config/fleet-alarm.json"
pass 'top stream: unreadable or truncated rows and bad configuration are findings, never an empty stream'
