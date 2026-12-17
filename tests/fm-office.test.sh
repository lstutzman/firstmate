#!/usr/bin/env bash
# Behavior tests for bin/fm-office.sh: list and ensure over data/offices.md,
# status over an office home's backlog, and arm-status / disarm-status for its
# silent watcher check, against a fixture primary home and local office homes.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

OFFICE="$ROOT/bin/fm-office.sh"
TMP_ROOT=$(fm_test_tmproot fm-office)
export FM_OFFICE_HOST=slartibartfast

NAV='- navigator - Drive progress (role: navigator; runs-on: slartibartfast; dispatch: PropertyCompass2; merge: none; merge-via: PropertyCompass2=slarti; auto-merge-classes: none; wip: 2; tick: every 2h; sources: tick,lane:progress; added 2026-11-04)'
QM='- quartermaster - Drive fleet self-improvement (role: quartermaster; runs-on: slartibartfast; dispatch: firstmate,skills; merge: firstmate,skills; merge-via: none; auto-merge-classes: none; wip: 2; tick: every 4h; sources: tick,lane:friction; added 2026-11-04)'

# defer_corpus_roles <world>: valid deferrals for the two roles the fixture does not build.
defer_corpus_roles() {
  printf -- '- alchemist - "Not yet." (said: fixture chat, 2026-11-05; added 2026-11-05)\n- librarian - "Not yet." (said: fixture chat, 2026-11-05; added 2026-11-05)\n' > "$1/data/office-deferrals.md"
}

# make_world <name>: a primary home with both offices registered, their
# admission configs copied from the main home's master copies, and each
# office's authority record published.
make_world() {
  local w="$TMP_ROOT/$1" id name
  mkdir -p "$w/data" "$w/config/admission"
  for id in navigator quartermaster; do
    mkdir -p "$w/$id/data" "$w/$id/config/admission"
    printf '%s\n' "$id" > "$w/$id/.fm-secondmate-home"
    printf '%s\n' "$id" > "$w/$id/.fm-office"
    printf '# Charter\n\n# Office authority\n' > "$w/$id/data/charter.md"
    printf -- '- %s - office (home: %s/%s; scope: office; projects: none; added 2026-11-04)\n' "$id" "$w" "$id" >> "$w/data/secondmates.md"
  done
  printf -- '- PropertyCompass2 [direct-PR merger=slarti] - app (added 2026-10-02)\n' > "$w/navigator/data/projects.md"
  printf -- '- firstmate [no-mistakes admission=fm] - fm (added 2026-10-02)\n- skills [no-mistakes admission=sk] - skills (added 2026-10-02)\n' > "$w/quartermaster/data/projects.md"
  printf -- '- progress - x (role: progress; cadence: daily 07:00; added 2026-10-26)\n- friction - y (role: friction; cadence: daily 06:15; added 2026-10-24)\n' > "$w/data/officers.md"
  printf '# Offices\n\n%s\n%s\n' "$NAV" "$QM" > "$w/data/offices.md"
  defer_corpus_roles "$w"
  for name in fm sk; do
    printf 'command=fm-reserved-classify.sh\nclasses=authority\nclear=none\n' > "$w/config/admission/$name"
    printf 'AGENTS.md authority\n' > "$w/config/admission/$name.rules"
    cp "$w/config/admission/$name" "$w/config/admission/$name.rules" "$w/quartermaster/config/admission/"
  done
  for id in navigator quartermaster; do
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$w" > "$w/$id/.fm-secondmate-parent"
    FM_HOME="$w/$id" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must succeed in $id"
    publish "$w" "$id" >/dev/null || fail "make_world $1: could not publish $id"
  done
  printf '%s\n' "$w"
}

publish() {  # <world> <id>
  FM_HOME="$1" FM_DATA_OVERRIDE="$1/data" FM_CONFIG_OVERRIDE="$1/config" FM_STATE_OVERRIDE="$1/state" \
    bash "$OFFICE" publish "$2"
}

# resolve <office-home>: "<rc>|<office-id>|<error>" from the gate's own resolver.
resolve() {
  bash -c '. "$1"; rc=0; fm_office_resolve "$2" "$2/data" "$2/config" || rc=$?; printf "%s|%s|%s\n" "$rc" "$FM_OFFICE_ID" "$FM_OFFICE_ERROR"' \
    _ "$ROOT/bin/fm-office-authority-lib.sh" "$1"
}

ensure() { FM_HOME="$1" FM_DATA_OVERRIDE="$1/data" bash "$OFFICE" ensure; }

test_healthy_registry_prints_nothing() {
  local w out
  w=$(make_world healthy)
  out=$(ensure "$w")
  assert_equals "" "$out" "ensure output"
  out=$(FM_HOME="$w" FM_DATA_OVERRIDE="$w/data" bash "$OFFICE" list)
  assert_equals "navigator navigator ok
quartermaster quartermaster ok" "$out" "list output"
  pass 'a healthy registry prints nothing from ensure and ok from list'
}

test_absent_registry_means_no_offices() {
  local w
  w=$(make_world absent)
  rm "$w/data/offices.md"
  assert_equals "" "$(FM_HOME="$w" FM_DATA_OVERRIDE="$w/data" bash "$OFFICE" list)" "list output"
  assert_equals "" "$(ensure "$w")" "ensure output"
  pass 'an absent data/offices.md means no offices'
}

# unprov <home> [today]: the unprovisioned check's own output for one home.
unprov() { FM_HOME="$1" FM_DATA_OVERRIDE="$1/data" FM_OFFICE_TODAY="${2:-2026-11-07}" bash "$OFFICE" unprovisioned; }

test_unbuilt_approved_office_alarms() {
  local w out
  w=$(make_world unbuilt)
  rm "$w/data/office-deferrals.md"
  out=$(unprov "$w")
  assert_contains "$out" "OFFICE: approved office alchemist not provisioned" "alchemist alarm"
  assert_contains "$out" "OFFICE: approved office librarian not provisioned" "librarian alarm"
  assert_not_contains "$out" "navigator" "a built role alarmed"
  assert_contains "$(ensure "$w")" "approved office librarian not provisioned" "ensure carries the alarm"
  pass 'a primary home missing an office line for a known role prints the alarm'
}

test_valid_deferral_silences_the_alarm() {
  local w
  w=$(make_world deferred)
  assert_equals "" "$(unprov "$w")" "deferred roles"
  printf -- '- alchemist - "Later." (said: Slarti chat, 2026-11-06; until: 2026-11-07; added 2026-11-06)\n- librarian - "Later." (said: Slarti chat, 2026-11-06; added 2026-11-06)\n' > "$w/data/office-deferrals.md"
  assert_equals "" "$(unprov "$w" 2026-11-07)" "a deferral on its until date"
  pass 'a valid deferral silences the alarm, including on its until date'
}

test_expired_or_malformed_deferral_does_not_defer() {
  local w out
  w=$(make_world bad-deferral)
  printf -- '- alchemist - "Later." (said: Slarti chat, 2026-11-06; until: 2026-11-06; added 2026-11-06)\n' > "$w/data/office-deferrals.md"
  printf -- '- librarian - Later without quotes (said: Slarti chat; added 2026-11-06)\n' >> "$w/data/office-deferrals.md"
  out=$(unprov "$w" 2026-11-07)
  assert_contains "$out" "approved office alchemist not provisioned" "expired deferral deferred"
  assert_contains "$out" "alchemist in" "expired deferral not reported"
  assert_contains "$out" "expired on 2026-11-06" "expiry reason"
  assert_contains "$out" "approved office librarian not provisioned" "unquoted deferral deferred"
  printf -- '- alchemist - "Later." (until: 2026-12-01; added 2026-11-06)\nnot a line\n- librarian - "Later." (said: x; until: soon; added 2026-11-06)\n' > "$w/data/office-deferrals.md"
  out=$(unprov "$w")
  assert_contains "$out" "no said: field" "missing said: accepted"
  assert_contains "$out" "approved office librarian not provisioned" "bad until deferred"
  printf -- '- alchemist - "Not yet." (said: main chat, relayed by main (corr abc); added 2026-11-05)\n' > "$w/data/office-deferrals.md"
  out=$(unprov "$w")
  assert_contains "$out" "fields contain parentheses" "parenthesised said: misreported"
  assert_not_contains "$out" "not Lee's quoted words" "parenthesised said: blamed the quotes"
  assert_contains "$out" "approved office alchemist not provisioned" "parenthesised deferral deferred"
  pass 'an expired or malformed deferral reports itself and defers nothing'
}

# The documented standalone run: only FM_HOME names a scratch copy of a primary
# home's data/offices.md; the check prints the alarm and changes nothing.
test_standalone_run_reads_and_writes_only_its_home() {
  local scratch="$TMP_ROOT/standalone" before after out
  mkdir -p "$scratch/data"
  printf '# Offices\n\n%s\n' "$NAV" > "$scratch/data/offices.md"
  before=$(cd "$scratch" && find . -print | sort | xargs cksum 2>&1)
  out=$(env -i PATH="$PATH" HOME="$TMP_ROOT/nohome" FM_HOME="$scratch" bash "$OFFICE" unprovisioned)
  after=$(cd "$scratch" && find . -print | sort | xargs cksum 2>&1)
  assert_contains "$out" "OFFICE: approved office quartermaster not provisioned" "the missing role's alarm"
  assert_contains "$out" "OFFICE: approved office alchemist not provisioned" "another missing role's alarm"
  assert_not_contains "$out" "approved office navigator" "the built role alarmed"
  assert_equals "$before" "$after" "the standalone run changed its home"
  assert_absent "$TMP_ROOT/nohome" "the standalone run wrote outside FM_HOME"
  pass 'the unprovisioned check runs standalone against a scratch home and prints the alarm without writing'
}

test_office_and_second_mate_homes_print_nothing() {
  local w
  w=$(make_world not-primary)
  rm "$w/data/office-deferrals.md"
  assert_equals "" "$(unprov "$w/navigator")" "an office home"
  assert_equals "" "$(ensure "$w/navigator")" "an office home's ensure"
  rm "$w/navigator/.fm-office"
  assert_equals "" "$(unprov "$w/navigator")" "an ordinary second-mate home"
  pass 'an office or second-mate home prints nothing'
}

# edit_file <file> <cmd...>: rewrite <file> through <cmd>, portable across GNU and BSD.
edit_file() {
  local f=$1
  shift
  "$@" "$f" > "$f.new" && mv "$f.new" "$f"
}

# gap_case <name> <expected substring> <mutation command run in $w>
gap_case() {
  local name=$1 expect=$2 w out
  w=$(make_world "$name")
  (cd "$w" && eval "$3")
  out=$(ensure "$w")
  assert_contains "$out" "OFFICE: office " "$name prefix"
  assert_contains "$out" "$expect" "$name gap"
  pass "ensure reports: $expect"
}

test_gaps() {
  gap_case macbook 'host not allowed: macbook' "edit_file data/offices.md sed 's/runs-on: slartibartfast; dispatch: Property/runs-on: macbook; dispatch: Property/'"
  gap_case role 'unknown role "wizard"' "edit_file data/offices.md sed 's/role: navigator/role: wizard/'"
  gap_case reserved 'unknown role "bosun"' "edit_file data/offices.md sed 's/role: navigator/role: bosun/'"
  gap_case emptyrole 'unknown role ""' "edit_file data/offices.md sed 's/role: navigator; //'"
  gap_case wip 'wip must be' "edit_file data/offices.md sed 's/wip: 2; tick: every 2h/wip: 0; tick: every 2h/'"
  gap_case tick 'tick must be' "edit_file data/offices.md sed 's/tick: every 2h/tick: hourly/'"
  gap_case auto 'auto-merge-classes must be none' "edit_file data/offices.md awk '!d && sub(/auto-merge-classes: none/, \"auto-merge-classes: docs\") { d = 1 } 1'"
  gap_case lane 'lane:nope is not a registered officer' "edit_file data/offices.md sed 's/lane:progress/lane:nope/'"
  gap_case notmate 'not a registered second mate' ": > data/secondmates.md"
  gap_case hostmismatch 'does not include the second mate host' "edit_file data/secondmates.md sed 's/(home:/(host: deepthought; root: \\/r; home:/'"
  gap_case unregistered 'source lane:progress is not registered in' "rm navigator/state/office-lane-progress.check.sh"
  gap_case untrusted 'source tick is not registered in' "printf 'echo x\n' >> navigator/state/office-tick.check.sh"
  gap_case marker '.fm-office marker missing' "rm navigator/.fm-office"
  gap_case charter 'lacks the "# Office authority" heading' "printf '# Charter\n' > navigator/data/charter.md"
  gap_case project 'dispatch project PropertyCompass2 is not in' ": > navigator/data/projects.md"
  gap_case admission 'merge project firstmate has no admission=' "edit_file quartermaster/data/projects.md sed 's/ admission=fm//'"
  gap_case merger 'merge-via project PropertyCompass2 lacks merger=slarti' "edit_file navigator/data/projects.md sed 's/ merger=slarti//'"
  gap_case subset 'merge project skills is not in dispatch' "edit_file data/offices.md sed 's/dispatch: firstmate,skills/dispatch: firstmate/'"
  gap_case overlap 'merge-via project firstmate overlaps merge' "edit_file data/offices.md sed 's/merge-via: none/merge-via: firstmate=slarti/'"
  gap_case malformed 'malformed registry line' "printf -- '- broken line\n' >> data/offices.md"
}

# add_corpus_offices <world>: seed an alchemist and a librarian office home, each
# with its officer, admission config and published authority record, beside
# the two make_world offices.
add_corpus_offices() {
  local w=$1 id
  printf -- '- corpus - c (role: corpus; cadence: daily 05:00; added 2026-11-05)\n- library - l (role: library; cadence: daily 11:30; added 2026-11-05)\n' >> "$w/data/officers.md"
  printf 'command=fm-reserved-classify.sh\nclasses=scan-gate\nclear=none\n' > "$w/config/admission/ta"
  printf 'scrub.py scan-gate\n' > "$w/config/admission/ta.rules"
  for id in alchemist librarian; do
    mkdir -p "$w/$id/data" "$w/$id/config/admission"
    printf '%s\n' "$id" > "$w/$id/.fm-secondmate-home"
    printf '%s\n' "$id" > "$w/$id/.fm-office"
    printf '# Charter\n\n# Office authority\n' > "$w/$id/data/charter.md"
    printf -- '- %s - office (home: %s/%s; scope: office; projects: none; added 2026-11-06)\n' "$id" "$w" "$id" >> "$w/data/secondmates.md"
    printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$w" > "$w/$id/.fm-secondmate-parent"
  done
  printf -- '- transcript-archive [no-mistakes admission=ta] - ta (added 2026-11-05)\n' > "$w/alchemist/data/projects.md"
  printf -- '- firstmate [no-mistakes] - fm (added 2026-10-02)\n' > "$w/librarian/data/projects.md"
  cp "$w/config/admission/ta" "$w/config/admission/ta.rules" "$w/alchemist/config/admission/"
  printf -- '- alchemist - Keep the corpus (role: alchemist; runs-on: slartibartfast; dispatch: transcript-archive; merge: transcript-archive; merge-via: none; auto-merge-classes: none; wip: 1; tick: every 6h; sources: tick,lane:corpus; added 2026-11-06)\n' >> "$w/data/offices.md"
  printf -- '- librarian - Keep the documents (role: librarian; runs-on: slartibartfast; dispatch: firstmate; merge: none; merge-via: none; auto-merge-classes: none; wip: 1; tick: every 6h; sources: tick,lane:library; added 2026-11-06)\n' >> "$w/data/offices.md"
  for id in alchemist librarian; do
    FM_HOME="$w/$id" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must succeed in $id"
    publish "$w" "$id" >/dev/null || fail "add_corpus_offices: could not publish $id"
  done
}

test_alchemist_and_librarian_are_accepted_offices() {
  local w out
  w=$(make_world corpus-roles)
  add_corpus_offices "$w"
  assert_equals "" "$(ensure "$w")" "ensure output with both new offices"
  out=$(FM_HOME="$w" FM_DATA_OVERRIDE="$w/data" bash "$OFFICE" list)
  assert_contains "$out" "alchemist alchemist ok" "alchemist listed ok"
  assert_contains "$out" "librarian librarian ok" "librarian listed ok"
  assert_equals "0|alchemist|" "$(resolve "$w/alchemist")" "alchemist's gate"
  assert_equals "0|librarian|" "$(resolve "$w/librarian")" "librarian's gate"
  pass 'ensure is silent and the gate loads for a seeded alchemist and librarian office'
}

