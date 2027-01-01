#!/usr/bin/env bash
# Behavior tests for the Chief Engineer officer, driven through bin/fm-officer.sh run against fixture
# fleet-app Engine room pages (a fake curl serving files of the shapes fleet-app's /api/engine-room/* answers).
#
# Covers: each finding class (stage regression, gate step regression on the critical path, step failure, failure
# rise, slow and new-entrant tests, brittle tests, queue wait growth, coverage drop) and the quiet world that raises none;
# the coverage gaps (a stale collector, sources the API says do not exist yet) that are never findings; recovery: an
# unreachable or unpublished endpoint is a gap, not "no findings", and keeps the reported-once ledger and the bundle
# state, so the next good read reports nothing as new; GET-only reads under /api/engine-room; rubric thresholds;
# registry validation; and, with writes: linear against a fake linear-axi, routing (tooling to team FLEET, SDLC to team PC
# with Source agent and area ci-cd), bundles, the production hold, starts, and duplicate prevention across days.
set -u

# shellcheck source=tests/officer-helpers.sh
. "$(dirname "${BASH_SOURCE[0]}")/officer-helpers.sh"

OFFICER="$ROOT/bin/fm-officer.sh"
TMP_ROOT=$(fm_test_tmproot fm-officer-engineer)
DATE=2026-12-28
NOW=1798530000 # 2026-12-29T07:40:00Z

# fake_linear <bindir>: the library suite's fake, answering both teams' label lists with $FAKE_LINEAR_DIR/labels.txt.
fake_linear() {
  cat > "$1/linear-axi" <<'SH'
#!/usr/bin/env bash
d=${FAKE_LINEAR_DIR:-}
[ -n "$d" ] || { echo '{"ok":false,"error":{"code":"UNKNOWN","message":"no fake linear dir"}}'; exit 1; }
printf '%s\n' "$*" >> "$d/log"
case "$1 $2" in
  "label list")
    printf '{"ok":true,"data":{"labels":['
    sep=''; while IFS= read -r l; do printf '%s{"name":"%s"}' "$sep" "$l"; sep=','; done < "$d/labels.txt"
    echo ']}}' ;;
  "issue search"|"issue list") echo '{"ok":true,"data":{"issues":[]}}' ;;
  "issue view")
    echo '{"ok":true,"data":{"issue":{"identifier":"'"$3"'","state":"Todo","stateType":"unstarted","description":"Found: 1 times (first 2026-12-24, last 2026-12-24, by engineer)"}}}' ;;
  "issue create")
    case " $* " in
      *" --verify "*)
        n=$(( $(cat "$d/created" 2>/dev/null || echo 100) + 1 ))
        echo "$n" > "$d/created"
        for a in "$@"; do [ "${prev:-}" = "--body-file" ] && cat "$a" >> "$d/bodies" && echo >> "$d/bodies"; prev=$a; done
        team=PC; case " $* " in *" --team FLEET "*) team=FLEET ;; esac
        echo '{"ok":true,"data":{"issue":{"identifier":"'"$team"'-'"$n"'"}}}' ;;
      *) echo '{"ok":true,"data":{"dryRun":true}}' ;;
    esac ;;
  "issue update")
    case " $* " in *" --verify "*) echo "UPDATE $3" >> "$d/updates" ;; esac
    echo '{"ok":true,"data":{"issue":{"identifier":"'"$3"'"}}}' ;;
  "issue comment")
    case " $* " in *" --verify "*) echo "COMMENT $3" >> "$d/comments" ;; esac
    echo '{"ok":true,"data":{"dryRun":true}}' ;;
  "issue relation") echo '{"ok":true,"data":{"dryRun":true}}' ;;
  *) echo '{"ok":false,"error":{"code":"UNKNOWN","message":"unexpected call"}}'; exit 1 ;;
esac
SH
  chmod +x "$1/linear-axi"
}

