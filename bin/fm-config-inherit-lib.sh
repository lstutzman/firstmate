# shellcheck shell=bash
# Inheritance propagation: the PRIMARY firstmate pushes a declared, extensible
# set of LOCAL (gitignored) config items down into each secondmate home's
# config/, so a secondmate's OWN crewmates inherit the primary's settings
# (e.g. primary config/crew-dispatch.json makes a secondmate use the same dispatch
# profile rules and primary config/dispatch-never-send keeps the same values
# out of its dispatch resolver requests, primary config/crew-harness=codex makes a secondmate's crewmates
# spawn on codex too, primary config/backlog-backend=manual makes that home
# hand-edit backlog files too, primary config/backend pins that home's local
# runtime-backend default for future spawns, primary config/startup-memory-budget
# bounds that home's startup-memory curation, primary config/firstmate-role
# carries the primary's resolved firstmate-repository role with a
# proof-of-state receipt (so a secondmate inherits only what the primary
# resolves), and primary
# config/herdr-presentation-spaces carries the same Herdr presentation-projection
# preference - an absent primary file and an absent destination file both mean
# the same unconfigured default, so the generic absence mirror below converges
# a secondmate without deciding the release-dependent floor; explicit "on" and
# "off" preferences propagate as files. Primary config/herdr-project-groups
# carries the opt-in Herdr project-group rules, because the agents view they
# sort is one per Herdr server and every home's tasks share it. Primary
# config/trace-context is copied at the launch convergence point as part of the
# default-off W3C trace-context setup, while live convergence leaves it unchanged.
# Primary config/lavish-axi-host carries the one per-machine Lavish server address
# to every worker so a worker never starts a second server on another interface.
# The primary passes its frozen home-session decision into a newly launched
# Secondmate; see docs/trace-context.md.
# Primary approval-mode settings follow the same inheritance rules as other
# declared configuration.
# Primary config/t3code-instances selects the T3 provider account for each
# harness, so secondmates inherit it rather than falling back to a default.
# Primary config/keep-ai-trailers is a home-wide commit-attribution choice, so
# a secondmate's own crewmates keep AI co-author trailers too.
# Primary config/supervision-host-off is the fleet's supervision-host opt-out,
# so a primary that opts out opts every secondmate home out too, while each
# home's config/supervision-host engine line stays its own.
# Primary config/brief-include.md holds the fleet's standing brief rules, so it
# becomes every secondmate home's base rather than a whole-file copy: the
# destination is the primary's text followed by the home's own lines, and only
# the base is replaced on later pushes. The home's own lines are whatever follows
# the base this route last published, located through the same
# .fm-inherit-brief-include.md.generation record both routes write; a home with
# no usable record keeps its whole file as its own lines, less a leading copy of
# the current base. fm_brief_include_compose owns that rule, and bin/fm-brief.sh
# owns how the composed file reaches a brief.
# It also pushes
# the one primary-authoritative shared captain-preference file,
# data/captain-shared.md, into each secondmate home's data/ as a read-only copy.
# Shared-captain convergence records the SHA-256 of the last successfully
# published destination generation beside that copy. A destination whose bytes
# still match that receipt is replaced quietly when the primary source advances.
# A destination that differs from the receipt, or that has no usable receipt, is
# quarantined before replacement so genuine local edits and interrupted
# publication keep a recovery copy, and primary absence always quarantines
# before removing. The receipt is written only after the destination file
# matches the intended generation.
#
# Usage: . bin/fm-config-inherit-lib.sh   (no FM_* setup required)
#
# Why this is separate from the tracked-files fast-forward (fm-ff-lib.sh): config/
# is gitignored, so a tracked-files fast-forward never carries these items. This
# is an explicit copy run at the convergence points the primary owns - a
# secondmate spawn (bin/fm-spawn.sh), the bootstrap secondmate sweep
# (bin/fm-bootstrap.sh), and the focused mid-session config push
# (bin/fm-config-push.sh). It is PRIMARY-AUTHORITATIVE: the primary's value wins
# and is re-pushed on every convergence, so the fleet stays converged on the
# primary; an item the primary does not set is mirrored as absence downstream.
# After successful config/* changes under an already-running secondmate, callers
# invoke fm_config_send_reread_nudge so the live agent re-reads exact post-write
# bytes (spawn/respawn already re-reads at launch and needs no redundant nudge).
#
# Extensible by design: FM_INHERITABLE_CONFIG is the single declared list of
# config-dir-relative items the primary propagates. Add an item there and every
# convergence point inherits it - no other change needed. config/secondmate-harness
# is deliberately NOT in the list: it is the primary's own setting for launching
# secondmates, and a secondmate never spawns secondmates, so it must not flow
# downstream.
#
# That single declaration is also the ONE owner of the inherited-material
# allowlist for remote routes: bin/fm-remote-inherit-push.sh (sender) and
# bin/fm-remote-inherit.sh (receiver, executing inside the remote home) both
# derive their item set from fm_config_inherit_items rather than restating it,
# so a new inheritable item cannot be accepted by one side and refused by the
# other. A local and remote code root that disagree about this list must be
# reconciled by the ordinary remote sync/update path before the transfer
# succeeds; there is no separate allowlist version negotiation. The one
# exception is an item the primary does not have: an older receiver that does
# not declare it refuses its absent record, and the sender counts that refusal
# as unchanged, since that code root cannot read the item anyway.
#
# shellcheck source=bin/fm-startup-memory-budget-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-startup-memory-budget-lib.sh"
# shellcheck source=bin/fm-role-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-role-lib.sh"
# shellcheck source=bin/fm-office-authority-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-office-authority-lib.sh"

# The one shared data file in this inheritance contract. There is deliberately
# no shared learnings file.
FM_SHARED_CAPTAIN_FILE="captain-shared.md"
FM_SHARED_CAPTAIN_REL="data/$FM_SHARED_CAPTAIN_FILE"
FM_SHARED_CAPTAIN_MODE="444"

# The declared inheritable set (space-separated, config-dir-relative item paths).
# Extend here to inherit more of the primary's local config; override via the
# environment only in tests. Items must not contain whitespace.
FM_INHERITABLE_CONFIG="${FM_INHERITABLE_CONFIG:-crew-dispatch.json dispatch-never-send typesafe-base-url typesafe-model typesafe-token-file crew-harness backlog-backend backend herdr-presentation-spaces herdr-project-groups startup-memory-budget trace-context launch-env-allowlist claude-permission-mode codex-approval-mode lavish-axi-host t3code-instances keep-ai-trailers supervision-host-off firstmate-role cpa-usage-host brief-include.md office-authority office-feed ci-slots pr-drain-off pr-drain-projects pr-freeze parent-branch-rows}"

# The one inherited item composed from a primary base plus the home's own lines
# (see the header) instead of copied whole.
FM_BRIEF_INCLUDE_FILE="brief-include.md"

# firstmate-role additionally carries a proof-of-state receipt: a scoped role
# grant (or its recorded absence) authorizes a secondmate home only while
# config/.fm-inherit-firstmate-role.generation there proves the exact bytes the
# primary last published, so revocation converges and a grant without a matching
# receipt is dead on arrival. The receipt proves consistency, not provenance;
# deliberately forged local records are out of scope. Both routes publish the
# primary's resolved role (fm_role_inherit_payload) rather than its raw file, so
# a primary file its own resolver rejects propagates as an absence, never as a
# grant. The remote route's receiver already writes that same receipt through
# its generation machinery; the local route commits
# it in propagate_secondmate_inheritance, and a failed propagation removes it
# rather than leaving a stale proof. bin/fm-role-lib.sh owns how the grant and
# receipt are interpreted.
#
# office-authority carries the same receipt, but its payload is computed per
# destination: fm_office_inherit_payload (bin/fm-office-authority-lib.sh, which
# owns the record and when a destination receives one) resolves only the
# destination's own office line, so every other secondmate receives an absence
# and a plain secondmate that never held a record gains no file and no receipt.
# Local publication stages the record and receipt together, preserving the
# previous publication when validation or staging fails.
# The destination id comes from the caller's registry or task record, never
# from the destination home; with no id the payload is an absence.
#
# office-feed carries no receipt and only ever reaches a remote office: the
# remote route's sender builds it per destination (fm_office_feed_payload in
# bin/fm-office-feed-lib.sh, which owns what it holds), and the primary has no
# such file of its own, so a local route mirrors it as an absence.
FM_RECEIPT_INHERITABLE_CONFIG="firstmate-role office-authority"

# Items whose value is a home-SESSION enablement decision rather than durable
# local configuration. They are inherited at the launch convergence point, where
# the primary also hands the new process its frozen on/off decision, and left
# untouched by live convergence into an already-running home, whose decision is
# already frozen for its current session (bin/fm-trace-context-lib.sh).
FM_SESSION_SCOPED_INHERITABLE_CONFIG="trace-context"

# True when <item> is session-scoped in the sense above.
fm_config_inherit_item_session_scoped() {  # <item>
  local item=$1 candidate
  for candidate in $FM_SESSION_SCOPED_INHERITABLE_CONFIG; do
    [ "$candidate" = "$item" ] && return 0
  done
  return 1
}

# The complete declared inherited-material set as home-relative paths, one per
# line, in propagation order: every FM_INHERITABLE_CONFIG item under config/,
# then the one shared data file. This is what remote senders and receivers
# derive from, so both ends of a transfer agree by construction.
fm_config_inherit_items() {
  local item
  for item in $FM_INHERITABLE_CONFIG; do
    printf 'config/%s\n' "$item"
  done
  printf '%s\n' "$FM_SHARED_CAPTAIN_REL"
}

fm_config_source_present() {
  perl -MErrno=ENOENT -e '
    if (lstat $ARGV[0]) { print 1 }
    elsif ($! == ENOENT) { print 0 }
    else { die "error: cannot inspect configuration source at $ARGV[0]: $!\n" }
  ' -- "$1"
}

fm_inherit_file_mode() {
  if [ "$(uname)" = Darwin ]; then
    /usr/bin/stat -f %Lp "$1" 2>/dev/null
  else
    stat -c %a "$1" 2>/dev/null
  fi
}

fm_inherit_file_device() {
  if [ "$(uname)" = Darwin ]; then
    /usr/bin/stat -f %d "$1" 2>/dev/null
  else
    stat -c %d "$1" 2>/dev/null
  fi
}

fm_inherit_file_link_count() {
  if [ "$(uname)" = Darwin ]; then
    /usr/bin/stat -f %l "$1" 2>/dev/null
  else
    stat -c %h "$1" 2>/dev/null
  fi
}

