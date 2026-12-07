#!/usr/bin/env python3
"""Assign the train/test split of cases.jsonl: a seeded draw, stratified by case kind.

Within each kind (agent-hit, status-wait, card-only) the cases, in id order, are shuffled with a fixed seed and the
first half goes to train. A kind with an odd count gives its extra case to whichever split is smaller so far, train
on a tie, so each kind splits within one case of 50/50 and the totals stay within one case too.

Usage: split.py [--check]
Without --check, rewrite the split field of cases.jsonl in place. With --check, exit 1 when cases.jsonl does not hold
the split this script draws.
"""
import collections
import json
import os
import random
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CASES = os.path.join(HERE, "cases.jsonl")
SEED = 20261207
KINDS = ("agent-hit", "status-wait", "card-only")


def assign(cases):
    rng = random.Random(SEED)
    by_kind = collections.defaultdict(list)
    for c in sorted(cases, key=lambda c: c["id"]):
        by_kind[c["kind"]].append(c["id"])
    unknown = set(by_kind) - set(KINDS)
    if unknown:
        raise SystemExit("unknown case kind: %s" % ", ".join(sorted(unknown)))
    split, sizes = {}, collections.Counter()
    for kind in KINDS:
        ids = by_kind[kind]
        rng.shuffle(ids)
        half = len(ids) // 2
        if len(ids) % 2:
            half += 1 if sizes["train"] <= sizes["test"] else 0
        for rank, cid in enumerate(ids):
            split[cid] = "train" if rank < half else "test"
            sizes[split[cid]] += 1
    return split


def main(argv):
    with open(CASES, encoding="utf-8") as fh:
        cases = [json.loads(line) for line in fh if line.strip()]
    split = assign(cases)
    if argv == ["--check"]:
        wrong = [c["id"] for c in cases if c["split"] != split[c["id"]]]
        if wrong:
            print("split differs from split.py for: %s" % " ".join(wrong))
            return 1
        return 0
    if argv:
        print("usage: split.py [--check]", file=sys.stderr)
        return 2
    with open(CASES, "w", encoding="utf-8") as fh:
        for c in cases:
            c["split"] = split[c["id"]]
            fh.write(json.dumps(c, sort_keys=True) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
