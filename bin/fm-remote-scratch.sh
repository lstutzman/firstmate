#!/usr/bin/env bash
# Clear or list a task's scratch folder on other hosts (FLEET-727).
#
# A task whose builds and tests run on a gate host over ssh (for example Deep
# Thought) leaves ~/fm-scratch/<task-id> there. bin/fm-teardown.sh clears only
# this host's copy, so the remote one used to stay forever.
#
# Usage:
#   fm-remote-scratch.sh clear <task-id> [--host <host>]...
#   fm-remote-scratch.sh sweep [--host <host>]
#
# clear   Clears ~/fm-scratch/<task-id> on each host. Hosts come from --host
#         (repeatable) or, without it, from config/remote-scratch-hosts: one
#         ssh host or alias per line, blank lines and # comments ignored. With
#         neither, it does nothing. bin/fm-teardown.sh runs it after its own
#         local scratch step. It always exits 0: an unreachable host, a kept
#         folder or a failed removal is reported on stderr, never a failure.
# sweep   Lists, and deletes nothing: the folders under ~/fm-scratch on one host
#         (default deepthought) whose name is a task id this home owns (a
#         data/<name>/ directory) and has closed (no state/<name>.meta), each
#         with its size and the guard's verdict. A folder of an open task, and
#         every name this home does not own, is skipped. Its owner clears a
#         "clearable" row with: fm-remote-scratch.sh clear <name> --host <host>
#
# The guard matches teardown's local one (scratch_repo_holds_work in
# bin/fm-teardown.sh). The remote copy is a small script piped to
# `ssh -o BatchMode=yes bash -s`, so the host needs only bash and git. It
# touches only the one direct child of ~/fm-scratch named exactly <task-id>:
# it refuses a name that has a slash, starts with a dot or is empty, a symlink,
# and a folder that does not resolve inside ~/fm-scratch. It keeps the folder,
# and says why, when any git repository under it has uncommitted, untracked,
# unpushed (commits on no remote) or stashed work, when git or find cannot read
# it, or when a file in it belongs to another user (root-owned files cannot be
# removed, so nothing is half-deleted). Hosts are probed at teardown rather
# than recorded per task because overflow and gate-host-steer live outside
# this repository; probing also covers tasks that ran before this existed.
# FM_SSH_BIN overrides the ssh program; FM_SSH_CONNECT_TIMEOUT (default 10 s)
# bounds a connect; FM_REMOTE_SCRATCH_BOUND (default 900 s) bounds a clear.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
DATA="${FM_DATA_OVERRIDE:-$FM_HOME/data}"
CONFIG="${FM_CONFIG_OVERRIDE:-$FM_HOME/config}"
SSH_BIN=${FM_SSH_BIN:-ssh}
CONNECT_TIMEOUT=${FM_SSH_CONNECT_TIMEOUT:-10}
CLEAR_BOUND=${FM_REMOTE_SCRATCH_BOUND:-900}
READ_BOUND=120
case "$CONNECT_TIMEOUT" in ''|*[!0-9]*) CONNECT_TIMEOUT=10 ;; esac
case "$CLEAR_BOUND" in ''|*[!0-9]*) CLEAR_BOUND=900 ;; esac

# shellcheck source=bin/fm-timeout-lib.sh
. "$SCRIPT_DIR/fm-timeout-lib.sh"

usage() { sed -n '2,/^set -u/p' "${BASH_SOURCE[0]}" | sed '$d' | sed 's/^# \{0,1\}//'; }

