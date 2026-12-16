#!/usr/bin/env bash
# Apply primary-authoritative inherited material or query remote generations.
#
# Usage:
#   fm-remote-inherit.sh put <allowlisted-relative-path> <bytes> <sha256> <generation> < stdin
#   fm-remote-inherit.sh absent <allowlisted-relative-path> 0 <empty-sha256> <generation>
#   fm-remote-inherit.sh generation
#   fm-remote-inherit.sh admission-rules <name>
#
# Only the inherited-material allowlist is writable or removable. Writes are
# atomic ordinary-file replacements. data/captain-shared.md is read-only and is
# quarantined before removal or before replacing bytes not last published here.
# config/brief-include.md is a base, never a whole file: put and absent both
# compose the home's own lines below it through fm_brief_include_compose in
# bin/fm-config-inherit-lib.sh, which owns that rule.
# config/admission/<name> and <name>.rules are also accepted by put, for an office home only.
# The admission-rules query (office home only, read-only) prints "present" or "absent" for
# config/admission/<name>.rules, so a sender never pins a digest the office's copy cannot match.
# The generation query prints the maximum committed generation across this code
# root's allowlist, or zero when no records exist. It locks and validates each
# record and refuses unsafe, unreadable, or malformed state.
set -eu

FM_HOME=${FM_HOME:?FM_HOME is required}
MAX_BYTES=1048576
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-config-inherit-lib.sh
. "$SCRIPT_DIR/fm-config-inherit-lib.sh"

die() { printf 'error: %s\n' "$1" >&2; exit 1; }
usage() { sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
file_link_count() {
  if [ "$(uname)" = Darwin ]; then /usr/bin/stat -f %l "$1" 2>/dev/null; else stat -c %h "$1" 2>/dev/null; fi
}
sha256_file() {
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 "$1" | awk '{print $1}'; else sha256sum "$1" | awk '{print $1}'; fi
}
# An office's admission copy (config/admission/<name> or <name>.rules, the files
# bin/fm-office.sh publish pins by digest): put only, and only into a home that
# carries the .fm-office marker. Never removed here.
admission_rel() {
  local name=${1#config/admission/}
  [ "$name" != "$1" ] || return 1
  name=${name%.rules}
  fm_office_name_ok "$name" || return 1
  case "$name" in .*) return 1 ;; esac
  [ -f "$FM_HOME/.fm-office" ] && [ ! -L "$FM_HOME/.fm-office" ]
}
# Writable set, derived from the ONE declared inherited-material owner
# (FM_INHERITABLE_CONFIG in bin/fm-config-inherit-lib.sh), so this code root's
# receiver and sender cannot drift silently. This runs under the remote
# entrypoint's fixed empty environment, so the declaration is this code root's
# own, never something the caller can widen over SSH; a caller from a different
# revision must match it or the transfer fails closed.
allowed() {
  local candidate
  admission_rel "$1" && return 0
  while IFS= read -r candidate; do
    [ "$candidate" = "$1" ] && return 0
  done <<EOF
$(fm_config_inherit_items)
EOF
  return 1
}

# Read the committed record under its item lock. Both the read-only high-water
# query and the write path use this validation, so corrupt state cannot reset
# the recovery floor. Variables belong to the calling function's local scope.
read_generation_record() {
  existing_generation=0
  if [ -e "$GENERATION_FILE" ] || [ -L "$GENERATION_FILE" ]; then
    [ -f "$GENERATION_FILE" ] && [ ! -L "$GENERATION_FILE" ] \
      && [ -r "$GENERATION_FILE" ] || die "inheritance generation record is unsafe or unreadable"
    {
      IFS= read -r existing_generation \
        && IFS= read -r existing_bytes \
        && IFS= read -r existing_hash \
        && IFS= read -r existing_command \
        && { ! IFS= read -r extra && [ -z "$extra" ]; }
    } < "$GENERATION_FILE" || die "inheritance generation record is malformed"
    case "$existing_generation" in ''|*[!0-9]*) die "inheritance generation record is malformed" ;; esac
    [ "${#existing_generation}" -le 18 ] && [ "$existing_generation" -ge 1 ] \
      || die "inheritance generation record is malformed"
    case "$existing_bytes" in ''|*[!0-9]*) die "inheritance generation record is malformed" ;; esac
    case "$existing_hash" in ''|*[!A-Fa-f0-9]*) die "inheritance generation record is malformed" ;; esac
    [ "${#existing_hash}" -eq 64 ] || die "inheritance generation record is malformed"
    case "$existing_command" in put|absent) ;; *) die "inheritance generation record is malformed" ;; esac
  fi
}

