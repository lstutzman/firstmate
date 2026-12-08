# shellcheck shell=bash
# Shared quota-axi compatibility floor for the bootstrap diagnostic, the
# --json snapshot validator, and the provider-row join dispatch consumers use.
# Usage: . bin/fm-quota-axi-lib.sh
#        bash bin/fm-quota-axi-lib.sh [--json]
# Run directly to read TOON (default) or JSON for the allowed providers.
#
# FM_QUOTA_AXI_MIN follows the axi-family floor policy owned beside the floor
# constants in bin/fm-bootstrap.sh.
#
# This file is the single owner of that version number. bin/fm-bootstrap.sh
# turns an absent binary into the operator-facing MISSING diagnostic and an
# incompatible installed build into OUTDATED, which keeps an older build from
# reaching a dispatch intake at all.
#
# Snapshot schemas: fm_quota_json_valid accepts quota-axi schema 5 (one row per
# provider, no accountKey) and schema 6 (every row carries accountKey, unique on
# provider + accountKey; quota-axi emits it once any provider expands to more
# than one account). Schema 5 keeps its exact pre-schema-6 rules so an older
# quota-axi keeps working unchanged. FM_QUOTA_ROW_JQ is the one join used to
# bind a candidate to its row under either schema.

FM_QUOTA_AXI_MIN=0.1.70
FM_QUOTA_PROVIDER_ID_RE='^[a-z0-9]+(-[a-z0-9]+)*\z'

