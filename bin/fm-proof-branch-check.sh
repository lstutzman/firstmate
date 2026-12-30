#!/usr/bin/env bash
# fm-proof-branch-check.sh - warn when a worker pushes a proof branch that is
# not named scratch/<task>-<what>.
#
# Usage:
#   fm-proof-branch-check.sh pre-push <remote> <url>
#       Git pre-push mode: reads "<local-ref> <local-oid> <remote-ref>
#       <remote-oid>" lines on stdin. The pre-push wrapper that
#       bin/fm-git-strip-ai-trailers.sh installs for a fleet launch
#       (install --proof-branch-check) runs this before chaining on.
#   fm-proof-branch-check.sh name <branch>
#       Print the scratch/ name for <branch> and exit 1 when <branch> looks like
#       a proof branch outside scratch/; print nothing and exit 0 otherwise.
#
# WHY. The fleet rules (section 6) let any session delete a scratch/* proof
# branch once its PR is merged, with no ask to the captain. A proof branch
# pushed under another name (feature/pc-8005-slice2-revertcheck) is outside that
# grant, so cleaning it up costs a captain ask. The scratch/ name stops that
# before the push, instead of at a later deletion request.
#
# A branch looks like a proof branch when a name token is revertcheck,
# revert-check, mutant(s), probe(s) or load-repro, where a token is bounded by
# '/', '-', '_' or '.' or the ends of the name. Branches under scratch/ never match.
#
# The check only warns and always exits 0: a legitimate branch can contain one
# of those words (feature/probe-endpoint), and a refusal cannot be bypassed by a
# worker. The warning goes to stderr, where git shows it beside the push output.
set -u

# proof_branch_suggestion <branch>: print scratch/<rest> when the branch looks
# like a proof branch outside scratch/; return 1 when it does.
proof_branch_suggestion() {
  local branch=$1 lower rest
  case "$branch" in scratch/*) return 0 ;; esac
  lower=$(printf '%s' "$branch" | tr '[:upper:]' '[:lower:]')
  if [[ $lower =~ (^|[/_.-])(revert-?check|mutants?|probes?|load-?repro)($|[/_.-]) ]]; then
    rest=${branch##*/}
    printf 'scratch/%s\n' "$rest"
    return 1
  fi
  return 0
}

pre_push() {
  local _local_ref _local_oid remote_ref _remote_oid branch suggestion
  while read -r _local_ref _local_oid remote_ref _remote_oid; do
    case "$remote_ref" in refs/heads/*) ;; *) continue ;; esac
    # A branch delete pushes the all-zero id; deleting needs no new name.
    case "$_local_oid" in *[!0]*) ;; *) continue ;; esac
    branch=${remote_ref#refs/heads/}
    suggestion=$(proof_branch_suggestion "$branch") && continue
    printf 'fm-proof-branch-check: warning: %s looks like a proof branch (revert check, mutant, probe or load repro) but is not named scratch/<task>-<what>.\n' "$branch" >&2
    printf '  Push it as %s instead, and never open a PR from it: the fleet rules let any session delete a scratch/* proof branch without asking the captain.\n' "$suggestion" >&2
    printf '  If this branch is real work that happens to contain one of those words, ignore this warning.\n' >&2
  done
  return 0
}

case "${1:-}" in
  pre-push) pre_push ;;
  name)
    [ "$#" -eq 2 ] || { echo "usage: fm-proof-branch-check.sh name <branch>" >&2; exit 2; }
    proof_branch_suggestion "$2"
    ;;
  *)
    echo "usage: fm-proof-branch-check.sh pre-push <remote> <url> | name <branch>" >&2
    exit 2
    ;;
esac
