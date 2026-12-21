# Friction classifier eval: hillclimb results

These are the results of the hillclimb over the friction officer's classifier rules, measured on the stratified split that `split.py` draws.
They supersede every earlier number.
The first commit's numbers (test 44/62 = 0.710, and v3+v4 at 0.774) were measured on the old unbalanced split, so they no longer apply.

## Method

Each round changed only the rules in `bin/fm-officer-friction.py`, applied to a scratch copy of the branch head.
The baseline and the rounds below used the earlier split of 123 cases: train held 62 cases and test held 61.
FLEET-771 added seven cases and reran `split.py`, which redrew the split to 65 train and 65 test cases, so the CI floor below does not compare directly with those numbers.
The grader is an exact class match, with 95% Wilson intervals and a paired two-sided sign test on the test split.
The keep rule keeps a rules change only if held-out accuracy rises beyond noise and no test case regresses.

## Baseline

On the earlier split, with the rules unchanged, train scores 46/62 = 0.742 (95% CI 0.621-0.834) and test scores 45/61 = 0.738 (95% CI 0.616-0.832).

## Rounds

| Round | Change | Train | Test | Test flips vs baseline (fixed/regressed) | Verdict |
|---|---|---|---|---|---|
| v1 | Gate-edit vocabulary, including "gate file" | 47/62 = 0.758 | 47/61 = 0.770 | 3/1, p = 0.625 | Reverted: one test case regressed. |
| v2 | Gate-edit vocabulary, without "gate file" | 47/62 = 0.758 | 46/61 = 0.754 | 1/0, p = 1.000 | Reverted: the gain is within noise. |
| v3 | Decision rule ("needs your decision", a trailing "?") | 49/62 = 0.790 | 47/61 = 0.770 | 2/0, p = 0.500 | Not kept: the gain is within noise. |
| v4 | Approval rule ("Lee's qualifier word") | 49/62 = 0.790 | 45/61 = 0.738 | 0/0 | Reverted: train rose, test stayed flat. |
| v3+v4 | Both | 52/62 = 0.839 | 47/61 = 0.770 (0.651-0.858) | 2/0, p = 0.500 | Not kept: the intervals overlap. |
| v5 | Scope rule, a bare "key" near a 403 (on top of v3+v4) | 53/62 = 0.855 | 47/61 = 0.770 | 2/0, p = 0.500 | Reverted: train rose, test stayed flat. |

## Verdict

No rules change raises held-out accuracy beyond noise: the best round fixes 2 test cases, with p = 0.5 and overlapping intervals.
The rules in `bin/fm-officer-friction.py` therefore stay unchanged, and only the eval ships.

## CI floor

`tests/fm-friction-classifier-eval.test.sh` fails when test accuracy drops below 0.78. That floor pins 51/65 = 0.785 on the redrawn split, after FLEET-771 added seven cases and the rule fixes that pass them.