fm_inherit_sha256() {
  local digest
  if command -v shasum >/dev/null 2>&1; then
    digest=$(shasum -a 256 "$1" 2>/dev/null | awk '{print $1}')
  elif command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum "$1" 2>/dev/null | awk '{print $1}')
  else
    return 1
  fi
  [ -n "$digest" ] || return 1
  printf '%s\n' "$digest"
}

copy_inheritable_file() {
  local src=$1 dest=$2 dest_parent tmp
  if [ -e "$dest" ] && [ ! -f "$dest" ] && [ ! -L "$dest" ]; then
    return 1
  fi
  dest_parent=${dest%/*}
  [ -n "$dest_parent" ] && [ "$dest_parent" != "$dest" ] || return 1
  mkdir -p "$dest_parent" 2>/dev/null || return 1
  tmp=$(mktemp "$dest_parent/.fm-inherit.XXXXXX" 2>/dev/null) || return 1
  if ! cp "$src" "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  if [ -L "$dest" ] && ! rm -f "$dest" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  if mv -f "$tmp" "$dest" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

destination_allows_inherited_item() {
  local dest_config=$1 item=$2 dest_parent dest_name dest_parent_abs top dest_path rel_path
  dest_parent=${dest_config%/*}
  dest_name=${dest_config##*/}
  [ -n "$dest_parent" ] && [ "$dest_parent" != "$dest_config" ] || return 1
  dest_parent_abs=$(cd "$dest_parent" 2>/dev/null && pwd -P) || return 1
  if ! git -C "$dest_parent_abs" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    return 0
  fi
  top=$(git -C "$dest_parent_abs" rev-parse --show-toplevel 2>/dev/null) || return 1
  dest_path="$dest_parent_abs/$dest_name/$item"
  case "$dest_path" in
    "$top"/*) rel_path=${dest_path#"$top"/} ;;
    *) return 1 ;;
  esac
  git -C "$top" check-ignore -q -- "$rel_path" 2>/dev/null
}

# propagate_inheritable_config <src-config-dir> <dest-config-dir>
# Copy each declared inheritable item from the primary's config dir (src) into a
# secondmate home's config dir (dest). SILENT on stdout - callers parse stdout,
# so this writes nothing there. It emits concise stderr diagnostics only for
# notable events: a guard skip or a copy/remove error. A source item that is
# present is copied only when its content differs (idempotent: a re-run never
# churns mtimes). A source item proven absent is mirrored as a missing
# destination item, so clearing the primary's value clears it downstream too
# (primary-authoritative). Inspection errors or existing nonregular sources
# leave that destination item unchanged and report an error; inaccessible paths
# and dangling source links must never silently remove an inherited grant.
# The destination dir is created lazily, only when there is something to copy;
# absence on both sides is a no-op. When FM_CONFIG_INHERIT_REPORT points at a writable
# file, one tab-separated line per item is appended there:
#   <item> <status> <reason>
# Status is pushed, unchanged, skipped, or error. Skipped items are warnings and
# do not affect the exit code. Returns non-zero only when a real propagation
# error, such as copy or remove failure, occurs.
record_inheritable_config_result() {
  local item=$1 status=$2 reason=${3:-} receipt
  if [ "$item" != office-authority ] && fm_config_inherit_item_has_receipt "$item" && [ -n "${FM_INHERIT_DEST_CONFIG:-}" ]; then
    # A receipt-bearing item is provable only through its receipt: write it
    # for converged outcomes that produced a destination state (a copied
    # payload or a mirrored absence), and drop it for every outcome that wrote
    # nothing, so a stale positive proof never outlives the propagation that
    # failed to prove the parent's current value. An unchanged outcome with no
    # destination file is a no-op state - no receipt is written and none needs
    # to exist.
    receipt="$FM_INHERIT_DEST_CONFIG/.fm-inherit-$item.generation"
    case $status in
    pushed)
      if ! fm_inherit_receipt_commit "$receipt" "$FM_INHERIT_DEST_CONFIG/$item"; then
        status=error
        reason="could not commit the $item inheritance receipt"
        warn_inheritable_config_error "$item" "$FM_INHERIT_DEST_CONFIG/$item" "$reason"
        FM_INHERIT_RECEIPT_FAILED=1
      fi
      ;;
    unchanged)
      if [ -f "$FM_INHERIT_DEST_CONFIG/$item" ] && [ ! -L "$FM_INHERIT_DEST_CONFIG/$item" ]; then
        if ! fm_inherit_receipt_commit "$receipt" "$FM_INHERIT_DEST_CONFIG/$item"; then
          status=error
          reason="could not commit the $item inheritance receipt"
          warn_inheritable_config_error "$item" "$FM_INHERIT_DEST_CONFIG/$item" "$reason"
          FM_INHERIT_RECEIPT_FAILED=1
        fi
      else
        rm -f "$receipt" 2>/dev/null || true
      fi
      ;;
    *)
      rm -f "$receipt" 2>/dev/null || true
      ;;
    esac
  fi
  [ -n "${FM_CONFIG_INHERIT_REPORT:-}" ] || return 0
  printf '%s\t%s\t%s\n' "$item" "$status" "$reason" >> "$FM_CONFIG_INHERIT_REPORT" 2>/dev/null || true
}

# True when <item> carries a proof-of-state receipt (see the header).
fm_config_inherit_item_has_receipt() {  # <item>
  case " $FM_RECEIPT_INHERITABLE_CONFIG " in *" $1 "*) return 0 ;; esac
  return 1
}

# fm_inherit_receipt_commit <receipt> <payload> [<previous-receipt>] - commit the
# proof of a receipt-bearing item's destination state in the same 4-line record
# the remote receiver's generation file carries: <generation> <bytes> <sha256>
# <put|absent>; <payload> present is a put of its bytes, absent an absent
# record. The generation continues the receipt's own sequence (prior value + 1,
# or 1), so a local commit never outpaces the remote route's monotonic counter
# with an unrelated clock value and later remote pushes are not refused as
# superseded. Written atomically at mode 0600 like the receiver's own
# commit_generation, so a torn or world-readable proof can never land.
fm_inherit_receipt_commit() {
  local receipt=$1 dest=$2 previous=${3:-$1} dest_config gen bytes sha cmd tmp prior_gen
  dest_config=${receipt%/*}
  [ -d "$dest_config" ] && [ ! -L "$dest_config" ] || return 1
  gen=1
  if [ -f "$previous" ] && [ ! -L "$previous" ]; then
    IFS= read -r prior_gen <"$previous" 2>/dev/null || prior_gen=
    case $prior_gen in
    '' | *[!0-9]*) ;;
    *) gen=$((prior_gen + 1)) ;;
    esac
  fi
  tmp=$(umask 077 && mktemp "$dest_config/.inherit-receipt.XXXXXX" 2>/dev/null) || return 1
  if [ -n "$dest" ] && [ -f "$dest" ] && [ ! -L "$dest" ]; then
    cmd=put
    bytes=$(wc -c <"$dest" 2>/dev/null | tr -d '[:space:]') || {
      rm -f "$tmp" 2>/dev/null
      return 1
    }
    sha=$(fm_inherit_sha256 "$dest") || {
      rm -f "$tmp" 2>/dev/null
      return 1
    }
  else
    cmd=absent
    bytes=0
    # The staged temp is still empty, so hashing it yields the empty-payload
    # digest the remote receiver requires on an absent record.
    sha=$(fm_inherit_sha256 "$tmp") || {
      rm -f "$tmp" 2>/dev/null
      return 1
    }
  fi
  printf '%s\n%s\n%s\n%s\n' "$gen" "$bytes" "$sha" "$cmd" >"$tmp" || {
    rm -f "$tmp" 2>/dev/null
    return 1
  }
  chmod 600 "$tmp" 2>/dev/null || {
    rm -f "$tmp" 2>/dev/null
    return 1
  }
  mv -f "$tmp" "$receipt" 2>/dev/null || {
    rm -f "$tmp" 2>/dev/null
    return 1
  }
  return 0
}

# Stage both files before replacing either live file. The caller holds the
# inheritance lock. Keep the previous record for rollback if the receipt
# rename fails. An empty source is an explicit revocation.
fm_inherit_office_authority_commit() (  # <destination> <source-or-empty> <status>
  local dest=$1 src=$2 status=$3 config=${1%/*} receipt stage
  receipt="$config/.fm-inherit-office-authority.generation"
  [ ! -L "$config" ] || return 1
  mkdir -p "$config" 2>/dev/null || return 1
  stage=$(mktemp -d "$config/.fm-office-authority.XXXXXX") || return 1
  trap 'rm -rf -- "$stage"' EXIT
  if [ "$status" = pushed ]; then
    if [ -e "$dest" ] || [ -L "$dest" ]; then
      { [ -f "$dest" ] || [ -L "$dest" ]; } && cp -pP "$dest" "$stage/previous" || return 1
    fi
    if [ -n "$src" ]; then
      copy_inheritable_file "$src" "$stage/record" || return 1
      src="$stage/record"
    fi
  fi
  fm_inherit_receipt_commit "$stage/receipt" "$src" "$receipt" || return 1
  # rename() addresses the exact destination, even when it is a symlink.
  perl -e '
    my ($stage, $dest, $receipt, $status, $source) = @ARGV;
    if ($status eq "pushed") {
      if (length $source) {
        rename "$stage/record", $dest or die "cannot publish authority record: $!\n";
      } else {
        unlink $dest or die "cannot remove authority record: $!\n";
      }
    }
    exit 0 if rename "$stage/receipt", $receipt;
    my $error = $!;
    if ($status eq "pushed") {
      if (-e "$stage/previous" || -l "$stage/previous") {
        rename "$stage/previous", $dest or die "cannot restore authority record: $!\n";
      } else {
        unlink $dest or die "cannot undo new authority record: $!\n";
      }
    }
    die "cannot publish authority receipt: $error\n";
  ' -- "$stage" "$dest" "$receipt" "$status" "$src"
)

propagate_office_authority() {  # <source> <source-present> <destination>
  local src=$1 present=$2 dest=$3 status=unchanged reason=
  if [ "$present" = 0 ] && [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
    record_inheritable_config_result office-authority unchanged
    return
  fi
  if ! destination_allows_inherited_item "${dest%/*}" office-authority; then
    reason=$(inheritable_config_skip_reason)
    warn_inheritable_config_skip office-authority "${dest%/*}" "$reason"
    record_inheritable_config_result office-authority skipped "$reason"
    return
  fi
  if [ "$present" = 0 ]; then
    src=
    status=pushed
    reason="mirrored primary absence"
  elif [ -L "$dest" ] || [ ! -f "$dest" ] || ! cmp -s "$src" "$dest"; then
    status=pushed
  fi
  if ! fm_inherit_office_authority_commit "$dest" "$src" "$status"; then
    reason="could not commit the office-authority record and receipt"
    warn_inheritable_config_error office-authority "$dest" "$reason"
    record_inheritable_config_result office-authority error "$reason"
    return 1
  fi
  record_inheritable_config_result office-authority "$status" "$reason"
}

# fm_inherit_receipt_put_prior <receipt> - print "<bytes> <sha256>" of the put
# payload a well-formed record proves, or "0 -" for an absent, missing, or
# malformed record, which then proves no base.
fm_inherit_receipt_put_prior() {
  local receipt=$1 gen='' bytes='' sha='' cmd=''
  if [ -f "$receipt" ] && [ ! -L "$receipt" ]; then
    { IFS= read -r gen && IFS= read -r bytes && IFS= read -r sha && IFS= read -r cmd; } <"$receipt" 2>/dev/null || cmd=
  fi
  case "$bytes" in ''|*[!0-9]*) cmd= ;; esac
  case "$sha" in *[!0-9a-fA-F]*) cmd= ;; esac
  if [ "$cmd" = put ] && [ "${#sha}" -eq 64 ]; then
    printf '%s %s\n' "$bytes" "$(printf '%s' "$sha" | tr 'A-F' 'a-f')"
  else
    printf '0 -\n'
  fi
}

# fm_brief_include_drop_base_runs <base-file> <own> <out>
# Copy <own> to <out> without any contiguous run of lines that is a whole copy
# of the base, and without any line that is byte-identical to a base line in the
# same context when it is 40 bytes or longer and does not start with "<!-- " (a
# project or kind marker, whose pairs must stay balanced). The same context is
# the same enclosing project and kind markers (or none) and outside a code fence
# on both sides. Every other line stays exactly as it is, so an edited line of an
# older base copy survives and its unchanged lines go.
fm_brief_include_drop_base_runs() {
  local final=1
  [ "$(tail -c 1 "$2" | wc -l | tr -d ' ')" = 1 ] || final=0
  LC_ALL=C awk -v final="$final" '
    FNR == 1 { p = ""; k = ""; f = 0 }
    /^<!-- \/project -->$/ { p = "" }
    /^<!-- project: .* -->$/ { p = $0 }
    /^<!-- \/kind -->$/ { k = "" }
    /^<!-- kind: .* -->$/ { k = $0 }
    { if ($0 ~ /^[ \t]*```/) { f = !f; ctx = "" } else ctx = f ? "" : p SUBSEP k SUBSEP $0 }
    FNR == NR { base[++n] = $0; if (ctx != "") inbase[ctx] = 1; next }
    { own[++m] = $0; key[m] = ctx }
    END {
      for (i = 1; i <= m; ) {
        hit = (n > 0 && i + n - 1 <= m)
        for (k = 1; hit && k <= n; k++) if (own[i + k - 1] != base[k]) hit = 0
        if (hit) { i += n; continue }
        if (length(own[i]) >= 40 && substr(own[i], 1, 5) != "<!-- " && key[i] in inbase) { i++; continue }
        out[++o] = own[i++]
      }
      for (j = 1; j <= o; j++) printf "%s%s", out[j], (j < o || final) ? "\n" : ""
    }
  ' "$1" "$2" >"$3"
}

# fm_brief_include_trim_sep <work-dir>
# Drop the one newline that separated a stripped <work>/prefix without a final
# newline from the own lines in <work>/own.
fm_brief_include_trim_sep() {
  [ "$(tail -c 1 "$1/prefix" | wc -l | tr -d ' ')" = 0 ] || return 0
  [ "$(head -c 1 "$1/own" | wc -l | tr -d ' ')" = 1 ] || return 0
  tail -c +2 "$1/own" >"$1/own.trim" && mv -f "$1/own.trim" "$1/own"
}

# fm_brief_include_compose <base-file-or-empty> <dest> <prior-bytes> <prior-sha256> <out>
# Write the composed brief include to <out>: the base bytes, then the home's own
# lines from <dest>, less any whole copy of the base inside them and any long
# line that repeats a base line (fm_brief_include_drop_base_runs). The own lines
# are what follows the first <prior-bytes>
# bytes of <dest> when those bytes still hash to <prior-sha256> (the base last
# published there); otherwise what follows a leading copy of the current base;
# otherwise the whole of <dest>, so an edit inside the old base is re-appended
# below the new one rather than lost. A newline is added between a base without
# one and the own lines, and dropped again when that base is stripped.
fm_brief_include_compose() {
  local base=$1 dest=$2 prior_bytes=$3 prior_sha=$4 out=$5 work strip=0 base_bytes=0 status=0
  work=$(mktemp -d "${TMPDIR:-/tmp}/fm-brief-include.XXXXXX" 2>/dev/null) || return 1
  [ -z "$base" ] || base_bytes=$(LC_ALL=C wc -c <"$base" | tr -d ' ') || status=1
  : >"$work/own" || status=1
  if [ "$status" -eq 0 ] && [ -f "$dest" ]; then
    if [ "$prior_bytes" -gt 0 ] 2>/dev/null \
      && head -c "$prior_bytes" "$dest" >"$work/prefix" 2>/dev/null \
      && [ "$(LC_ALL=C wc -c <"$work/prefix" | tr -d ' ')" = "$prior_bytes" ] \
      && [ "$(fm_inherit_sha256 "$work/prefix")" = "$prior_sha" ]; then
      strip=$prior_bytes
    elif [ "$base_bytes" -gt 0 ] && head -c "$base_bytes" "$dest" | cmp -s - "$base"; then
      strip=$base_bytes
      cp "$base" "$work/prefix" || status=1
    fi
    tail -c +"$((strip + 1))" "$dest" >"$work/own" || status=1
    [ "$status" -ne 0 ] || [ "$strip" -eq 0 ] || fm_brief_include_trim_sep "$work" || status=1
    # Heal a file that repeats the base: drop a whole copy of the prior base
    # (known by its bytes and sha256) from the start of the own lines, and every
    # whole copy of the current base. Any other line is the home's own.
    while [ "$status" -eq 0 ] && [ "$strip" -eq "$prior_bytes" ] 2>/dev/null && [ "$strip" -gt 0 ] \
      && head -c "$strip" "$work/own" >"$work/prefix" 2>/dev/null \
      && [ "$(LC_ALL=C wc -c <"$work/prefix" | tr -d ' ')" = "$strip" ] \
      && [ "$(fm_inherit_sha256 "$work/prefix")" = "$prior_sha" ]; do
      { tail -c +"$((strip + 1))" "$work/own" >"$work/own.heal" && mv -f "$work/own.heal" "$work/own" \
        && fm_brief_include_trim_sep "$work"; } || status=1
    done
    if [ "$status" -eq 0 ] && [ "$base_bytes" -gt 0 ] && [ -s "$work/own" ]; then
      fm_brief_include_drop_base_runs "$base" "$work/own" "$work/own.heal" \
        && mv -f "$work/own.heal" "$work/own" || status=1
    fi
  fi
  if [ "$status" -eq 0 ]; then
    {
      [ -z "$base" ] || cat "$base"
      if [ -s "$work/own" ]; then
        if [ "$base_bytes" -gt 0 ] && [ "$(tail -c 1 "$base" | wc -l | tr -d ' ')" = 0 ]; then
          printf '\n'
        fi
        cat "$work/own"
      fi
    } >"$out" || status=1
  fi
  rm -rf "$work"
  return "$status"
}

# propagate_brief_include <src> <source-present> <dest-config>
# Run the local route's composed write under the destination's inherit lock, the
# one fm-remote-inherit.sh takes for the same item, so a push never reads a
# generation record while another push is between its file write and its
# record commit. A destination config dir that does not exist yet has nothing to
# race on and takes no lock.
propagate_brief_include() {
  local dest_config=$3 lock='' snap='' rc
  if [ -d "$dest_config" ] && [ ! -L "$dest_config" ]; then
    type fm_lock_acquire_wait >/dev/null 2>&1 \
      || . "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-wake-lib.sh"
    lock="$dest_config/.fm-inherit-$FM_BRIEF_INCLUDE_FILE.lock"
    if ! fm_lock_acquire_wait "$lock"; then
      warn_inheritable_config_error "$FM_BRIEF_INCLUDE_FILE" "$dest_config" "cannot lock inherited destination"
      record_inheritable_config_result "$FM_BRIEF_INCLUDE_FILE" error "cannot lock inherited destination"
      return 1
    fi
  fi
  # Compose and record from one snapshot of the base: the record is committed
  # after the file write, and a primary edit in between must not be recorded as
  # a base the home's file never carried.
  if [ "$2" = 1 ] && [ -f "$1" ] && snap=$(mktemp "${TMPDIR:-/tmp}/fm-inherit-base.XXXXXX" 2>/dev/null) && cp "$1" "$snap" 2>/dev/null; then
    propagate_brief_include_locked "$snap" "$2" "$3"
  else
    [ -z "$snap" ] || rm -f "$snap"
    snap=''
    propagate_brief_include_locked "$@"
  fi
  rc=$?
  [ -z "$snap" ] || rm -f "$snap"
  [ -z "$lock" ] || fm_lock_release "$lock" || true
  return "$rc"
}

# propagate_brief_include_locked <src> <source-present> <dest-config>
# The local route's composed write of brief-include.md, recorded through the
# same per-item report as every other item. An empty composition leaves no
# destination file; the receipt records the base published, or its absence.
propagate_brief_include_locked() {
  local src=$1 present=$2 dest_config=$3 item=$FM_BRIEF_INCLUDE_FILE dest receipt base='' prior stage reason status
  dest="$dest_config/$item"
  receipt="$dest_config/.fm-inherit-$item.generation"
  if [ "$present" = 1 ] && [ ! -f "$src" ]; then
    reason="primary source is not a regular file"
    warn_inheritable_config_error "$item" "$src" "$reason"
    record_inheritable_config_result "$item" error "$reason"
    return 1
  fi
  if [ "$present" = 0 ] && [ ! -e "$dest" ] && [ ! -L "$dest" ]; then
    record_inheritable_config_result "$item" unchanged ""
    return 0
  fi
  if [ -L "$dest" ] || { [ -e "$dest" ] && [ ! -f "$dest" ]; }; then
    reason="destination is not a regular file"
    warn_inheritable_config_error "$item" "$dest" "$reason"
    record_inheritable_config_result "$item" error "$reason"
    return 1
  fi
  if ! destination_allows_inherited_item "$dest_config" "$item"; then
    reason=$(inheritable_config_skip_reason)
    warn_inheritable_config_skip "$item" "$dest_config" "$reason"
    record_inheritable_config_result "$item" skipped "$reason"
    return 0
  fi
  [ "$present" = 0 ] || base=$src
  prior=$(fm_inherit_receipt_put_prior "$receipt")
  stage=$(mktemp "${TMPDIR:-/tmp}/fm-inherit-brief-include.XXXXXX" 2>/dev/null) || stage=
  if [ -z "$stage" ] || ! fm_brief_include_compose "$base" "$dest" "${prior%% *}" "${prior#* }" "$stage"; then
    [ -z "$stage" ] || rm -f "$stage"
    reason="failed to compose"
    warn_inheritable_config_error "$item" "$dest" "$reason"
    record_inheritable_config_result "$item" error "$reason"
    return 1
  fi
  status=unchanged
  if [ -s "$stage" ]; then
    if [ ! -f "$dest" ] || ! cmp -s "$stage" "$dest"; then
      copy_inheritable_file "$stage" "$dest" && status=pushed || status=error
    fi
  elif [ -e "$dest" ]; then
    rm -f "$dest" 2>/dev/null && status=pushed || status=error
  fi
  rm -f "$stage"
  if [ "$status" != error ] && [ -d "$dest_config" ] && ! fm_inherit_receipt_commit "$receipt" "$base"; then
    status=error
  fi
  if [ "$status" = error ]; then
    reason="failed to write the composed file or its receipt"
    warn_inheritable_config_error "$item" "$dest" "$reason"
    record_inheritable_config_result "$item" error "$reason"
    return 1
  fi
  record_inheritable_config_result "$item" "$status" ""
}

inheritable_config_skip_reason() {
  printf '%s' "destination does not allow inherited item (not gitignored or guard failed)"
}

warn_inheritable_config_skip() {
  local item=$1 dest_config=$2 reason=$3
  echo "fm-config-inherit: warning: skipped $item for $dest_config: $reason" >&2
}

warn_inheritable_config_error() {
  local item=$1 dest=$2 reason=$3
  echo "fm-config-inherit: error: $reason $item at $dest" >&2
}

# Prints nothing and returns 0 when the header carries every required phrase.
# Otherwise prints the first required phrase it did not find on stdout and
# returns 1, so a caller can name the concrete gap instead of a generic
# rejection. The accept set itself is unchanged.
shared_captain_header_valid() {
  local src=$1 head
  head=$(sed -n '1,12p' "$src" 2>/dev/null) || return 1
  case "$head" in *main-authoritative*) ;; *) printf '%s' "main-authoritative"; return 1 ;; esac
  case "$head" in *"read-only in secondmate homes"*) ;; *) printf '%s' "read-only in secondmate homes"; return 1 ;; esac
  case "$head" in *"must not be edited there"*) ;; *) printf '%s' "must not be edited there"; return 1 ;; esac
  case "$head" in *"main firstmate"*) ;; *) printf '%s' "main firstmate"; return 1 ;; esac
  case "$head" in *"marked status"*|*"document pointer"*) ;; *) printf '%s' "marked status\" or \"document pointer"; return 1 ;; esac
}

shared_captain_dir_safe() {
  local dir=$1
  [ -n "$dir" ] || return 1
  if [ -e "$dir" ] || [ -L "$dir" ]; then
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
  else
    mkdir -p "$dir" 2>/dev/null || return 1
  fi
  [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
}

shared_captain_file_safe_existing() {
  local path=$1
  [ -f "$path" ] && [ ! -L "$path" ] || return 1
  [ "$(fm_inherit_file_link_count "$path")" = 1 ]
}

restore_shared_captain_readonly() {
  local dest=$1
  [ -e "$dest" ] || [ -L "$dest" ] || return 0
  shared_captain_file_safe_existing "$dest" || return 1
  chmod "$FM_SHARED_CAPTAIN_MODE" "$dest" 2>/dev/null || return 1
}

shared_captain_inherited_receipt_path() {
  printf '%s/.%s.inherited\n' "$1" "$FM_SHARED_CAPTAIN_FILE"
}

# Prints the recorded SHA-256 when the receipt is a safe ordinary file containing
# exactly one 64-hex digest. Returns 1 for every other receipt state, which the
# callers treat as "no usable receipt" and answer by quarantining first.
shared_captain_read_inherited_hash() {
  local parent=$1 path hash
  path=$(shared_captain_inherited_receipt_path "$parent")
  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    return 1
  fi
  shared_captain_file_safe_existing "$path" || return 1
  hash=$(awk '
    NR == 1 { digest = $0; next }
    { extra = 1 }
    END { if (extra || NR != 1) exit 1; print digest }
  ' "$path" 2>/dev/null) || return 1
  case "$hash" in
    *[!a-f0-9]*) return 1 ;;
  esac
  [ "${#hash}" -eq 64 ] || return 1
  printf '%s\n' "$hash"
}

shared_captain_write_inherited_hash() {
  local parent=$1 hash=$2 path tmp
  shared_captain_dir_safe "$parent" || return 1
  path=$(shared_captain_inherited_receipt_path "$parent")
  tmp=$(mktemp "$parent/.fm-captain-shared-inherited.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s\n' "$hash" > "$tmp"; then
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  chmod 0600 "$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null || true; return 1; }
  shared_captain_file_safe_existing "$tmp" || { rm -f "$tmp" 2>/dev/null || true; return 1; }
  if mv -f -- "$tmp" "$path" 2>/dev/null; then
    shared_captain_file_safe_existing "$path" || return 1
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

shared_captain_remove_inherited_receipt() {
  local parent=$1 path
  path=$(shared_captain_inherited_receipt_path "$parent")
  [ -e "$path" ] || [ -L "$path" ] || return 0
  shared_captain_file_safe_existing "$path" || return 1
  rm -f -- "$path" 2>/dev/null
}

# Record hash after the destination already matches that generation. Skip a
# rewrite when the receipt already names the same digest.
shared_captain_record_inherited_hash() {
  local parent=$1 hash=$2 current
  if current=$(shared_captain_read_inherited_hash "$parent" 2>/dev/null); then
    [ "$current" = "$hash" ] && return 0
  fi
  shared_captain_write_inherited_hash "$parent" "$hash"
}

shared_captain_quarantine_existing_for_hash() {
  local parent=$1 hash=$2 artifact artifact_hash
  for artifact in "$parent"/."$FM_SHARED_CAPTAIN_FILE".quarantine.*."$hash" "$parent"/."$FM_SHARED_CAPTAIN_FILE".quarantine.*."$hash".[0-9]*; do
    [ -e "$artifact" ] || [ -L "$artifact" ] || continue
    shared_captain_file_safe_existing "$artifact" || return 1
    artifact_hash=$(fm_inherit_sha256 "$artifact") || return 1
    [ "$artifact_hash" = "$hash" ] || continue
    printf '%s\n' "$artifact"
    return 0
  done
  return 1
}

shared_captain_quarantine_name() {
  local parent=$1 hash=$2 stamp base candidate n
  stamp=$(date -u +%Y%m%dT%H%M%SZ 2>/dev/null) || return 1
  base="$parent/.$FM_SHARED_CAPTAIN_FILE.quarantine.$stamp.$hash"
  candidate=$base
  n=0
  while [ -e "$candidate" ] || [ -L "$candidate" ]; do
    n=$((n + 1))
    candidate="$base.$n"
  done
  printf '%s\n' "$candidate"
}

quarantine_shared_captain_dest() {
  local dest=$1 dest_parent=$2 dest_hash artifact existing
  shared_captain_file_safe_existing "$dest" || return 1
  dest_hash=$(fm_inherit_sha256 "$dest") || return 1
  if existing=$(shared_captain_quarantine_existing_for_hash "$dest_parent" "$dest_hash" 2>/dev/null); then
    chmod u+w "$dest" 2>/dev/null || return 1
    if rm -f -- "$dest" 2>/dev/null; then
      printf '%s\n' "$existing"
      return 0
    fi
    restore_shared_captain_readonly "$dest" || true
    return 1
  fi
  artifact=$(shared_captain_quarantine_name "$dest_parent" "$dest_hash") || return 1
  chmod u+w "$dest" 2>/dev/null || return 1
  if mv -- "$dest" "$artifact" 2>/dev/null; then
    chmod 0600 "$artifact" 2>/dev/null || return 1
    shared_captain_file_safe_existing "$artifact" || return 1
    printf '%s\n' "$artifact"
    return 0
  fi
  restore_shared_captain_readonly "$dest" || true
  return 1
}

copy_shared_captain_file() {
  local src=$1 dest=$2 dest_parent tmp
  dest_parent=${dest%/*}
  shared_captain_dir_safe "$dest_parent" || return 1
  tmp=$(mktemp "$dest_parent/.fm-captain-shared.XXXXXX" 2>/dev/null) || return 1
  if ! cp "$src" "$tmp" 2>/dev/null; then
    rm -f "$tmp" 2>/dev/null || true
    return 1
  fi
  chmod 0600 "$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null || true; return 1; }
  shared_captain_file_safe_existing "$tmp" || { rm -f "$tmp" 2>/dev/null || true; return 1; }
  if mv -f -- "$tmp" "$dest" 2>/dev/null; then
    chmod "$FM_SHARED_CAPTAIN_MODE" "$dest" 2>/dev/null || return 1
    shared_captain_file_safe_existing "$dest" || return 1
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

propagate_shared_captain_preferences() {
  local src_data=$1 dest_data=$2 src dest src_hash dest_hash dest_parent dest_home
  local quarantine inherited_hash reason rc missing
  [ -n "$src_data" ] || return 1
  [ -n "$dest_data" ] || return 1
  src="$src_data/$FM_SHARED_CAPTAIN_FILE"
  dest="$dest_data/$FM_SHARED_CAPTAIN_FILE"
  dest_parent=${dest%/*}
  dest_home=${dest_data%/data}
  rc=0

  if [ -e "$src" ] || [ -L "$src" ]; then
    if ! shared_captain_file_safe_existing "$src"; then
      reason="unsafe primary source"
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$src" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      return 1
    fi
    if ! missing=$(shared_captain_header_valid "$src"); then
      reason="primary source header missing required main-authoritative warning"
      [ -z "$missing" ] || reason="$reason: missing \"$missing\""
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$src" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      return 1
    fi
    src_hash=$(fm_inherit_sha256 "$src") || {
      reason="failed to hash primary source"
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$src" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      return 1
    }
    if [ -e "$dest" ] || [ -L "$dest" ]; then
      if ! shared_captain_file_safe_existing "$dest"; then
        reason="unsafe destination"
        warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
        record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
        return 1
      fi
      dest_hash=$(fm_inherit_sha256 "$dest") || {
        reason="failed to hash destination"
        warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
        record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
        restore_shared_captain_readonly "$dest" || true
        return 1
      }
      inherited_hash=$(shared_captain_read_inherited_hash "$dest_parent" 2>/dev/null) || inherited_hash=
      if [ "$src_hash" = "$dest_hash" ]; then
        if restore_shared_captain_readonly "$dest" \
          && shared_captain_record_inherited_hash "$dest_parent" "$dest_hash"; then
          record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" unchanged ""
          return 0
        fi
        reason="failed to restore read-only mode or record inherited generation"
        warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
        record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
        return 1
      fi
      if ! shared_captain_dir_safe "$dest_parent"; then
        reason="unsafe destination directory"
        warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest_parent" "$reason"
        record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
        restore_shared_captain_readonly "$dest" || true
        return 1
      fi
      if [ "$dest_hash" != "$inherited_hash" ]; then
        if ! quarantine=$(quarantine_shared_captain_dest "$dest" "$dest_parent"); then
          reason="failed to quarantine divergent destination"
          warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
          record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
          restore_shared_captain_readonly "$dest" || true
          return 1
        fi
        printf 'SECONDMATE_SYNC: secondmate home %s: quarantined %s drift at %s\n' "$dest_home" "$FM_SHARED_CAPTAIN_REL" "$quarantine"
      fi
    elif ! shared_captain_dir_safe "$dest_parent"; then
      reason="unsafe destination directory"
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest_parent" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      return 1
    fi
    if copy_shared_captain_file "$src" "$dest"; then
      if shared_captain_record_inherited_hash "$dest_parent" "$src_hash"; then
        if [ -n "${quarantine:-}" ]; then
          record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" pushed "quarantined local drift at $quarantine"
        else
          record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" pushed ""
        fi
      else
        reason="failed to record inherited generation"
        warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
        record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
        rc=1
      fi
    else
      reason="failed to copy"
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      rc=1
    fi
  elif [ -e "$dest" ] || [ -L "$dest" ]; then
    if ! shared_captain_file_safe_existing "$dest"; then
      reason="unsafe destination"
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      return 1
    fi
    if ! shared_captain_dir_safe "$dest_parent"; then
      reason="unsafe destination directory"
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest_parent" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      restore_shared_captain_readonly "$dest" || true
      return 1
    fi
    if quarantine=$(quarantine_shared_captain_dest "$dest" "$dest_parent"); then
      shared_captain_remove_inherited_receipt "$dest_parent" || true
      printf 'SECONDMATE_SYNC: secondmate home %s: quarantined %s drift at %s\n' "$dest_home" "$FM_SHARED_CAPTAIN_REL" "$quarantine"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" pushed "mirrored primary absence after quarantining local copy at $quarantine"
    else
      reason="failed to quarantine destination before mirroring primary absence"
      warn_inheritable_config_error "$FM_SHARED_CAPTAIN_REL" "$dest" "$reason"
      record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" error "$reason"
      restore_shared_captain_readonly "$dest" || true
      rc=1
    fi
  else
    shared_captain_remove_inherited_receipt "$dest_parent" || true
    record_inheritable_config_result "$FM_SHARED_CAPTAIN_REL" unchanged ""
  fi
  return "$rc"
}

propagate_secondmate_inheritance() {  # <src-home> <dest-home> [src-config] [src-data] [dest-id]
  local src_home=$1 dest_home=$2 src_config=${3:-} src_data=${4:-} dest_id=${5:-} rc
  [ -n "$src_home" ] || return 1
  [ -n "$dest_home" ] || return 1
  [ -n "$src_config" ] || src_config="$src_home/config"
  [ -n "$src_data" ] || src_data="$src_home/data"
  rc=0
  propagate_inheritable_config "$src_config" "$dest_home/config" "$src_home" "$dest_id" "$src_data" || rc=1
  propagate_shared_captain_preferences "$src_data" "$dest_home/data" || rc=1
  return "$rc"
}

propagate_inheritable_config() {  # <src-config> <dest-config> [src-home] [dest-id] [src-data]
  local src_config=$1 dest_config=$2 src_home=${3:-${1%/*}} dest_id=${4:-} src_data=${5:-} item src dest source_present reason rc
  local prior_dest_config=${FM_INHERIT_DEST_CONFIG-} role_stage=
  [ -n "$src_config" ] || return 1
  [ -n "$dest_config" ] || return 1
  rc=0
  # Dest dir the per-item outcome recorder uses for receipt
  # bookkeeping; restored on return so nested callers keep their own.
  FM_INHERIT_DEST_CONFIG=$dest_config
  FM_INHERIT_RECEIPT_FAILED=
  for item in $FM_INHERITABLE_CONFIG; do
    case "$item" in
      ''|/*|.|..|../*|*/../*|*/..)
        FM_INHERIT_DEST_CONFIG=$prior_dest_config
        [ -z "$role_stage" ] || rm -rf "$role_stage"
        return 1
        ;;
    esac
    if [ "${FM_CONFIG_INHERIT_LIVE:-0}" = 1 ] && fm_config_inherit_item_session_scoped "$item"; then
      record_inheritable_config_result "$item" unchanged "session-scoped"
      continue
    fi
    src="$src_config/$item"
    dest="$dest_config/$item"
    if [ "$item" = firstmate-role ]; then
      if ! { [ -n "$role_stage" ] || role_stage=$(mktemp -d "${TMPDIR:-/tmp}/fm-inherit-role.XXXXXX" 2>/dev/null); } ||
        ! fm_role_inherit_payload "$src_home" "$src_config" "$role_stage/$item"; then
        reason="cannot resolve the primary role"
        warn_inheritable_config_error "$item" "$src" "$reason"
        record_inheritable_config_result "$item" error "$reason"
        rc=1
        continue
      fi
      src="$role_stage/$item"
    fi
    if [ "$item" = office-authority ]; then
      if ! { [ -n "$role_stage" ] || role_stage=$(mktemp -d "${TMPDIR:-/tmp}/fm-inherit-role.XXXXXX" 2>/dev/null); } ||
        ! fm_office_inherit_payload "$src_config" "${src_data:-$src_home/data}" "$dest_id" "${dest_config%/*}" "$role_stage/$item"; then
        reason=${FM_OFFICE_ERROR:-"cannot stage the office authority record"}
        warn_inheritable_config_error "$item" "$dest" "$reason"
        record_inheritable_config_result "$item" error "$reason"
        rc=1
        continue
      fi
      src="$role_stage/$item"
      # The pin names the master's admission digest, so the office's copy must hash the same
      # before the record is published; a failed copy leaves the old record and pin.
      if [ -f "$src" ] && ! fm_office_admission_carry_record "$src" "$src_config" "$dest_config" "${dest_config%/*}"; then
        reason=${FM_OFFICE_ERROR:-"cannot carry the admission config"}
        warn_inheritable_config_error "$item" "$dest" "$reason"
        record_inheritable_config_result "$item" error "$reason"
        rc=1
        continue
      fi
    fi
    if ! source_present=$(fm_config_source_present "$src"); then
      reason="cannot inspect primary source"
      warn_inheritable_config_error "$item" "$src" "$reason"
      record_inheritable_config_result "$item" error "$reason"
      rc=1
      continue
    fi
    if [ "$item" = office-authority ]; then
      propagate_office_authority "$src" "$source_present" "$dest" || rc=1
      continue
    fi
    if [ "$item" = "$FM_BRIEF_INCLUDE_FILE" ]; then
      propagate_brief_include "$src" "$source_present" "$dest_config" || rc=1
      continue
    fi
    # This one scalar config is consumed as a local safety boundary, so reject
    # every unsafe or malformed source/destination artifact before the generic
    # byte-copy behavior below can treat it as ordinary inherited material.
    if [ "$item" = "$FM_STARTUP_MEMORY_BUDGET_FILE" ]; then
      if [ -e "$src_config" ] || [ -L "$src_config" ]; then
        if ! fm_startup_memory_budget_config_dir_safe "$src_config"; then
          reason="unsafe primary config directory: $FM_STARTUP_MEMORY_BUDGET_ERROR"
          warn_inheritable_config_error "$item" "$src_config" "$reason"
          record_inheritable_config_result "$item" error "$reason"
          rc=1
          continue
        fi
      fi
      if [ -e "$dest_config" ] || [ -L "$dest_config" ]; then
        if ! fm_startup_memory_budget_config_dir_safe "$dest_config"; then
          reason="unsafe destination config directory: $FM_STARTUP_MEMORY_BUDGET_ERROR"
          warn_inheritable_config_error "$item" "$dest_config" "$reason"
          record_inheritable_config_result "$item" error "$reason"
          rc=1
          continue
        fi
      fi
      if [ -e "$src" ] || [ -L "$src" ]; then
        if ! fm_startup_memory_budget_file_valid "$src"; then
          reason="unsafe or invalid primary source: $FM_STARTUP_MEMORY_BUDGET_ERROR"
          warn_inheritable_config_error "$item" "$src" "$reason"
          record_inheritable_config_result "$item" error "$reason"
          rc=1
          continue
        fi
      fi
      if [ -e "$dest" ] || [ -L "$dest" ]; then
        if ! fm_startup_memory_budget_file_valid "$dest"; then
          reason="unsafe or invalid destination: $FM_STARTUP_MEMORY_BUDGET_ERROR"
          warn_inheritable_config_error "$item" "$dest" "$reason"
          record_inheritable_config_result "$item" error "$reason"
          rc=1
          continue
        fi
      fi
    fi
    if [ -f "$src" ]; then
      if ! destination_allows_inherited_item "$dest_config" "$item"; then
        reason=$(inheritable_config_skip_reason)
        warn_inheritable_config_skip "$item" "$dest_config" "$reason"
        record_inheritable_config_result "$item" skipped "$reason"
        continue
      fi
      if [ -L "$dest" ] || [ ! -f "$dest" ] || ! cmp -s "$src" "$dest"; then
        if copy_inheritable_file "$src" "$dest"; then
          record_inheritable_config_result "$item" pushed ""
        else
          reason="failed to copy"
          warn_inheritable_config_error "$item" "$dest" "$reason"
          record_inheritable_config_result "$item" error "$reason"
          rc=1
        fi
      else
        record_inheritable_config_result "$item" unchanged ""
      fi
    elif [ "$source_present" = 1 ]; then
      reason="primary source is not a regular file"
      warn_inheritable_config_error "$item" "$src" "$reason"
      record_inheritable_config_result "$item" error "$reason"
      rc=1
    elif [ -e "$dest" ] || [ -L "$dest" ]; then
      if ! destination_allows_inherited_item "$dest_config" "$item"; then
        reason=$(inheritable_config_skip_reason)
        warn_inheritable_config_skip "$item" "$dest_config" "$reason"
        record_inheritable_config_result "$item" skipped "$reason"
        continue
      fi
      # Primary has no value for this item: mirror the absence downstream.
      if rm -f "$dest" 2>/dev/null; then
        record_inheritable_config_result "$item" pushed "mirrored primary absence"
      else
        reason="failed to remove"
        warn_inheritable_config_error "$item" "$dest" "$reason"
        record_inheritable_config_result "$item" error "$reason"
        rc=1
      fi
    else
      record_inheritable_config_result "$item" unchanged ""
    fi
  done
  FM_INHERIT_DEST_CONFIG=$prior_dest_config
  [ -z "$role_stage" ] || rm -rf "$role_stage"
  [ -z "${FM_INHERIT_RECEIPT_FAILED:-}" ] || rc=1
  return "$rc"
}