# The script sent to the host: bash -s -- <mode> [<name>]. Modes: list (one
# folder name per line), check <name> and clear <name> (one result line,
# status TAB detail TAB size-in-KiB). Everything stays under $HOME/fm-scratch.
remote_payload() {
  cat <<'REMOTE'
mode=${1:-}
name=${2:-}
root=$HOME/fm-scratch

holds_work() {  # <work-tree>; any git failure counts as work
  local out
  out=$(git -c core.fsmonitor=false -C "$1" status --porcelain --untracked-files=all 2>/dev/null) || return 0
  [ -z "$out" ] || return 0
  if git -c core.fsmonitor=false -C "$1" rev-parse -q --verify HEAD >/dev/null 2>&1; then
    out=$(git -c core.fsmonitor=false -C "$1" log --oneline HEAD --branches --not --remotes 2>/dev/null) || return 0
  else
    out=$(git -c core.fsmonitor=false -C "$1" log --oneline --branches --not --remotes 2>/dev/null) || return 0
  fi
  [ -z "$out" ] || return 0
  out=$(git -c core.fsmonitor=false -C "$1" stash list 2>/dev/null) || return 0
  [ -n "$out" ]
}

emit() {  # <status> <detail> [<size-kib>]
  printf '%s\t%s\t%s\n' "$1" "$2" "${3:-}"
}

if [ "$mode" = list ]; then
  [ -d "$root" ] && [ ! -L "$root" ] || exit 0
  for p in "$root"/*; do
    [ -d "$p" ] && [ ! -L "$p" ] && printf '%s\n' "${p##*/}"
  done
  exit 0
fi

