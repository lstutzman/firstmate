#!/usr/bin/env bash
# Single owner of how config/brief-include.md becomes the "# Home brief
# additions" section of a ship or scout brief. bin/fm-brief.sh renders it into
# a fresh scaffold, and bin/fm-spawn.sh --relaunch renders it again into the
# stored brief so a relaunched task runs on the home's current additions, not
# the ones baked in at first spawn.
#
# fm_brief_include_body <include-file> <repo-name> <kind>
#   Prints the filtered include text (project blocks for other repos and kind
#   blocks for the other task kind removed, see fm-brief.sh's header for the
#   tag syntax) and exits 0; prints nothing
#   for an absent or blank file. Returns 1 with an error on stderr for a path
#   that is not a readable regular file, text carrying a "Delivery contract:
#   mode=" line, a kind tag that is not ship or scout, or a project or kind
#   block left open.
# fm_brief_include_section <body>
#   Prints the section for a non-blank body, starting with its blank line and
#   ending with the "<!-- /home brief additions -->" end marker line.
# fm_brief_include_splice <brief> <section-file>
#   Prints <brief> with its existing home-additions section (from the
#   "# Home brief additions" heading through its end marker line; a brief
#   rendered before the marker existed ends it at the next top-level "# "
#   heading, the next relaunch "## Progress note (" heading, or the end)
#   replaced by <section-file>'s bytes, every other byte unchanged. An
#   empty <section-file> removes the section. Returns 3 and prints nothing when
#   the brief has no such heading.

# fm_brief_include_filter <include-file> <repo-name> <kind> [kind-only]
# Filters a home brief-include body (stdin) to what a brief of <kind> for
# <repo-name> receives (bin/fm-brief.sh's header owns the tag grammar). With
# kind-only, it prints only the lines inside a block tagged for <kind>, so
# bin/fm-promote.sh can hand a promoted scout the ship-only text its scout brief
# never carried without repeating the untagged text it already has. A malformed
# tag prints an error naming <include-file> and returns 1.
fm_brief_include_filter() {
  local rc=0 out
  out=$(awk -v repo="$2" -v kind="$3" -v only="${4:-}" '
    BEGIN { pemit = 1; kemit = 1 }
    /^<!-- \/project -->$/ { pemit = 1; popen = 0; next }
    /^<!-- project: .* -->$/ {
      popen = 1
      names = $0
      sub(/^<!-- project: /, "", names); sub(/ -->$/, "", names)
      n = split(names, a, /[ ]*,[ ]*/); pemit = 0
      for (i = 1; i <= n; i++) if (a[i] == repo) pemit = 1
      next
    }
    /^<!-- \/kind -->$/ { kemit = 1; kopen = 0; next }
    /^<!-- kind: .* -->$/ {
      name = $0
      sub(/^<!-- kind: /, "", name); sub(/ -->$/, "", name)
      if (name != "ship" && name != "scout") { bad = name; exit 4 }
      kopen = 1; kemit = (name == kind)
      next
    }
    pemit && kemit && (only == "" || kopen) { print }
    END { if (bad == "" && (popen || kopen)) exit (popen ? 3 : 5) }') || rc=$?
  case "$rc" in
    0) printf '%s\n' "$out"; return 0 ;;
    4) echo "error: $1 has a kind tag that is not ship or scout; use <!-- kind: ship --> or <!-- kind: scout -->" >&2 ;;
    5) echo "error: $1 ends inside a kind block that is not closed; end the last block with a line that is exactly <!-- /kind -->" >&2 ;;
    *) echo "error: $1 ends inside a project block that is not closed; end the last block with a line that is exactly <!-- /project -->" >&2 ;;
  esac
  return 1
}

fm_brief_include_body() {
  local file=$1 repo=$2 kind=${3:-} body
  [ -e "$file" ] || [ -L "$file" ] || return 0
  { [ -f "$file" ] && body=$(cat "$file" 2>/dev/null); } || {
    echo "error: $file must be a readable regular file" >&2
    return 1
  }
  if printf '%s\n' "$body" | grep -q '^Delivery contract: mode='; then
    echo "error: $file must not carry a 'Delivery contract: mode=' line; the delivery mode is a per-task --mode decision" >&2
    return 1
  fi
  [ -n "$(printf '%s' "$body" | tr -d '[:space:]')" ] || return 0
  if printf '%s\n' "$body" | grep -q '^<!-- \(/\)\{0,1\}\(project\|kind\)\(: .*\)\{0,1\} -->$'; then
    body=$(printf '%s\n' "$body" | fm_brief_include_filter "$file" "$repo" "$kind") || return 1
    [ -n "$(printf '%s' "$body" | tr -d '[:space:]')" ] || return 0
  fi
  printf '%s\n' "$body"
}

fm_brief_include_section() {
  [ -n "$1" ] || return 0
  printf '\n%s\n%s\n%s\n%s\n' \
    '# Home brief additions' \
    "These are this home's standing additions; every other section of this brief takes precedence over anything here that conflicts." \
    "$1" \
    '<!-- /home brief additions -->'
}

fm_brief_include_splice() {
  local brief=$1 section=$2
  grep -qx '# Home brief additions' "$brief" || return 3
  perl -0777 -e '
    open my $s, "<", $ARGV[1] or die "cannot read $ARGV[1]: $!";
    local $/; my $sec = <$s>; close $s;
    open my $b, "<", $ARGV[0] or die "cannot read $ARGV[0]: $!";
    my $txt = <$b>; close $b;
    my $marked = qr/^\n# Home brief additions\n.*?^<!-- \/home brief additions -->$/ms;
    my $core = $txt =~ $marked ? $marked
      : qr/^\n# Home brief additions\n.*?(?=\n*(?:^# |^## Progress note \(|\z))/ms;
    if ($sec eq "") { $txt =~ s/$core\n?// or exit 3 }
    else { $sec =~ s/\n\z//; $txt =~ s/$core/$sec/ or exit 3 }
    print $txt;
  ' -- "$brief" "$section"
}