generation_max() {
  local home parent rel value maximum=0
  local existing_generation existing_bytes existing_hash existing_command extra
  home=$(CDPATH='' cd -- "$FM_HOME" 2>/dev/null && pwd -P) || die "FM_HOME is unavailable"
  while IFS= read -r rel; do
    parent="$home/${rel%/*}"
    [ ! -L "$parent" ] || die "inherited destination parent is a symlink"
    if [ ! -d "$parent" ]; then
      [ ! -e "$parent" ] || die "inherited destination parent is not a directory"
      continue
    fi
    value=$(
      LOCK="$parent/.fm-inherit-${rel##*/}.lock"
      GENERATION_FILE="$parent/.fm-inherit-${rel##*/}.generation"
      fm_lock_acquire_wait "$LOCK" || die "cannot lock inherited destination"
      trap 'fm_lock_release "$LOCK" || true' EXIT
      read_generation_record
      printf '%s\n' "$existing_generation"
    ) || return 1
    [ "$value" -le "$maximum" ] || maximum=$value
  done <<EOF
$(fm_config_inherit_items)
EOF
  printf '%s\n' "$maximum"
}

if [ "$#" -eq 1 ] && [ "$1" = generation ]; then
  generation_max
  exit $?
fi

if [ "$#" -eq 2 ] && [ "$1" = admission-rules ]; then
  case "$2" in *.rules) die "path is not an office's admission copy: $2" ;; esac
  admission_rel "config/admission/$2" || die "path is not an office's admission copy: $2"
  if [ -e "$FM_HOME/config/admission/$2.rules" ] || [ -L "$FM_HOME/config/admission/$2.rules" ]; then
    printf 'present\n'
  else
    printf 'absent\n'
  fi
  exit 0
fi

[ "$#" -eq 5 ] || usage
COMMAND=$1
REL=$2
EXPECTED_BYTES=$3
EXPECTED_HASH=$4
GENERATION=$5
allowed "$REL" || die "path is not inherited material: $REL"
case "$EXPECTED_BYTES" in ''|*[!0-9]*) die "expected bytes must be a nonnegative integer" ;; esac
[ "${#EXPECTED_BYTES}" -le 10 ] || die "expected bytes exceed the byte bound"
[ "$EXPECTED_BYTES" -le "$MAX_BYTES" ] || die "expected bytes exceed the byte bound"
case "$EXPECTED_HASH" in ''|*[!A-Fa-f0-9]*) die "expected SHA-256 is invalid" ;; esac
[ "${#EXPECTED_HASH}" -eq 64 ] || die "expected SHA-256 has the wrong length"
EXPECTED_HASH=$(printf '%s' "$EXPECTED_HASH" | tr 'A-F' 'a-f')
case "$GENERATION" in ''|*[!0-9]*) die "generation must be a positive integer" ;; esac
[ "${#GENERATION}" -le 18 ] && [ "$GENERATION" -ge 1 ] || die "generation is outside the supported range"
HOME_REAL=$(CDPATH='' cd -- "$FM_HOME" 2>/dev/null && pwd -P) || die "FM_HOME is unavailable"
PARENT="$HOME_REAL/$(dirname "$REL")"
# The captain accepts this config/data parent TOCTOU within Firstmate's single-user trust boundary.
[ ! -L "$PARENT" ] || die "inherited destination parent is a symlink"
mkdir -p "$PARENT" || die "cannot create inherited destination parent"
PARENT_REAL=$(CDPATH='' cd -- "$PARENT" && pwd -P)
case "$PARENT_REAL" in "$HOME_REAL/config"|"$HOME_REAL/data"|"$HOME_REAL/config/admission") ;; *) die "inherited destination escapes FM_HOME" ;; esac
[ -w "$PARENT_REAL" ] || die "inherited destination parent is not writable"
DEST="$PARENT_REAL/$(basename "$REL")"
[ ! -L "$DEST" ] || die "inherited destination is a symlink"
if [ -e "$DEST" ]; then
  [ -f "$DEST" ] || die "inherited destination is not a regular file"
  [ "$(file_link_count "$DEST")" = 1 ] || die "inherited destination is hardlinked"