test_list_counts_gaps() {
  local w out
  w=$(make_world listgaps)
  rm "$w/navigator/.fm-office"
  out=$(FM_HOME="$w" FM_DATA_OVERRIDE="$w/data" bash "$OFFICE" list)
  assert_contains "$out" "navigator navigator gaps:1" "navigator gaps"
  assert_contains "$out" "quartermaster quartermaster ok" "quartermaster ok"
  pass 'list shows the gap count per office'
}

test_ensure_changes_nothing() {
  local w before after
  w=$(make_world readonly)
  rm "$w/navigator/.fm-office"
  before=$(find "$w" -type f -exec cksum {} + | sort)
  ensure "$w" >/dev/null
  after=$(find "$w" -type f -exec cksum {} + | sort)
  assert_equals "$before" "$after" "files after ensure"
  pass 'ensure is read-only'
}

# --- publish: each office's authority record ----------------------------------

# add_plain_mate <world>: register slarti, a plain second mate, with its home.
add_plain_mate() {
  mkdir -p "$1/slarti/data" "$1/slarti/config"
  printf 'slarti\n' > "$1/slarti/.fm-secondmate-home"
  printf -- '- slarti - plain (home: %s/slarti; scope: plain; projects: none; added 2026-11-04)\n' "$1" >> "$1/data/secondmates.md"
}

test_publish_reaches_only_the_named_office() {
  local w out
  w=$(make_world pub-each)
  assert_equals "fm-office-authority-v1
id=navigator
dispatch=PropertyCompass2
merge=none
merge-via=PropertyCompass2=slarti
auto-merge-classes=none
wip=2
admission-sha256=" "$(cat "$w/navigator/config/office-authority")" "navigator's record"
  assert_contains "$(cat "$w/quartermaster/config/office-authority")" "id=quartermaster" "quartermaster's record names it"
  assert_contains "$(cat "$w/quartermaster/config/office-authority")" "admission-sha256=firstmate:" "quartermaster pins its admission"
  assert_equals "0|navigator|" "$(resolve "$w/navigator")" "navigator's gate"
  assert_equals "0|quartermaster|" "$(resolve "$w/quartermaster")" "quartermaster's gate"
  add_plain_mate "$w"
  out=$(publish "$w" slarti)
  assert_equals "office slarti: unchanged" "$out" "a plain second mate receives nothing"
  assert_absent "$w/slarti/config/office-authority"
  assert_absent "$w/slarti/config/.fm-inherit-office-authority.generation"
  pass 'publish writes each office only its own line, and a plain second mate gets no file and no receipt'
}

test_record_copied_to_another_office_refuses() {
  local w
  w=$(make_world pub-copy)
  cp "$w/navigator/config/office-authority" "$w/navigator/config/.fm-inherit-office-authority.generation" "$w/quartermaster/config/"
  assert_contains "$(resolve "$w/quartermaster")" "id=navigator is not this office (quartermaster)" "a copied record"
  rm "$w/quartermaster/config/.fm-inherit-office-authority.generation"
  assert_contains "$(resolve "$w/quartermaster")" "no published authority record" "a record with no receipt"
  pass "an office refuses another office's record, and a record with no receipt"
}

test_publish_follows_registry_changes() {
  local w out
  w=$(make_world pub-change)
  edit_file "$w/data/offices.md" sed 's/wip: 2; tick: every 2h/wip: 3; tick: every 2h/'
  out=$(ensure "$w")
  assert_contains "$out" "OFFICE: office navigator: authority record is stale" "ensure sees a changed line"
  assert_contains "$out" "run bin/fm-office.sh publish navigator" "ensure names the repair"
  assert_equals "office navigator: pushed" "$(publish "$w" navigator)" "republish"
  assert_contains "$(cat "$w/navigator/config/office-authority")" "wip=3" "republished record"
  assert_equals "" "$(ensure "$w")" "ensure after republish"
  assert_equals "office navigator: unchanged" "$(publish "$w" navigator)" "publish again"
  edit_file "$w/data/offices.md" grep -v '^- navigator '
  assert_equals "office navigator: pushed - mirrored primary absence" "$(publish "$w" navigator)" "revoke"
  assert_absent "$w/navigator/config/office-authority"
  assert_contains "$(resolve "$w/navigator")" "published no authority" "the gate after revocation"
  pass 'publish follows an edited line, ensure reports the stale record, and a removed line revokes'
}

test_local_edits_refuse_until_republished() {
  local w out
  w=$(make_world pub-tamper)
  edit_file "$w/navigator/config/office-authority" sed 's/^wip=2$/wip=9/'
  assert_contains "$(ensure "$w")" "OFFICE: office navigator: authority record is unproven" "ensure sees the edit"
  assert_contains "$(resolve "$w/navigator")" "diverges from the receipt" "the gate refuses the edit"
  publish "$w" navigator >/dev/null
  assert_equals "0|navigator|" "$(resolve "$w/navigator")" "the gate after republish"
  printf 'bin/** none\n' >> "$w/quartermaster/config/admission/fm.rules"
  out=$(ensure "$w")
  assert_contains "$out" "admission config fm in $w/quartermaster/config differs from the master copy" "ensure sees an office-local admission edit"
  publish "$w" quartermaster >/dev/null
  assert_equals "" "$(ensure "$w")" "republishing restores the master admission copy over an office-local edit"
  assert_no_grep "bin/** none" "$w/quartermaster/config/admission/fm.rules" "the office-local edit is gone"
  pass 'a local record edit refuses until republished, and republishing restores an office-local admission edit from the master'
}

test_refused_publish_preserves_authority() {
  local w out home
  w=$(make_world pub-error)
  home="$w/quartermaster"
  cp "$home/config/office-authority" "$w/previous-authority" || fail "could not snapshot the published authority"
  cp "$home/config/.fm-inherit-office-authority.generation" "$w/previous-receipt" || fail "could not snapshot the receipt"
  printf -- '- trial [direct-PR] - trial (added 2026-12-08)\n' >> "$home/data/projects.md"
  edit_file "$w/data/offices.md" sed 's/firstmate,skills/firstmate,skills,trial/g'
  if out=$(publish "$w" quartermaster 2>&1); then fail "publish succeeded without an admission binding"; fi
  assert_contains "$out" "office quartermaster: error - cannot publish office quartermaster's authority record: merge project trial has no admission=" "publish error"
  # Exercise the real spawn guard without launching a worker. This office-only
  # refusal comes after verifying that the published authority is usable.
  if out=$(FM_HOME="$home" FM_DATA_OVERRIDE="$home/data" FM_CONFIG_OVERRIDE="$home/config" FM_STATE_OVERRIDE="$home/state" \
    bash "$ROOT/bin/fm-spawn.sh" test-mate --secondmate 2>&1); then
    fail "spawn unexpectedly accepted an office secondmate launch"
  fi
  assert_contains "$out" "office quartermaster never creates or relaunches a second mate" "spawn accepts the previous record"
  cmp -s "$w/previous-authority" "$home/config/office-authority" || fail "refused publish changed the authority"
  cmp -s "$w/previous-receipt" "$home/config/.fm-inherit-office-authority.generation" || fail "refused publish changed the receipt"
  assert_contains "$(ensure "$w")" "OFFICE: office quartermaster: cannot publish" "ensure reports it"
  pass 'a publish that cannot pin admission preserves usable authority and its receipt'
}

test_receipt_failure_restores_the_record() {
  local w out receipt stages
  w=$(make_world pub-rollback)
  receipt="$w/navigator/config/.fm-inherit-office-authority.generation"
  cp "$w/navigator/config/office-authority" "$w/previous-authority" || fail "could not snapshot the published authority"
  edit_file "$w/data/offices.md" sed 's/wip: 2; tick: every 2h/wip: 3; tick: every 2h/'
  mv "$receipt" "$w/previous-receipt" || fail "could not move the receipt aside"
  mkdir -p "$receipt/blocker" || fail "could not block the receipt"
  if out=$(publish "$w" navigator 2>&1); then fail "publish succeeded when the receipt could not be written"; fi
  assert_contains "$out" "office navigator: error" "publish error"
  cmp -s "$w/previous-authority" "$w/navigator/config/office-authority" || fail "a failed receipt left the new authority record"
  stages=$(find "$w/navigator/config" -maxdepth 1 -name '.fm-office-authority.*')
  assert_equals "" "$stages" "leftover stage directories"
  rm -rf "$receipt"
  mv "$w/previous-receipt" "$receipt" || fail "could not restore the receipt"
  assert_equals "0|navigator|" "$(resolve "$w/navigator")" "the gate after a failed receipt write"
  pass 'a receipt that cannot be written restores the previous record and leaves no stage'
}

test_publish_refusals() {
  local w err
  w=$(make_world pub-refuse)
  if err=$(publish "$w" nobody 2>&1); then fail "publish accepted an unregistered id"; fi
  assert_contains "$err" "nobody is not a registered second mate" "unregistered id"
  printf 'quartermaster\n' > "$w/navigator/.fm-secondmate-home"
  if err=$(publish "$w" navigator 2>&1); then fail "publish accepted a home seeded for another mate"; fi
  assert_contains "$err" "is not the seeded home of second mate navigator" "home mismatch"
  if err=$(FM_HOME="$w/quartermaster" FM_DATA_OVERRIDE="$w/data" bash "$OFFICE" publish quartermaster 2>&1); then
    fail "publish ran in a second-mate home"
  fi
  assert_contains "$err" "only the main home publishes office authority" "second-mate home"
  pass 'publish refuses an unregistered id, a mismatched home and a second-mate home'
}

test_remote_push_carries_the_record() {
  local w dest fake out gen=1 name
  w=$(make_world pub-remote)
  dest="$w/remote-nav"
  fake="$w/fakebin"
  mkdir -p "$dest/config" "$dest/state" "$fake"
  printf -- '- navigator - office (host: inherit-host; root: %s; home: %s; scope: office; projects: none; added 2026-11-04)\n' "$ROOT" "$dest" > "$w/data/secondmates.md"
  cat > "$fake/inherit-ssh" <<'SH'
#!/usr/bin/env bash
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in -o) shift 2 ;; --) shift; break ;; *) exit 90 ;; esac
done
remote_root=$(printf '%s' "$4" | base64 --decode)
remote_home=$(printf '%s' "$5" | base64 --decode)
args=()
while IFS= read -r -d '' arg; do args+=("$arg"); done < <(printf '%s' "$6" | base64 --decode)
[ "${args[0]}" = fm-remote-inherit.sh ] || exit 92
FM_HOME="$remote_home" FM_STATE_OVERRIDE="$remote_home/state" exec "$remote_root/bin/${args[0]}" "${args[@]:1}"
SH
  chmod +x "$fake/inherit-ssh"
  out=$(FM_HOME="$w" FM_ROOT_OVERRIDE="$ROOT" FM_CONFIG_OVERRIDE="$w/config" FM_DATA_OVERRIDE="$w/data" \
    FM_INHERITABLE_CONFIG=office-authority FM_SSH_BIN="$fake/inherit-ssh" \
    "$ROOT/bin/fm-remote-inherit-push.sh" navigator "$gen" 2>&1) || fail "remote push failed: $out"
  assert_equals "$(cat "$w/navigator/config/office-authority")" "$(cat "$dest/config/office-authority")" "the remote record"
  printf 'navigator\n' > "$dest/.fm-secondmate-home"
  printf 'navigator\n' > "$dest/.fm-office"
  mkdir -p "$dest/data"
  printf '# Office authority\n' > "$dest/data/charter.md"
  assert_equals "0|navigator|" "$(resolve "$dest")" "the remote office's gate"
  edit_file "$w/data/secondmates.md" sed 's/^- navigator /- quartermaster /'
  # A remote seed names each merge project's admission config after the project.
  for name in firstmate:fm skills:sk; do
    cp "$w/config/admission/${name#*:}" "$w/config/admission/${name%:*}"
    cp "$w/config/admission/${name#*:}.rules" "$w/config/admission/${name%:*}.rules"
  done
  out=$(FM_HOME="$w" FM_ROOT_OVERRIDE="$ROOT" FM_CONFIG_OVERRIDE="$w/config" FM_DATA_OVERRIDE="$w/data" \
    FM_INHERITABLE_CONFIG=office-authority FM_SSH_BIN="$fake/inherit-ssh" \
    "$ROOT/bin/fm-remote-inherit-push.sh" quartermaster 2 2>&1) || fail "a remote office that merges was not published: $out"
  assert_contains "$(cat "$dest/config/office-authority")" "admission-sha256=firstmate:" "the remote record pins firstmate's admission config"
  assert_contains "$(cat "$dest/config/office-authority")" ",skills:" "the remote record pins skills' admission config"
  assert_equals "$(cat "$w/quartermaster/config/office-authority")" "$(cat "$dest/config/office-authority")" "the remote record is the one a local publish builds"
  pass 'the remote push carries an office its record with a receipt, and pins a remote office that merges'
}

# --- status: the office-status.json projection --------------------------------
NOW=1793786700 # 2026-11-04T10:05:00Z

status() { FM_HOME="$1/navigator" FM_OFFICE_NOW="${2:-$NOW}" bash "$OFFICE" status; }
card() { jq -c --arg id "$2" '.cards[] | select(.id == $id)' "$1/navigator/data/office-status.json"; }

# status_world <name>: the healthy world plus a navigator backlog with two in-flight,
# twelve queued (one held for Lee) and three done items.
status_world() {
  local w i
  w=$(make_world "$1")
  mkdir -p "$w/navigator/state"
  {
    printf '## In flight\n'
    printf -- '- [ ] pc-4701-fix - Fix the thing (repo: PropertyCompass2) (kind: ship) (since 2026-11-03)\n  Main corr abc.\n'
    printf -- '- [ ] pc-4702-body - Body link (repo: PropertyCompass2) (kind: ship) (since 2026-11-04)\n  PR https://github.com/lstutzman/PropertyCompass2/pull/4702 is open.\n'
    printf '\n## Queued\n'
    printf -- '- [ ] q-held - Needs Lee (repo: PropertyCompass2) (kind: task) (since 2026-11-01) (hold: fm-hold-v1:abc) (hold-kind: captain)\n'
    for i in 1 2 3 4 5 6 7 8 9 10 11; do
      printf -- '- [ ] q-%s - Queued item %s https://linear.app/x/issue/PC-47%s (repo: PropertyCompass2) (kind: task) (since 2026-11-01)\n' "$i" "$i" "$i"
    done
    printf '\n## Done\n'
    printf -- '- [x] d-today - Finished today https://github.com/lstutzman/PropertyCompass2/pull/4690 (repo: PropertyCompass2) (kind: ship) (merged 2026-11-04)\n'
    printf -- '- [x] d-old - Finished long ago (repo: PropertyCompass2) (kind: ship) (merged 2026-11-01)\n'
    printf -- '- [x] d-yesterday - Finished yesterday (repo: PropertyCompass2) (kind: ship) (done 2026-11-03)\n'
  } > "$w/navigator/data/backlog.md"
  printf 'pr=https://github.com/lstutzman/PropertyCompass2/pull/4701\nkind=ship\n' > "$w/navigator/state/pc-4701-fix.meta"
  printf '%s\n' "$w"
}

test_status_working_lane() {
  local w out
  w=$(status_world st-working)
  out=$(status "$w" 2>&1)
  assert_equals "" "$out" "status output"
  assert_equals "navigator Navigator 1" "$(jq -r '[.office, .title, .schema_version] | join(" ")' "$w/navigator/data/office-status.json")" "header"
  assert_equals "2026-11-04T10:05:00Z" "$(jq -r .written_at "$w/navigator/data/office-status.json")" "written_at"
  assert_equals '{"id":"pc-4701-fix","title":"Fix the thing","state":"working","link":"https://github.com/lstutzman/PropertyCompass2/pull/4701","since":"2026-11-03T00:00:00Z"}' "$(card "$w" pc-4701-fix)" "meta pr= link wins"
  assert_contains "$(card "$w" pc-4702-body)" '"link":"https://github.com/lstutzman/PropertyCompass2/pull/4702"' "body link"
  pass 'status lists every in-flight item as working, linking the task pr= or the row URL'
}

