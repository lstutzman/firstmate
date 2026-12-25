#!/usr/bin/env bash
# Mark, clear or list a task's scratch folder on other hosts (FLEET-727).
#
# A task whose builds and tests run on a gate host over ssh (for example Deep
# Thought) leaves ~/fm-scratch/<task-id> there. bin/fm-teardown.sh clears only
# this host's copy, so the remote one used to stay forever.
#
# Usage:
#   fm-remote-scratch.sh mark <task-id> <host>
#   fm-remote-scratch.sh clear <task-id> [--host <host>]...
#   fm-remote-scratch.sh sweep [--host <host>]
#
# mark    Run when a task first uses a host (an overflow or gate-host run).
#         Creates <host>:~/fm-scratch/<task-id> and writes the owner marker
#         .fm-scratch-owner into it (with noclobber): this home
#         (`uname -n`:$FM_HOME) and the task id. A folder that already carries
#         this home's and task's marker is kept and succeeds; any other existing
#         folder, unmarked or marked by another owner, empty or not, is refused
#         and nothing is written, because the marker must prove this home
#         created the folder. So a caller marks before its first copy to the
#         host, and uses the same FM_HOME as teardown: a different FM_HOME reads
#         as another owner and is never cleared. On success it records the host in
#         state/<task-id>.remote-scratch-hosts, which teardown removes when it
#         finishes with the task. Exits 0 when marked, 1 otherwise.
# clear   Clears ~/fm-scratch/<task-id> on each host, only when its marker
#         names this home and this task. Hosts come from --host (repeatable)
#         or, without it, from state/<task-id>.remote-scratch-hosts plus the
#         optional extra list config/remote-scratch-hosts: one ssh host or
#         alias per line, blank lines and # comments ignored. With none, it
#         does nothing. bin/fm-teardown.sh runs it after its own local scratch
#         step. It always exits 0: an unreachable host, a kept folder or a
#         failed removal is reported on stderr, never a failure. A folder kept
#         only because a git repository in it holds work (FLEET-1001) is still
#         kept whole, but the rebuildable output inside its git copies is
#         removed first: a directory named exactly bin, obj or node_modules
#         that `git ls-files --others --ignored --exclude-standard --directory`
#         lists as wholly ignored and `git check-ignore` confirms is itself
#         ignored, not only the files in it. It never selects by name alone
#         (tracked bin folders exist), never uses `git clean`, and skips a
#         copy whose git reads fail, a symlink, a directory that resolves
#         outside the folder, one holding a tracked file or a nested git
#         repository, and every folder that holds files owned by another user.
#         Logs, TestResults, .env and every other ignored file stay. The kept line carries the
#         same reason plus "freed N MiB of rebuildable output", and "some
#         output could not be read or removed" when a read or removal failed.
# sweep   Lists, and deletes nothing, the folders under ~/fm-scratch on one
#         host (default deepthought), each with its size and verdict: this
#         home's closed tasks (marker names this home, no state/<name>.meta)
#         as clearable or kept, and every unmarked or other-owner folder with
#         the reason it is never deleted. This home's open tasks are skipped.
#         A kept row says how much of the folder is such rebuildable output.
#         Its owner clears a "clearable" row with:
#         fm-remote-scratch.sh clear <name> --host <host>
#
# A folder with no marker, or another home's or task's marker, is kept and
# reported, never deleted. The guard matches teardown's local one
# (scratch_repo_holds_work in bin/fm-teardown.sh). The remote copy is a small
# script piped to `ssh -o BatchMode=yes bash -s`, with its arguments quoted
# inside the script, so the host needs only bash and git. It touches only the
# one direct child of ~/fm-scratch named exactly <task-id>: it refuses a name
# that has a slash or whitespace, starts with a dot or is empty, a symlink, and
# a folder that does not resolve inside ~/fm-scratch. It keeps the folder, and
# says why, when any git repository under it has uncommitted, untracked,
# unpushed (commits on no remote) or stashed work, when git or find cannot read
# it, or when a file in it belongs to another user (root-owned files cannot be
# removed, so nothing is half-deleted; under FM_TEST_SEAM=1,
# FM_TEST_REMOTE_SCRATCH_UID stands in for this user's uid).
# FM_SSH_BIN overrides the ssh program; FM_SSH_CONNECT_TIMEOUT (default 10 s)
# bounds a connect; FM_REMOTE_SCRATCH_BOUND (default 900 s) bounds a clear.
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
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