# build_world <dir> <quiet|loud>: Engine room pages, one file per request the officer makes.
# "loud" regresses the gate, a production stage, a boat stage and the pile's wait, with slow and brittle tests and a
# coverage drop; "quiet" is the same pipeline with nothing past a threshold.
build_world() {
  python3 -I - "$1" "$2" "$NOW" <<'PY'
import datetime, json, os, sys
root, mode, now = sys.argv[1], sys.argv[2], int(sys.argv[3])
loud = mode == "loud"
os.makedirs(root, exist_ok=True)
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
day = lambda n: datetime.datetime.fromtimestamp(now - n * 86400, datetime.timezone.utc).strftime("%Y-%m-%d")
def put(name, doc):
    with open(os.path.join(root, name), "w") as fh:
        json.dump(doc, fh)

def days(recent_runs, recent_failed, prior_runs, prior_failed):
    out = []
    for n in range(34, -1, -1):
        r, f = (recent_runs, recent_failed) if n < 7 else (200, 0) if n == 7 else (prior_runs, prior_failed)
        out.append({"day": day(n), "runs": r, "p50_s": 100, "p90_s": 150, "failed": f})
    return out

def wow(a, b, ra=20, rb=40):
    return {"last7_p50_s": a, "prior28_p50_s": b, "change_s": round(a - b, 1), "change_pct": round(100 * (a - b) / b, 1), "runs_last7": ra, "runs_prior28": rb}

stages = [
    {"stage": "gate", "runs": 60, "p50_s": 2200, "p90_s": 2600, "failure_share": .2, "week_over_week": wow(2400, 2000) if loud else wow(2050, 2000), "wait_p50_s": 30,
     "by_day": days(4, 2, 6, 1) if loud else days(4, 0, 6, 0)},
    {"stage": "staging-deploy", "runs": 80, "p50_s": 850, "p90_s": 900, "failure_share": 0.0, "week_over_week": wow(890, 850, 30, 50), "wait_p50_s": None, "by_day": days(2, 0, 2, 0)},
    {"stage": "release", "runs": 12, "p50_s": 1800, "p90_s": 1900, "failure_share": 0.0, "week_over_week": wow(2500, 1800, 10, 12) if loud else None, "wait_p50_s": None, "by_day": days(0, 0, 0, 0)},
    {"stage": "boat-admission", "runs": 200, "p50_s": 600, "p90_s": 700, "failure_share": 0.1, "week_over_week": wow(800, 600, 30, 70) if loud else wow(610, 600, 30, 70), "wait_p50_s": None, "by_day": days(5, 0, 5, 0)},
    {"stage": "pile", "runs": 40, "p50_s": 300, "p90_s": 400, "failure_share": 0.0, "week_over_week": None, "wait_p50_s": 200 if loud else 100, "by_day": days(1, 0, 1, 0)},
    {"stage": "nightly-e2e", "runs": 20, "p50_s": 3000, "p90_s": 3500, "failure_share": .3, "week_over_week": None, "wait_p50_s": None, "by_day": days(1, 0, 1, 0)},
]
put("summary", {"generated_at": iso(now), "days": 35, "stages": stages, "tests": [],
                "collected": [{"stage": "gate", "runs": 60, "first": iso(now - 34 * 86400), "last": iso(now - 3600)},
                              {"stage": "nightly-e2e", "runs": 20, "first": iso(now - 34 * 86400), "last": iso(now - 2 * 86400)}],
                "storage": {"test_blob_bytes": 1}, "no_source": ["queue and slot wait (gate-host-steer keeps no history)", "coverage"]})

def run(key, stage, age_days, wait=None, result="pass"):
    return {"run_key": key, "stage": stage, "source": "pc-ci", "started_at": iso(now - age_days * 86400), "wait_s": wait, "result": result, "duration_s": 100}

passes = [run("gp%d" % i, "gate", 0.2 + i * 0.3) for i in range(20)] + [run("gq%d" % i, "gate", 8 + i * 0.6) for i in range(40)]
fails = [run("gf%d" % i, "gate", 0.5 + i * 0.5, result="fail") for i in range(8 if loud else 0)] + [run("gg%d" % i, "gate", 10 + i * 3, result="fail") for i in range(4 if loud else 0)]
put("runs_gate_pass", {"runs": passes})
put("runs_gate_fail", {"runs": fails})
put("runs_gate", {"runs": passes + fails})
put("runs_pile", {"runs": [run("pl%d" % i, "pile", 0.3 + i * 0.3, wait=300 if loud else 100) for i in range(20)] + [run("pm%d" % i, "pile", 8 + i, wait=100) for i in range(20)]})
put("runs_release", {"runs": []})

def step(name, start, end, exit_=0, parent=None):
    return {"name": name, "parent": parent, "start_s": start, "end_s": end, "duration_s": end - start, "exit": exit_}

def steps(test_s, failing=None):
    return [step("build", 0, 100), step("lint", 100, 200, 1 if failing == "lint" else 0), step("test.infrastructure-3", 100, 100 + test_s, 1 if failing == "test.infrastructure-3" else 0, parent="tests"),
            step("tests", 100, 100 + test_s)]
for r in passes:
    recent = r["run_key"].startswith("gp")
    put("run_" + r["run_key"], {**r, "steps": steps(900 if recent and loud else 600)})
for r in fails:
    first = r["run_key"].startswith("gf") or r["run_key"] == "gg0"
    put("run_" + r["run_key"], {**r, "steps": steps(600, "test.infrastructure-3" if first else "lint")})

def test(framework, test_id, runs, median):
    return {"test_id": test_id, "framework": framework, "suite": "S", "runs": runs, "max_ms": median * 2, "median_ms": median, "last_run_key": "gp0"}
put("tests_recent", {"slowest": [test("dotnet", "Pc.Tests.SlowA", 5, 5000), test("dotnet", "Pc.Tests.NewB", 4, 4000), test("dotnet", "Pc.Tests.StableC", 6, 3000),
                                 test("dotnet", "Pc.Tests.FastD", 4, 800), test("vitest", "Pc.Tests.RareE", 2, 9000)] if loud else
                                [test("dotnet", "Pc.Tests.StableC", 6, 3000)]})
put("tests_base", {"slowest": [test("dotnet", "Pc.Tests.SlowA", 20, 3000), test("dotnet", "Pc.Tests.NewB", 4, 4000), test("dotnet", "Pc.Tests.StableC", 24, 3000),
                               test("dotnet", "Pc.Tests.FastD", 4, 800), test("vitest", "Pc.Tests.RareE", 2, 9000)]})
put("tests_brittle", {"brittle": [
    {"test_id": "Pc.Tests.BrittleF", "framework": "dotnet", "tree": "t1", "failed_in": ["gf0"], "passed_in": ["gp0"], "kind": "fail-then-pass"},
    {"test_id": "Pc.Tests.BrittleF", "framework": "dotnet", "tree": "t2", "failed_in": ["gf1"], "passed_in": ["gp1"], "kind": "fail-then-pass"},
    {"test_id": "checkout flow", "framework": "playwright", "tree": "t3", "failed_in": ["n1"], "passed_in": ["n1"], "kind": "passed-on-retry"}] if loud else []})
point = lambda n, project, c, t, bc, bt: {"day": day(n), "project": project, "lines_covered": c, "lines_total": t, "branches_covered": bc, "branches_total": bt, "source": "nightly"}
put("coverage", {"source": "nightly", "note": "Coverage points as collected.", "points": [
    point(2, "Infrastructure", 9100, 10000, 920, 1000), point(1, "Infrastructure", 8800 if loud else 9100, 10000, 920, 1000),
    point(2, "Web", 5687, 10000, 444, 1000), point(1, "Web", 5700, 10000, 445, 1000),
    {**point(2, "Infrastructure", 9100, 10000, 920, 1000), "source": "gate"}, {**point(1, "Infrastructure", 8700 if loud else 9100, 10000, 920, 1000), "source": "gate"}]})
PY
}