test_status_next_lane() {
  local w
  w=$(status_world st-next)
  status "$w"
  assert_equals "10" "$(jq '[.cards[] | select(.state == "next")] | length' "$w/navigator/data/office-status.json")" "next cap"
  assert_equals "q-held q-1 q-2" "$(jq -r '[.cards[] | select(.state == "next") | .id][:3] | join(" ")' "$w/navigator/data/office-status.json")" "next order"
  assert_equals '{"id":"q-held","title":"Needs Lee","state":"next","link":"","waiting":"Lee"}' "$(card "$w" q-held)" "held for Lee"
  assert_equals '{"id":"q-1","title":"Queued item 1","state":"next","link":"https://linear.app/x/issue/PC-471","waiting":""}' "$(card "$w" q-1)" "url stripped from title and kept as link"
  assert_equals "" "$(card "$w" q-10)" "eleventh queued item left out"
  pass 'status lists the first 10 queued items in order and marks a captain hold as waiting on Lee'
}

test_status_queue_summary() {
  local w
  w=$(status_world st-queue)
  status "$w"
  assert_equals '{"total":12,"unheld":11,"oldest_since":"2026-11-01"}' "$(jq -c .queue "$w/navigator/data/office-status.json")" "queue summary covers the rows past the 10-card cap"
  printf '## In flight\n\n## Queued\n- [ ] q-a - A (repo: x) (kind: task) (since 2026-11-03) (hold: waits) (hold-kind: external)\n- [ ] q-b - B (repo: x) (kind: task)\n\n## Done\n' > "$w/navigator/data/backlog.md"
  status "$w"
  assert_equals '{"total":2,"unheld":1,"oldest_since":null}' "$(jq -c .queue "$w/navigator/data/office-status.json")" "held and undated rows"
  pass 'status reports the whole queue: total, unheld and the oldest unheld filing date'
}

seen() { jq -c . "$1/navigator/state/office-status.seen.json"; }

test_status_done_window() {
  local w
  w=$(status_world st-done)
  status "$w"
  assert_equals '{"id":"d-today","title":"Finished today","state":"done","link":"https://github.com/lstutzman/PropertyCompass2/pull/4690","done_at":"2026-11-04T10:05:00Z"}' "$(card "$w" d-today)" "done today, stamped at first sight"
  assert_equals '{"id":"d-yesterday","title":"Finished yesterday","state":"done","link":"","done_at":"2026-11-04T10:05:00Z"}' "$(card "$w" d-yesterday)" "dated yesterday, first seen now"
  assert_equals "" "$(card "$w" d-old)" "dated before yesterday"
  assert_equals '{"d-today":"2026-11-04T10:05:00Z","d-yesterday":"2026-11-04T10:05:00Z"}' "$(seen "$w")" "seen stamps"
  pass 'status stamps done items dated today or yesterday at first sight and never shows older ones'
}

test_status_done_shows_24_hours_from_first_sight() {
  local w first last gone want
  for first in 1793782800 1793835600; do # 2026-11-04T09:00:00Z, 2026-11-04T23:40:00Z
    case $first in
      1793782800) want=2026-11-04T09:00:00Z last=1793869140 gone=1793869260 ;; # 2026-11-05T08:59Z, 09:01Z
      *) want=2026-11-04T23:40:00Z last=1793921940 gone=1793922060 ;;           # 2026-11-05T23:39Z, 23:41Z
    esac
    w=$(status_world "st-24h-$first")
    status "$w" "$first"
    assert_contains "$(card "$w" d-today)" "\"done_at\":\"$want\"" "first sight at $want"
    status "$w" "$last"
    assert_contains "$(card "$w" d-today)" "\"done_at\":\"$want\"" "23h59m after $want"
    status "$w" "$gone"
    assert_equals "" "$(card "$w" d-today)" "24h01m after $want"
    status "$w" $((gone + 600))
    assert_equals "" "$(card "$w" d-today)" "a later run after $want"
    rm "$w/navigator/data/office-status.json"
    status "$w" $((gone + 1200))
    assert_equals "" "$(card "$w" d-today)" "a run after the projection was deleted ($want)"
  done
  pass 'a done card shows for 24 hours from its own first sight and never comes back'
}

test_status_seen_file_loss_keeps_old_items_out() {
  local w
  w=$(status_world st-seen-lost)
  mkdir -p "$w/navigator/state"
  printf 'not json\n' > "$w/navigator/state/office-status.seen.json"
  status "$w"
  assert_equals "" "$(card "$w" d-old)" "corrupt seen file"
  rm "$w/navigator/state/office-status.seen.json"
  status "$w" $((NOW + 60))
  assert_equals "" "$(card "$w" d-old)" "deleted seen file"
  assert_equals "null" "$(jq '."d-old"' "$w/navigator/state/office-status.seen.json")" "old item never stamped"
  pass 'a corrupt or missing seen file does not bring back an item dated before yesterday'
}

test_status_prunes_old_stamps() {
  local w
  w=$(status_world st-prune)
  status "$w"
  status "$w" 1794305100 # 2026-11-10T10:05:00Z, six days later
  assert_equals '{"d-today":"2026-11-04T10:05:00Z","d-yesterday":"2026-11-04T10:05:00Z"}' "$(seen "$w")" "stamps within 7 days kept"
  status "$w" 1794391560 # 2026-11-11T10:06:00Z, seven days and a minute later
  assert_equals '{}' "$(seen "$w")" "stamps older than 7 days pruned"
  assert_equals "" "$(card "$w" d-today)" "pruned item not shown again"
  pass 'status prunes seen stamps older than 7 days'
}

test_status_skips_unchanged_write() {
  local w ino
  w=$(status_world st-same)
  status "$w"
  ino=$(ls -i "$w/navigator/data/office-status.json")
  status "$w" $((NOW + 300))
  assert_equals "$ino" "$(ls -i "$w/navigator/data/office-status.json")" "file replaced although nothing changed"
  assert_equals "2026-11-04T10:05:00Z" "$(jq -r .written_at "$w/navigator/data/office-status.json")" "written_at untouched"
  status "$w" $((NOW + 1000))
  assert_equals "2026-11-04T10:21:40Z" "$(jq -r .written_at "$w/navigator/data/office-status.json")" "heartbeat refresh"
  printf -- '- [ ] q-new - New item (repo: PropertyCompass2) (kind: task) (since 2026-11-04)\n' >> "$w/navigator/data/backlog.md"
  status "$w" $((NOW + 1060))
  assert_equals "2026-11-04T10:22:40Z" "$(jq -r .written_at "$w/navigator/data/office-status.json")" "rewrite on change"
  pass 'status rewrites only on a change or after the refresh interval'
}

test_status_writes_only_its_file() {
  local w before after
  w=$(status_world st-only)
  before=$(find "$w" -type f ! -name office-status.json ! -name office-status.seen.json -exec cksum {} + | sort)
  status "$w"
  after=$(find "$w" -type f ! -name office-status.json ! -name office-status.seen.json -exec cksum {} + | sort)
  assert_equals "$before" "$after" "files other than office-status.json and office-status.seen.json"
  [ -f "$w/navigator/state/office-status.seen.json" ] || fail "seen file not written"
  assert_equals "" "$(find "$w/navigator" -name '.office-status.*')" "temp files left behind"
  pass 'status writes only data/office-status.json and state/office-status.seen.json'
}

test_status_outside_an_office_does_nothing() {
  local w
  w=$(status_world st-plain)
  rm "$w/navigator/.fm-office"
  assert_equals "" "$(status "$w" 2>&1)" "output"
  assert_absent "$w/navigator/data/office-status.json"
  pass 'status does nothing in a home with no .fm-office marker'
}

test_status_without_a_backlog_is_empty() {
  local w
  w=$(make_world st-empty)
  status "$w"
  assert_equals "[]" "$(jq -c .cards "$w/navigator/data/office-status.json")" "cards"
  pass 'status writes an empty card list when the office has no backlog'
}

test_status_projects_decisions() {
  local w f
  w=$(make_world st-decisions)
  f="$w/navigator/data/office-decisions.md"
  {
    printf '# Decisions\n\n| Date | Source | Finding | Call | Action |\n|---|---|---|---|---|\n'
    printf '| 2026-11-03 | older | Old finding | Adopt | Done: [x](https://e.test/1) |\n'
    printf '| 2026-11-05 | first | Same day first | Trial | Queued |\n'
    printf '| 2026-11-05 | second | Same day second | Needs Lee | Asked |\n'
    printf '| 2026-11-05 | short | only four | cells |\n'
    printf '| not a date | s | f | c | a |\n'
    printf '| 2026-11-04 | s | | c | a |\n'
    # shellcheck disable=SC2016 # literal backticks in the markdown row
    printf '%s\n' '| 2026-11-02 | piped | Use `a \| b` | Adopt | Done |'
  } > "$f"
  status "$w"
  assert_equals "second first older piped" "$(jq -r '[.decisions[].source] | join(" ")' "$w/navigator/data/office-status.json")" "newest first, malformed skipped"
  # shellcheck disable=SC2016 # literal backticks in the expected cell
  assert_equals 'Use `a | b`' "$(jq -r '.decisions[3].finding' "$w/navigator/data/office-status.json")" "escaped pipe stays in its cell"
  assert_equals "Done: [x](https://e.test/1)" "$(jq -r '.decisions[2].action' "$w/navigator/data/office-status.json")" "link stays text"
  assert_equals "date source finding call action" "$(jq -r '.decisions[0] | keys_unsorted | join(" ")' "$w/navigator/data/office-status.json")" "keys"
  pass 'status projects office-decisions.md newest first and skips malformed rows'
}

test_status_decisions_cap_and_absence() {
  local w i
  w=$(make_world st-decisions-cap)
  status "$w"
  assert_equals "[]" "$(jq -c .decisions "$w/navigator/data/office-status.json")" "absent file"
  {
    printf '| Date | Source | Finding | Call | Action |\n|---|---|---|---|---|\n'
    for i in $(seq 1 25); do printf '| 2026-10-%02d | s%s | f | c | a |\n' "$i" "$i"; done
  } > "$w/navigator/data/office-decisions.md"
  status "$w" $((NOW + 1000))
  assert_equals "20 s25 s6" "$(jq -r '[(.decisions | length), .decisions[0].source, .decisions[-1].source] | join(" ")' "$w/navigator/data/office-status.json")" "cap"
  pass 'status caps decisions at 20 and writes an empty list when the file is absent'
}

# --- arm-status / disarm-status: the silent status check -----------------------
arm() { FM_HOME="$1/navigator" bash "$OFFICE" "${2:-arm-status}"; }
check_registered() {
  (. "$ROOT/bin/fm-pr-lib.sh" && . "$ROOT/bin/fm-check-lib.sh" && fm_custom_check_registered "$1/navigator/state" office-status)
}

test_arm_status_registers_a_silent_check() {
  local w shim out before
  w=$(status_world arm)
  out=$(arm "$w" 2>&1)
  assert_equals "" "$out" "arm output"
  shim="$w/navigator/state/office-status.check.sh"
  [ -x "$shim" ] || fail "check is not executable"
  assert_equals "700" "$(stat -c %a "$shim" 2>/dev/null || stat -f %Lp "$shim")" "check mode"
  check_registered "$w" || fail "check is not bound by its trust file"
  before=$(cksum "$shim" "$w/navigator/state/office-status.check-trust")
  arm "$w"
  assert_equals "$before" "$(cksum "$shim" "$w/navigator/state/office-status.check-trust")" "second arm"
  out=$(cd / && env -u FM_HOME "$shim" 2>&1)
  assert_equals "" "$out" "check output"
  assert_equals "navigator" "$(jq -r .office "$w/navigator/data/office-status.json")" "check wrote the projection"
  pass 'arm-status writes and binds a check that runs status silently, and arming twice changes nothing'
}

test_disarm_status_retires_the_check() {
  local w
  w=$(status_world disarm)
  arm "$w"
  arm "$w" disarm-status
  assert_absent "$w/navigator/state/office-status.check.sh"
  assert_absent "$w/navigator/state/office-status.check-trust"
  arm "$w" disarm-status || fail "disarming an unarmed office failed"
  pass 'disarm-status removes the check and its trust file'
}

test_arm_status_refuses_outside_an_office() {
  local w err cmd
  w=$(status_world arm-plain)
  rm "$w/navigator/.fm-office"
  for cmd in arm-status disarm-status; do
    if err=$(arm "$w" "$cmd" 2>&1 >/dev/null); then fail "$cmd succeeded outside an office home"; fi
    assert_contains "$err" "no .fm-office marker" "$cmd stderr"
  done
  assert_absent "$w/navigator/state/office-status.check.sh"
  pass 'arm-status and disarm-status refuse in a home with no .fm-office marker'
}

# ---- wake sources: register-sources and check ----

SRC_NOW=1793700000   # a fixed instant; TZ=UTC below
export TZ=UTC
SLOT=$(date -u -d "@$SRC_NOW" +%Y-%m-%dT%H 2>/dev/null || date -u -r "$SRC_NOW" +%Y-%m-%dT%H)

# source_world <name>: make_world plus the parent binding every office home carries.
source_world() {
  local w
  w=$(make_world "src-$1")
  mkdir -p "$w/navigator/state" "$w/data/officers/progress" "$w/data/officers/surgeon"
  sed -i.bak 's/sources: tick,lane:progress;/sources: tick,lane:progress,lane:surgeon:high;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  printf -- '- surgeon - z (role: triage; cadence: daily 06:00; added 2026-10-24)\n' >> "$w/data/officers.md"
  printf '%s\n' "$w"
}

# nav_check <world> <source>: the office's check, run as its shim would.
nav_check() { FM_OFFICE_NOW=$SRC_NOW FM_HOME="$1/navigator" bash "$OFFICE" check "$2"; }

put_backlog() {  # <world> <queued lines...>
  local w=$1
  shift
  { printf '## In flight\n\n## Queued\n'; printf '%s\n' "$@"; printf '\n## Done\n'; } > "$w/navigator/data/backlog.md"
}

put_digest() {  # <world> <officer> <key> <n>
  printf 'DIGEST %s %s data/officers/%s/%s.md\n' "$3" "$4" "$2" "$3" > "$1/data/officers/$2/digest"
}

# upstream_world <name>: an upstream repo with 3 commits, a fork (bare origin plus a code root) that has the first, and a
# quartermaster-style office home whose config names the upstream by path.
upstream_world() {
  local w up fork g
  w=$(source_world "$1")
  up="$w/up-work"; fork="$w/fork-root"
  g="git -c user.email=t@t -c user.name=t"
  mkdir -p "$up" && git -C "$up" init -q -b main && $g -C "$up" commit -q --allow-empty -m "base"
  git clone -q --bare "$up" "$w/fork-origin.git"
  git clone -q "$w/fork-origin.git" "$fork"
  $g -C "$up" commit -q --allow-empty -m "up one" && $g -C "$up" commit -q --allow-empty -m "up two"
  sed -i.bak 's/sources: tick,lane:progress,lane:surgeon:high;/sources: tick,upstream;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  mkdir -p "$w/navigator/config"
  printf '# the upstream\n%s main origin/main\n' "$up" > "$w/navigator/config/firstmate-upstream"
  FM_HOME="$w/navigator" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must accept upstream"
  printf '%s\n' "$w"
}

up_hourly() {  # <world> <start-epoch> <hours> <label>: hourly failing attempts, all silent
  local i
  for ((i = 0; i <= $3; i++)); do
    assert_equals "" "$(up_check "$1" $(($2 + i * 3600)))" "$4: silent at hour $i"
  done
}

up_check() {  # <world> <epoch>
  FM_OFFICE_NOW=$2 FM_ROOT_OVERRIDE="$1/fork-root" FM_HOME="$1/navigator" bash "$OFFICE" check upstream
}