HOME_ID="$(uname -n 2>/dev/null || echo unknown):$(cd -P -- "$FM_HOME" 2>/dev/null && pwd -P || printf '%s' "$FM_HOME")"
TEST_UID=
[ "${FM_TEST_SEAM:-}" != 1 ] || TEST_UID=${FM_TEST_REMOTE_SCRATCH_UID:-}

valid_name() {
  case "$1" in ''|.|..|.*|*/*|*[[:space:]]*) return 1 ;; esac
}

valid_host() {
  case "$1" in ''|-*|*[[:space:]]*) return 1 ;; esac
}

# The script sent to the host after its quoted arguments (mode, name, home,
# uid). Modes: list (one folder name per line), mark, check and clear (one
# result line, status TAB detail TAB size-in-KiB). Everything stays under
# $HOME/fm-scratch.
remote_payload() {
  cat <<'REMOTE'
root=$HOME/fm-scratch
want=$(printf 'home=%s\ntask=%s' "$home" "$name")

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

# strip_outputs <dry>: the rebuildable output in the git copies listed in
# gitcopies (FLEET-1001). Sets stripped_kb to the KiB found (dry=1) or freed
# (dry=0), and strip_note when a read or a removal failed. A copy whose listing
# fails is skipped whole.
strip_outputs() {
  local dry=$1 wt rwt rel cand tmp dir rc tracked nested b a
  local failed='; some output could not be read or removed'
  stripped_kb=0
  strip_note=
  tmp=$(mktemp 2>/dev/null) || { strip_note=$failed; return 0; }
  for wt in "${gitcopies[@]}"; do
    rwt=$(cd -P -- "$wt" 2>/dev/null && pwd -P) || { strip_note=$failed; continue; }
    case $rwt in "$real"|"$real"/*) ;; *) continue ;; esac
    GIT_LITERAL_PATHSPECS=1 git -c core.fsmonitor=false -C "$rwt" ls-files --others --ignored --exclude-standard --directory -z >"$tmp" 2>/dev/null || { strip_note=$failed; continue; }
    while IFS= read -r -d '' rel; do
      case $rel in
        bin/|obj/|node_modules/|*/bin/|*/obj/|*/node_modules/) rel=${rel%/} ;;
        *) continue ;;
      esac
      cand=$rwt/$rel
      [ -d "$cand" ] && [ ! -L "$cand" ] || continue
      dir=$(cd -P -- "$cand" 2>/dev/null && pwd -P) || { strip_note=$failed; continue; }
      [ "$dir" = "$cand" ] || continue
      rc=0
      GIT_LITERAL_PATHSPECS=0 git -c core.fsmonitor=false -C "$rwt" check-ignore -q -- "./$rel" 2>/dev/null || rc=$?
      [ "$rc" -le 1 ] || strip_note=$failed
      [ "$rc" -eq 0 ] || continue
      tracked=$(GIT_LITERAL_PATHSPECS=1 git -c core.fsmonitor=false -C "$rwt" ls-files --cached -- "$rel" 2>/dev/null) || { strip_note=$failed; continue; }
      [ -z "$tracked" ] || continue
      nested=$(find "$cand" -name .git -prune -print 2>/dev/null) || { strip_note=$failed; continue; }
      [ -z "$nested" ] || continue
      b=$(du -sk -- "$cand" 2>/dev/null | cut -f1)
      case "$b" in ''|*[!0-9]*) strip_note=$failed; continue ;; esac
      if [ "$dry" = 1 ]; then stripped_kb=$((stripped_kb + b)); continue; fi
      rm -rf -- "$cand" 2>/dev/null || strip_note=$failed
      a=0
      if [ -e "$cand" ]; then a=$(du -sk -- "$cand" 2>/dev/null | cut -f1); fi
      case "$a" in ''|*[!0-9]*) a=$b ;; esac
      stripped_kb=$((stripped_kb + b - a))
    done <"$tmp"
  done
  rm -f -- "$tmp"
}

mib() {  # <kib>: whole MiB, rounded up
  printf '%s' $(( ($1 + 1023) / 1024 ))
}

emit() {  # <status> <detail> [<size-kib>]
  printf '%s\t%s\t%s\n' "$1" "$(printf '%s' "$2" | tr '\t\n' '  ')" "${3:-}"
}

if [ "$mode" = list ]; then
  [ -d "$root" ] && [ ! -L "$root" ] || exit 0
  for p in "$root"/*; do
    [ -d "$p" ] && [ ! -L "$p" ] && printf '%s\n' "${p##*/}"
  done
  exit 0
fi