# Relative prefix of per-home instruction files written after a successful
# config push so the live secondmate can re-read exact post-write bytes.
# Kept under state/ (gitignored operational dir) so it never dirties the home.
FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL="state/.fm-inherited-config-reread"
FM_CONFIG_REREAD_MAX_SENT=16
FM_CONFIG_REREAD_RETRY_ROOT_REL="state/.fm-inherited-config-reread-retry"
FM_CONFIG_REREAD_MAX_PENDING=16
FM_CONFIG_REREAD_MAX_QUARANTINE=16
FM_CONFIG_INHERIT_LOCK_REL="state/.fm-inherited-config.lock"

# Framing lines for the config-reread instruction. Defaults/rules only - never
# an enforcement claim, and never a parsed summary of file contents.
FM_CONFIG_REREAD_FRAMING='These inherited config files changed. Re-read and apply their exact contents at every future intake. They are defaults/rules and do not remove your judgment to choose differently when warranted.'

# fm_config_reread_is_allowlisted_item <item>
# True only for the declared inheritable config allowlist (bare item name as
# recorded in FM_CONFIG_INHERIT_REPORT). data/captain-shared.md is never
# allowlisted here and must never be inlined into a reread instruction.
fm_config_reread_is_allowlisted_item() {
  local item=$1 candidate
  for candidate in $FM_INHERITABLE_CONFIG; do
    [ "$candidate" = "$item" ] && return 0
  done
  return 1
}