fi

BASE=$(basename "$REL")
LOCK="$PARENT_REAL/.fm-inherit-$BASE.lock"
GENERATION_FILE="$PARENT_REAL/.fm-inherit-$BASE.generation"
fm_lock_acquire_wait "$LOCK" || die "cannot lock inherited destination"
TMP=
GENERATION_TMP=
# Digest this receiver last published to DEST, read from the record before
# commit_generation overwrites it, which happens only once DEST is published.
# Empty when no put generation has been committed here.
LAST_PUBLISHED_HASH=
LAST_PUBLISHED_BYTES=0
GENERATION_PENDING=0
cleanup() {
  [ -z "$TMP" ] || rm -f -- "$TMP"
  [ -z "$GENERATION_TMP" ] || rm -f -- "$GENERATION_TMP"
  fm_lock_release "$LOCK" || true
}
trap cleanup EXIT

check_generation() {
  local existing_generation existing_bytes existing_hash existing_command extra
  read_generation_record
  if [ -e "$GENERATION_FILE" ] || [ -L "$GENERATION_FILE" ]; then
    if [ "$existing_command" = put ]; then
      LAST_PUBLISHED_HASH=$(printf '%s' "$existing_hash" | tr 'A-F' 'a-f')
      LAST_PUBLISHED_BYTES=$existing_bytes
    fi
    if [ "$existing_generation" -gt "$GENERATION" ]; then
      die "inheritance write generation is superseded"
    fi
    if [ "$existing_generation" -eq "$GENERATION" ]; then
      [ "$existing_bytes" = "$EXPECTED_BYTES" ] \
        && [ "$existing_hash" = "$EXPECTED_HASH" ] \
        && [ "$existing_command" = "$COMMAND" ] \
        || die "inheritance generation conflicts with its committed payload"
      return 0
    fi
  fi
  GENERATION_PENDING=1
}

commit_generation() {
  [ "$GENERATION_PENDING" = 1 ] || return 0
  GENERATION_TMP=$(umask 077; mktemp "$PARENT_REAL/.inherit-generation.XXXXXX") \
    || die "cannot stage inheritance generation"
  printf '%s\n%s\n%s\n%s\n' "$GENERATION" "$EXPECTED_BYTES" "$EXPECTED_HASH" "$COMMAND" > "$GENERATION_TMP" \
    || die "cannot write inheritance generation"
  chmod 600 "$GENERATION_TMP" || die "cannot secure inheritance generation"
  mv -f -- "$GENERATION_TMP" "$GENERATION_FILE" || die "cannot publish inheritance generation"
  GENERATION_TMP=
  GENERATION_PENDING=0
}

# True when the destination still holds the bytes this receiver last published,
# so replacing it is ordinary convergence rather than destination drift.
dest_matches_last_published() {
  local actual
  [ -n "$LAST_PUBLISHED_HASH" ] && [ -f "$DEST" ] || return 1
  actual=$(sha256_file "$DEST") || return 1
  [ "$actual" = "$LAST_PUBLISHED_HASH" ]
}

