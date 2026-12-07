#!/usr/bin/env bash
# Regression eval for the friction officer's event classifier (bin/fm-officer-friction.py): the labelled cases in
# tests/friction-classifier-eval/cases.jsonl run through the officer's own per-event decision functions, graded by an
# exact class label, offline and without a model. The held-out test split must not score below the pinned floor,
# and the case file must hold only scrubbed excerpts. Cases, labelling and scrubbing: tests/friction-classifier-eval/run.py.
set -u
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
EVAL="$ROOT/tests/friction-classifier-eval"
# The baseline test-split accuracy was 45/61 = 0.738 when the eval was built; raise the floor when the classifier improves.
FLOOR=0.737

test_test_split_meets_pinned_floor() {
  local out
  out=$(python3 -I "$EVAL/run.py" --min-test "$FLOOR" 2>&1) || fail "test split below the pinned floor: $out"
  assert_contains "$out" "test  accuracy" "the run reports the test split"
  pass "friction classifier eval: test split meets the pinned floor"
}

test_eval_separates_good_from_constant_answers() {
  local out
  out=$(python3 -I "$EVAL/run.py" 2>&1) || fail "eval run failed: $out"
  python3 -I - "$out" <<'PY' || fail "the officer does not beat a constant answer by a wide margin"
import re, sys
out = sys.argv[1]
acc = float(re.search(r"^all\s+accuracy \d+/\d+ = ([0-9.]+)", out, re.M).group(1))
null = float(re.search(r"null \(always .*?\) accuracy ([0-9.]+)", out).group(1))
sys.exit(0 if acc - null >= 0.25 else 1)
PY
  pass "friction classifier eval: the officer beats a constant answer"
}

test_cases_are_scrubbed_and_balanced() {
  python3 -I - "$EVAL/cases.jsonl" <<'PY' || fail "cases.jsonl breaks its scrubbing or balance contract"
import collections, json, re, sys
cases = [json.loads(line) for line in open(sys.argv[1], encoding="utf-8") if line.strip()]
bad = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+|\b\d{1,3}(?:\.\d{1,3}){3}\b|op://[\w-]|https?://|\b[0-9a-f]{10,}\b")
for c in cases:
    assert len(c["text"]) <= 140, c["id"]
    assert not bad.search(c["text"]), "unscrubbed text in " + c["id"]
    assert c["split"] in ("train", "test") and c["label"], c["id"]
ids = [c["id"] for c in cases]
assert len(ids) == len(set(ids))
sides = collections.Counter(c["split"] for c in cases)
assert min(sides.values()) >= 50, sides
for split in ("train", "test"):
    assert any(c["split"] == split and c["label"] == "noise" for c in cases), "no noise case in " + split
PY
  pass "friction classifier eval: cases are scrubbed and both splits hold noise cases"
}

test_split_is_reproducible() {
  local out
  out=$(python3 -I "$EVAL/split.py" --check 2>&1) || fail "cases.jsonl does not hold split.py's split: $out"
  pass "friction classifier eval: the stored split is the one split.py draws"
}

fm_test_run test_test_split_meets_pinned_floor test_eval_separates_good_from_constant_answers test_cases_are_scrubbed_and_balanced test_split_is_reproducible