case "$mode" in mark|check|clear) ;; *) emit error "unknown mode $mode"; exit 0 ;; esac
case "$name" in
  ''|.|..|.*|*/*|*[[:space:]]*) emit refused "invalid folder name"; exit 0 ;;
esac
target=$root/$name
if [ -L "$root" ]; then emit kept "$root is a symlink, never followed"; exit 0; fi
if [ -L "$target" ]; then emit kept "is a symlink, never followed"; exit 0; fi
created=0
if [ "$mode" = mark ]; then
  mkdir -p -- "$root" 2>/dev/null || { emit error "cannot create $root"; exit 0; }
  if mkdir -- "$target" 2>/dev/null; then created=1
  elif [ ! -d "$target" ]; then emit error "cannot create $target"; exit 0
  fi
fi
[ -d "$target" ] || { emit absent "no such folder"; exit 0; }
real_root=$(cd -P -- "$root" 2>/dev/null && pwd -P) || { emit kept "cannot resolve $root"; exit 0; }
real=$(cd -P -- "$target" 2>/dev/null && pwd -P) || { emit kept "cannot resolve the folder"; exit 0; }
if [ "$real" != "$real_root/$name" ]; then emit kept "does not resolve inside $real_root"; exit 0; fi

marker=$real/.fm-scratch-owner
got=
if [ -f "$marker" ] && [ ! -L "$marker" ]; then got=$(cat -- "$marker" 2>/dev/null); fi
if [ "$mode" = mark ]; then
  if [ "$created" = 1 ]; then
    if ! (set -C; printf '%s\n' "$want" > "$marker") 2>/dev/null; then
      rmdir -- "$real" 2>/dev/null
      emit error "cannot write $marker"
      exit 0
    fi
    got=
    if [ -f "$marker" ] && [ ! -L "$marker" ]; then got=$(cat -- "$marker" 2>/dev/null); fi
  fi
  if [ "$got" = "$want" ]; then emit marked "$real"
  elif [ -z "$got" ]; then emit unmarked "folder exists without an owner marker, so this home never claims it"
  else emit other-owner "already marked by another home or task: $got"
  fi
  exit 0
fi

size=$(du -sk -- "$real" 2>/dev/null | cut -f1)
if [ -z "$got" ]; then emit unmarked "no owner marker, so never deleted" "$size"; exit 0; fi
if [ "$got" != "$want" ]; then emit other-owner "marked by another home or task ($got), so never deleted" "$size"; exit 0; fi
gits=$(find "$real" -name .git -prune -print 2>/dev/null); rc=$?
if [ "$rc" -ne 0 ]; then emit kept "unreadable: find failed" "$size"; exit 0; fi
workrepo=
gitcopies=()
while IFS= read -r g; do
  [ -n "$g" ] || continue
  gitcopies+=("${g%/.git}")
  if [ -z "$workrepo" ] && holds_work "${g%/.git}"; then workrepo=${g%/.git}; fi
done <<EOF
$gits
EOF
foreign=$(find "$real" ! -user "${uid:-$(id -u)}" -print 2>/dev/null | head -n 1)
if [ -n "$workrepo" ]; then
  reason="git repository $workrepo holds uncommitted, unpushed, or stashed work (or git cannot read it)"
  if [ -n "$foreign" ]; then emit kept "$reason" "$size"; exit 0; fi
  if [ "$mode" = clear ]; then
    strip_outputs 0
    emit kept "$reason; freed $(mib "$stripped_kb") MiB of rebuildable output (bin, obj, node_modules)$strip_note" "$size"
  else
    strip_outputs 1
    emit kept "$reason; $(mib "$stripped_kb") MiB of it is rebuildable output that clear frees$strip_note" "$size"
  fi
  exit 0
fi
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
# The arguments travel inside the script, quoted, never through ssh's command
# line, which the remote shell would re-parse.
remote() {
  local host=$1 bound=$2 mode=$3 name=${4:-}
  { printf 'mode=%q\nname=%q\nhome=%q\nuid=%q\n' "$mode" "$name" "$HOME_ID" "$TEST_UID"; remote_payload; } \
    | fm_run_timed "$bound" "$SSH_BIN" -o BatchMode=yes \
      -o ConnectTimeout="$CONNECT_TIMEOUT" -- "$host" bash -s
}

# remote_line <host> <bound> <mode> <name>: the one result line, or fail.
remote_line() {
  local out line rc=0
  out=$(remote "$@" </dev/null 2>/dev/null) || rc=$?
  line=$(printf '%s\n' "$out" | tail -n 1)
  [ "$rc" -eq 0 ] && [ -n "$line" ] && [ "$(printf '%s' "$line" | awk -F'\t' '{print NF}')" -eq 3 ] || return 1
  printf '%s\n' "$line"
}

host_list() {  # <file>
  [ -f "$1" ] || return 0
  sed -e 's/#.*//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$1" | sed '/^$/d'
}