# The eligibility section of .agents/skills/quota-array-dispatch/SKILL.md
# owns the account-matching contract these jq definitions implement.
# Prepend them to a consumer's program:
#   quota_lane($harness; $model)   the candidate's account key, or "" when none
#                                  is identified by the contract.
#   quota_row($snapshot; $provider; $lane)
#                                  the one provider row the candidate binds to,
#                                  or null; schema 5 ignores $lane.
# shellcheck disable=SC2016,SC2034  # jq program text, not shell expansion; read by the sourcing consumers
FM_QUOTA_ROW_JQ='
  def quota_lane($harness; $model):
    if $harness == "codex" then "codex-home"
    elif ($harness == "pi" or $harness == "pi-signed") and (($model // "") | contains("/"))
    then ($model | split("/") | first | if . == "codex-native" then "codex-home" else . end)
    else "" end;
  def quota_row($snapshot; $provider; $lane):
    ([$snapshot.providers[]? | select(.provider == $provider)]) as $rows |
    if $snapshot.schemaVersion == 6 then
      (([$rows[] | select(.accountKey == $lane)] | first) //
       ([$rows[] | select(.accountKey == "default")] | first) // null)
    else ($rows | first) // null
    end;
'

# fm_quota_axi_version_compatible <version-output>
# True when the printed `quota-axi --version` text meets FM_QUOTA_AXI_MIN.
# Callers that already captured a bounded --version pass that text here so they
# do not launch a second, unbounded version probe.
fm_quota_axi_version_compatible() {
  local output=${1-} parts major minor patch extra
  local min_major min_minor min_patch min_extra
  parts=$(printf '%s\n' "$output" |
    sed -n 's/.*\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2 \3/p' |
    head -1)
  IFS=' ' read -r major minor patch extra <<< "$parts"
  # An unparseable version is incompatible, never assumed current, so a
  # development or vendored build cannot pass a floor it was never checked against.
  [ -n "$major" ] && [ -n "$minor" ] && [ -n "$patch" ] && [ -z "$extra" ] || return 1
  # The floor is compared from FM_QUOTA_AXI_MIN so bumping it needs one edit.
  IFS='.' read -r min_major min_minor min_patch min_extra <<< "$FM_QUOTA_AXI_MIN"
  [ -n "$min_major" ] && [ -n "$min_minor" ] && [ -n "$min_patch" ] && [ -z "$min_extra" ] || return 1
  [ "$major" -gt "$min_major" ] && return 0
  [ "$major" -eq "$min_major" ] || return 1
  [ "$minor" -gt "$min_minor" ] && return 0
  [ "$minor" -eq "$min_minor" ] || return 1
  [ "$patch" -ge "$min_patch" ]
}

fm_quota_axi_compatible() {
  local timeout=${1:-} output
  command -v quota-axi >/dev/null 2>&1 || return 1
  if [ -n "$timeout" ]; then
    case "$timeout" in
      ''|*[!0-9]*|0) return 1 ;;
    esac
    [ "$(type -t fm_run_timed)" = function ] || return 1
    output=$(fm_run_timed "$timeout" quota-axi --version 2>/dev/null </dev/null) || return 1
  else
    output=$(quota-axi --version 2>/dev/null </dev/null) || return 1
  fi
  fm_quota_axi_version_compatible "$output"
}

fm_quota_json_valid() {
  jq -se --arg provider_re "$FM_QUOTA_PROVIDER_ID_RE" '
    length == 1 and
    (.[0] | type) == "object" and
    (.[0] |
      (.providers | type) == "array" and
      (if .schemaVersion == 5 then
         (([.providers[].provider] | length) == ([.providers[].provider] | unique | length))
       elif .schemaVersion == 6 then
         all(.providers[];
           (.accountKey | type) == "string" and
           (.accountKey | length) > 0 and
           ((.accountKey | test("\\s")) | not)) and
         (([.providers[] | [.provider, .accountKey]] | length) ==
          ([.providers[] | [.provider, .accountKey]] | unique | length))
       else false
       end) and
      all(.providers[];
      (.provider | type) == "string" and
      (.provider | test($provider_re)) and
      (.quotaSemantics | type) == "object" and
      (.quotaSemantics.status as $semantics_status |
        (["known", "partial", "unknown"] | index($semantics_status)) != null and
        (.quotaSemantics.effectiveAvailability | type) == "array" and
        (if $semantics_status == "known" then
           ((.quotaSemantics.effectiveAvailability | length) > 0 and
            all(.quotaSemantics.effectiveAvailability[];
              .status == "known" or .status == "unknown"
            ))
         elif $semantics_status == "unknown" then
           all(.quotaSemantics.effectiveAvailability[]; .status == "unknown")
         else true
         end) and
        all(.quotaSemantics.effectiveAvailability[];
          type == "object" and
          (.scope | type) == "string" and
          (.scope | length) > 0 and
          ((.scope | test("^\\s|\\s$")) | not) and
          ((.status == "known" and
            (.runway.status as $runway_status |
            ((.effectivePercentRemaining | type) == "number" and
             .effectivePercentRemaining >= 0 and
             .effectivePercentRemaining <= 100 and
             (.runway | type) == "object" and
             ($runway_status | type) == "string" and
             (["through_reset", "projected_exhaustion", "exhausted_now", "unknown"] |
               index($runway_status)) != null))) or
           (.status == "unknown" and
            (has("effectivePercentRemaining") | not) and
            ((has("runway") | not) or
             ((.runway | type) == "object" and
              (.runway.status as $unknown_runway_status |
               (["unknown", "exhausted_now"] | index($unknown_runway_status)) != null)))))
        )
      )
    )
    )
  ' >/dev/null 2>&1
}

# fm_quota_replace_provider <snapshot-file> <provider> <percent> <spend-priority> <runway-status>
# Prints the snapshot with every <provider> row replaced by one known
# all_models row carrying the given percent remaining, spendPriority, and
# runway status; under schema 6 that row is the provider's "default" account,
# the row quota_row falls back to. Fails, printing nothing, unless the result
# passes fm_quota_json_valid.
fm_quota_replace_provider() {
  local merged
  merged=$(jq -c --arg provider "$2" --argjson pct "$3" --argjson priority "$4" --arg runway "$5" '
    ({provider: $provider,
      quotaSemantics: {status: "known", effectiveAvailability: [
        {scope: "all_models", status: "known", effectivePercentRemaining: $pct,
         runway: {status: $runway}, selection: {spendPriority: $priority}}]}}
     + (if .schemaVersion == 6 then {accountKey: "default"} else {} end)) as $entry |
    .providers = [.providers[] | select(.provider != $provider)] + [$entry]' "$1" 2>/dev/null) || return 1
  fm_quota_json_valid <<<"$merged" || return 1
  printf '%s\n' "$merged"
}

# The provider ids a fleet quota read may hand quota-axi --provider: the set
# quota-axi --help lists (quota-axi rejects any other id, failing the whole
# read), minus agy. `quota-axi --provider agy` runs `agy -p /quota` and a
# fallback that reads agy's runtime token. Lee, main chat,
# 2026-12-08T01:13:12Z: "for agy, proxy is never allowed and neither is quota
# check". The agy exclusion is permanent, not tied to the fleet rules section 9
# pause.
FM_QUOTA_READ_PROVIDERS='claude codex cursor copilot grok kimi zai alibaba opencode-go commandcode minimax mimo deepseek openrouter elevenlabs devin muse higgsfield'

# fm_quota_read_providers
# Reads provider ids, one per line, on stdin. Prints the comma list to hand
# quota-axi --provider: ids deduplicated in first-seen order, the dispatch
# family name "meta" spelled as quota-axi's "muse", and every id outside
# FM_QUOTA_READ_PROVIDERS dropped, so that provider stays unmeasured.
# Prints nothing when no readable provider is left; the caller then makes no
# quota-axi call at all, because a bare quota-axi call reads every provider.
fm_quota_read_providers() {
  local id seen=' ' out=''
  while IFS= read -r id; do
    [ "$id" = meta ] && id=muse
    [ -n "$id" ] || continue
    case " $FM_QUOTA_READ_PROVIDERS " in *" $id "*) ;; *) continue ;; esac
    case "$seen" in *" $id "*) continue ;; esac
    seen="$seen$id "
    out="${out:+$out,}$id"
  done
  [ -z "$out" ] || printf '%s
' "$out"
}