case "$mode" in check|clear) ;; *) emit error "unknown mode $mode"; exit 0 ;; esac
case "$name" in
  ''|.|..|.*|*/*|*[[:space:]]*) emit refused "invalid folder name"; exit 0 ;;
esac
target=$root/$name
if [ -L "$target" ]; then emit kept "is a symlink, never followed"; exit 0; fi
[ -d "$target" ] || { emit absent "no such folder"; exit 0; }
real_root=$(cd -P -- "$root" 2>/dev/null && pwd -P) || { emit kept "cannot resolve $root"; exit 0; }
real=$(cd -P -- "$target" 2>/dev/null && pwd -P) || { emit kept "cannot resolve the folder"; exit 0; }
if [ "$real" != "$real_root/$name" ]; then emit kept "does not resolve inside $real_root"; exit 0; fi

size=$(du -sk -- "$real" 2>/dev/null | cut -f1)
gits=$(find "$real" -name .git -prune -print 2>/dev/null); rc=$?
if [ "$rc" -ne 0 ]; then emit kept "unreadable: find failed" "$size"; exit 0; fi
while IFS= read -r g; do
  [ -n "$g" ] || continue
  if holds_work "${g%/.git}"; then
    emit kept "git repository ${g%/.git} holds uncommitted, unpushed, or stashed work (or git cannot read it)" "$size"
    exit 0
  fi
done <<EOF
$gits
EOF
foreign=$(find "$real" ! -user "$(id -u)" -print 2>/dev/null | head -n 1)
if [ -n "$foreign" ]; then emit kept "holds files owned by another user (for example $foreign)" "$size"; exit 0; fi
if [ "$mode" = check ]; then emit clearable "" "$size"; exit 0; fi
if rm -rf -- "$real"; then
  emit cleared "$real" "$size"
else
  emit kept "removal failed; the folder may be partly removed" "$size"
fi
REMOTE
}

# remote <host> <bound-seconds> <mode> [<name>]: run the payload on the host.
remote() {
  local host=$1 bound=$2; shift 2
  remote_payload | fm_run_timed "$bound" "$SSH_BIN" -o BatchMode=yes \
    -o ConnectTimeout="$CONNECT_TIMEOUT" -- "$host" bash -s -- "$@"
}

configured_hosts() {
  [ -f "$CONFIG/remote-scratch-hosts" ] || return 0
  sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$CONFIG/remote-scratch-hosts" | sed '/^$/d'
}

cmd_clear() {
  local id=${1:-} host line status detail hosts=() out rc
  [ -n "$id" ] || { echo "usage: fm-remote-scratch.sh clear <task-id> [--host <host>]..." >&2; return 0; }
  shift
  while [ $# -gt 0 ]; do
    case "$1" in
      --host) [ $# -ge 2 ] || { echo "error: --host needs a value" >&2; return 0; }; hosts+=("$2"); shift 2 ;;
      *) echo "error: unknown argument: $1" >&2; return 0 ;;
    esac
  done
  if [ "${#hosts[@]}" -eq 0 ]; then
    while IFS= read -r host; do hosts+=("$host"); done < <(configured_hosts)
  fi
  [ "${#hosts[@]}" -gt 0 ] || return 0
  for host in "${hosts[@]}"; do
    # Hostnames come from config; refuse anything ssh could read as an option.
    case "$host" in -*|*[[:space:]]*) echo "note: remote scratch for '$id': skipped invalid host '$host'" >&2; continue ;; esac
    rc=0
    out=$(remote "$host" "$CLEAR_BOUND" clear "$id" </dev/null 2>&1) || rc=$?
    line=$(printf '%s\n' "$out" | tail -n 1)
    if [ "$rc" -ne 0 ] || [ -z "$line" ] || [ "$(printf '%s' "$line" | awk -F'\t' '{print NF}')" -ne 3 ]; then
      echo "note: remote scratch $host:fm-scratch/$id not cleared: host unreachable or its answer unreadable (exit $rc)" >&2
      continue
    fi
    status=$(printf '%s' "$line" | cut -f1)
    detail=$(printf '%s' "$line" | cut -f2)
    case "$status" in
      cleared) echo "remote scratch cleared: $host:$detail" ;;
      absent) ;;
      *) echo "note: remote scratch $host:fm-scratch/$id kept: $detail" >&2 ;;
    esac
  done
  return 0
}

cmd_sweep() {
  local host=deepthought name out line status detail size rc owned=0 open=0 listed=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --host) [ $# -ge 2 ] || { echo "error: --host needs a value" >&2; return 2; }; host=$2; shift 2 ;;
      *) echo "error: unknown argument: $1" >&2; return 2 ;;
    esac
  done
  case "$host" in -*|*[[:space:]]*|'') echo "error: invalid host '$host'" >&2; return 2 ;; esac
  rc=0
  out=$(remote "$host" "$READ_BOUND" list </dev/null 2>/dev/null) || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "error: cannot list $host:fm-scratch (exit $rc)" >&2
    return 1
  fi
  printf '%s\t%s\t%s\t%s\n' task size_mib verdict detail
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    [ -d "$DATA/$name" ] && [ ! -L "$DATA/$name" ] || continue
    owned=$((owned + 1))
    if [ -e "$STATE/$name.meta" ]; then open=$((open + 1)); continue; fi
    rc=0
    line=$(remote "$host" "$READ_BOUND" check "$name" </dev/null 2>/dev/null | tail -n 1) || rc=$?
    if [ "$rc" -ne 0 ] || [ "$(printf '%s' "$line" | awk -F'\t' '{print NF}')" -ne 3 ]; then
      printf '%s\t-\tunreadable\thost did not answer for this folder\n' "$name"
      listed=$((listed + 1))
      continue
    fi
    status=$(printf '%s' "$line" | cut -f1)
    detail=$(printf '%s' "$line" | cut -f2)
    size=$(printf '%s' "$line" | cut -f3)
    case "$size" in ''|*[!0-9]*) size=- ;; *) size=$(( (size + 1023) / 1024 )) ;; esac
    [ "$status" = absent ] && continue
    printf '%s\t%s\t%s\t%s\n' "$name" "$size" "$status" "$detail"
    listed=$((listed + 1))
  done <<EOF
$out
EOF
  echo "# $listed closed folder(s) listed; $open owned folder(s) skipped because the task is still open; nothing deleted" >&2
  return 0
}

case "${1:-}" in
  clear) shift; cmd_clear "$@" ;;
  sweep) shift; cmd_sweep "$@" ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 2 ;;
esac
