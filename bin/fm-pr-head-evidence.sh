#!/usr/bin/env bash
# fm-pr-head-evidence.sh - refuse a GitHub pull request whose comments carry no
# evidence for its exact live head.
#
# Usage:
#   fm-pr-head-evidence.sh [--receipt <tag> <mode>] [--marker <text>] <pr-url> <head>
#
# Meant to be called from a project's ready-evidence command set
# (config/ready-evidence/<name>, bin/fm-dod-lib.sh owns how that runs), which
# passes the PR URL and the named head as $1 and $2 and exports FM_BIN, the
# running home's bin directory. Registration runs that set before
# bin/fm-pr-check.sh hands a PR to its merger home, so a refusal here records
# a ready_evidence fail, records no pr=, and hands nothing off. In a home with
# config/pr-register-scan, each watcher scan sweep runs it again until the
# evidence lands; elsewhere, register the PR again once it has.
#
# Checks, each refusing with one line that names the missing evidence and head:
#   - The PR's live head, read from the forge, equals <head>.
#   - --receipt <tag> <mode>: among the PR comments, the last JSON object that
#     follows "<tag> " and whose "mode" is <mode> has a "head" equal to <head>.
#     Each receipt is parsed with a JSON decoder, because a receipt may nest
#     lists or objects that a pattern match would cut short.
#   - --marker <text>: some comment line contains <text> and <head>.
# Comment authors are not checked: this stops a handoff that lacks evidence,
# and the merger home still runs its own merge-time checks.
# At least one of --receipt and --marker is required. A forge read that fails
# refuses with its own line; it is never read as "no evidence" or as a pass.
# Exits 0 when every requested check passes, 1 on a refusal, 2 on bad usage.
#
# Example, for PropertyCompass2's admission receipt and review marker:
#   "$FM_BIN/fm-pr-head-evidence.sh" --receipt pc-pre-handoff:v1 admission \
#     --marker review-evidence "$1" "$2"
set -u

usage() {
  printf '%s\n' 'usage: fm-pr-head-evidence.sh [--receipt <tag> <mode>] [--marker <text>] <pr-url> <head>' >&2
  exit 2
}

tag='' mode='' marker=''
while [ "$#" -gt 0 ]; do
  case "$1" in
    --receipt) [ "$#" -ge 3 ] && [ -n "$2" ] && [ -n "$3" ] || usage; tag=$2 mode=$3; shift 3 ;;
    --marker) [ "$#" -ge 2 ] && [ -n "$2" ] || usage; marker=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) usage ;;
    *) break ;;
  esac
done
[ "$#" -eq 2 ] || usage
url=$1 head=$2
[ -n "$tag" ] || [ -n "$marker" ] || usage
[[ $head =~ ^[0-9a-f]{40}$ ]] || { printf 'refused: %s has no full commit head to check (got %s)\n' "$url" "${head:-nothing}"; exit 1; }
[[ $url =~ ^https://([A-Za-z0-9.-]+)/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/pull/([0-9]+)$ ]] \
  || { printf 'refused: %s is not a GitHub pull request URL\n' "$url"; exit 1; }
host=${BASH_REMATCH[1]} repo="${BASH_REMATCH[2]}/${BASH_REMATCH[3]}" number=${BASH_REMATCH[4]}
[ "$host" = github.com ] || export GH_HOST="$host"
short=${head:0:10}

pr_json=$(gh api "repos/$repo/pulls/$number" 2>/dev/null) \
  || { printf 'refused: could not read the live head of %s from the forge\n' "$url"; exit 1; }
live=$(printf '%s' "$pr_json" | python3 -I -c 'import json, sys
d = json.load(sys.stdin)
print(d["head"]["sha"])' 2>/dev/null) \
  || { printf 'refused: could not read the live head of %s from the forge\n' "$url"; exit 1; }
[ "$live" = "$head" ] \
  || { printf 'refused: %s live head %s is not the named head %s\n' "$url" "${live:0:10}" "$short"; exit 1; }

comments=$(gh api "repos/$repo/issues/$number/comments?per_page=100" --paginate --slurp 2>/dev/null) \
  || { printf 'refused: could not read the comments of %s from the forge\n' "$url"; exit 1; }

# Prints the missing evidence as one line, empty when none is missing; exit 3
# means the comment JSON itself could not be read.
missing=$(printf '%s' "$comments" | python3 -I -c '
import json, sys
tag, mode, marker, head, short = sys.argv[1:6]
try:
    pages = json.load(sys.stdin)
    bodies = [c.get("body") or "" for page in pages for c in page]
except (ValueError, TypeError, AttributeError):
    sys.exit(3)
text = "\n".join(bodies)
missing = []
if tag:
    dec = json.JSONDecoder()
    needle = tag + " "
    last = ""
    i = 0
    while (i := text.find(needle, i)) != -1:
        i += len(needle)
        try:
            d, _ = dec.raw_decode(text[i:])
        except ValueError:
            continue
        if isinstance(d, dict) and d.get("mode") == mode and isinstance(d.get("head"), str):
            last = d["head"]
    if last != head:
        seen = last[:10] if last else "none"
        missing.append(f"no {mode} receipt ({tag}) at head {short} (the last one is at {seen})")
if marker and not any(marker in line and head in line for line in text.splitlines()):
    missing.append(f"no {marker} marker at head {short}")
print("; ".join(missing))
' "$tag" "$mode" "$marker" "$head" "$short")
rc=$?
[ "$rc" -eq 0 ] || { printf 'refused: could not read the comments of %s from the forge\n' "$url"; exit 1; }
if [ -n "$missing" ]; then
  printf 'refused: %s has %s\n' "$url" "$missing"
  exit 1
fi
exit 0