# fm_config_reread_changed_items <report>
# Print bare allowlisted config item names whose report status is "pushed",
# in FM_INHERITABLE_CONFIG order (deterministic path order). Empty when none.
fm_config_reread_changed_items() {
  local report=$1 item status
  [ -n "$report" ] && [ -f "$report" ] || return 0
  for item in $FM_INHERITABLE_CONFIG; do
    status=$(awk -F '\t' -v item="$item" '$1 == item { print $2; exit }' "$report" 2>/dev/null) || status=""
    [ "$status" = pushed ] || continue
    printf '%s\n' "$item"
  done
}

fm_config_inherit_lock_path() {
  local dest_home=$1
  [ -n "$dest_home" ] || return 1
  printf '%s/%s\n' "$dest_home" "$FM_CONFIG_INHERIT_LOCK_REL"
}

fm_config_reread_retry_dir() {
  local source_home=$1 id=$2 token
  [ -n "$source_home" ] && [ -n "$id" ] || return 1
  token=${id//[^a-zA-Z0-9_.-]/_}
  [ -n "$token" ] || token=unknown
  printf '%s/%s/%s\n' "$source_home" "$FM_CONFIG_REREAD_RETRY_ROOT_REL" "$token"
}

fm_config_reread_pending_stages() {
  local source_home=$1 id=$2 retry_dir stage
  retry_dir=$(fm_config_reread_retry_dir "$source_home" "$id") || return 1
  for stage in "$retry_dir"/.fm-inherited-config-reread.*; do
    case "$stage" in
      *.report) continue ;;
    esac
    [ -f "$stage" ] && [ ! -L "$stage" ] || continue
    [ -s "$stage" ] || continue
    printf '%s\n' "$stage"
  done | LC_ALL=C sort
}