cmd_mark() {
  local id=${1:-} host=${2:-} line status detail record
  [ $# -eq 2 ] || { echo "usage: fm-remote-scratch.sh mark <task-id> <host>" >&2; return 2; }
  valid_name "$id" || { echo "error: invalid task id '$id'" >&2; return 2; }
  valid_host "$host" || { echo "error: invalid host '$host'" >&2; return 2; }
  line=$(remote_line "$host" "$READ_BOUND" mark "$id") || {
    echo "error: remote scratch $host:fm-scratch/$id not marked: host unreachable or its answer unreadable" >&2
    return 1
  }
  status=$(printf '%s' "$line" | cut -f1)
  detail=$(printf '%s' "$line" | cut -f2)
  if [ "$status" != marked ]; then
    echo "error: remote scratch $host:fm-scratch/$id not marked: $detail" >&2
    return 1
  fi
  record=$STATE/$id.remote-scratch-hosts
  if ! host_list "$record" | grep -qxF -- "$host"; then
    printf '%s\n' "$host" >> "$record" || { echo "error: cannot record $host in $record" >&2; return 1; }
  fi
  echo "remote scratch marked: $host:$detail"
}

cmd_clear() {
  local id=${1:-} host line status detail hosts=()
  [ -n "$id" ] || { echo "usage: fm-remote-scratch.sh clear <task-id> [--host <host>]..." >&2; return 0; }
  shift
  valid_name "$id" || { echo "error: invalid task id '$id'" >&2; return 0; }
  while [ $# -gt 0 ]; do
    case "$1" in
      --host) [ $# -ge 2 ] || { echo "error: --host needs a value" >&2; return 0; }; hosts+=("$2"); shift 2 ;;
      *) echo "error: unknown argument: $1" >&2; return 0 ;;
    esac
  done
  if [ "${#hosts[@]}" -eq 0 ]; then
    while IFS= read -r host; do hosts+=("$host"); done \
      < <({ host_list "$STATE/$id.remote-scratch-hosts"; host_list "$CONFIG/remote-scratch-hosts"; } | awk '!seen[$0]++')
  fi
  [ "${#hosts[@]}" -gt 0 ] || return 0
  for host in "${hosts[@]}"; do
    valid_host "$host" || { echo "note: remote scratch for '$id': skipped invalid host '$host'" >&2; continue; }
    if ! line=$(remote_line "$host" "$CLEAR_BOUND" clear "$id"); then
      echo "note: remote scratch $host:fm-scratch/$id not cleared: host unreachable or its answer unreadable" >&2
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
  local host=deepthought name out line status detail size rc open=0 listed=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --host) [ $# -ge 2 ] || { echo "error: --host needs a value" >&2; return 2; }; host=$2; shift 2 ;;
      *) echo "error: unknown argument: $1" >&2; return 2 ;;
    esac
  done
  valid_host "$host" || { echo "error: invalid host '$host'" >&2; return 2; }
  rc=0
  out=$(remote "$host" "$READ_BOUND" list </dev/null 2>/dev/null) || rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "error: cannot list $host:fm-scratch (exit $rc)" >&2
    return 1
  fi
  printf '%s\t%s\t%s\t%s\n' task size_mib verdict detail
  while IFS= read -r name; do
    valid_name "$name" || continue
    if ! line=$(remote_line "$host" "$READ_BOUND" check "$name"); then
      printf '%s\t-\tunreadable\thost did not answer for this folder\n' "$name"
      listed=$((listed + 1))
      continue
    fi
    status=$(printf '%s' "$line" | cut -f1)
    detail=$(printf '%s' "$line" | cut -f2)
    size=$(printf '%s' "$line" | cut -f3)
    case "$size" in ''|*[!0-9]*) size=- ;; *) size=$(( (size + 1023) / 1024 )) ;; esac
    case "$status" in
      absent) continue ;;
      unmarked|other-owner) ;;
      *) if [ -e "$STATE/$name.meta" ]; then open=$((open + 1)); continue; fi ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$name" "$size" "$status" "$detail"
    listed=$((listed + 1))
  done <<EOF
$out
EOF
  echo "# $listed folder(s) listed; $open folder(s) of this home's open tasks skipped; nothing deleted" >&2
  return 0
}

case "${1:-}" in
  mark) shift; cmd_mark "$@" ;;
  clear) shift; cmd_clear "$@" ;;
  sweep) shift; cmd_sweep "$@" ;;
  -h|--help|help) usage ;;
  *) usage >&2; exit 2 ;;
esac