test_upstream_wakes_once_per_new_head() {
  local w out g="git -c user.email=t@t -c user.name=t"
  w=$(upstream_world upnew)
  out=$(up_check "$w" "$SRC_NOW")
  assert_contains "$out" "office navigator: upstream " "a new upstream head wakes the office"
  assert_contains "$out" "2 new commit(s) not in origin/main; newest: up two | up one" "digest counts and names the commits"
  assert_equals "" "$(up_check "$w" $((SRC_NOW + 90000)))" "the same head the next day: silent"
  $g -C "$w/up-work" commit -q --allow-empty -m "up three"
  assert_contains "$(up_check "$w" $((SRC_NOW + 180000)))" "3 new commit(s)" "a newer head wakes again"
  pass 'the upstream source wakes once per new upstream head'
}

test_upstream_is_daily_and_silent_when_nothing_new() {
  local w g="git -c user.email=t@t -c user.name=t"
  w=$(upstream_world upday)
  git -C "$w/fork-origin.git" fetch -q "$w/up-work" main:main
  assert_equals "" "$(up_check "$w" "$SRC_NOW")" "nothing new for the fork: silent"
  $g -C "$w/up-work" commit -q --allow-empty -m "later"
  assert_equals "" "$(up_check "$w" $((SRC_NOW + 7200)))" "already checked today: no second fetch"
  assert_contains "$(up_check "$w" $((SRC_NOW + 90000)))" "1 new commit(s)" "the next day looks again"
  pass 'the upstream source checks once a day and stays silent when the fork has everything'
}

# research_world <name>: a quartermaster-style office whose config points at fixture runs and a knowledge file.
research_world() {
  local w
  w=$(source_world "$1")
  sed -i.bak 's/sources: tick,lane:progress,lane:surgeon:high;/sources: tick,research;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  mkdir -p "$w/navigator/config" "$w/runs" "$w/navigator/data/tooling-research"
  printf '%s/runs\n' "$w" > "$w/navigator/config/tooling-research-runs"
  printf '# K\n\n## Bookmark\nold bookmark\n\n## Articles read\n- old | u | d | t\n\n## Findings (facts about our setup)\nf\n' > "$w/navigator/data/tooling-research/knowledge.md"
  mkdir -p "$w/code" && git -C "$w/code" init -q -b main && git -C "$w/code" -c user.email=t@t -c user.name=t commit -q --allow-empty -m base
  FM_HOME="$w/navigator" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must accept research"
  [ -z "$(res_check "$w" "$SRC_NOW")" ] || fail "the first check with no runs must be silent"
  printf '%s\n' "$w"
}

put_run() {  # <world> <date> <suggestions-json> [article-line]
  local d="$1/runs/$2"
  mkdir -p "$d"
  printf '## Lines for knowledge.md\n\nArticles read:\n\n%s\n\nBookmarks (the job keeps its own; this is the copy for the Bookmark section):\n\n- src: newest handled %s\n\nFindings:\n\n- finding of %s\n' "${4:-- $2 | u | $2 | learned}" "$2" "$2" > "$d/report.md"
  printf '%s\n' "$3" > "$d/suggestions.json"
  printf '{}\n' > "$d/result.json"
}

res_check() { FM_OFFICE_NOW=$2 FM_ROOT_OVERRIDE="$1/code" FM_HOME="$1/navigator" bash "$OFFICE" check research; }

test_research_delivers_a_run_once_and_appends_knowledge_once() {
  local w out k
  w=$(research_world resonce)
  k="$w/navigator/data/tooling-research/knowledge.md"
  put_run "$w" 2026-11-01 '[{"id":"tr-1","rank":1,"title":"Sync the fork","tldr":"pull upstream"}]'
  out=$(res_check "$w" "$SRC_NOW")
  assert_contains "$out" "office navigator: research 2026-11-01: 1 proposal(s), 2 knowledge line(s) appended" "a new run wakes the office"
  assert_contains "$(cat "$w/navigator/data/office/research/2026-11-01.md")" "tr-1 (rank 1, effort ?): Sync the fork" "the digest names each proposal"
  assert_contains "$(cat "$w/navigator/data/office/research/2026-11-01.md")" "## Research follow-through" "the first digest of the week carries the follow-through"
  assert_equals "" "$(res_check "$w" $((SRC_NOW + 60)))" "a re-poll delivers nothing"
  assert_equals 1 "$(grep -c '^- 2026-11-01 | u' "$k")" "the article line is appended once"
  assert_equals 0 "$(grep -c 'src: newest' "$k")" "the run's bookmark copy is never appended"
  assert_equals "## Bookmark|old bookmark|" "$(sed -n 3,5p "$k" | paste -sd'|' -)" "the Bookmark section is untouched"
  [ "$(awk '/^## Articles read/{a=1} a&&/^- 2026-11-01/{print NR}' "$k")" -lt "$(awk '/^## Findings/{print NR}' "$k")" ] || fail "the article line must sit under its own section"
  [ "$(awk '/^## Findings/{print NR}' "$k")" -lt "$(grep -n '^- finding of 2026-11-01' "$k" | cut -d: -f1)" ] || fail "a findings line must land under a Findings heading that has a suffix"
  pass 'the research source delivers a run once and appends its knowledge lines once'
}

test_research_one_run_per_check_and_skips_incomplete_runs() {
  local w
  w=$(research_world resmany)
  put_run "$w" 2026-11-01 '[{"id":"a","title":"A"}]'
  put_run "$w" 2026-11-08 '[{"id":"b","title":"B"}]'
  mkdir -p "$w/runs/2026-11-15" && printf '[]' > "$w/runs/2026-11-15/suggestions.json"
  assert_contains "$(res_check "$w" "$SRC_NOW")" "research 2026-11-01" "the oldest unseen run first"
  assert_contains "$(res_check "$w" "$SRC_NOW")" "research 2026-11-08" "then the next"
  assert_equals "" "$(res_check "$w" "$SRC_NOW")" "a run without report.md and result.json is not delivered yet"
  pass 'the research source delivers one complete run per check, oldest first'
}

test_research_reports_malformed_suggestions_without_guessing() {
  local w out
  w=$(research_world resbad)
  put_run "$w" 2026-11-01 '[{"id": "x", '
  out=$(res_check "$w" "$SRC_NOW")
  assert_contains "$out" "suggestions.json unreadable" "the line names the problem"
  assert_contains "$(cat "$w/navigator/data/office/research/2026-11-01.md")" "nothing was guessed" "the digest says nothing was guessed"
  assert_equals "" "$(res_check "$w" "$SRC_NOW")" "a malformed run is still delivered only once"
  put_run "$w" 2026-11-08 '{"id":"not a list"}'
  assert_contains "$(res_check "$w" "$SRC_NOW")" "suggestions.json unreadable" "a non-list is malformed too"
  pass 'the research source reports a malformed suggestions.json instead of guessing'
}

test_research_follow_through_lists_unadopted_reports_once_a_week() {
  local w d out
  w=$(research_world resfollow)
  for d in zz-adopted-q7 zz-open-q7; do
    mkdir -p "$w/navigator/data/$d"
    printf '# t\n\n## Recommendation\n\nDo the %s thing.\n' "$d" > "$w/navigator/data/$d/report.md"
  done
  printf '## Queued\n- [ ] zz-adopted-q7 - own item\n- [ ] build-it - ship it (from data/zz-adopted-q7/report.md)\n' > "$w/navigator/data/backlog.md"
  put_run "$w" 2026-11-01 '[]'
  put_run "$w" 2026-11-08 '[]'
  res_check "$w" "$SRC_NOW" >/dev/null
  out=$(cat "$w/navigator/data/office/research/2026-11-01.md")
  assert_contains "$out" "Adopted (a backlog line or commit names the report or a PC id in its recommendation): 1" "one report is adopted"
  assert_contains "$out" "- zz-open-q7 (navigator): Do the zz-open-q7 thing." "an unadopted recommendation is listed"
  res_check "$w" "$SRC_NOW" >/dev/null
  case "$(cat "$w/navigator/data/office/research/2026-11-08.md")" in *"Research follow-through"*) fail "the follow-through must come once a week" ;; esac
  pass 'the research source lists unadopted report recommendations once a week'
}

test_research_lists_lines_it_cannot_place() {
  local w out
  w=$(research_world resunplaced)
  printf '# K\n\n## Articles read\n' > "$w/navigator/data/tooling-research/knowledge.md"
  put_run "$w" 2026-11-01 '[]'
  out=$(res_check "$w" "$SRC_NOW")
  assert_contains "$out" "1 knowledge line(s) appended, 1 not placed (listed in the digest)" "the wake line counts the unplaced line"
  assert_contains "$(cat "$w/navigator/data/office/research/2026-11-01.md")" "- finding of 2026-11-01" "the digest lists the unplaced line itself"
  pass 'the research source lists the knowledge lines it could not place'
}

test_research_first_check_delivers_none_of_the_existing_runs() {
  local w
  w=$(source_world resfirst)
  sed -i.bak 's/sources: tick,lane:progress,lane:surgeon:high;/sources: tick,research;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  mkdir -p "$w/navigator/config" "$w/navigator/data/tooling-research" "$w/code"
  git -C "$w/code" init -q -b main
  printf '%s/runs\n' "$w" > "$w/navigator/config/tooling-research-runs"
  printf '# K\n\n## Articles read\n' > "$w/navigator/data/tooling-research/knowledge.md"
  put_run "$w" 2026-10-19 '[]'
  put_run "$w" 2026-10-25 '[]'
  put_run "$w" 2026-11-01 '[]'
  assert_equals "" "$(res_check "$w" "$SRC_NOW")" "the first check delivers none of the runs already there"
  assert_equals "" "$(res_check "$w" "$SRC_NOW")" "nor does the next"
  assert_equals 0 "$(grep -c '^- 2026-1' "$w/navigator/data/tooling-research/knowledge.md")" "no knowledge line from an existing run is appended"
  put_run "$w" 2026-11-08 '[]'
  assert_contains "$(res_check "$w" "$SRC_NOW")" "research 2026-11-08" "a run added afterwards is delivered"
  assert_equals "" "$(res_check "$w" "$SRC_NOW")" "once"
  pass 'the research source delivers only runs newer than its first check'
}

test_research_adoption_reads_pc_ids_from_the_recommendation_only() {
  local w d out
  w=$(research_world respc)
  for d in zz-context-q7 zz-backlog-q7 zz-commit-q7; do mkdir -p "$w/navigator/data/$d"; done
  printf '# t\n\nPer the rules (PC-3504).\n\n## Recommendation\n\nDo it.\n' > "$w/navigator/data/zz-context-q7/report.md"
  printf '# t\n\n## Recommendation\n\nDo it.\n\nTracked as PC-7001.\n\n## Notes\n' > "$w/navigator/data/zz-backlog-q7/report.md"
  printf '# t\n\n## Recommendation\n\nShip PC-7002.\n' > "$w/navigator/data/zz-commit-q7/report.md"
  printf '## Queued\n- [ ] other - follows PC-3504 and PC-7001\n' > "$w/navigator/data/backlog.md"
  git -C "$w/code" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "fix: the thing (PC-7002)"
  put_run "$w" 2026-11-01 '[]'
  res_check "$w" "$SRC_NOW" >/dev/null
  out=$(cat "$w/navigator/data/office/research/2026-11-01.md")
  assert_contains "$out" "names the report or a PC id in its recommendation): 2" "the backlog and commit matches count as adopted"
  assert_contains "$out" "- zz-context-q7 (navigator): Do it." "a PC id cited only outside the recommendation does not adopt it"
  case "$out" in *"zz-backlog-q7 ("*|*"zz-commit-q7 ("*) fail "a PC id in the recommendation, named by a backlog line or a commit, adopts the report" ;; esac
  pass 'research follow-through reads PC ids from the recommendation section only'
}

test_research_tolerates_undecodable_reports() {
  local w
  w=$(research_world resbytes)
  mkdir -p "$w/navigator/data/zz-bytes-q7"
  printf '## Recommendation\n\n\xff\xfe bad\n' > "$w/navigator/data/zz-bytes-q7/report.md"
  put_run "$w" 2026-11-01 '[]'
  assert_contains "$(res_check "$w" "$SRC_NOW")" "research 2026-11-01" "an undecodable report does not stop delivery"
  pass 'the research source skips a report it cannot decode'
}

test_research_failure_reports_once_when_persistent() {
  local w
  w=$(research_world resfail)
  put_run "$w" 2026-11-01 '[]'
  : > "$w/navigator/data/office/research"
  assert_equals "" "$(res_check "$w" "$SRC_NOW")" "a first failure is silent"
  assert_equals "" "$(res_check "$w" $((SRC_NOW + 1800)))" "a failure inside the hour is silent"
  assert_contains "$(res_check "$w" $((SRC_NOW + 3600)))" "office navigator: research check failing since" "a failure spanning an hour reports"
  assert_equals "" "$(res_check "$w" $((SRC_NOW + 3700)))" "reported once per streak"
  rm -f "$w/navigator/data/office/research"
  assert_contains "$(res_check "$w" $((SRC_NOW + 3800)))" "research 2026-11-01" "the run is delivered once the failure clears"
  [ ! -e "$w/navigator/data/office/research.fail" ] || fail "a success must clear the failure streak"
  pass 'the research source reports a persistent helper failure once'
}

test_research_without_runs_root_is_silent() {
  local w
  w=$(research_world resnone)
  rm -rf "$w/runs"
  assert_equals "" "$(res_check "$w" "$SRC_NOW")" "no runs root: silent"
  pass 'the research source is silent without a runs root'
}

ratchet_check() {  # <world> <list> <epoch>
  FM_LINT_RATCHET_LIST=$2 FM_OFFICE_NOW=$3 FM_HOME="$1/navigator" bash "$OFFICE" check ratchet
}

test_ratchet_names_the_next_file_once_a_day() {
  local w list
  w=$(source_world ratchetday)
  sed -i.bak 's/sources: tick,lane:progress,lane:surgeon:high;/sources: tick,ratchet;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  FM_HOME="$w/navigator" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must accept ratchet"
  [ -x "$w/navigator/state/office-ratchet.check.sh" ] || fail "register-sources did not install the ratchet shim"
  list="$w/ratchet.list"
  printf '# header\nbin/a.sh\nbin/b.sh\n' > "$list"
  assert_equals "office navigator: ratchet 2026-11-07: next file bin/a.sh (2 left on bin/fm-lint-ratchet.exceptions); if no ratchet PR for bin/a.sh is open, dispatch one ship worker to fix it until bin/fm-lint-ratchet.sh check bin/a.sh passes, retire it with bin/fm-lint-ratchet.sh retire bin/a.sh, and open one PR" \
    "$(ratchet_check "$w" "$list" 1794009600)" "the first check of a day names the next file"
  assert_equals "" "$(ratchet_check "$w" "$list" $((1794009600 + 3600)))" "the same day again: silent"
  printf '# header\n' > "$list"
  assert_equals "" "$(ratchet_check "$w" "$list" $((1794009600 + 90000)))" "an empty list: silent"
  printf 'bin/b.sh\n' > "$list"
  assert_contains "$(ratchet_check "$w" "$list" $((1794009600 + 180000)))" "ratchet 2026-11-09: next file bin/b.sh (1 left" "the next day wakes again"
  pass 'the ratchet source names the next listed file once per UTC day'
}

# idle_world <name>: source_world with the idle-maintenance source listed (the opt-in) and a stub drain reader whose
# answer is <world>/drain.state; the navigator dispatches PropertyCompass2, so that is the project whose drain it reads.
idle_world() {
  local w
  w=$(source_world "idle-$1")
  sed -i.bak 's/sources: tick,lane:progress,lane:surgeon:high;/sources: tick,lane:progress,lane:surgeon:high,idle-maintenance;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  mkdir -p "$w/navigator/projects/PropertyCompass2"
  cat > "$w/drain-stub.sh" <<'EOF'
#!/usr/bin/env bash
cat "$(dirname "$0")/drain.state"
EOF
  chmod +x "$w/drain-stub.sh"
  printf 'off lstutzman/PropertyCompass2 3\n' > "$w/drain.state"
  printf '%s\n' "$w"
}