fm_config_reread_pending_reports() {
  local source_home=$1 id=$2 retry_dir report
  retry_dir=$(fm_config_reread_retry_dir "$source_home" "$id") || return 1
  for report in "$retry_dir"/.fm-inherited-config-reread.*.report; do
    [ -f "$report" ] && [ ! -L "$report" ] || continue
    printf '%s\n' "$report"
  done | LC_ALL=C sort
}

fm_config_reread_has_staged() {
  local source_home=$1 id=$2 stage
  while IFS= read -r stage; do
    [ -n "$stage" ] && return 0
  done < <(fm_config_reread_pending_stages "$source_home" "$id")
  while IFS= read -r stage; do
    [ -n "$stage" ] && return 0
  done < <(fm_config_reread_pending_reports "$source_home" "$id")
  return 1
}

fm_config_reread_retry_queue_is_full() {
  local source_home=$1 id=$2 count report_count
  count=$(fm_config_reread_pending_stages "$source_home" "$id" | wc -l | tr -d ' ')
  report_count=$(fm_config_reread_pending_reports "$source_home" "$id" | wc -l | tr -d ' ')
  count=$((count + report_count))
  [ "$count" -ge "$FM_CONFIG_REREAD_MAX_PENDING" ]
}

fm_config_reread_retry_pending() {
  local id=$1 dest_home=$2 report retry_out rc
  report=$(mktemp "${TMPDIR:-/tmp}/fm-config-reread-retry.XXXXXX" 2>/dev/null) || {
    printf 'CONFIG_REREAD: secondmate %s: send failed: could not create retry report\n' "$id"
    return 1
  }
  retry_out=$(fm_config_send_reread_nudge "$id" "$dest_home" "$report" 2>&1)
  rc=$?
  rm -f "$report"
  [ -z "$retry_out" ] || printf '%s\n' "$retry_out"
  return "$rc"
}