quarantine_shared() {
  local reason=$1 quarantine stamp base n=0
  [ "$REL" = data/captain-shared.md ] && [ -f "$DEST" ] || return 0
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  base="$HOME_REAL/data/captain-shared.md.remote-quarantine-$stamp-$$"
  quarantine=$base
  while [ -e "$quarantine" ] || [ -L "$quarantine" ]; do
    n=$((n + 1))
    quarantine="$base.$n"
  done
  cp -p -- "$DEST" "$quarantine" || die "cannot quarantine divergent shared captain preferences"
  chmod 600 "$quarantine" || die "cannot secure shared-preference quarantine"
  printf 'quarantined: %s (%s)\n' "${quarantine#"$HOME_REAL/"}" "$reason" >&2
}

# Replace TMP with the composition of base <file-or-empty> and DEST's own lines.
compose_brief_include() {
  local out
  out=$(umask 077; mktemp "$PARENT_REAL/.inherit-compose.XXXXXX") || die "cannot stage the composed brief include"
  if ! fm_brief_include_compose "$1" "$DEST" "$LAST_PUBLISHED_BYTES" "${LAST_PUBLISHED_HASH:--}" "$out"; then
    rm -f -- "$out"
    die "cannot compose the inherited brief include"
  fi
  [ -z "$TMP" ] || rm -f -- "$TMP"
  TMP=$out
}

case "$COMMAND" in
  put)
    TMP=$(umask 077; mktemp "$PARENT_REAL/.inherit.XXXXXX") || die "cannot stage inherited material"
    head -c "$((MAX_BYTES + 1))" > "$TMP" || die "cannot read inherited material"
    BYTES=$(LC_ALL=C wc -c < "$TMP" | tr -d ' ')
    [ "$BYTES" -le "$MAX_BYTES" ] || die "inherited material exceeds the byte bound"
    [ "$BYTES" -eq "$EXPECTED_BYTES" ] || die "inherited material length does not match its commitment"
    ACTUAL_HASH=$(sha256_file "$TMP") || die "cannot hash inherited material"
    [ "$ACTUAL_HASH" = "$EXPECTED_HASH" ] || die "inherited material digest does not match its commitment"
    check_generation
    ;;
  absent)
    ! admission_rel "$REL" || die "an office's admission copy is never removed"
    [ "$EXPECTED_BYTES" -eq 0 ] || die "absent inheritance has a nonzero payload commitment"
    EMPTY=$(umask 077; mktemp "$PARENT_REAL/.inherit-empty.XXXXXX") || die "cannot stage empty inheritance commitment"
    : > "$EMPTY"
    EMPTY_HASH=$(sha256_file "$EMPTY") || die "cannot hash empty inheritance payload"
    rm -f -- "$EMPTY"
    [ "$EMPTY_HASH" = "$EXPECTED_HASH" ] || die "absent inheritance digest is not the empty payload"
    check_generation
    ;;
  *) usage ;;
esac

# The committed base is composed with DEST's own lines; an empty composition
# means no destination file, and a nonempty one is published like any put.
# The generation record keeps the sender's own command.
PUBLISH=$COMMAND
if [ "$REL" = config/brief-include.md ]; then
  if [ "$COMMAND" = put ]; then compose_brief_include "$TMP"; else compose_brief_include ""; fi
  if [ -s "$TMP" ]; then PUBLISH=put; else PUBLISH=absent; fi
fi

case "$PUBLISH" in
  put)
    if [ -f "$DEST" ] && cmp -s "$TMP" "$DEST"; then
      [ "$REL" != data/captain-shared.md ] || chmod 444 "$DEST"
      OUTCOME=unchanged
    else
      dest_matches_last_published || quarantine_shared replaced
      chmod 600 "$TMP" || die "cannot secure inherited material"
      mv -f -- "$TMP" "$DEST" || die "cannot publish inherited material"
      TMP=
      [ "$REL" != data/captain-shared.md ] || chmod 444 "$DEST"
      OUTCOME=pushed
    fi
    ;;
  absent)
    if [ ! -e "$DEST" ]; then
      OUTCOME=unchanged
    else
      quarantine_shared removed
      rm -f -- "$DEST" || die "cannot remove absent inherited material"
      OUTCOME=removed
    fi
    ;;
esac

commit_generation
printf '%s: %s\n' "$OUTCOME" "$REL"