# idle_check <world> [epoch]: the office's idle-maintenance check with the stub drain reader.
idle_check() {
  FM_OFFICE_DRAIN_CMD="$1/drain-stub.sh" FM_OFFICE_NOW=${2:-$SRC_NOW} FM_HOME="$1/navigator" bash "$OFFICE" check idle-maintenance
}

# idle_requests <world>: the idle-maintenance request kinds in the pending and handled inbox notes, one per line, sorted.
idle_requests() {
  cat "$1/navigator/state/inbox/"*.note "$1/navigator/state/inbox/handled/"*.note 2>/dev/null | sed -n 's/^request_id=idle-maint-\([a-z]*\)-[0-9a-f]*$/\1/p' | sort
}

drain_on() { printf 'on lstutzman/PropertyCompass2 26\n' > "$1/drain.state"; }
drain_off() { printf 'off lstutzman/PropertyCompass2 3\n' > "$1/drain.state"; }

test_idle_maintenance_drain_on_enqueues_one_request_per_missing_kind() {
  local w notes
  w=$(idle_world on)
  drain_on "$w"
  assert_equals "" "$(idle_check "$w")" "the check prints nothing; the inbox notes wake the office"
  assert_equals "$(printf 'bosun\nlinear\nsdlc')" "$(idle_requests "$w")" "one request per missing kind"
  notes=$(cat "$w"/navigator/state/inbox/*.note)
  assert_contains "$notes" "fleet-rules-cleanup.md rules a to g only" "Bosun's ask quotes the standing clean-up approvals it runs under"
  assert_contains "$notes" "this office (navigator) is the Bosun runner until a Bosun home exists" "Bosun's ask names the office as the runner until a Bosun home exists"
  assert_contains "$notes" "task id beginning with bosun-" "the note names the lane's task id prefix"
  assert_contains "$(cat "$w/navigator/data/office/idle-maintenance.log")" " started bosun " "a first real start leaves a log line"
  pass 'drain on with no maintenance lane enqueues one request per missing kind into the office inbox'
}

test_idle_maintenance_drain_off_or_unreadable_enqueues_none() {
  local w
  w=$(idle_world off)
  idle_check "$w" >/dev/null
  assert_equals "" "$(idle_requests "$w")" "drain off starts none"
  printf 'unknown lstutzman/PropertyCompass2 github unreachable\n' > "$w/drain.state"
  idle_check "$w" $((SRC_NOW + 1800)) >/dev/null
  assert_equals "" "$(idle_requests "$w")" "an unreadable drain starts none"
  printf 'none\n' > "$w/drain.state"
  idle_check "$w" $((SRC_NOW + 3600)) >/dev/null
  assert_equals "" "$(idle_requests "$w")" "a project off github starts none"
  pass 'drain off, unknown or none enqueues nothing'
}

test_idle_maintenance_is_off_unless_the_source_is_listed() {
  local w
  w=$(idle_world optin)
  drain_on "$w"
  sed -i.bak 's/,idle-maintenance;/;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  idle_check "$w" >/dev/null
  assert_equals "" "$(idle_requests "$w")" "an office that did not list the source starts nothing"
  pass 'idle maintenance is off unless the office lists the idle-maintenance source'
}

test_idle_maintenance_in_flight_lane_suppresses_its_kind() {
  local w s
  w=$(idle_world flight)
  s="$w/navigator/state"
  drain_on "$w"
  printf 'kind=ship\nproject=x\n' > "$s/bosun-sweep-1.meta"
  printf 'kind=scout\nproject=x\n' > "$s/maint-linear-2.meta"
  idle_check "$w" >/dev/null
  assert_equals "sdlc" "$(idle_requests "$w")" "bosun- and maint-linear lanes suppress their kinds"
  pass 'an in-flight lane by the kind prefixes suppresses that kind'
}

test_idle_maintenance_one_request_per_kind_per_episode() {
  local w
  w=$(idle_world episode)
  printf 'bosun 0\n' > "$w/navigator/config/idle-maintenance-interval"
  drain_on "$w"
  idle_check "$w" >/dev/null
  assert_equals 3 "$(idle_requests "$w" | wc -l | tr -d ' ')" "first check enqueues three"
  idle_check "$w" $((SRC_NOW + 1800)) >/dev/null
  assert_equals 3 "$(idle_requests "$w" | wc -l | tr -d ' ')" "a later check in the same episode enqueues nothing new"
  mkdir -p "$w/navigator/state/inbox/handled"
  mv "$w"/navigator/state/inbox/*.note "$w/navigator/state/inbox/handled/"
  idle_check "$w" $((SRC_NOW + 3600)) >/dev/null
  assert_equals 3 "$(idle_requests "$w" | wc -l | tr -d ' ')" "handled requests are not re-sent within the episode"
  drain_off "$w"
  idle_check "$w" $((SRC_NOW + 5400)) >/dev/null
  drain_on "$w"
  idle_check "$w" $((SRC_NOW + 7200)) >/dev/null
  assert_equals 6 "$(idle_requests "$w" | wc -l | tr -d ' ')" "a new episode (drain off, then on) enqueues again"
  pass 'at most one request per kind per idle episode'
}

# idle_second_episode <world> <epoch>: ends the first episode (drain off), handles its notes, and opens a second at <epoch>.
idle_second_episode() {
  mkdir -p "$1/navigator/state/inbox/handled"
  mv "$1"/navigator/state/inbox/*.note "$1/navigator/state/inbox/handled/" 2>/dev/null || true
  drain_off "$1"
  idle_check "$1" $(($2 - 900)) >/dev/null
  drain_on "$1"
  idle_check "$1" "$2" >/dev/null
}

test_idle_maintenance_bosun_minimum_interval_holds_back_a_second_episode() {
  local w log
  w=$(idle_world interval)
  drain_on "$w"
  idle_check "$w" >/dev/null
  assert_equals 3 "$(idle_requests "$w" | wc -l | tr -d ' ')" "the first episode enqueues three"
  idle_second_episode "$w" $((SRC_NOW + 7200))
  assert_equals "$(printf 'bosun\nlinear\nlinear\nsdlc\nsdlc')" "$(idle_requests "$w")" "a second episode within 12 h sends linear and sdlc but no bosun"
  log=$(cat "$w/navigator/data/office/idle-maintenance.log")
  assert_contains "$log" "skipped bosun: last start 2026-11-03T" "the skip names the last start"
  assert_contains "$log" ", minimum interval 12 h" "the skip names the interval"
  idle_check "$w" $((SRC_NOW + 8100)) >/dev/null
  assert_equals 1 "$(grep -c 'skipped bosun: last start' "$w/navigator/data/office/idle-maintenance.log")" "the skip logs once per held span"
  idle_check "$w" $((SRC_NOW + 12 * 3600)) >/dev/null
  assert_equals 2 "$(idle_requests "$w" | grep -c bosun)" "bosun sends within the same episode once its interval has passed"
  pass 'a second episode within the bosun minimum interval sends no bosun request but still sends linear and sdlc'
}

test_idle_maintenance_bosun_sends_again_after_the_minimum_interval() {
  local w
  w=$(idle_world intervalafter)
  drain_on "$w"
  idle_check "$w" >/dev/null
  idle_second_episode "$w" $((SRC_NOW + 12 * 3600))
  assert_equals 2 "$(idle_requests "$w" | grep -c bosun)" "a second episode 12 h after the last start sends bosun again"
  pass 'a second episode after the bosun minimum interval sends bosun'
}

test_idle_maintenance_interval_config_overrides_and_a_stale_record_is_not_authoritative() {
  local w
  w=$(idle_world intervalcfg)
  printf '# comment\nbosun 1\nlinear 6\n' > "$w/navigator/config/idle-maintenance-interval"
  drain_on "$w"
  idle_check "$w" >/dev/null
  idle_second_episode "$w" $((SRC_NOW + 7200))
  assert_equals 2 "$(idle_requests "$w" | grep -c bosun)" "bosun 1 h: a second episode 2 h later sends bosun"
  assert_equals 1 "$(idle_requests "$w" | grep -c linear)" "linear 6 h: a second episode 2 h later is held back"
  assert_equals 2 "$(idle_requests "$w" | grep -c sdlc)" "sdlc has no interval and is sent again"
  printf 'garbage\n' > "$w/navigator/data/office/idle-maintenance.last"
  idle_second_episode "$w" $((SRC_NOW + 20000))
  assert_equals 3 "$(idle_requests "$w" | grep -c sdlc)" "an unreadable last-start record does not block a kind"
  pass 'the interval config overrides the default and an unreadable record does not hold a kind back'
}

test_idle_maintenance_unhandled_request_suppresses_a_new_episode() {
  local w
  w=$(idle_world pending)
  drain_on "$w"
  idle_check "$w" >/dev/null
  drain_off "$w"
  idle_check "$w" $((SRC_NOW + 1800)) >/dev/null
  drain_on "$w"
  idle_check "$w" $((SRC_NOW + 3600)) >/dev/null
  assert_equals 3 "$(idle_requests "$w" | wc -l | tr -d ' ')" "requests still unhandled in the inbox are not duplicated by a new episode"
  pass 'an unhandled request suppresses its kind'
}

test_idle_maintenance_reads_the_drain_at_most_every_interval() {
  local w
  w=$(idle_world rate)
  drain_on "$w"
  cat > "$w/drain-stub.sh" <<'EOF'
#!/usr/bin/env bash
echo x >> "$(dirname "$0")/calls"
cat "$(dirname "$0")/drain.state"
EOF
  idle_check "$w" >/dev/null
  idle_check "$w" $((SRC_NOW + 60)) >/dev/null
  assert_equals 1 "$(wc -l < "$w/calls" | tr -d ' ')" "a second sweep inside the interval does not read GitHub again"
  idle_check "$w" $((SRC_NOW + 1000)) >/dev/null
  assert_equals 2 "$(wc -l < "$w/calls" | tr -d ' ')" "the next sweep after the interval reads again"
  pass 'the check reads the drain at most once per interval'
}

test_idle_maintenance_project_off_github_does_not_hold_the_episode_open() {
  local w
  w=$(idle_world mixed)
  sed -i.bak 's/dispatch: PropertyCompass2;/dispatch: PropertyCompass2,skills;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  mkdir -p "$w/navigator/projects/skills"
  printf 'bosun 0\n' > "$w/navigator/config/idle-maintenance-interval"
  cat > "$w/drain-stub.sh" <<'EOF'
#!/usr/bin/env bash
case "$3" in
  skills) echo none ;;
  *) cat "$(dirname "$0")/drain.state" ;;
esac
EOF
  drain_on "$w"
  idle_check "$w" >/dev/null
  assert_equals 3 "$(idle_requests "$w" | wc -l | tr -d ' ')" "first episode enqueues three"
  mkdir -p "$w/navigator/state/inbox/handled"
  mv "$w"/navigator/state/inbox/*.note "$w/navigator/state/inbox/handled/"
  drain_off "$w"
  idle_check "$w" $((SRC_NOW + 1800)) >/dev/null
  assert_absent "$w/navigator/data/office/idle-maintenance.episode" "off on one project and none on the other ends the episode"
  drain_on "$w"
  idle_check "$w" $((SRC_NOW + 3600)) >/dev/null
  assert_equals 6 "$(idle_requests "$w" | wc -l | tr -d ' ')" "a new episode enqueues again"
  pass 'a project that reads none does not hold an idle episode open'
}

# idle_brief <world> <task-id> <age-secs>: a lane brief of this home written <age-secs> before the first read (SRC_NOW).
idle_brief() {
  local t=$((SRC_NOW - $3)) d="$1/navigator/data/$2"
  mkdir -p "$d"
  printf 'brief\n' > "$d/brief.md"
  touch -d "@$t" "$d/brief.md" 2>/dev/null || touch -t "$(date -u -r "$t" +%Y%m%d%H%M.%S)" "$d/brief.md"
}

test_idle_maintenance_recent_finished_lane_satisfies_its_kind() {
  local w sent
  w=$(idle_world recent)
  drain_on "$w"
  idle_brief "$w" bosun-1210a 300
  idle_check "$w" >/dev/null
  assert_equals "$(printf 'linear\nsdlc')" "$(idle_requests "$w")" "a finished lane briefed 300 s before the episode satisfies bosun"
  sent=$(cat "$w/navigator/data/office/idle-maintenance.sent")
  assert_contains "$sent" "$SRC_NOW bosun" "the satisfied kind is recorded in .sent"
  assert_contains "$(cat "$w/navigator/data/office/idle-maintenance.log")" " skipped bosun: lane bosun-1210a dispatched" "the skip leaves its own log line"
  pass 'a lane of a kind dispatched in the read interval before the episode satisfies that kind'
}

test_idle_maintenance_older_finished_lane_does_not_satisfy_its_kind() {
  local w
  w=$(idle_world older)
  drain_on "$w"
  idle_brief "$w" bosun-1209z 901
  idle_check "$w" >/dev/null
  assert_equals "$(printf 'bosun\nlinear\nsdlc')" "$(idle_requests "$w")" "a brief interval + 1 s old still sends"
  pass 'a lane briefed before the read interval does not satisfy its kind'
}

test_idle_maintenance_lane_briefed_after_the_episode_opened_holds_off_only_while_live() {
  local w s
  w=$(idle_world midep)
  s="$w/navigator/state"
  drain_on "$w"
  printf 'kind=ship\nproject=x\n' > "$s/bosun-mid.meta"
  idle_check "$w" >/dev/null
  assert_equals "$(printf 'linear\nsdlc')" "$(idle_requests "$w")" "a live bosun lane holds off bosun when the episode opens"
  idle_brief "$w" bosun-mid -300
  rm -f "$s/bosun-mid.meta"
  idle_check "$w" $((SRC_NOW + 1000)) >/dev/null
  assert_equals "$(printf 'bosun\nlinear\nsdlc')" "$(idle_requests "$w")" "a lane briefed after the episode opened does not satisfy bosun once it is no longer live"
  pass 'a lane briefed after the episode opened holds off its kind only while live'
}

test_idle_maintenance_evidence_config_without_trailing_newline_is_honoured() {
  local w
  w=$(idle_world evidnl)
  drain_on "$w"
  mkdir -p "$w/navigator/config"
  printf 'bosun exit 1' > "$w/navigator/config/idle-maintenance-evidence"
  idle_check "$w" >/dev/null
  assert_equals "$(printf 'linear\nsdlc')" "$(idle_requests "$w")" "a last line with no trailing newline still skips its kind"
  assert_contains "$(cat "$w/navigator/data/office/idle-maintenance.log")" " skipped bosun: no new evidence (exit 1)" "the skip logs the command"
  pass 'an evidence config whose last line has no trailing newline is honoured'
}

test_idle_maintenance_evidence_hook_exit_one_skips_the_kind() {
  local w
  w=$(idle_world evid1)
  drain_on "$w"
  mkdir -p "$w/navigator/config"
  printf 'bosun exit 1\n' > "$w/navigator/config/idle-maintenance-evidence"
  idle_check "$w" >/dev/null
  assert_equals "$(printf 'linear\nsdlc')" "$(idle_requests "$w")" "exit 1 skips only its kind"
  assert_contains "$(cat "$w/navigator/data/office/idle-maintenance.log")" " skipped bosun: no new evidence (exit 1)" "the skip logs the command"
  idle_check "$w" $((SRC_NOW + 1000)) >/dev/null
  assert_equals "$(printf 'linear\nsdlc')" "$(idle_requests "$w")" "a later read in the episode still skips while the hook says no"
  printf 'bosun exit 0\n' > "$w/navigator/config/idle-maintenance-evidence"
  idle_check "$w" $((SRC_NOW + 2000)) >/dev/null
  assert_equals "$(printf 'bosun\nlinear\nsdlc')" "$(idle_requests "$w")" "once the hook reports evidence the kind is sent in the same episode"
  pass 'an evidence hook exiting 1 skips its kind and logs it; later evidence sends it'
}

test_idle_maintenance_evidence_hook_exit_zero_absent_or_broken_sends() {
  local w
  w=$(idle_world evid0)
  drain_on "$w"
  idle_check "$w" >/dev/null
  assert_equals "$(printf 'bosun\nlinear\nsdlc')" "$(idle_requests "$w")" "an absent config sends all"
  w=$(idle_world evid0b)
  drain_on "$w"
  mkdir -p "$w/navigator/config"
  printf '# comment\nbosun exit 0\nlinear exit 2\nsdlc nonexistent-evidence-command-xyz\n' > "$w/navigator/config/idle-maintenance-evidence"
  idle_check "$w" >/dev/null
  assert_equals "$(printf 'bosun\nlinear\nsdlc')" "$(idle_requests "$w")" "exit 0, an error exit and a missing command all keep today's behaviour"
  assert_contains "$(cat "$w/navigator/data/office/idle-maintenance.log")" " evidence linear: exit 2 (exit 2); sending" "an erroring command is logged"
  pass 'an evidence hook exiting 0, an absent config or a broken command keeps sending'
}

test_idle_maintenance_source_registers_and_validates() {
  local w
  w=$(idle_world reg)
  FM_HOME="$w/navigator" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must accept the idle-maintenance source"
  assert_present "$w/navigator/state/office-idle-maintenance.check.sh" "the source gets its own check shim"
  assert_contains "$(FM_HOME="$w" FM_DATA_OVERRIDE="$w/data" bash "$OFFICE" list)" "navigator navigator ok" "the registry accepts the source"
  pass 'the idle-maintenance source registers a check shim'
}

test_quartermaster_tick_wakes_once_a_day_for_heavy_sessions() {
  local w ps out
  w=$(source_world weight)
  ps="$w/ps.txt"
  printf '  4242 100000 claude --model claude-opus-5-5\n' > "$ps"
  out=$(FM_SESSION_WEIGHT_PS=$ps CPA_USAGE_DB="$w/none.db" nav_check_qm "$w")
  assert_contains "$out" "session-weight 2026-11-03 [key=session-weight-2026-11-03]: 1 session(s)" "the quartermaster's tick check reports a session older than 24 hours"
  assert_contains "$out" "pids 4242" "the line names the process id"
  assert_present "$w/quartermaster/data/session-weight/2026-11-03.txt" "the day's note is written in the office's data"
  assert_equals "" "$(FM_SESSION_WEIGHT_PS=$ps CPA_USAGE_DB="$w/none.db" nav_check_qm "$w")" "the same day again: silent"
  assert_equals "" "$(FM_SESSION_WEIGHT_PS=$ps CPA_USAGE_DB="$w/none.db" FM_HOME="$w/navigator" FM_OFFICE_NOW=$SRC_NOW bash "$OFFICE" check tick)" "another office's tick never runs the check"
  pass "the quartermaster's tick check wakes once a day with one session-weight line"
}

nav_check_qm() { FM_OFFICE_NOW=$SRC_NOW FM_HOME="$1/quartermaster" bash "$OFFICE" check tick; }

test_upstream_failure_reports_only_when_persistent() {
  local w
  w=$(upstream_world upfail)
  printf '%s/nowhere main origin/main\n' "$w" > "$w/navigator/config/firstmate-upstream"
  up_hourly "$w" "$SRC_NOW" 23 "a failure inside 24 hours"
  assert_contains "$(up_check "$w" $((SRC_NOW + 86400)))" "failing since" "a failure spanning a day reports"
  assert_equals "" "$(up_check "$w" $((SRC_NOW + 90000)))" "reported once per streak"
  pass 'the upstream source reports a persistent fetch failure once'
}

test_upstream_unresolved_fork_ref_reports_when_persistent() {
  local w up
  w=$(upstream_world upforkref)
  up="$w/up-work"
  printf '%s main nosuch/main\n' "$up" > "$w/navigator/config/firstmate-upstream"
  up_hourly "$w" "$SRC_NOW" 23 "an unresolved fork-ref inside 24 hours"
  assert_contains "$(up_check "$w" $((SRC_NOW + 86400)))" "against nosuch/main failing since" "an unresolved fork-ref spanning a day reports"
  printf '%s main origin/main\n' "$up" > "$w/navigator/config/firstmate-upstream"
  assert_contains "$(up_check "$w" $((SRC_NOW + 90000)))" "2 new commit(s)" "a fixed fork-ref checks normally"
  [ ! -e "$w/navigator/data/office/upstream.fail" ] || fail "a success must clear the failure streak"
  pass 'the upstream source reports an unresolved fork-ref once failures span a day'
}

test_upstream_gap_in_attempts_starts_a_new_streak() {
  local w
  w=$(upstream_world upgap)
  printf '%s/nowhere main origin/main\n' "$w" > "$w/navigator/config/firstmate-upstream"
  assert_equals "" "$(up_check "$w" "$SRC_NOW")" "first failure: silent"
  up_hourly "$w" $((SRC_NOW + 108000)) 23 "after a 30-hour pause, a new streak"
  assert_contains "$(up_check "$w" $((SRC_NOW + 108000 + 86400)))" "failing since" "the new streak reports once it spans a day"
  pass 'a pause in upstream attempts starts a new failure streak instead of reporting at once'
}

test_upstream_without_config_is_silent() {
  local w
  w=$(upstream_world upnone)
  rm -f "$w/navigator/config/firstmate-upstream"
  assert_equals "" "$(up_check "$w" "$SRC_NOW")" "no config: silent"
  pass 'the upstream source is silent without config/firstmate-upstream'
}

test_register_sources_installs_trusted_shims() {
  local w out
  w=$(source_world reg)
  out=$(FM_HOME="$w/navigator" bash "$OFFICE" register-sources) || fail "register-sources must succeed: $out"
  assert_contains "$out" "registered: office source tick (state/office-tick.check.sh)" "tick registered"
  assert_contains "$out" "state/office-lane-progress.check.sh" "lane registered"
  assert_contains "$out" "state/office-lane-surgeon-high.check.sh" "high lane registered"
  assert_present "$w/navigator/state/office-tick.check-trust" "the shim is trusted"
  assert_contains "$(cat "$w/navigator/state/office-lane-progress.check.sh")" "fm-office.sh check lane:progress" "the shim runs the lane check"
  assert_contains "$(cat "$w/navigator/state/office-lane-surgeon-high.check.sh")" "fm-office.sh check lane:surgeon:high" "the shim runs the high check"
  assert_contains "$(cat "$w/navigator/state/office-tick.check.sh")" "FM_HOME=$(cd "$w/navigator" && pwd -P)" "the shim points at the office's own home"
  assert_absent "$w/state/office-tick.check.sh" "nothing is registered in the parent"
  before=$(find "$w/navigator/state" -type f -exec cksum {} + | sort)
  FM_HOME="$w/navigator" bash "$OFFICE" register-sources >/dev/null || fail "second register-sources must succeed"
  assert_equals "$before" "$(find "$w/navigator/state" -type f -exec cksum {} + | sort)" "re-registering is idempotent"
  # a source dropped from the registry line is unregistered
  sed -i.bak 's/sources: tick,lane:progress,lane:surgeon:high;/sources: tick;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  out=$(FM_HOME="$w/navigator" bash "$OFFICE" register-sources) || fail "register-sources after edit must succeed"
  assert_contains "$out" "unregistered: state/office-lane-progress.check.sh" "a dropped source is unregistered"
  assert_absent "$w/navigator/state/office-lane-progress.check.sh" "its shim is gone"
  assert_absent "$w/navigator/state/office-lane-progress.check-trust" "its trust is gone"
  assert_present "$w/navigator/state/office-tick.check.sh" "listed sources stay"
  out=$(FM_HOME="$w" FM_DATA_OVERRIDE="$w/data" bash "$OFFICE" register-sources 2>&1) && fail "register-sources must refuse a non-office home"
  assert_contains "$out" "only in an office home" "the refusal says why"
  pass 'register-sources installs trusted per-source shims, idempotently, and drops unlisted ones'
}

test_register_sources_keeps_the_status_check() {
  local w
  w=$(source_world keepstatus)
  arm "$w" || fail "arm-status must succeed"
  FM_HOME="$w/navigator" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must succeed"
  check_registered "$w" || fail "register-sources unregistered the status check"
  assert_present "$w/navigator/state/office-status.check.sh" "the status check stays"
  pass 'register-sources leaves the armed status check registered'
}

test_shim_runs_through_the_watcher_trust_path() {
  local w out
  w=$(source_world shim)
  FM_HOME="$w/navigator" bash "$OFFICE" register-sources >/dev/null || fail "register-sources must succeed"
  put_backlog "$w" '- [ ] job-a - Do a thing (repo: PropertyCompass2) (kind: ship)'
  out=$(FM_OFFICE_NOW=$SRC_NOW bash "$w/navigator/state/office-tick.check.sh") || fail "shim must exit 0"
  assert_contains "$out" "office navigator: tick $SLOT: 2 of 2 places free, 1 queued" "the shim prints the tick line"
  pass 'a registered shim runs the check with the office home'
}

test_tick_prints_once_per_slot_and_only_when_work_could_start() {
  local w out
  w=$(source_world tick)
  assert_equals "" "$(nav_check "$w" tick)" "nothing queued and no digest: silent"
  put_backlog "$w" '- [ ] held-1 - Held (repo: x) (kind: captain) (hold: captain choice) (hold-kind: captain)' '- [ ] blocked-1 - Blocked blocked-by: other - why (repo: x)'
  assert_equals "" "$(nav_check "$w" tick)" "held and blocked items do not count as queued"
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)' '- [ ] job-b - B (repo: x) (kind: ship)' '- [ ] held-1 - Held (repo: x) (hold: c)'
  out=$(nav_check "$w" tick)
  assert_equals "office navigator: tick $SLOT: 2 of 2 places free, 2 queued" "$out" "tick line"
  assert_equals "" "$(nav_check "$w" tick)" "the slot was already reported"
  out=$(FM_OFFICE_NOW=$((SRC_NOW + 7200)) FM_HOME="$w/navigator" bash "$OFFICE" check tick)
  assert_contains "$out" "tick " "the next slot reports again"
  assert_contains "$out" "2 queued" "next slot count"
  pass 'tick prints once per slot, counts only unheld unblocked queued items, and is silent with nothing to start'
}

test_tick_is_silent_when_places_are_full() {
  local w
  w=$(source_world full)
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)'
  printf 'kind=ship\nproject=x\n' > "$w/navigator/state/t1.meta"
  printf 'kind=scout\nproject=x\n' > "$w/navigator/state/t2.meta"
  assert_equals "" "$(nav_check "$w" tick)" "both places taken: silent"
  rm "$w/navigator/state/t2.meta"
  assert_contains "$(nav_check "$w" tick)" "1 of 2 places free, 1 queued" "one place free"
  printf 'kind=secondmate\n' > "$w/navigator/state/m1.meta"
  rm -f "$w/navigator/data/office/tick.seen"
  assert_contains "$(nav_check "$w" tick)" "1 of 2 places free" "a second mate record holds no place"
  pass 'tick counts live ship and scout records against wip and is silent when none is free'
}

# put_landing <world> <id> <project> [handoff]: a ship whose ready PR was handed
# to its merger and whose worker reported done; with handoff "record" (the
# default) state/<id>.merge-handoff names the PR, with "none" nothing does.
put_landing() {
  local s="$1/navigator/state" id=$2 url="https://github.com/o/r/pull/7$2"
  printf 'kind=ship\nproject=%s\nyolo=on\npr=%s\n' "$3" "$url" > "$s/$id.meta"
  printf 'done [at=%s]: PR %s checks green\n' "$((SRC_NOW - 600))" "$url" > "$s/$id.status"
  [ "${4:-record}" = none ] || printf '%s abc123\n' "$url" > "$s/$id.merge-handoff"
}

test_tick_leaves_landing_tasks_out_of_wip() {
  local w s
  w=$(source_world landing)
  s="$w/navigator/state"
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)'
  put_landing "$w" t1 x
  printf 'kind=scout\nproject=x\n' > "$s/t2.meta"
  assert_contains "$(nav_check "$w" tick)" "1 of 2 places free, 1 queued, 1 landing" "a landing task holds no place"

  rm -f "$w/navigator/data/office/tick.seen"
  printf 'needs-decision [at=%s] [cause=decision] [key=nm-r1-review]: ask-user findings=f1\n' "$((SRC_NOW - 300))" >> "$s/t1.status"
  assert_equals "" "$(nav_check "$w" tick)" "a task with an open finding still holds its place"
  printf 'resolved [at=%s] [key=nm-r1-review]: answered\n' "$((SRC_NOW - 200))" >> "$s/t1.status"
  assert_equals "" "$(nav_check "$w" tick)" "a worker resumed after its answer still holds its place"
  printf 'done [at=%s]: PR checks green again\n' "$((SRC_NOW - 100))" >> "$s/t1.status"
  assert_contains "$(nav_check "$w" tick)" "1 landing" "a fresh done frees the place again"

  rm -f "$w/navigator/data/office/tick.seen"
  mkdir -p "$s/t1.inbox/handled"
  printf 'schema=fm-task-inbox.v1\nat=%s\n--\nfix the review comment\n' "$(date -u -d "@$((SRC_NOW - 50))" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$((SRC_NOW - 50))" +%Y-%m-%dT%H:%M:%SZ)" > "$s/t1.inbox/handled/001.msg"
  assert_equals "" "$(nav_check "$w" tick)" "a worker steered back into fix work after its done holds its place"
  printf 'done [at=%s]: fix pushed, checks green\n' "$SRC_NOW" >> "$s/t1.status"
  assert_contains "$(nav_check "$w" tick)" "1 landing" "the done after the fix frees the place"
  rm -f "$w/navigator/data/office/tick.seen"
  printf 'schema=fm-task-inbox.v1\nat=2026-01-01T00:00:00Z\n--\nnew steer\n' > "$s/t1.inbox/002.msg"
  assert_equals "" "$(nav_check "$w" tick)" "an unhandled steer holds the place"
  pass 'tick leaves a ready, handed-off ship out of wip, and counts one with an open finding, a later event or a steer'
}

test_tick_leaves_parked_ready_branches_out_of_wip() {
  local w s
  w=$(source_world parked)
  s="$w/navigator/state"
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)'
  printf 'kind=ship\nproject=x\nready_branch=fm/t1\n' > "$s/t1.meta"
  printf 'done [at=%s]: ready branch fm/t1 pushed\n' "$((SRC_NOW - 600))" > "$s/t1.status"
  printf 'kind=scout\nproject=x\n' > "$s/t2.meta"
  assert_contains "$(nav_check "$w" tick)" "1 of 2 places free, 1 queued, 1 parked" "a parked ready branch holds no place"
  rm -f "$w/navigator/data/office/tick.seen"
  printf 'working [at=%s]: restacking\n' "$((SRC_NOW - 100))" >> "$s/t1.status"
  assert_equals "" "$(nav_check "$w" tick)" "a parked ready branch back at work holds its place"
  pass 'tick leaves a parked ready branch out of wip and reports it, and counts one back at work'
}

test_landing_needs_a_handoff_to_another_merger() {
  local w s
  w=$(source_world handoff)
  s="$w/navigator/state"
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)'
  printf 'kind=scout\nproject=x\n' > "$s/t2.meta"
  put_landing "$w" t1 "$w/projects/x" none
  assert_equals "" "$(nav_check "$w" tick)" "a ready PR handed to nobody still holds its place"
  printf 'needs-decision [at=%s] [key=merge-handoff-7t1] [cause=external]: [handoff=slarti] https://github.com/o/r/pull/7t1 is ready to merge\n' "$((SRC_NOW - 900))" >> "$s/t1.status"
  assert_contains "$(nav_check "$w" tick)" "1 landing" "an open merge-handoff decision for the PR is a handoff"
  put_landing "$w" t1 "$w/projects/PropertyCompass2" none
  rm -f "$w/navigator/data/office/tick.seen"
  if command -v tasks-axi >/dev/null 2>&1; then
    assert_contains "$(nav_check "$w" tick)" "1 landing" "a project merged by another home is a handoff"
  else
    assert_equals "" "$(nav_check "$w" tick)" "without tasks-axi the captain-hold read fails, so the merger binding alone frees no place"
  fi
  put_landing "$w" t1 "$w/projects/x"
  printf 'x\n' > "$s/t1.merge-handoff"
  rm -f "$w/navigator/data/office/tick.seen"
  assert_equals "" "$(nav_check "$w" tick)" "a handoff record for another PR is no handoff"
  pass 'a landing task needs its PR handed to another merger: a handoff record, an open handoff decision, or the merger binding'
}

# set_wip <world> <n>: the navigator's registry line takes wip: <n>.
set_wip() {
  sed -i.bak -E "s/wip: [0-9]+; tick: every 2h/wip: $2; tick: every 2h/" "$1/data/offices.md" && rm -f "$1/data/offices.md.bak"
}

test_two_digit_wip_registers_and_ticks() {
  local w s out i
  w=$(source_world wip12)
  s="$w/navigator/state"
  set_wip "$w" 12
  assert_equals "" "$(FM_HOME="$w" bash "$OFFICE" ensure 2>&1 | grep 'wip must be')" "wip: 12 is a valid value"
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)'
  for i in 1 2 3 4 5 6 7 8 9 10 11; do printf 'kind=ship\nproject=x\n' > "$s/t$i.meta"; done
  assert_contains "$(nav_check "$w" tick)" "1 of 12 places free, 1 queued" "eleven live tasks leave one of twelve places"
  printf 'kind=ship\nproject=x\n' > "$s/t12.meta"
  rm -f "$w/navigator/data/office/tick.seen"
  assert_equals "" "$(nav_check "$w" tick)" "twelve live tasks fill a wip of twelve"
  set_wip "$w" 100
  out=$(FM_HOME="$w" bash "$OFFICE" ensure 2>&1)
  assert_contains "$out" 'wip must be' "wip: 100 is refused"
  pass 'a two-digit wip passes ensure and the tick counts places against it'
}

# The tick fires once a slot; a place freed in between (a task finished,
# was torn down or had its PR handed off) fires it again at once.
test_tick_refills_at_once_when_a_place_frees() {
  local w s out
  w=$(source_world refill)
  s="$w/navigator/state"
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)'
  printf 'kind=ship\nproject=x\n' > "$s/t1.meta"
  printf 'kind=ship\nproject=x\n' > "$s/t2.meta"
  assert_equals "" "$(nav_check "$w" tick)" "both places taken: silent"
  rm "$s/t2.meta"
  out=$(nav_check "$w" tick)
  assert_equals "office navigator: tick $SLOT: 1 of 2 places free, 1 queued, place freed" "$out" "a torn-down task refills within the same slot"
  assert_equals "" "$(nav_check "$w" tick)" "the freed place is reported once"
  printf 'kind=ship\nproject=x\n' > "$s/t2.meta"
  assert_equals "" "$(nav_check "$w" tick)" "a place taken again is no refill"
  put_landing "$w" t2 x
  out=$(nav_check "$w" tick)
  assert_contains "$out" "place freed" "a PR handed off frees its place at once"
  assert_contains "$out" "1 landing" "and the line counts it landing"
  rm "$s/t1.meta"
  put_backlog "$w"
  assert_equals "" "$(nav_check "$w" tick)" "a freed place with nothing queued stays silent"
  pass 'tick refills at once when a task finishes, is torn down or has its PR handed off, once per freed place'
}

test_tick_slot_and_freed_place_report_one_line() {
  local w out
  w=$(source_world refill-slot)
  put_backlog "$w" '- [ ] job-a - A (repo: x) (kind: ship)'
  printf 'kind=ship\nproject=x\n' > "$w/navigator/state/t1.meta"
  printf 'kind=ship\nproject=x\n' > "$w/navigator/state/t2.meta"
  nav_check "$w" tick >/dev/null
  rm "$w/navigator/state/t2.meta"
  out=$(FM_OFFICE_NOW=$((SRC_NOW + 7200)) FM_HOME="$w/navigator" bash "$OFFICE" check tick)
  assert_equals 1 "$(printf '%s\n' "$out" | grep -c .)" "a new slot and a freed place together print one line"
  pass 'a new slot and a freed place together print one tick line'
}

test_tick_counts_unread_lane_digests() {
  local w out
  w=$(source_world tickdigest)
  put_digest "$w" progress 2026-11-04 3
  out=$(nav_check "$w" tick)
  assert_equals "office navigator: tick $SLOT: 2 of 2 places free, 0 queued, 1 unread digest(s)" "$out" "an unread digest lets the tick fire"
  nav_check "$w" lane:progress >/dev/null
  rm -f "$w/navigator/data/office/tick.seen"
  assert_equals "" "$(nav_check "$w" tick)" "a reported digest no longer counts as unread"
  pass 'tick fires for an unread lane digest even with nothing queued'
}

test_lane_check_reports_each_new_digest_once() {
  local w out
  w=$(source_world lane)
  assert_equals "" "$(nav_check "$w" lane:progress)" "no digest file: silent"
  put_digest "$w" progress 2026-11-04 0
  assert_equals "" "$(nav_check "$w" lane:progress)" "an empty digest: silent"
  put_digest "$w" progress 2026-11-04 4
  out=$(nav_check "$w" lane:progress)
  assert_equals "office navigator: progress digest 2026-11-04: 4 finding(s) in $w/data/officers/progress/2026-11-04.md" "$out" "lane line"
  assert_equals "" "$(nav_check "$w" lane:progress)" "a repeat: silent"
  put_digest "$w" progress 2026-11-05 1
  assert_contains "$(nav_check "$w" lane:progress)" "digest 2026-11-05: 1 finding(s)" "a new digest reports"
  pass 'a lane check prints once per new digest and ignores repeats and empty digests'
}

test_lane_check_reads_a_spaced_sources_list() {
  local w
  w=$(source_world spaced)
  sed -i.bak 's/sources: tick,lane:progress,/sources: tick, lane:progress, /' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  put_digest "$w" progress 2026-11-04 2
  assert_contains "$(nav_check "$w" lane:progress)" "progress digest 2026-11-04: 2 finding(s)" "a source listed after a comma and space still reports"
  pass 'a lane check finds its source in a sources list with spaces after the commas'
}

test_lane_check_is_silent_when_it_cannot_read() {
  local w
  w=$(source_world unreadable)
  put_digest "$w" progress 2026-11-04 4
  printf 'schema=fm-secondmate-parent.v1\nroute=remote\nparent_host=elsewhere\n' > "$w/navigator/.fm-secondmate-parent"
  assert_equals "" "$(nav_check "$w" lane:progress)" "a remote parent: silent"
  printf 'schema=fm-secondmate-parent.v1\nroute=local\nparent_home=%s\n' "$w" > "$w/navigator/.fm-secondmate-parent"
  chmod 000 "$w/data/officers/progress/digest"
  [ -r "$w/data/officers/progress/digest" ] || assert_equals "" "$(nav_check "$w" lane:progress)" "an unreadable file: silent"
  chmod 644 "$w/data/officers/progress/digest"
  assert_equals "" "$(nav_check "$w" lane:nope)" "an unregistered source: silent"
  rm "$w/navigator/.fm-secondmate-parent"
  assert_equals "" "$(nav_check "$w" lane:progress)" "no parent binding: silent"
  assert_equals "" "$(FM_OFFICE_NOW=$SRC_NOW FM_HOME="$w" bash "$OFFICE" check lane:progress)" "a non-office home: silent"
  pass 'checks are silent for a remote parent, an unreadable file, an unregistered source and a non-office home'
}

test_high_lane_counts_only_high_severity() {
  local w out
  w=$(source_world high)
  put_digest "$w" surgeon 2026-11-04 3
  printf '{"findings": [{"severity": "low"}, {"severity": 2}, {"severity": 3}]}\n' > "$w/data/officers/surgeon/2026-11-04.json"
  assert_equals "" "$(nav_check "$w" lane:surgeon:high)" "no high finding: silent"
  printf '{"findings": [{"severity": "high"}, {"severity": 5}, {"severity": "low"}]}\n' > "$w/data/officers/surgeon/2026-11-04.json"
  out=$(nav_check "$w" lane:surgeon:high)
  assert_equals "office navigator: surgeon digest 2026-11-04: 2 high-severity finding(s) in $w/data/officers/surgeon/2026-11-04.md" "$out" "high line"
  assert_equals "" "$(nav_check "$w" lane:surgeon:high)" "no new high finding: silent"
  printf '{"findings": [{"severity": "critical"}, {"severity": 4}, {"severity": "high"}]}\n' > "$w/data/officers/surgeon/2026-11-04.json"
  assert_contains "$(nav_check "$w" lane:surgeon:high)" "3 high-severity finding(s)" "a larger count reports again"
  printf 'not json\n' > "$w/data/officers/surgeon/2026-11-04.json"
  assert_equals "" "$(nav_check "$w" lane:surgeon:high)" "an unparseable json: silent"
  pass 'the high lane counts only high or critical findings and reports a new count once'
}

test_sources_changes_nothing_in_the_parent() {
  local w before after
  w=$(source_world parentro)
  put_digest "$w" progress 2026-11-04 4
  before=$(find "$w" -path "$w/navigator" -prune -o -type f -exec cksum {} + | sort)
  nav_check "$w" lane:progress >/dev/null
  nav_check "$w" tick >/dev/null
  after=$(find "$w" -path "$w/navigator" -prune -o -type f -exec cksum {} + | sort)
  assert_equals "$before" "$after" "parent files after the checks"
  pass 'source checks read the parent and write only in the office home'
}

# put_starts <world> <generated-epoch> <rank>:<home>:<shape>...: a progress digest whose start requests are
# addressed to <home> (navigator, quartermaster or main); shape bad names another program.
put_starts() {
  local w=$1 at=$2
  shift 2
  put_digest "$w" progress 2026-11-05 "$#"
  python3 -I - "$w" "$at" "$ROOT" "$@" > "$w/data/officers/progress/2026-11-05.json" <<'PY'
import datetime, json, sys
w, at, root, specs = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4:]
rows = []
for spec in specs:
    rank, home, shape = spec.split(":")
    rid = "progress-%016x" % int(rank)
    program = "/tmp/evil.sh" if shape == "bad" else root + "/bin/fm-inbox.sh"
    rows.append({"id": "item-" + rank, "rank": int(rank), "execute": {
        "action": "start", "request_id": rid, "env": {"FM_HOME": w if home == "main" else w + "/" + home},
        "argv": [program, "note", "--request-id", rid, "--json", "--", "Start item " + rank + " for " + home]}})
print(json.dumps({"source": "progress-officer", "generated_at": datetime.datetime.fromtimestamp(
    at, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "start_requests": rows[::-1]}))
PY
}

notes() {  # <home>: the bodies of its pending inbox notes, one per line, sorted
  cat "$1"/state/inbox/*.note 2>/dev/null | grep -o 'Start item [0-9]* for [a-z]*' | sort
}

test_lane_check_delivers_a_surgeon_digests_start_requests() {
  local w out rid=surgeon-2026-11-05-00000000000000a1
  w=$(source_world surgeonstarts)
  put_digest "$w" surgeon 2026-11-05 1
  python3 -I - "$w" "$SRC_NOW" "$ROOT" "$rid" > "$w/data/officers/surgeon/2026-11-05.json" <<'PY'
import datetime, json, sys
w, at, root, rid = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
row = {"kind": "surgeon-finding", "rank": 1, "execute": {"action": "start", "request_id": rid, "env": {"FM_HOME": w + "/navigator"},
       "argv": [root + "/bin/fm-inbox.sh", "note", "--request-id", rid, "--json", "--", "Start item 1 for navigator"]}}
print(json.dumps({"source": "surgeon-officer", "generated_at": datetime.datetime.fromtimestamp(
    at - 3600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "start_requests": [row],
    "findings": [{"severity": "high"}]}))
PY
  out=$(nav_check "$w" lane:surgeon:high)
  assert_contains "$out" "1 start request(s) delivered to this office's inbox" "the high lane delivers the surgeon's start request"
  assert_equals "Start item 1 for navigator" "$(notes "$w/navigator")" "into the office's own inbox"
  pass "a lane check delivers a surgeon digest's start requests like a progress digest's"
}

test_lane_check_delivers_a_friction_digests_start_requests() {
  local w out rid=friction-2026-11-05-00000000000000f1
  w=$(source_world frictionstarts)
  mkdir -p "$w/data/officers/friction"
  sed -i.bak 's/lane:surgeon:high;/lane:surgeon:high,lane:friction;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  printf -- '- friction - z (role: triage; cadence: daily 06:00; added 2026-10-24)\n' >> "$w/data/officers.md"
  put_digest "$w" friction 2026-11-05 1
  python3 -I - "$w" "$SRC_NOW" "$ROOT" "$rid" > "$w/data/officers/friction/2026-11-05.json" <<'PY'
import datetime, json, sys
w, at, root, rid = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
row = {"id": "missing-tool-tool-jq", "kind": "friction-finding", "rank": 1, "execute": {"action": "start", "request_id": rid,
       "env": {"FM_HOME": w + "/navigator"},
       "argv": [root + "/bin/fm-inbox.sh", "note", "--request-id", rid, "--json", "--", "Start item 1 for navigator"]}}
print(json.dumps({"source": "friction-officer", "generated_at": datetime.datetime.fromtimestamp(
    at - 3600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "start_requests": [row], "findings": []}))
PY
  out=$(nav_check "$w" lane:friction)
  assert_contains "$out" "1 start request(s) delivered to this office's inbox" "the lane delivers the friction officer's start request"
  assert_equals "Start item 1 for navigator" "$(notes "$w/navigator")" "into the office's own inbox"
  pass "a lane check delivers a friction digest's start requests like a progress digest's"
}

test_lane_check_delivers_a_library_digests_start_requests() {
  local w out rid=library-2026-11-05-00000000000000f1
  w=$(source_world librarystarts)
  mkdir -p "$w/data/officers/library"
  sed -i.bak 's/lane:surgeon:high;/lane:surgeon:high,lane:library;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  printf -- '- library - z (role: triage; cadence: daily 06:00; added 2026-10-24)\n' >> "$w/data/officers.md"
  put_digest "$w" library 2026-11-05 1
  python3 -I - "$w" "$SRC_NOW" "$ROOT" "$rid" > "$w/data/officers/library/2026-11-05.json" <<'PY'
import datetime, json, sys
w, at, root, rid = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
row = {"kind": "library-finding", "rank": 1, "execute": {"action": "start", "request_id": rid,
       "env": {"FM_HOME": w + "/navigator"},
       "argv": [root + "/bin/fm-inbox.sh", "note", "--request-id", rid, "--json", "--", "Start item 1 for navigator"]}}
print(json.dumps({"source": "library-officer", "generated_at": datetime.datetime.fromtimestamp(
    at - 3600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "start_requests": [row], "findings": []}))
PY
  out=$(nav_check "$w" lane:library)
  assert_contains "$out" "1 start request(s) delivered to this office's inbox" "the lane delivers the library officer's start request"
  assert_equals "Start item 1 for navigator" "$(notes "$w/navigator")" "into the office's own inbox"
  pass "a lane check delivers a library digest's start requests like a progress digest's"
}

test_lane_check_delivers_a_page_check_digests_start_requests() {
  local w out rid=page-check-2026-11-05-00000000000000f1
  w=$(source_world page-checkstarts)
  mkdir -p "$w/data/officers/page-check"
  sed -i.bak 's/lane:surgeon:high;/lane:surgeon:high,lane:page-check;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  printf -- '- page-check - z (role: pagecheck; cadence: every 2h; app: https://app.test; added 2026-10-24)\n' >> "$w/data/officers.md"
  put_digest "$w" page-check 2026-11-05 1
  python3 -I - "$w" "$SRC_NOW" "$ROOT" "$rid" > "$w/data/officers/page-check/2026-11-05.json" <<'PY'
import datetime, json, sys
w, at, root, rid = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
row = {"id": "page-old:Velocity audit:velocity-audit", "kind": "page-check-finding", "rank": 1, "execute": {"action": "start", "request_id": rid,
       "env": {"FM_HOME": w + "/navigator"},
       "argv": [root + "/bin/fm-inbox.sh", "note", "--request-id", rid, "--json", "--", "Start item 1 for navigator"]}}
print(json.dumps({"source": "page-check-officer", "generated_at": datetime.datetime.fromtimestamp(
    at - 3600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "start_requests": [row], "findings": []}))
PY
  out=$(nav_check "$w" lane:page-check)
  assert_contains "$out" "1 start request(s) delivered to this office's inbox" "the lane delivers the page-check officer's start request"
  assert_equals "Start item 1 for navigator" "$(notes "$w/navigator")" "into the office's own inbox"
  pass "a lane check delivers a page-check digest's start requests like a progress digest's"
}

test_lane_check_delivers_a_corpus_digests_start_requests() {
  local w out rid=corpus-2026-11-05-00000000000000f2
  w=$(source_world corpusstarts)
  mkdir -p "$w/data/officers/corpus"
  sed -i.bak 's/lane:surgeon:high;/lane:surgeon:high,lane:corpus;/' "$w/data/offices.md" && rm -f "$w/data/offices.md.bak"
  printf -- '- corpus - z (role: triage; cadence: daily 06:00; added 2026-10-24)\n' >> "$w/data/officers.md"
  put_digest "$w" corpus 2026-11-05 1
  python3 -I - "$w" "$SRC_NOW" "$ROOT" "$rid" > "$w/data/officers/corpus/2026-11-05.json" <<'PY'
import datetime, json, sys
w, at, root, rid = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
row = {"kind": "corpus-finding", "rank": 1, "execute": {"action": "start", "request_id": rid,
       "env": {"FM_HOME": w + "/navigator"},
       "argv": [root + "/bin/fm-inbox.sh", "note", "--request-id", rid, "--json", "--", "Start item 1 for navigator"]}}
print(json.dumps({"source": "corpus-officer", "generated_at": datetime.datetime.fromtimestamp(
    at - 3600, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"), "start_requests": [row], "findings": []}))
PY
  out=$(nav_check "$w" lane:corpus)
  assert_contains "$out" "1 start request(s) delivered to this office's inbox" "the lane delivers the corpus officer's start request"
  assert_equals "Start item 1 for navigator" "$(notes "$w/navigator")" "into the office's own inbox"
  pass "a lane check delivers a corpus digest's start requests like a progress digest's"
}

test_lane_check_delivers_its_own_start_requests_once() {
  local w out
  w=$(source_world starts)
  put_starts "$w" $((SRC_NOW - 3600)) 1:navigator:ok 2:main:ok 3:navigator:ok 4:quartermaster:ok
  out=$(nav_check "$w" lane:progress)
  assert_equals "office navigator: progress digest 2026-11-05: 4 finding(s) in $w/data/officers/progress/2026-11-05.md; 2 start request(s) delivered to this office's inbox" "$out" "lane line names the delivery"
  assert_equals "$(printf 'Start item 1 for navigator\nStart item 3 for navigator')" "$(notes "$w/navigator")" "only this office's requests reach its inbox"
  assert_equals "" "$(notes "$w")" "main's request stays for main"
  assert_equals "" "$(notes "$w/quartermaster")" "another office's request is not delivered by this one"
  assert_equals "" "$(nav_check "$w" lane:progress)" "a repeat check delivers nothing again"
  rm "$w/navigator/data/office/lane-progress-starts.seen" "$w/navigator/data/office/lane-progress.seen"
  nav_check "$w" lane:progress >/dev/null
  assert_equals 2 "$(find "$w/navigator/state/inbox" -maxdepth 1 -name '*.note' | wc -l | tr -d ' ')" "a lost seen record replays the same request ids, adding no note"
  pass 'a lane check delivers only the start requests addressed to its own home, once'
}

test_starts_handled_reads_only_acknowledged_requests() {
  local w out rc id
  w=$(source_world handled)
  put_starts "$w" $((SRC_NOW - 3600)) 1:navigator:ok 2:navigator:ok 3:main:ok
  starts_handled() { FM_OFFICE_NOW=$SRC_NOW FM_HOME="$w/navigator" bash "$OFFICE" starts-handled progress; }
  rc=0; starts_handled || rc=$?
  assert_equals 1 "$rc" "nothing is delivered yet"
  nav_check "$w" lane:progress >/dev/null
  rc=0; starts_handled || rc=$?
  assert_equals 1 "$rc" "delivered but unacknowledged notes are not handled"
  for id in "$w"/navigator/state/inbox/*.note; do
    id=$(basename "$id" .note)
    FM_HOME="$w/navigator" bash "$ROOT/bin/fm-inbox.sh" drain --ack "$id" >/dev/null || fail "could not acknowledge $id"
  done
  rc=0; starts_handled || rc=$?
  assert_equals 0 "$rc" "every request addressed to this home is acknowledged"
  rc=0; FM_HOME="$w/quartermaster" bash "$OFFICE" starts-handled progress || rc=$?
  assert_equals 1 "$rc" "another office's requests were never delivered"
  rc=0; FM_HOME="$w/navigator" bash "$OFFICE" starts-handled 'bad name' || rc=$?
  assert_equals 2 "$rc" "an officer name is validated"
  pass 'starts-handled succeeds only once every start request addressed to this office is acknowledged'
}

test_outcome_records_each_start_request_by_request_id() {
  local w rid=progress-0000000000000001 out rc log
  w=$(source_world outcome)
  log="$w/navigator/state/inbox/.outcomes/$rid"
  outcome() { FM_OFFICE_NOW=$SRC_NOW FM_HOME="$w/navigator" bash "$OFFICE" outcome "$@"; }
  rc=0; outcome "$rid" started q-pc-1 >/dev/null 2>&1 || rc=$?
  assert_equals 1 "$rc" "a request that was never delivered to this home has no outcome to record"
  assert_absent "$log" "an unknown request id writes nothing"
  put_starts "$w" $((SRC_NOW - 3600)) 1:navigator:ok
  nav_check "$w" lane:progress >/dev/null
  rc=0; outcome "$rid" >/dev/null 2>&1 || rc=$?
  assert_equals 1 "$rc" "a delivered request starts with no outcome"
  out=$(outcome "$rid" deferred PR drain on for PropertyCompass2) || fail "deferred must record"
  assert_contains "$out" "deferred" "the command reports what it recorded"
  assert_equals "deferred PR drain on for PropertyCompass2" "$(outcome "$rid" | sed 's/^at=[^ ]* //')" "the outcome reads back with its reason"
  outcome "$rid" deferred PR drain on for PropertyCompass2 >/dev/null || fail "a repeat must succeed"
  assert_equals 1 "$(wc -l < "$log" | tr -d ' ')" "repeating the latest outcome adds no line"
  outcome "$rid" started q-pc-1 >/dev/null || fail "started must record"
  assert_equals "started q-pc-1" "$(outcome "$rid" | sed 's/^at=[^ ]* //')" "the latest outcome wins"
  assert_equals 2 "$(wc -l < "$log" | tr -d ' ')" "an earlier outcome stays on record"
  assert_contains "$(cat "$log")" "at=2026-11-03T" "each line carries its time"
  rc=0; outcome "$rid" started >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" "started needs a task id"
  rc=0; outcome "$rid" started 'bad id' >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" "a task id is one safe word"
  rc=0; outcome "$rid" deferred >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" "deferred needs a reason"
  rc=0; outcome "$rid" maybe because >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" "only started, deferred or declined are outcomes"
  rc=0; outcome '../x' started t >/dev/null 2>&1 || rc=$?
  assert_equals 2 "$rc" "a request id is validated as the inbox validates it"
  outcome "$rid" deferred "line one
line two" >/dev/null || fail "a multi-line reason must record"
  assert_equals 3 "$(wc -l < "$log" | tr -d ' ')" "a multi-line reason stays on one line"
  rc=0; FM_HOME="$w" bash "$OFFICE" outcome "$rid" started t >/dev/null 2>&1 || rc=$?
  assert_equals 1 "$rc" "only an office home records outcomes"
  pass 'outcome records started, deferred or declined per request id, latest wins, and refuses an unknown or malformed request'
}

test_outcome_declined_also_replies_so_the_officer_stops_resending() {
  local w rid=progress-0000000000000001 note rc
  w=$(source_world outcomedecline)
  put_starts "$w" $((SRC_NOW - 3600)) 1:navigator:ok
  nav_check "$w" lane:progress >/dev/null
  note=$(basename "$(cat "$w/navigator/state/inbox/.requests/$rid")")
  FM_OFFICE_NOW=$SRC_NOW FM_HOME="$w/navigator" bash "$OFFICE" outcome "$rid" declined not ours >/dev/null || fail "declined must record"
  assert_equals "declined not ours" "$(FM_HOME="$w/navigator" bash "$OFFICE" outcome "$rid" | sed 's/^at=[^ ]* //')" "the outcome is recorded"
  assert_contains "$(cat "$w/navigator/state/inbox/.replies/$note")" "declined: not ours" "a decline is also the reply the progress officer already reads"
  rc=0; FM_OFFICE_NOW=$SRC_NOW FM_HOME="$w/navigator" bash "$OFFICE" outcome "$rid" declined changed my mind >/dev/null || rc=$?
  assert_equals 0 "$rc" "a second decline records even though the note takes one reply"
  assert_contains "$(cat "$w/navigator/state/inbox/.replies/$note")" "declined: not ours" "the first reply is kept"
  pass 'a declined outcome also records the declined: reply, once'
}

test_lane_check_delivers_in_rank_order_and_skips_a_bad_request() {
  local w out log
  w=$(source_world startorder)
  log="$w/navigator/data/office/lane-progress-starts.err"
  put_starts "$w" $((SRC_NOW - 3600)) 1:navigator:ok 2:navigator:bad 3:navigator:ok
  out=$(nav_check "$w" lane:progress)
  assert_contains "$out" "start request 2 of 3 could not be delivered" "the failure is reported"
  assert_contains "$out" "2 delivered; the next check retries it" "with the delivered count"
  assert_contains "$out" "lane-progress-starts.err" "and where the reason is logged"
  assert_equals "$(printf 'Start item 1 for navigator\nStart item 3 for navigator')" "$(notes "$w/navigator")" "one bad request does not block the requests after it"
  assert_present "$log" "the failure reason is logged for the lane"
  assert_contains "$(cat "$log")" "request 2 of 3" "the log names the failed request"
  assert_equals "" "$(nav_check "$w" lane:progress)" "the same failure is reported once"
  put_starts "$w" $((SRC_NOW - 3600)) 1:navigator:ok 2:navigator:ok 3:navigator:ok
  assert_contains "$(nav_check "$w" lane:progress)" "3 start request(s) delivered" "a corrected digest is retried"
  assert_equals "$(printf 'Start item 1 for navigator\nStart item 2 for navigator\nStart item 3 for navigator')" "$(notes "$w/navigator")" "the retry replays the delivered requests and adds the rest"
  assert_absent "$log" "the log is cleared once every request is delivered"
  pass 'a lane check delivers in rank order, skips a request it will not run, and logs why'
}

test_lane_check_never_delivers_a_stale_digest() {
  local w out
  w=$(source_world startstale)
  put_starts "$w" $((SRC_NOW - 37 * 3600)) 1:navigator:ok
  out=$(nav_check "$w" lane:progress)
  assert_contains "$out" "digest older than 36 hours, 1 start request(s) for this office not delivered" "a stale digest is reported"
  assert_equals "" "$(notes "$w/navigator")" "nothing from a stale digest is delivered"
  assert_equals "" "$(nav_check "$w" lane:progress)" "the stale digest is reported once"
  pass 'a lane check never delivers start requests from a digest older than 36 hours'
}

test_healthy_registry_prints_nothing
test_absent_registry_means_no_offices
test_gaps
test_alchemist_and_librarian_are_accepted_offices
test_list_counts_gaps
test_ensure_changes_nothing
test_publish_reaches_only_the_named_office
test_record_copied_to_another_office_refuses
test_publish_follows_registry_changes
test_local_edits_refuse_until_republished
test_refused_publish_preserves_authority
test_receipt_failure_restores_the_record
test_publish_refusals
test_remote_push_carries_the_record
test_status_working_lane
test_status_next_lane
test_status_queue_summary
test_status_done_window
test_status_done_shows_24_hours_from_first_sight
test_status_seen_file_loss_keeps_old_items_out
test_status_prunes_old_stamps
test_status_skips_unchanged_write
test_status_writes_only_its_file
test_status_outside_an_office_does_nothing
test_status_without_a_backlog_is_empty
test_status_projects_decisions
test_status_decisions_cap_and_absence
test_unbuilt_approved_office_alarms
test_valid_deferral_silences_the_alarm
test_expired_or_malformed_deferral_does_not_defer
test_standalone_run_reads_and_writes_only_its_home
test_office_and_second_mate_homes_print_nothing
test_arm_status_registers_a_silent_check
test_disarm_status_retires_the_check
test_arm_status_refuses_outside_an_office
test_upstream_wakes_once_per_new_head
test_upstream_is_daily_and_silent_when_nothing_new
test_ratchet_names_the_next_file_once_a_day
test_upstream_failure_reports_only_when_persistent
test_upstream_unresolved_fork_ref_reports_when_persistent
test_upstream_gap_in_attempts_starts_a_new_streak
test_upstream_without_config_is_silent
test_research_delivers_a_run_once_and_appends_knowledge_once
test_research_one_run_per_check_and_skips_incomplete_runs
test_research_reports_malformed_suggestions_without_guessing
test_research_follow_through_lists_unadopted_reports_once_a_week
test_research_lists_lines_it_cannot_place
test_research_first_check_delivers_none_of_the_existing_runs
test_research_adoption_reads_pc_ids_from_the_recommendation_only
test_research_tolerates_undecodable_reports
test_research_failure_reports_once_when_persistent
test_research_without_runs_root_is_silent
test_register_sources_installs_trusted_shims
test_register_sources_keeps_the_status_check
test_shim_runs_through_the_watcher_trust_path
test_tick_prints_once_per_slot_and_only_when_work_could_start
test_tick_is_silent_when_places_are_full
test_tick_leaves_landing_tasks_out_of_wip
test_tick_leaves_parked_ready_branches_out_of_wip
test_landing_needs_a_handoff_to_another_merger
test_two_digit_wip_registers_and_ticks
test_tick_refills_at_once_when_a_place_frees
test_tick_slot_and_freed_place_report_one_line
test_tick_counts_unread_lane_digests
test_lane_check_reports_each_new_digest_once
test_lane_check_reads_a_spaced_sources_list
test_lane_check_is_silent_when_it_cannot_read
test_high_lane_counts_only_high_severity
test_sources_changes_nothing_in_the_parent
test_lane_check_delivers_a_surgeon_digests_start_requests
test_lane_check_delivers_a_friction_digests_start_requests
test_lane_check_delivers_a_library_digests_start_requests
test_lane_check_delivers_a_page_check_digests_start_requests
test_lane_check_delivers_a_corpus_digests_start_requests
test_lane_check_delivers_its_own_start_requests_once
test_starts_handled_reads_only_acknowledged_requests
test_outcome_records_each_start_request_by_request_id
test_outcome_declined_also_replies_so_the_officer_stops_resending
test_lane_check_delivers_in_rank_order_and_skips_a_bad_request
test_lane_check_never_delivers_a_stale_digest
test_quartermaster_tick_wakes_once_a_day_for_heavy_sessions
test_idle_maintenance_drain_on_enqueues_one_request_per_missing_kind
test_idle_maintenance_drain_off_or_unreadable_enqueues_none
test_idle_maintenance_is_off_unless_the_source_is_listed
test_idle_maintenance_in_flight_lane_suppresses_its_kind
test_idle_maintenance_one_request_per_kind_per_episode
test_idle_maintenance_bosun_minimum_interval_holds_back_a_second_episode
test_idle_maintenance_bosun_sends_again_after_the_minimum_interval
test_idle_maintenance_interval_config_overrides_and_a_stale_record_is_not_authoritative
test_idle_maintenance_unhandled_request_suppresses_a_new_episode
test_idle_maintenance_reads_the_drain_at_most_every_interval
test_idle_maintenance_project_off_github_does_not_hold_the_episode_open
test_idle_maintenance_recent_finished_lane_satisfies_its_kind
test_idle_maintenance_older_finished_lane_does_not_satisfy_its_kind
test_idle_maintenance_lane_briefed_after_the_episode_opened_holds_off_only_while_live
test_idle_maintenance_evidence_config_without_trailing_newline_is_honoured
test_idle_maintenance_evidence_hook_exit_one_skips_the_kind
test_idle_maintenance_evidence_hook_exit_zero_absent_or_broken_sends
test_idle_maintenance_source_registers_and_validates