# install_curl <fakebin> <pages>: serves the pages for https://app.test/api/engine-room/*, logs every call; a run listing is cut
# to its from= (inclusive) and to= (exclusive) window and its limit=, as the API does.
install_curl() {
  cat > "$1/filter.py" <<'EOF'
import json, re, sys
doc = json.load(open(sys.argv[1]))
q = dict(re.findall(r"[?&]([a-z]+)=([^&]*)", sys.argv[2]))
runs = [r for r in doc["runs"] if q.get("from", "") <= r["started_at"] and ("to" not in q or r["started_at"] < q["to"])]
runs.sort(key=lambda r: r["started_at"], reverse=True)
print(json.dumps({"runs": runs[: int(q.get("limit", "100"))]}))
EOF
  cat > "$1/curl" <<SH
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$1/curl.calls"
[ -f "$1/unreachable" ] && exit 7
url=\${@: -1}
p=\${url#https://app.test/api/engine-room/}
case "\$p" in
  summary*) f=summary ;;
  "runs?stage=gate&result=pass"*) f=runs_gate_pass ;;
  "runs?stage=gate&result=fail"*) f=runs_gate_fail ;;
  "runs?stage="*) st=\${p#runs?stage=}; f=runs_\${st%%&*} ;;
  runs/*) f=run_\${p#runs/} ;;
  "tests?slowest=20&days=7"*) f=tests_recent ;;
  "tests?slowest=500&days=35"*) f=tests_base ;;
  "tests?brittle=1"*) f=tests_brittle ;;
  coverage*) f=coverage ;;
  *) f=none ;;
esac
if [ -f "$2/\$f" ] && [ ! -f "$1/missing.\$f" ]; then
  case "\$f" in runs_*) python3 -I "$1/filter.py" "$2/\$f" "\$url" ;; *) cat "$2/\$f" ;; esac
  printf '\n200'
else printf '\n404'; fi
SH
  chmod +x "$1/curl"
}

# make_world <name> <loud|quiet> [extra registry fields]: sets HOME_DIR, PAGES, FAKEBIN; the registry line has no writes.
make_world() {
  local name=$1
  HOME_DIR="$TMP_ROOT/$name/home"
  PAGES="$TMP_ROOT/$name/pages"
  FAKEBIN="$TMP_ROOT/$name/fakebin"
  officer_home "$HOME_DIR"
  mkdir -p "$FAKEBIN"
  build_world "$PAGES" "$2"
  install_curl "$FAKEBIN" "$PAGES"
  fake_linear "$FAKEBIN"
  fake_officer_graphql "$FAKEBIN"
  printf -- '- engineer - Chief Engineer (role: engineer; cadence: daily 07:40; app: https://app.test%s; model: none; added 2026-12-28)\n' "${3:-}" \
    > "$HOME_DIR/data/officers.md"
  export FAKE_LINEAR_DIR="$TMP_ROOT/$name/linear"
  mkdir -p "$FAKE_LINEAR_DIR"
  printf '%s\n' Bug Improvement agent ci-cd > "$FAKE_LINEAR_DIR/labels.txt"
}

run_engineer() {  # [date] [now]
  PATH="$FAKEBIN:$PATH" FM_OFFICER_NOW="${2:-$NOW}" FM_HOME="$HOME_DIR" "$OFFICER" run engineer --date "${1:-$DATE}"
}

lane() { printf '%s/data/officers/engineer\n' "$HOME_DIR"; }
count_class() { jq --arg c "$1" '[.findings[] | select(.class == $c)] | length' "$(lane)/${2:-$DATE}.json"; }
titles_of() { jq -r --arg c "$1" '[.findings[] | select(.class == $c) | .scope] | sort | join(",")' "$(lane)/${2:-$DATE}.json"; }
count_lines() { local n; n=$(grep -c -- "$1" "$2" 2>/dev/null || true); echo "${n:-0}"; }

test_every_class_is_found() {
  local out json
  make_world loud loud
  out=$(run_engineer) || fail "an engineer run must succeed: $out"
  json="$(lane)/$DATE.json"
  assert_equals "boat-admission,gate,release" "$(titles_of stage-regression)" "a stage whose 7-day median rose 15% and 60 s is a regression (the gate, a boat stage and the release)"
  assert_equals "gate/test.infrastructure-3" "$(titles_of step-regression)" "a critical-path gate step that grew is one finding; lint, which did not grow, is not"
  assert_equals "gate/test.infrastructure-3" "$(titles_of step-failure)" "a gate step failing in more of the gate's runs is one finding"
  assert_equals "gate" "$(titles_of failure-rise)" "a stage failing 10 points more is a failure rise"
  assert_equals "dotnet,dotnet" "$(titles_of slow-test)" "a slow test that grew and a new entrant are found; a stable, a fast and a rare one are not"
  assert_equals "Pc.Tests.NewB new entrant,Pc.Tests.SlowA grew" "$(jq -r '[.findings[] | select(.class == "slow-test") | (.key | split("|")[1]) + " " + .evidence.reason] | sort | join(",")' "$json")" \
    "the new entrant and the grown test are the two"
  assert_equals "dotnet,playwright" "$(titles_of brittle-test)" "a fail-then-pass test and a pass-on-retry test are brittle, once per test"
  assert_equals "pile" "$(titles_of wait-growth)" "a stage whose runs wait 25% and 60 s longer is wait growth"
  assert_equals "Infrastructure/gate,Infrastructure/nightly" "$(titles_of coverage-drop)" "a project whose coverage fell 3 points is a drop in each source; a rising one is not"
  assert_equals high "$(jq -r '.findings[] | select(.class == "stage-regression" and .scope == "release") | .severity' "$json")" "a 38% and 700 s regression is high"
  assert_equals medium "$(jq -r '.findings[] | select(.class == "stage-regression" and .scope == "gate") | .severity' "$json")" "a 20% regression is medium"
  assert_equals high "$(jq -r '.findings[] | select(.class == "failure-rise") | .severity' "$json")" "a 30-point failure rise is high"
  assert_equals "" "$(jq -r '.findings[] | select(.class == "wait-growth" and .project != "Fleet") | .scope' "$json")" "queue waits are fleet tooling"
  assert_equals Fleet "$(jq -r '.findings[] | select(.class == "stage-regression" and .scope == "boat-admission") | .project' "$json")" "a boat stage is fleet tooling"
  assert_equals "" "$(jq -r '.findings[] | select(.class == "stage-regression" and .scope == "gate") | .project' "$json")" "a gate stage is PropertyCompass2 SDLC"
  assert_contains "$out" "DIGEST $DATE 13 data/officers/engineer/$DATE.md" "every finding is new on the first run"
  assert_contains "$(<"$(lane)/$DATE.md")" "median 2400 s against 2000 s (+20.0%)" "the digest shows the measured figures"
  assert_contains "$(<"$(lane)/$DATE.md")" "on the critical path in 20 of 20 sampled runs" "and what put a step on the critical path"
  pass "fm-officer engineer: each finding class is found, scored and routed from its Engine room figures"
}

test_quiet_world_raises_nothing_and_gaps_are_not_findings() {
  local out
  make_world quiet quiet
  out=$(run_engineer) || fail "a quiet run must succeed: $out"
  assert_contains "$out" "DIGEST $DATE 0 " "figures inside every threshold raise nothing"
  assert_equals 0 "$(jq '.findings | length' "$(lane)/$DATE.json")" "no finding of any class"
  assert_contains "$out" "Coverage gap: engineer: the nightly-e2e stage has no run since" "a collector with no run for 36 hours is a gap"
  assert_contains "$out" "Coverage gap: engineer: queue and slot wait (gate-host-steer keeps no history)" "a source the API says does not exist yet is a gap"
  assert_contains "$out" "Coverage gap: engineer: coverage" "so is coverage"
  assert_not_contains "$out" "the gate stage has no run" "a fresh collector is not stale"
  pass "fm-officer engineer: a quiet pipeline files nothing, and stale or missing sources are gaps, not findings"
}

test_reads_are_get_only_and_stay_under_engine_room() {
  local calls
  make_world getonly loud
  run_engineer >/dev/null || fail "a run must succeed"
  calls=$(<"$FAKEBIN/curl.calls")
  assert_equals 0 "$(grep -c -- ' -X \|--data\|--request\| -d \| -T \|--upload' "$FAKEBIN/curl.calls")" "no read carries a write flag"
  assert_equals 0 "$(grep -o 'https\?://[^ ]*' "$FAKEBIN/curl.calls" | grep -vc '^https://app.test/api/engine-room/')" "every request is under /api/engine-room/"
  assert_equals "$(grep -c '^-sS' "$FAKEBIN/curl.calls")" "$(grep -c 'https://app.test/api/engine-room/' "$FAKEBIN/curl.calls")" "and every call names such a URL"
  assert_contains "$calls" "api/engine-room/summary?days=35" "the summary is read"
  assert_contains "$calls" "api/engine-room/coverage" "so is coverage"
  assert_contains "$calls" "api/engine-room/tests?brittle=1&days=7" "so are the brittle tests"
  assert_absent "$FAKE_LINEAR_DIR/log" "with no writes a run makes no Linear call"
  assert_absent "$(lane)/filed-fingerprints.json" "and keeps no ledger"
  pass "fm-officer engineer: it reads only GET /api/engine-room/* and, with writes: none, touches no Linear"
}

# The recovery contract: an input that cannot be read is a gap and a kept ledger, never "nothing found".
test_unreachable_or_stale_input_keeps_the_ledger_and_recovers() {
  local out before
  make_world recover loud
  run_engineer >/dev/null || fail "the first run must succeed"
  before=$(cksum < "$(lane)/reported.json")
  touch "$FAKEBIN/unreachable"
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "a run with the app unreachable must succeed, as a gap: $out"
  assert_contains "$out" "Coverage gap: engineer: the summary is unreachable" "an unreachable app is named, not read as an empty pipeline"
  assert_contains "$out" "DIGEST 2026-12-29 0 " "an outage reports no new finding"
  assert_equals 0 "$(jq '.findings | length' "$(lane)/2026-12-29.json")" "and judges none"
  assert_equals "$before" "$(cksum < "$(lane)/reported.json")" "the reported-once ledger is kept exactly as it was (treating missing data as empty would clear it)"
  rm "$FAKEBIN/unreachable"
  touch "$FAKEBIN/missing.coverage" "$FAKEBIN/missing.tests_brittle"
  out=$(run_engineer 2026-12-30 $((NOW + 2 * 86400))) || fail "a run with two endpoints unpublished must succeed: $out"
  assert_contains "$out" "/api/engine-room/coverage is never published" "an unpublished endpoint is named"
  assert_equals 0 "$(count_class coverage-drop 2026-12-30)" "the coverage class is not judged"
  assert_equals 0 "$(count_class brittle-test 2026-12-30)" "and neither is the brittle-test class"
  assert_equals 9 "$(jq '.findings | length' "$(lane)/2026-12-30.json")" "while the classes whose pages were read are judged as before"
  assert_contains "$out" "DIGEST 2026-12-30 0 " "a class that was not read does not make the others new"
  rm "$FAKEBIN/missing.coverage" "$FAKEBIN/missing.tests_brittle"
  out=$(run_engineer 2026-12-31 $((NOW + 3 * 86400))) || fail "the recovered run must succeed: $out"
  assert_contains "$out" "DIGEST 2026-12-31 0 " "after recovery nothing is reported as new again"
  assert_equals "$before" "$(cksum < "$(lane)/reported.json")" "and the ledger still holds every earlier entry"
  assert_equals 13 "$(jq '.findings | length' "$(lane)/2026-12-31.json")" "every finding is judged again"
  touch "$FAKEBIN/missing.run_gp3"
  out=$(run_engineer 2026-12-31 $((NOW + 3 * 86400))) || fail "a run with one step detail unpublished must succeed: $out"
  assert_contains "$(<"$(lane)/2026-12-31.md")" "run detail(s) could not be read" "an unreadable run detail is named"
  assert_equals 0 "$(count_class step-regression 2026-12-31)" "the step classes are not judged on the details that were read"
  assert_equals 11 "$(jq '.findings | length' "$(lane)/2026-12-31.json")" "while every other class still is"
  assert_equals "$before" "$(cksum < "$(lane)/reported.json")" "and the step classes' earlier entries are kept"
  rm "$FAKEBIN/missing.run_gp3"
  out=$(run_engineer 2026-12-31 $((NOW + 3 * 86400))) || fail "the recovered rerun must succeed: $out"
  assert_contains "$out" "DIGEST 2026-12-31 0 " "the step findings are not new again once their details can be read"
  cp "$PAGES/runs_gate_fail" "$TMP_ROOT/recover/runs_gate_fail"
  python3 -I - "$PAGES/runs_gate_fail" "$NOW" <<'PY'
import datetime, json, sys
path, now = sys.argv[1], int(sys.argv[2]) + 3 * 86400
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
runs = [{"run_key": "gc%d" % i, "stage": "gate", "source": "pc-ci", "started_at": iso(now - 8 * 86400 - i * 3600), "wait_s": None, "result": "fail", "duration_s": 100}
        for i in range(500)]
json.dump({"runs": runs}, open(path, "w"))
PY
  out=$(run_engineer 2026-12-31 $((NOW + 3 * 86400))) || fail "a run with a capped gate listing must succeed: $out"
  assert_contains "$(<"$(lane)/2026-12-31.md")" "A gate run listing reached the 500-row cap, so step failures were not judged." "a capped listing is named"
  assert_equals 0 "$(count_class step-failure 2026-12-31)" "step failures are not judged on a capped denominator"
  assert_equals 12 "$(jq '.findings | length' "$(lane)/2026-12-31.json")" "while every other class still is"
  assert_equals "$before" "$(cksum < "$(lane)/reported.json")" "and the step-failure entries are kept"
  cp "$TMP_ROOT/recover/runs_gate_fail" "$PAGES/runs_gate_fail"
  printf '{"generated_at":"x","days":35,"stages":[],"tests":[],"collected":[],"storage":{"test_blob_bytes":0},"no_source":[]}' > "$PAGES/summary"
  out=$(run_engineer 2027-01-01 $((NOW + 4 * 86400))) || fail "a run with an empty summary must succeed: $out"
  assert_contains "$out" "the summary lists no stage with a run, so nothing was judged" "a summary with no stage is a gap too"
  assert_equals "$before" "$(cksum < "$(lane)/reported.json")" "and it clears no ledger entry the pages that were read still hold"
  pass "fm-officer engineer: an unreachable, unpublished or empty source is a coverage gap that keeps the ledger, and the next good read reports nothing as new"
}

# set_partial <pages> <stage:true|false|absent>...: sets prior28_partial (and prior28_first_at when true) on each stage's week_over_week.
set_partial() {
  local pages=$1; shift
  python3 -I - "$pages/summary" "$@" <<'INNER'
import json, sys
path = sys.argv[1]
doc = json.load(open(path))
for arg in sys.argv[2:]:
    stage, val = arg.split(":")
    for s in doc["stages"]:
        if s["stage"] == stage and s["week_over_week"]:
            s["week_over_week"].pop("prior28_partial", None)
            s["week_over_week"].pop("prior28_first_at", None)
            if val != "absent":
                s["week_over_week"]["prior28_partial"] = val == "true"
                if val == "true":
                    s["week_over_week"]["prior28_first_at"] = "2026-12-20T10:00:00.000Z"
json.dump(doc, open(path, "w"))
INNER
}

test_partial_prior_window_skips_regressions_and_is_a_coverage_gap() {
  local out md
  make_world partial loud
  out=$(run_engineer) || fail "the first run must succeed: $out"
  assert_equals "boat-admission,gate,release" "$(titles_of stage-regression)" "with every prior window complete, each stage regression is found"
  set_partial "$PAGES" gate:true boat-admission:false release:absent
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "a run with a partial prior window must succeed: $out"
  md=$(<"$(lane)/2026-12-29.md")
  assert_equals "boat-admission,release" "$(titles_of stage-regression 2026-12-29)" "a stage with a partial prior window raises no regression; a not-partial one and one with the field missing still do"
  assert_equals 0 "$(count_class step-regression 2026-12-29)" "while the gate's prior window is partial, no step-regression is raised on it"
  assert_equals "gate/test.infrastructure-3" "$(titles_of step-failure 2026-12-29)" "and the classes that do not use that window are unchanged"
  assert_contains "$md" "stage gate: prior window partial since 2026-12-20T10:00:00.000Z" "the partial stage is listed in the coverage section"
  assert_equals 0 "$(count_lines "stage boat-admission: prior window partial" "$(lane)/2026-12-29.md")" "a stage that is not partial is not listed"
  set_partial "$PAGES" gate:false
  out=$(run_engineer 2026-12-30 $((NOW + 2 * 86400))) || fail "the recovered run must succeed: $out"
  assert_equals "boat-admission,gate,release" "$(titles_of stage-regression 2026-12-30)" "once the window is complete the regression is found again"
  assert_equals "gate/test.infrastructure-3" "$(titles_of step-regression 2026-12-30)" "and so is the step regression"
  assert_contains "$out" "DIGEST 2026-12-30 0 " "the regressions reported before the partial window are not new again"
  pass "fm-officer engineer: a partial prior window skips the stage and step regressions and is named as a coverage gap (FLEET-1056)"
}

test_empty_prior_test_window_raises_no_new_entrant_and_is_a_coverage_gap() {
  local out md
  make_world emptytests loud
  out=$(run_engineer) || fail "the first run must succeed: $out"
  assert_equals "Pc.Tests.NewB new entrant,Pc.Tests.SlowA grew" "$(jq -r '[.findings[] | select(.class == "slow-test") | (.key | split("|")[1]) + " " + .evidence.reason] | sort | join(",")' "$(lane)/$DATE.json")" \
    "with a real prior window the new entrant and the grown test are found"
  python3 -I - "$PAGES" <<'INNER'
import json, os, sys
root = sys.argv[1]
recent = json.load(open(os.path.join(root, "tests_recent")))
# the 35-day listing holds only what the 7-day one holds: test history does not reach back before the last 7 days
json.dump({"slowest": [dict(t) for t in recent["slowest"]]}, open(os.path.join(root, "tests_base"), "w"))
INNER
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "a run with an empty prior test window must succeed: $out"
  md=$(<"$(lane)/2026-12-29.md")
  assert_equals 0 "$(count_class slow-test 2026-12-29)" "with nothing before the last 7 days, no test is a new entrant and none grew"
  assert_contains "$md" "slow tests: no test history before the last 7 days, so new entrants were not judged" "the empty prior window is a coverage gap"
  assert_contains "$out" "Coverage gap: engineer: slow tests: no test history before the last 7 days" "and is printed as a Coverage gap line"
  assert_contains "$out" "DIGEST 2026-12-29 0 " "the slow tests reported before the history gap are not new again"
  make_world emptytests2 loud
  out=$(run_engineer 2026-12-30 $((NOW + 2 * 86400))) || fail "the recovered run must succeed: $out"
  assert_equals 0 "$(count_lines "slow tests: no test history" "$(lane)/2026-12-30.md")" "once a prior window exists the gap is gone"
  pass "fm-officer engineer: an empty prior test window raises no new-entrant slow test and is a coverage gap"
}

test_partial_prior_test_window_raises_no_new_entrant_and_is_a_coverage_gap() {
  local out md
  make_world partialtests loud
  out=$(run_engineer) || fail "the first run must succeed: $out"
  assert_equals "Pc.Tests.NewB new entrant,Pc.Tests.SlowA grew" "$(jq -r '[.findings[] | select(.class == "slow-test") | (.key | split("|")[1]) + " " + .evidence.reason] | sort | join(",")' "$(lane)/$DATE.json")" \
    "with every prior window complete the new entrant and the grown test are found"
  set_partial "$PAGES" gate:true
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "a run with a partial gate prior window must succeed: $out"
  md=$(<"$(lane)/2026-12-29.md")
  assert_equals 0 "$(count_class slow-test 2026-12-29)" "while the test history before the last 7 days is partial, no test is judged a new entrant or grown"
  assert_contains "$md" "slow tests: prior window partial (stage gate since 2026-12-20T10:00:00.000Z), so new entrants were not judged" "the partial test window is a coverage gap"
  assert_contains "$out" "DIGEST 2026-12-29 0 " "the slow tests reported before the partial window are not new again"
  assert_equals 2 "$(count_class brittle-test 2026-12-29)" "brittle tests do not use the prior window and are still found"
  set_partial "$PAGES" gate:false
  out=$(run_engineer 2026-12-30 $((NOW + 2 * 86400))) || fail "the recovered run must succeed: $out"
  assert_equals 0 "$(count_lines "slow tests: prior window partial" "$(lane)/2026-12-30.md")" "once the window is complete the gap is gone"
  assert_equals 2 "$(count_class slow-test 2026-12-30)" "and the slow tests are judged again"
  pass "fm-officer engineer: a partial prior test window raises no new-entrant slow test and is a coverage gap"
}

# shape_nightly <pages> <full|young>: nightly-e2e fails 1 of 3 runs a day in the last 7 days. "full" has 3 runs a day before that too, none failed;
# "young" has only the 4 days before the recent window (its first run 10 days ago) and no week_over_week, as the app reports a stage it has just started to collect.
shape_nightly() {
  python3 -I - "$1/summary" "$2" "$NOW" <<'INNER'
import datetime, json, sys
path, shape, now = sys.argv[1], sys.argv[2], int(sys.argv[3])
day = lambda n: datetime.datetime.fromtimestamp(now - n * 86400, datetime.timezone.utc).strftime("%Y-%m-%d")
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
doc = json.load(open(path))
for s in doc["stages"]:
    if s["stage"] == "nightly-e2e":
        s["by_day"] = [{"day": day(n), "runs": 3, "p50_s": 100, "p90_s": 150, "failed": 1 if n < 7 else 0} for n in range(34, -1, -1) if shape == "full" or n < 11]
for c in doc["collected"]:
    if c["stage"] == "nightly-e2e":
        c["first"] = iso(now - (34 if shape == "full" else 10) * 86400)
json.dump(doc, open(path, "w"))
INNER
}

test_failure_rise_skips_a_partial_prior_window() {
  local out md
  make_world risepartial loud
  shape_nightly "$PAGES" full
  out=$(run_engineer) || fail "the first run must succeed: $out"
  assert_equals "gate,nightly-e2e" "$(titles_of failure-rise)" "with a full prior window a stage whose failures rose is a failure rise"
  shape_nightly "$PAGES" young
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "a run with a young stage must succeed: $out"
  assert_equals "gate" "$(titles_of failure-rise 2026-12-29)" "a stage with only 4 days before the recent window raises no failure rise, though its share rose"
  assert_contains "$(<"$(lane)/2026-12-29.md")" "stage nightly-e2e: prior window partial since" "and the gap is named"
  assert_contains "$(jq -r '.unread | join(",")' "$(lane)/2026-12-29.json")" "failure-rise" "and the class stays unread, so its earlier entry is kept"
  shape_nightly "$PAGES" full
  set_partial "$PAGES" gate:true
  out=$(run_engineer 2026-12-30 $((NOW + 2 * 86400))) || fail "a run with a flagged partial window must succeed: $out"
  assert_contains "$out" "DIGEST 2026-12-30 0 " "so the failure rise found again once the young window fills is not new again"
  md=$(<"$(lane)/2026-12-30.md")
  assert_equals "nightly-e2e" "$(titles_of failure-rise 2026-12-30)" "a stage the app flags prior28_partial raises no failure rise either"
  assert_contains "$md" "stage gate: prior window partial since 2026-12-20T10:00:00.000Z, so its stage regression and failure rise were not judged" "and its gap names the failure rise"
  assert_contains "$(jq -r '.unread | join(",")' "$(lane)/2026-12-30.json")" "failure-rise" "and the class stays unread, so an earlier entry is kept"
  set_partial "$PAGES" gate:false
  out=$(run_engineer 2026-12-31 $((NOW + 3 * 86400))) || fail "the recovered run must succeed: $out"
  assert_equals "gate,nightly-e2e" "$(titles_of failure-rise 2026-12-31)" "once the window is complete the failure rise is found again"
  pass "fm-officer engineer: a partial prior window (flagged by the app, or too young to hold a baseline) raises no failure rise and is named as a gap"
}

# boat_full <pages> <recent_failed> <prior_failed> <recent_refusals> <prior_refusals>: a boat-full stage with 2 runs a day over the whole summary
# (14 in the last 7 days, 28 in the 28 before them), failures spread over the last days of each window, and the refusals among them listed
# as error runs the way the runs listing shows a launcher refusal (result error, no lanes ran).
boat_full() {
  python3 -I - "$1" "$2" "$3" "$4" "$5" "$NOW" <<'INNER'
import datetime, json, os, sys
root, rf, pf, rr, pr, now = sys.argv[1], *map(int, sys.argv[2:])
day = lambda n: datetime.datetime.fromtimestamp(now - n * 86400, datetime.timezone.utc).strftime("%Y-%m-%d")
iso = lambda t: datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
days = [{"day": day(n), "runs": 2 if n < 7 else 1, "p50_s": 100, "p90_s": 150, "failed": 0} for n in range(34, -1, -1)]
for i in range(rf):
    days[-1 - i]["failed"] += 1
for i in range(pf):
    days[-8 - i]["failed"] += 1
doc = json.load(open(os.path.join(root, "summary")))
doc["stages"].append({"stage": "boat-full", "runs": 41, "p50_s": 2400, "p90_s": 2800, "failure_share": 0.3, "week_over_week": None, "wait_p50_s": None, "by_day": days})
doc["collected"].append({"stage": "boat-full", "runs": 41, "first": iso(now - 34 * 86400), "last": iso(now - 3600)})
json.dump(doc, open(os.path.join(root, "summary"), "w"))
def refusal(key, age, step):
    return {"run_key": key, "stage": "boat-full", "source": "boat", "started_at": iso(now - age * 86400), "finished_at": iso(now - age * 86400 + 120), "wait_s": None,
            "result": "error", "duration_s": 120, "detail": {"kind": "full", "failing_step": step}}
steps = ["pilot: sandbox or script did not finish (boat rc=2)", "pilot: sandbox or script did not finish (boat rc=1)", "PRECHECK-ERROR --lanes did not run: lint; need build in --lanes: lint"]
runs = [refusal("rr%d" % i, 1 + i * 0.5, steps[i % 3]) for i in range(rr)] + [refusal("pr%d" % i, 9 + i * 2, steps[i % 3]) for i in range(pr)]
# an error run whose lanes ran is a failure, not a refusal
runs.append({**refusal("tool", 2.2, "script-suites(ERROR)"), "detail": {"kind": "full", "failing_step": "script-suites(ERROR)", "lanes_peak_mib": {"build": 7000, "script-suites": 2200}}})
json.dump({"runs": runs}, open(os.path.join(root, "runs_boat-full"), "w"))
INNER
}

test_boat_full_launcher_refusals_are_not_failures() {
  local out json
  make_world refusals quiet
  boat_full "$PAGES" 7 6 2 3
  out=$(run_engineer) || fail "the run must succeed: $out"
  json="$(lane)/$DATE.json"
  assert_equals "boat-full" "$(titles_of failure-rise)" "5 of the 13 failed runs are launcher refusals; the other 8 still raise a failure rise"
  assert_equals "12 5 2 25 3 3" "$(jq -r '.findings[] | select(.class == "failure-rise") | .evidence | [.runs_last7, (.failure_share_last7 * .runs_last7 | round), .launcher_refusals_last7, .runs_prior, (.failure_share_prior * .runs_prior | round), .launcher_refusals_prior] | map(floor) | join(" ")' "$json")" \
    "the counted runs leave the refusals out (12 runs with 5 failed, 25 with 3) and the refusals are reported as their own figures (2 and 3)"
  assert_contains "$(jq -r '.notes | join("\n")' "$json")" "boat-full: 5 launcher refusals" "the digest notes report the refusals separately, with their count"
  assert_contains "$(jq -r '.findings[] | select(.class == "failure-rise") | .line' "$json")" "5 launcher refusals left out" "and so does the finding's line"
  boat_full "$PAGES" 7 6 5 0
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "the second run must succeed: $out"
  assert_equals 0 "$(count_class failure-rise 2026-12-29)" "when the refusals explain the rise (7 failed runs, 5 of them refusals, 2 counted) no failure rise is raised"
  assert_contains "$(jq -r '.notes | join("\n")' "$(lane)/2026-12-29.json")" "boat-full: 5 launcher refusals" "but the refusals are still reported"
  pass "fm-officer engineer: a boat-full run whose lanes never ran is a launcher refusal, left out of the failure share and reported on its own"
}

test_unreadable_refusal_listing_judges_no_boat_full_failure_rise() {
  local out json
  make_world refusalsgone quiet
  boat_full "$PAGES" 7 6 2 3
  out=$(run_engineer) || fail "the first run must succeed: $out"
  assert_equals "boat-full" "$(titles_of failure-rise)" "with the error runs listed the boat-full failure rise is found"
  : > "$FAKEBIN/missing.runs_boat-full"
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "a run without the error-run listing must succeed: $out"
  json="$(lane)/2026-12-29.json"
  assert_equals 0 "$(count_class failure-rise 2026-12-29)" "a stage whose refusals cannot be listed is not judged on the counts that include them"
  assert_contains "$(jq -r '.unread | join(",")' "$json")" "failure-rise" "the class is unread, so the earlier entry is kept"
  assert_contains "$out" "runs?stage=boat-full" "and the unreadable listing is a coverage gap"
  rm -f "$FAKEBIN/missing.runs_boat-full"
  out=$(run_engineer 2026-12-30 "$NOW") || fail "the recovered run must succeed: $out"
  assert_equals "boat-full" "$(titles_of failure-rise 2026-12-30)" "once the listing is readable the finding is back"
  assert_contains "$out" "DIGEST 2026-12-30 0 " "and it is not new again"
  pass "fm-officer engineer: an unreadable boat-full error-run listing is a gap that keeps the ledger (never an empty list of refusals)"
}

test_rerun_writes_identical_bytes() {
  local first second
  make_world rerun loud
  run_engineer >/dev/null || fail "first run must succeed"
  first=$(cd "$(lane)" && cksum "$DATE.json" "$DATE.md" reported.json)
  run_engineer >/dev/null || fail "rerun must succeed"
  second=$(cd "$(lane)" && cksum "$DATE.json" "$DATE.md" reported.json)
  assert_equals "$first" "$second" "a rerun of a date on unchanged pages writes identical bytes"
  pass "fm-officer engineer: a rerun is byte-identical"
}

test_rubric_thresholds_and_bad_values() {
  local rubric out
  make_world rubric loud
  rubric="$TMP_ROOT/rubric/rubric.md"
  sed -e 's/^- stage-regression-pct: 15$/- stage-regression-pct: 50/' -e 's/^- slow-test-new-ms: 2000$/- slow-test-new-ms: banana/' "$ROOT/docs/officers/engineer-rubric.md" > "$rubric"
  sed -i.bak "s|; model: none;|; rubric: $rubric; model: none;|" "$HOME_DIR/data/officers.md"
  out=$(run_engineer) || fail "a run with an edited rubric must succeed: $out"
  assert_equals "" "$(titles_of stage-regression)" "a 50% regression threshold admits none of the 20%, 38% and 33% regressions"
  assert_contains "$out" "slow-test-new-ms is not a positive number; the starting value 2000 stands" "a bad threshold is named and the starting value stays"
  assert_equals 2 "$(count_class slow-test)" "so the new entrant is still found at 2000 ms"
  pass "fm-officer engineer: thresholds come from the rubric, and a bad value keeps the starting value and says so"
}

test_registry_line_is_checked() {
  make_world registry quiet
  assert_equals "" "$(FM_HOME="$HOME_DIR" "$OFFICER" ensure | grep -v 'watcher check is not registered' || true)" "a well-formed engineer line has no problem beyond its unregistered check"
  sed -i.bak 's|; app: https://app.test||' "$HOME_DIR/data/officers.md"
  assert_contains "$(FM_HOME="$HOME_DIR" "$OFFICER" ensure)" "an engineer officer needs app: <https URL of the fleet app>" "an engineer line without app is refused"
  sed -i.bak 's|; cadence|; app: https://app.test; writes: corrections; cadence|' "$HOME_DIR/data/officers.md"
  assert_contains "$(FM_HOME="$HOME_DIR" "$OFFICER" ensure)" "writes must be linear or none" "a writes value the contract does not have is refused"
  pass "fm-officer engineer: the registry line needs the app and a contract writes value"
}

# linear_world <name> [fields]: the loud world with writes: linear through the fake.
linear_world() {
  make_world "$1" loud "; writes: linear; jev: /nonexistent/jev.py${2:-}"
}

test_findings_are_routed_bundled_and_filed_once() {
  local log dir json
  linear_world filed
  dir=$FAKE_LINEAR_DIR
  log=$dir/log
  json="$(lane)/$DATE.json"
  run_engineer >/dev/null || fail "a writing run must succeed"
  assert_equals 5 "$(count_lines '^issue create .*--verify' "$log")" "at most max-creates (5) bundles: the loud world has seven (PC timing, reliability, test health, coverage and production deploy; FLEET timing and queue wait)"
  assert_contains "$(grep '^issue create .*--verify' "$log")" "--title Automated findings: pipeline timing (engine room)" "a bundle is titled by area and source family"
  assert_equals 1 "$(count_lines '^issue create .*--team FLEET .*--label Improvement --verify' "$log")" "fleet tooling files in team FLEET with the Type label alone"
  assert_equals 1 "$(jq '[.not_filed[] | select(contains("max-creates"))] | length' "$json")" "the bundle the cap left (FLEET queue wait) is named in the digest"
  assert_equals 0 "$(count_lines '^issue create .*--team FLEET .*--label agent' "$log")" "and no Source label"
  assert_contains "$(grep '^issue create .*--team PC .*--verify' "$log" | head -n 1)" "--label Improvement --label agent --label ci-cd" "a PropertyCompass2 bundle has Type, Source agent and area ci-cd"
  assert_equals 5 "$(count_lines '^engineer-fp:' "$dir/bodies")" "every body carries its bundle's engineer-fp marker"
  assert_contains "$(<"$dir/bodies")" "- [ ] engineer-fp:" "and one checklist line per finding"
  assert_equals 0 "$(count_lines 'Pc.Tests.StableC\|Pc.Tests.FastD\|RareE' "$dir/bodies")" "findings under a threshold are never filed"
  assert_equals 1 "$(jq '.asks_for_lee | length' "$json")" "the production release finding is one keyed hold"
  assert_equals "engineer-holds-$DATE" "$(jq -r '.asks_for_lee[0].key' "$json")" "named engineer-holds-<date>"
  assert_equals production-actions "$(jq -r '.held[0].class' "$json")" "held as the contract's production-actions class"
  assert_equals "failure-rise" "$(jq -r '[.start_requests[].source] | join(",")' "$json")" "the high PropertyCompass2 reliability bundle starts; the held timing bundle and the medium ones do not"
  pass "fm-officer engineer: findings are routed to FLEET or PC, bundled by area, held when they name the production deploy path, and started"
}

test_second_day_files_nothing_new() {
  local log fp1 fp2
  linear_world dup
  log=$FAKE_LINEAR_DIR/log
  run_engineer >/dev/null || fail "first run must succeed"
  fp1=$(jq -r '[.findings[].fingerprint] | sort | join(",")' "$(lane)/$DATE.json")
  run_engineer >/dev/null || fail "a same-day rerun must succeed"
  assert_equals 5 "$(count_lines '^issue create .*--verify' "$log")" "a rerun files nothing more"
  run_engineer 2026-12-29 $((NOW + 86400)) >/dev/null || fail "the next day's run must succeed"
  fp2=$(jq -r '[.findings[].fingerprint] | sort | join(",")' "$(lane)/2026-12-29.json")
  assert_equals "$fp1" "$fp2" "a recurring finding keeps the same fingerprint the next day (it hashes the class and subject, not the date)"
  assert_equals 7 "$(count_lines '^issue create .*--verify' "$log")" "so the next day creates only the two bundles the cap left, and no second item for any finding"
  assert_equals 2 "$(count_lines '^issue create .*--team FLEET .*--verify' "$log")" "both FLEET bundles are filed by then"
  assert_contains "$(grep '^issue create .*--verify' "$log")" "--title Automated findings: production deploy (engine room)" "a release finding has its own bundle, so its hold cannot stop the timing bundle"
  assert_equals 0 "$(jq '[.held[] | select(.title | test("Stage (gate|boat-admission)"))] | length' "$(lane)/2026-12-29.json")" "and no gate or boat finding is held"
  assert_equals 0 "$(count_lines '^COMMENT' "$FAKE_LINEAR_DIR/comments")" "and a bundle gets no per-finding comment"
  assert_equals true "$(jq '[.findings[] | select(.linear.found >= 2)] | length > 0' "$(lane)/2026-12-29.json")" "while each finding's found count rises"
  pass "fm-officer engineer: a finding that recurs is the same fingerprint, files no second item and raises its found count"
}

# What an outage preserves with writes: linear: the Linear ledger, the bundle state and the found counts, byte for byte, and
# makes no Linear call, so the run after it neither refiles nor loses anything.
test_outage_with_writes_keeps_linear_state_and_makes_no_call() {
  local before calls out
  linear_world outage
  run_engineer >/dev/null || fail "the first run must succeed"
  before=$(cd "$(lane)" && cksum filed-fingerprints.json bundles.json found.json reported.json)
  calls=$(wc -l < "$FAKE_LINEAR_DIR/log")
  touch "$FAKEBIN/unreachable"
  out=$(run_engineer 2026-12-29 $((NOW + 86400))) || fail "an outage run must succeed: $out"
  assert_contains "$out" "Coverage gap: engineer: the summary is unreachable" "the outage is named"
  assert_equals "$calls" "$(wc -l < "$FAKE_LINEAR_DIR/log")" "a run that read nothing makes no Linear call"
  assert_equals "$before" "$(cd "$(lane)" && cksum filed-fingerprints.json bundles.json found.json reported.json)" "the ledger, bundles, found counts and reported-once ledger are untouched"
  assert_equals 0 "$(jq '.start_requests | length' "$(lane)/2026-12-29.json")" "and nothing starts"
  rm "$FAKEBIN/unreachable"
  out=$(run_engineer 2026-12-30 $((NOW + 2 * 86400))) || fail "the recovered run must succeed: $out"
  assert_contains "$out" "DIGEST 2026-12-30 0 " "after recovery nothing is reported as new"
  assert_equals 7 "$(count_lines '^issue create .*--verify' "$FAKE_LINEAR_DIR/log")" "and the recovered run files only the two bundles the cap had left, none twice"
  pass "fm-officer engineer: an outage with writes: linear leaves the Linear ledger and bundle state exactly as they were and makes no call"
}

test_digest_only_files_and_starts_nothing() {
  local json
  make_world digestonly loud "; writes: none"
  run_engineer >/dev/null || fail "a digest-only run must succeed"
  json="$(lane)/$DATE.json"
  assert_equals none "$(jq -r .writes "$json")" "the registry's writes value is carried"
  assert_equals 0 "$(jq '.start_requests | length' "$json")" "no start request is made"
  assert_equals 0 "$(jq '.asks_for_lee | length' "$json")" "and no hold is put to Lee for a finding that was never filed"
  assert_equals 0 "$(jq '.held | length' "$json")" "or recorded"
  assert_equals 13 "$(jq '.findings | length' "$json")" "while the digest still lists every finding, the production one included"
  assert_absent "$FAKE_LINEAR_DIR/log" "and Linear is never called"
  assert_absent "$(lane)/bundles.json" "and no bundle state is kept"
  pass "fm-officer engineer: writes: none is digest-only"
}

test_every_class_is_found
test_quiet_world_raises_nothing_and_gaps_are_not_findings
test_reads_are_get_only_and_stay_under_engine_room
test_unreachable_or_stale_input_keeps_the_ledger_and_recovers
test_partial_prior_window_skips_regressions_and_is_a_coverage_gap
test_empty_prior_test_window_raises_no_new_entrant_and_is_a_coverage_gap
test_partial_prior_test_window_raises_no_new_entrant_and_is_a_coverage_gap
test_failure_rise_skips_a_partial_prior_window
test_boat_full_launcher_refusals_are_not_failures
test_unreadable_refusal_listing_judges_no_boat_full_failure_rise
test_rerun_writes_identical_bytes
test_rubric_thresholds_and_bad_values
test_registry_line_is_checked
test_findings_are_routed_bundled_and_filed_once
test_second_day_files_nothing_new
test_outage_with_writes_keeps_linear_state_and_makes_no_call
test_digest_only_files_and_starts_nothing