fm_config_reread_new_retry_stage_path() {
  local source_home=$1 id=$2 retry_dir sequence sequence_file sequence_tmp generation stage
  retry_dir=$(fm_config_reread_retry_dir "$source_home" "$id") || return 1
  mkdir -p "$retry_dir" 2>/dev/null || return 1
  chmod 0700 "$retry_dir" 2>/dev/null || return 1
  sequence=$(cat "$retry_dir/.sequence" 2>/dev/null || true)
  case "$sequence" in
    ''|*[!0-9]*) sequence=0 ;;
  esac
  sequence=$((sequence + 1))
  sequence_file="$retry_dir/.sequence"
  sequence_tmp=$(umask 077; mktemp "$retry_dir/.sequence.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s\n' "$sequence" > "$sequence_tmp" || ! chmod 0600 "$sequence_tmp" 2>/dev/null || ! mv -f "$sequence_tmp" "$sequence_file" 2>/dev/null; then
    rm -f "$sequence_tmp"
    return 1
  fi
  generation=$(date -u +%Y%m%dT%H%M%S 2>/dev/null) || return 1
  generation="$generation.$(printf '%08d' "$sequence")"
  stage=$(umask 077; mktemp "$retry_dir/.fm-inherited-config-reread.$generation.XXXXXX" 2>/dev/null) || return 1
  printf '%s\n' "$stage"
}