# fm_quota_default_read_providers
# The comma list for a read that names no provider: every provider family a
# harness can dispatch to, from the table below, minus the excluded ones.
fm_quota_default_read_providers() {
  local harness provider
  while read -r harness provider; do
    printf '%s\n' "$provider"
  done < <(fm_quota_single_provider_table) | fm_quota_read_providers
}

fm_quota_single_provider_table() {
  printf '%s\n' \
    'claude claude' \
    'codex codex' \
    'grok grok' \
    'kimi kimi' \
    'cursor cursor' \
    'agy agy' \
    'muse meta'
}

# Reads the whole table before answering: leaving the loop early closes the
# pipe mid-write, and where SIGPIPE is ignored the writer prints a broken-pipe
# error on stderr.
fm_quota_single_provider_for_harness() {
  local harness provider found=''
  while read -r harness provider; do
    [ -z "$found" ] && [ "$harness" = "$1" ] && found=$provider || :
  done < <(fm_quota_single_provider_table)
  [ -n "$found" ] || return 1
  printf '%s\n' "$found"
}

fm_quota_provider_for_harness() {
  case "$1" in
    omp)
      case "${2:-}" in
        openai-codex/*)  printf 'codex\n' ;;
        claude-bridge/*) printf 'claude\n' ;;
        *)               return 1 ;;
      esac
      ;;
    claude)       printf 'claude\n' ;;
    codex)        printf 'codex\n' ;;
    opencode)     printf 'codex\n' ;;
    pi|pi-signed) printf 'pi\n' ;;
    grok)         printf 'grok\n' ;;
    kimi)         printf 'kimi\n' ;;
    cursor)       printf 'cursor\n' ;;
    muse)         printf 'meta\n' ;;
    *)            return 1 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "$#:${1:-}" in
    0:|1:--json)
      [ -n "$FM_QUOTA_READ_PROVIDERS" ] || exit 1
      exec quota-axi --provider "${FM_QUOTA_READ_PROVIDERS// /,}" "$@"
      ;;
    1:--help)
      printf '%s\n' 'Usage: bash bin/fm-quota-axi-lib.sh [--json]'
      ;;
    *)
      printf '%s\n' 'Usage: bash bin/fm-quota-axi-lib.sh [--json]' >&2
      exit 2
      ;;
  esac
fi