fm_config_reread_save_retry_report() {
  local report=$1 stage_path=$2 report_path tmp parent
  parent=${stage_path%/*}
  report_path="$stage_path.report"
  tmp=$(umask 077; mktemp "$parent/.fm-config-reread-report.XXXXXX" 2>/dev/null) || return 1
  if ! cat "$report" > "$tmp" || ! chmod 0600 "$tmp" 2>/dev/null || ! mv -f "$tmp" "$report_path" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  printf '%s\n' "$report_path"
}

# fm_config_write_reread_instruction <dest-home> <report> <instruction-path>
# After successful propagation, write one instruction from the validated
# destination state. Includes only changed allowlisted config files, each with
# relative path, begin/end delimiters, and either the destination file's full
# exact post-write bytes (streamed unparsed) or the literal token ABSENT when
# the destination copy was removed. Returns 1 when no allowlisted config item
# changed (or on write failure). Never inlines data/captain-shared.md, SHA
# values, selected profiles, or any generated interpretation.
fm_config_write_reread_instruction() {
  local dest_home=$1 report=$2 instruction_path=$3 item rel dest parent tmp first=1
  FM_CONFIG_REREAD_FAILED_TEMP=""
  [ -n "$dest_home" ] || return 1
  [ -n "$report" ] && [ -f "$report" ] || return 1
  [ -n "$instruction_path" ] || return 1
  parent=${instruction_path%/*}
  [ -n "$parent" ] && [ "$parent" != "$instruction_path" ] || return 1
  mkdir -p "$parent" 2>/dev/null || return 1
  tmp=$(umask 077; mktemp "$instruction_path.tmp.XXXXXX" 2>/dev/null) || return 1
  chmod 0600 "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  while IFS= read -r item; do
    [ -n "$item" ] || continue
    fm_config_reread_is_allowlisted_item "$item" || continue
    rel="config/$item"
    dest="$dest_home/config/$item"
    if [ "$first" = 1 ]; then
      printf '%s\n' "$FM_CONFIG_REREAD_FRAMING" >> "$tmp" || { rm -f "$tmp"; return 1; }
      first=0
    fi
    {
      printf '\n'
      printf '%s\n' "$rel"
      printf '%s\n' "-----BEGIN $rel-----"
    } >> "$tmp" || { rm -f "$tmp"; return 1; }
    if [ -f "$dest" ] && [ ! -L "$dest" ]; then
      # Stream destination post-write bytes only - never re-read the primary.
      cat "$dest" >> "$tmp" || { rm -f "$tmp"; return 1; }
    else
      printf '%s\n' "ABSENT" >> "$tmp" || { rm -f "$tmp"; return 1; }
    fi
    printf '%s\n' "-----END $rel-----" >> "$tmp" || { rm -f "$tmp"; return 1; }
  done < <(fm_config_reread_changed_items "$report")
  if [ "$first" = 1 ]; then
    rm -f "$tmp"
    return 1
  fi
  if ! mv -f "$tmp" "$instruction_path" 2>/dev/null; then
    FM_CONFIG_REREAD_FAILED_TEMP="$tmp"
    return 1
  fi
  return 0
}

fm_config_reread_adopt_exact_temp() {
  local exact_tmp=$1 stage_path=$2
  [ -f "$exact_tmp" ] && [ ! -L "$exact_tmp" ] || return 1
  [ ! -L "$stage_path" ] || return 1
  if mv -f "$exact_tmp" "$stage_path" 2>/dev/null; then
    return 0
  fi
  if cp "$exact_tmp" "$stage_path" 2>/dev/null \
    && chmod 0600 "$stage_path" 2>/dev/null \
    && cmp -s "$exact_tmp" "$stage_path"; then
    rm -f "$exact_tmp" 2>/dev/null || true
    return 0
  fi
  rm -f "$stage_path" 2>/dev/null || true
  return 1
}

fm_config_reread_pending_instructions() {
  local state=$1 pending instruction
  for pending in "$state"/.fm-inherited-config-reread.*.pending; do
    [ -f "$pending" ] && [ ! -L "$pending" ] || continue
    instruction=${pending%.pending}
    printf '%s\n' "$instruction"
  done | LC_ALL=C sort
}

fm_config_reread_has_pending() {
  local dest_home=$1 state pending
  state="$dest_home/${FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL%/*}"
  for pending in "$state"/.fm-inherited-config-reread.*.pending; do
    [ -f "$pending" ] && [ ! -L "$pending" ] || continue
    return 0
  done
  return 1
}

fm_config_reread_cleanup_sent() {
  local dest_home=$1 state path paths sorted total remove
  state="$dest_home/${FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL%/*}"
  [ -d "$state" ] || return 0
  paths=""
  for path in "$state"/.fm-inherited-config-reread.*; do
    case "$path" in
      *.pending) continue ;;
    esac
    [ -f "$path" ] && [ ! -L "$path" ] || continue
    [ -e "$path.pending" ] || [ -L "$path.pending" ] && continue
    if [ -n "$paths" ]; then
      paths+=$'\n'
    fi
    paths+="$path"
  done
  [ -n "$paths" ] || return 0
  sorted=$(printf '%s\n' "$paths" | LC_ALL=C sort)
  total=$(printf '%s\n' "$sorted" | wc -l | tr -d ' ')
  remove=$((total - FM_CONFIG_REREAD_MAX_SENT))
  [ "$remove" -gt 0 ] || return 0
  while IFS= read -r path; do
    [ "$remove" -gt 0 ] || break
    [ -n "$path" ] || continue
    [ -e "$path.pending" ] || [ -L "$path.pending" ] && continue
    rm -f "$path" 2>/dev/null || continue
    remove=$((remove - 1))
  done <<EOF
$sorted
EOF
}

fm_config_reread_mark_pending() {
  local instruction_path=$1 pending_path=$2 parent tmp
  parent=${pending_path%/*}
  [ -n "$parent" ] && [ "$parent" != "$pending_path" ] || return 1
  mkdir -p "$parent" 2>/dev/null || return 1
  tmp=$(umask 077; mktemp "$parent/.fm-config-reread-pending.XXXXXX" 2>/dev/null) || return 1
  if ! printf '%s\n' "$instruction_path" > "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  if ! chmod 0600 "$tmp" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  if ! mv -f "$tmp" "$pending_path" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  return 0
}

fm_config_reread_publish_stage() {
  local dest_home=$1 stage=$2 state final pending_pointer tmp
  [ -f "$stage" ] && [ ! -L "$stage" ] || return 1
  state="$dest_home/${FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL%/*}"
  mkdir -p "$state" 2>/dev/null || return 1
  final="$state/${stage##*/}"
  if [ -f "$final.pending" ] && [ ! -L "$final.pending" ]; then
    pending_pointer=$(cat "$final.pending" 2>/dev/null || true)
    [ "$pending_pointer" = "$final" ] || return 1
    [ -f "$final" ] && [ ! -L "$final" ] || return 1
    printf '%s\n' "$final"
    return 0
  fi
  tmp=$(umask 077; mktemp "$state/.fm-config-reread-publish.XXXXXX" 2>/dev/null) || return 1
  if ! cat "$stage" > "$tmp" || ! chmod 0600 "$tmp" 2>/dev/null || ! mv -f "$tmp" "$final" 2>/dev/null; then
    rm -f "$tmp"
    return 1
  fi
  if ! fm_config_reread_mark_pending "$final" "$final.pending"; then
    rm -f "$final"
    return 1
  fi
  printf '%s\n' "$final"
}

fm_config_reread_send_failure() {
  local id=$1 instruction_path=$2 pending_path=$3 detail=$4
  if ! fm_config_reread_mark_pending "$instruction_path" "$pending_path"; then
    detail="$detail; could not record retry marker"
  fi
  printf 'CONFIG_REREAD: secondmate %s: send failed: %s\n' "$id" "$detail"
  return 1
}

# fm_config_reread_send_pointer <id> <instruction-path>
fm_config_reread_send_pointer() {
  local id=$1 instruction_path=$2 pending_path selector out rc send_bin message pending_pointer
  pending_path="$instruction_path.pending"
  if [ ! -f "$instruction_path" ] || [ -L "$instruction_path" ]; then
    printf 'CONFIG_REREAD: secondmate %s: send failed: pending instruction file is missing\n' "$id"
    return 1
  fi
  pending_pointer=$(cat "$pending_path" 2>/dev/null || true)
  if [ "$pending_pointer" != "$instruction_path" ]; then
    printf 'CONFIG_REREAD: secondmate %s: send failed: pending instruction file is mismatched\n' "$id"
    return 1
  fi
  selector="fm-$id"
  send_bin="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-send.sh"
  if [ ! -x "$send_bin" ]; then
    fm_config_reread_send_failure "$id" "$instruction_path" "$pending_path" "fm-send.sh not executable at $send_bin"
    return 1
  fi
  if [ -z "${FM_HOME:-}" ]; then
    fm_config_reread_send_failure "$id" "$instruction_path" "$pending_path" "FM_HOME is not set"
    return 1
  fi
  message="CONFIG_REREAD: $instruction_path"
  out=$(FM_HOME="$FM_HOME" \
    FM_ROOT_OVERRIDE="${FM_ROOT_OVERRIDE:-}" \
    FM_STATE_OVERRIDE="${FM_STATE_OVERRIDE:-}" \
    FM_SEND_SETTLE="${FM_SEND_SETTLE:-0}" \
    "$send_bin" "$selector" "$message" 2>&1) && rc=0 || rc=$?
  if [ "$rc" -eq 0 ]; then
    rm -f "$pending_path"
    return 0
  fi
  out=${out%%$'\n'*}
  [ -n "$out" ] || out="fm-send exited $rc"
  fm_config_reread_send_failure "$id" "$instruction_path" "$pending_path" "$out"
  return 1
}

# fm_config_reread_discard_pending <dest-home>
fm_config_reread_discard_pending() {
  local dest_home=$1 id=${2:-} source_home=${3:-} state pending instruction retry_dir retry_stage rc=0
  state="$dest_home/${FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL%/*}"
  for pending in "$state"/.fm-inherited-config-reread.*.pending; do
    [ -f "$pending" ] && [ ! -L "$pending" ] || continue
    instruction=${pending%.pending}
    rm -f "$pending" 2>/dev/null || rc=1
    rm -f "$instruction" 2>/dev/null || rc=1
  done
  if [ -n "$id" ] && [ -n "$source_home" ]; then
    retry_dir=$(fm_config_reread_retry_dir "$source_home" "$id") || rc=1
    if [ -d "$retry_dir" ]; then
      for retry_stage in "$retry_dir"/.fm-inherited-config-reread.*; do
        [ -f "$retry_stage" ] && [ ! -L "$retry_stage" ] || continue
        rm -f "$retry_stage" 2>/dev/null || rc=1
      done
      rm -f "$retry_dir/.sequence" 2>/dev/null || true
      rmdir "$retry_dir" 2>/dev/null || true
    fi
  fi
  return "$rc"
}

fm_config_reread_quarantine_prune() {
  local root=$1 keep=${2:-$FM_CONFIG_REREAD_MAX_QUARANTINE} dirs dir oldest path remove
  case "$keep" in
    ''|*[!0-9]*) keep=$FM_CONFIG_REREAD_MAX_QUARANTINE ;;
  esac
  [ -d "$root" ] || return 0
  dirs=""
  for dir in "$root"/generation.*; do
    [ -d "$dir" ] && [ ! -L "$dir" ] || continue
    [ -n "$dirs" ] && dirs+=$'\n'
    dirs+="$dir"
  done
  dirs=$(printf '%s\n' "$dirs" | LC_ALL=C sort)
  [ -n "$dirs" ] || return 0
  remove=$(printf '%s\n' "$dirs" | wc -l | tr -d ' ')
  remove=$((remove - keep))
  while [ "$remove" -gt 0 ]; do
    oldest=${dirs%%$'\n'*}
    if [ "$oldest" = "$dirs" ]; then
      dirs=""
    else
      dirs=${dirs#*$'\n'}
    fi
    for path in "$oldest"/.[!.]* "$oldest"/..?* "$oldest"/*; do
      [ -e "$path" ] || [ -L "$path" ] || continue
      if [ -d "$path" ] && [ ! -L "$path" ]; then
        rmdir "$path" 2>/dev/null || return 1
      else
        rm -f "$path" 2>/dev/null || return 1
      fi
    done
    rmdir "$oldest" 2>/dev/null || return 1
    remove=$((remove - 1))
  done
}

fm_config_reread_quarantine_dir() {
  local home=$1 state root quarantine
  state="$home/${FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL%/*}"
  root="$state/.fm-inherited-config-reread-quarantine"
  mkdir -p "$root" 2>/dev/null || return 1
  chmod 0700 "$root" 2>/dev/null || return 1
  fm_config_reread_quarantine_prune "$root" $((FM_CONFIG_REREAD_MAX_QUARANTINE - 1)) || return 1
  quarantine=$(umask 077; mktemp -d "$root/generation.XXXXXX" 2>/dev/null) || return 1
  chmod 0700 "$quarantine" 2>/dev/null || return 1
  printf '%s\n' "$quarantine"
}

fm_config_reread_quarantine_pending() {
  local dest_home=$1 id=${2:-} source_home=${3:-}
  local state pending instruction retry_dir retry_stage dest_quarantine source_quarantine
  local dest_has_artifacts source_has_artifacts rc=0
  state="$dest_home/${FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL%/*}"
  dest_has_artifacts=0
  for pending in "$state"/.fm-inherited-config-reread.*.pending; do
    [ -f "$pending" ] && [ ! -L "$pending" ] || continue
    dest_has_artifacts=1
    break
  done
  dest_quarantine=""
  if [ "$dest_has_artifacts" -eq 1 ]; then
    dest_quarantine=$(fm_config_reread_quarantine_dir "$dest_home" 2>/dev/null || true)
  fi
  for pending in "$state"/.fm-inherited-config-reread.*.pending; do
    [ -f "$pending" ] && [ ! -L "$pending" ] || continue
    instruction=${pending%.pending}
    if [ -n "$dest_quarantine" ] && mv -f "$pending" "$dest_quarantine/${pending##*/}" 2>/dev/null; then
      if [ -e "$instruction" ] || [ -L "$instruction" ]; then
        mv -f "$instruction" "$dest_quarantine/${instruction##*/}" 2>/dev/null || {
          rm -f "$instruction" 2>/dev/null || true
          rc=1
        }
      fi
    else
      rm -f "$pending" 2>/dev/null || rc=1
      rm -f "$instruction" 2>/dev/null || rc=1
      rc=1
    fi
  done
  if [ -n "$id" ] && [ -n "$source_home" ]; then
    retry_dir=$(fm_config_reread_retry_dir "$source_home" "$id") || retry_dir=
    source_has_artifacts=0
    if [ -d "$retry_dir" ]; then
      for retry_stage in "$retry_dir"/.fm-inherited-config-reread.*; do
        [ -f "$retry_stage" ] && [ ! -L "$retry_stage" ] || continue
        source_has_artifacts=1
        break
      done
    fi
    source_quarantine=""
    if [ "$source_has_artifacts" -eq 1 ]; then
      source_quarantine=$(fm_config_reread_quarantine_dir "$source_home" 2>/dev/null || true)
    fi
    if [ -d "$retry_dir" ]; then
      for retry_stage in "$retry_dir"/.fm-inherited-config-reread.*; do
        [ -f "$retry_stage" ] && [ ! -L "$retry_stage" ] || continue
        if [ -n "$source_quarantine" ] && mv -f "$retry_stage" "$source_quarantine/${retry_stage##*/}" 2>/dev/null; then
          :
        else
          rm -f "$retry_stage" 2>/dev/null || rc=1
          rc=1
        fi
      done
      if [ -f "$retry_dir/.sequence" ] && [ ! -L "$retry_dir/.sequence" ]; then
        if [ -n "$source_quarantine" ] && mv -f "$retry_dir/.sequence" "$source_quarantine/.sequence" 2>/dev/null; then
          :
        else
          rm -f "$retry_dir/.sequence" 2>/dev/null || rc=1
          rc=1
        fi
      fi
      rmdir "$retry_dir" 2>/dev/null || true
    fi
  fi
  return "$rc"
}

# fm_config_send_reread_nudge <id> <dest-home> <report>
# After successful propagation, if any allowlisted config item changed for this
# home, write the exact-byte instruction under the destination home and send a
# single-line pointers to those files through the routed secondmate path
# (fm-send). The files contain only changed config paths, clear delimiters, and
# the destination's full exact post-write bytes (or ABSENT) - never summaries,
# SHA values, selected profiles, or data/captain-shared.md. No-op (return 0) when
# nothing changed and no pending delivery exists. On publication or send
# failure, print a concrete CONFIG_REREAD retry diagnostic to stdout and return
# non-zero - never claim the live agent reread the values.
fm_config_send_reread_nudge() {
  local id=$1 dest_home=$2 report=$3
  local dest_home_abs state source_home_abs changed_items pending_paths stage_paths delivery_paths
  local stage_path instruction_path current_stage_path exact_tmp
  local send_failures retry_report_paths retry_report_path retry_stage_path retry_record_path
  [ -n "$id" ] || return 1
  [ -n "$dest_home" ] || return 1
  [ -n "$report" ] && [ -f "$report" ] || return 1
  dest_home_abs=$(cd "$dest_home" 2>/dev/null && pwd -P) || {
    printf 'CONFIG_REREAD: secondmate %s: send failed: destination home is not readable\n' "$id"
    return 1
  }
  state="$dest_home_abs/${FM_CONFIG_REREAD_INSTRUCTION_PREFIX_REL%/*}"
  changed_items=$(fm_config_reread_changed_items "$report")
  pending_paths=""
  stage_paths=""
  retry_report_paths=""
  if [ "${FM_CONFIG_REREAD_SKIP_PENDING:-0}" != 1 ]; then
    pending_paths=$(fm_config_reread_pending_instructions "$state")
    source_home_abs=$(cd "${FM_HOME:-}" 2>/dev/null && pwd -P || true)
    if [ -n "$source_home_abs" ]; then
      stage_paths=$(fm_config_reread_pending_stages "$source_home_abs" "$id")
      retry_report_paths=$(fm_config_reread_pending_reports "$source_home_abs" "$id")
    fi
  fi
  send_failures=0
  while IFS= read -r retry_report_path; do
    [ -n "$retry_report_path" ] || continue
    retry_stage_path=${retry_report_path%.report}
    exact_tmp=""
    for stage_path in "$retry_stage_path".tmp.*; do
      [ -f "$stage_path" ] && [ ! -L "$stage_path" ] || continue
      exact_tmp="$stage_path"
      break
    done
    if [ -n "$exact_tmp" ]; then
      rm -f "$retry_report_path" 2>/dev/null || send_failures=1
      continue
    fi
    if fm_config_write_reread_instruction "$dest_home_abs" "$retry_report_path" "$retry_stage_path"; then
      rm -f "$retry_report_path" 2>/dev/null || send_failures=1
      if [ -n "$stage_paths" ]; then
        stage_paths+=$'\n'
      fi
      stage_paths+="$retry_stage_path"
    else
      exact_tmp=${FM_CONFIG_REREAD_FAILED_TEMP:-}
      if [ -n "$exact_tmp" ] \
        && fm_config_reread_adopt_exact_temp "$exact_tmp" "$retry_stage_path"; then
        rm -f "$retry_report_path" 2>/dev/null || send_failures=1
        if [ -n "$stage_paths" ]; then
          stage_paths+=$'\n'
        fi
        stage_paths+="$retry_stage_path"
      elif [ -n "$exact_tmp" ] && [ -f "$exact_tmp" ]; then
        printf 'CONFIG_REREAD: secondmate %s: send failed: retained exact retry temporary %s\n' "$id" "$exact_tmp"
        send_failures=1
        break
      else
        printf 'CONFIG_REREAD: secondmate %s: send failed: could not rebuild retry instruction\n' "$id"
        send_failures=1
        break
      fi
    fi
  done <<EOF
$retry_report_paths
EOF
  if [ "$send_failures" -ne 0 ]; then
    fm_config_reread_cleanup_sent "$dest_home_abs"
    return 1
  fi
  if [ -n "$changed_items" ]; then
    source_home_abs=$(cd "${FM_HOME:-}" 2>/dev/null && pwd -P || true)
    if [ -z "$source_home_abs" ]; then
      printf 'CONFIG_REREAD: secondmate %s: send failed: could not reserve retry instruction\n' "$id"
      return 1
    fi
    if fm_config_reread_retry_queue_is_full "$source_home_abs" "$id"; then
      printf 'CONFIG_REREAD: secondmate %s: send failed: retry instruction queue is full\n' "$id"
      return 1
    fi
    current_stage_path=$(fm_config_reread_new_retry_stage_path "$source_home_abs" "$id") || {
      printf 'CONFIG_REREAD: secondmate %s: send failed: could not reserve retry instruction\n' "$id"
      return 1
    }
    if ! fm_config_write_reread_instruction "$dest_home_abs" "$report" "$current_stage_path"; then
      exact_tmp=${FM_CONFIG_REREAD_FAILED_TEMP:-}
      if [ -n "$exact_tmp" ] \
        && fm_config_reread_adopt_exact_temp "$exact_tmp" "$current_stage_path"; then
        printf 'CONFIG_REREAD: secondmate %s: send failed: could not publish retry instruction; retained exact retry generation %s\n' "$id" "$current_stage_path"
      elif [ -n "$exact_tmp" ] && [ -f "$exact_tmp" ]; then
        rm -f "$current_stage_path" 2>/dev/null || true
        printf 'CONFIG_REREAD: secondmate %s: send failed: retained exact retry temporary %s\n' "$id" "$exact_tmp"
      elif retry_record_path=$(fm_config_reread_save_retry_report "$report" "$current_stage_path"); then
        rm -f "$current_stage_path" 2>/dev/null || true
        printf 'CONFIG_REREAD: secondmate %s: send failed: could not write retry instruction; retained retry report %s\n' "$id" "$retry_record_path"
      else
        rm -f "$current_stage_path" 2>/dev/null || true
        printf 'CONFIG_REREAD: secondmate %s: send failed: could not write retry instruction or retain retry report\n' "$id"
      fi
      return 1
    fi
    if [ -n "$stage_paths" ]; then
      stage_paths+=$'\n'
    fi
    stage_paths+="$current_stage_path"
  fi
  delivery_paths="$pending_paths"
  while IFS= read -r stage_path; do
    [ -n "$stage_path" ] || continue
    if instruction_path=$(fm_config_reread_publish_stage "$dest_home_abs" "$stage_path"); then
      if [ -n "$delivery_paths" ]; then
        case $'\n'"$delivery_paths"$'\n' in
          *$'\n'"$instruction_path"$'\n'*) ;;
          *) delivery_paths+=$'\n'; delivery_paths+="$instruction_path" ;;
        esac
      else
        delivery_paths="$instruction_path"
      fi
    else
      printf 'CONFIG_REREAD: secondmate %s: send failed: could not publish retry instruction\n' "$id"
      send_failures=1
      break
    fi
  done <<EOF
$stage_paths
EOF
  if [ -z "$delivery_paths" ]; then
    fm_config_reread_cleanup_sent "$dest_home_abs"
    [ "${send_failures:-0}" = 1 ] && return 1
    return 0
  fi
  delivery_paths=$(printf '%s\n' "$delivery_paths" | LC_ALL=C sort)
  while IFS= read -r instruction_path; do
    [ -n "$instruction_path" ] || continue
    if fm_config_reread_send_pointer "$id" "$instruction_path"; then
      while IFS= read -r stage_path; do
        [ -n "$stage_path" ] || continue
        [ "${stage_path##*/}" = "${instruction_path##*/}" ] || continue
        rm -f "$stage_path" 2>/dev/null || true
      done <<EOF
$stage_paths
EOF
    else
      send_failures=1
      break
    fi
  done <<EOF
$delivery_paths
EOF
  if [ "$send_failures" -ne 0 ]; then
    fm_config_reread_cleanup_sent "$dest_home_abs"
    return 1
  fi
  fm_config_reread_cleanup_sent "$dest_home_abs"
  return 0
}
