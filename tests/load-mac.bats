#!/usr/bin/env bats
#
# Tests for load-mac.sh.

setup() {
  DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" >/dev/null 2>&1 && pwd)"
  export BATS_LIB_PATH="$DIR/../node_modules${BATS_LIB_PATH:+:$BATS_LIB_PATH}"
  bats_load_library bats-support
  bats_load_library bats-assert
  LOAD_LIB=1 source "$DIR/../src/load-mac.sh"
  PREFS="$BATS_TEST_TMPDIR/prefs"
  # Scratch preferences domain for the Audacity tests - v4 settings are a plist,
  # so they go through `defaults` rather than a file in the tmpdir.
  AUDACITY_TEST_DOMAIN="test.load.audacity"
  defaults delete "$AUDACITY_TEST_DOMAIN" 2>/dev/null || true
  # Discover every captured version; adding a premiere_pro_* fixture dir is enough.
  PREMIERE_VERSIONS=()
  for d in "$DIR"/fixtures/premiere_pro_*/; do
    [ -d "$d" ] && PREMIERE_VERSIONS+=("$(basename "$d")")
  done
  MEDIA_CACHE_DOMAIN="test.load.mediacache"
  defaults delete "$MEDIA_CACHE_DOMAIN" 2>/dev/null || true
}

teardown() {
  defaults delete "$MEDIA_CACHE_DOMAIN" 2>/dev/null || true
  defaults delete "$AUDACITY_TEST_DOMAIN" 2>/dev/null || true
}

# Truncation safety: the installer's work is wrapped in main(), invoked on the very
# last line, so bash parses the whole script before running anything - a dropped
# connection can't half-execute it (see the header comment).
@test "main is invoked only on the final line (truncation safety)" {
  run awk 'NF{l=$0} END{print l}' "$DIR/../src/load-mac.sh"
  assert_output 'main "$@"'
}

# --fast executes only run_fast; every privileged step lives in run_slow. Guard
# that run_fast escalates nothing, so the quick pass never blocks on a sudo
# prompt. Parses the function body from the script text (col-0 '}' closes the
# function).
@test "run_fast performs no sudo (the fast pass needs no root)" {
  run awk '/^run_fast\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-mac.sh"
  assert_output --partial 'defaults write com.apple.dock' # guard: body actually captured
  refute_output --partial 'sudo'
}

# Copy the given version's prefs fixture into the per-test temp file.
#
# The prefs fixtures are LF, and that is a faithful capture on BOTH platforms -
# Premiere writes this file LF even on Windows (unlike UserWorkspace*.xml, which
# is CRLF there). Do not "fix" them to CRLF to match the workspace fixtures; the
# two files genuinely differ. See set_pref_node in load-mac.sh.
copy_prefs() { cp "$DIR/fixtures/$1/Adobe Premiere Pro Prefs_truncated" "$PREFS"; }

@test "shortcut set is activated" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    customise_premiere_pro "$PREFS" "LGG_25.1.kys" "LGG - Single monitor" "$v"
    run cat "$PREFS"
    assert_output --partial '<FE.Prefs.Shortcuts.Filename>LGG_25.1.kys</FE.Prefs.Shortcuts.Filename>'
  done
}

@test "workspace is activated, spaces preserved" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    customise_premiere_pro "$PREFS" "LGG_25.1.kys" "LGG - Single monitor" "$v"
    run cat "$PREFS"
    assert_output --partial '<FE.Application.LastWorkspaceName>LGG - Single monitor</FE.Application.LastWorkspaceName>'
  done
}

@test "labels switch to Classic (names + colours + marker)" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    customise_premiere_pro "$PREFS" "x.kys" "WS" "$v"
    run cat "$PREFS"
    assert_output --partial '<BE.Prefs.LabelNames.0>Violet</BE.Prefs.LabelNames.0>'
    assert_output --partial '<BE.Prefs.LabelNames.15>Yellow</BE.Prefs.LabelNames.15>'
    assert_output --partial '<BE.Prefs.LabelColors.0>14717094</BE.Prefs.LabelColors.0>'
    assert_output --partial '<BE.Prefs.LabelColors.15>6611682</BE.Prefs.LabelColors.15>'
    assert_output --partial '"name":"Classic"'
    refute_output --partial 'Vibrant'
  done
}

@test "auto-save enabled every 5 minutes, keeping 200 project versions" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    customise_premiere_pro "$PREFS" "x.kys" "WS" "$v"
    run cat "$PREFS"
    assert_output --partial '<BE.Prefs.AutoSave.DoSave>true</BE.Prefs.AutoSave.DoSave>'
    assert_output --partial '<BE.Prefs.AutoSave.Interval>5</BE.Prefs.AutoSave.Interval>'
    assert_output --partial '<BE.Prefs.AutoSave.MaxProjectVersions>200</BE.Prefs.AutoSave.MaxProjectVersions>'
  done
}

# Major version of a fixture dir ("premiere_pro_v25.6.6" -> 25).
premiere_major() { [[ "$1" =~ v([0-9]+)\. ]] && printf '%s' "${BASH_REMATCH[1]}"; }

# Read the force-written prefs straight from the `forced=(...)` table in the
# script, one "node|value|min-major" row each (the trailing UI-label comment is
# stripped). Adding a row there automatically adds its checks below - no test
# edit needed.
forced_prefs() {
  awk '
    /^  local forced=\(/ { capture = 1; next }
    capture && /^  \)/ { exit }
    capture {
      sub(/#.*$/, "", $0)
      gsub(/^[[:space:]]*"|"[[:space:]]*$/, "", $0)
      if ($0 != "") print $0
    }
  ' "$DIR/../src/load-mac.sh"
}

# The same table and the same force-write whitelist live in load-win.ps1: each
# installer is invoked as a single downloaded script, so neither can read a shared
# file on the target machine. Guard the two copies against drift here.
forced_prefs_win() {
  awk '/\$forced = @\(/,/^    \)/' "$DIR/../src/load-win.ps1" | grep -oE "'[^']+'" | tr -d "'"
}

@test "the forced pref table matches the one in load-win.ps1" {
  local win
  win="$(forced_prefs_win)"
  [ -n "$win" ] # non-empty, so a silently non-matching parse can't pass vacuously
  assert_equal "$(forced_prefs)" "$win"
}

@test "the force-write version whitelist matches the one in load-win.ps1" {
  local mac win
  mac="$(grep -oE '^ *[0-9]+( \| [0-9]+)*\) force_pref_node' "$DIR/../src/load-mac.sh" | grep -oE '[0-9]+' | sort -n | tr '\n' ' ')"
  win="$(grep -oE '\$major -in [0-9, ]+' "$DIR/../src/load-win.ps1" | grep -oE '[0-9]+' | sort -n | tr '\n' ' ')"
  [ -n "$mac" ]
  assert_equal "$mac" "$win"
}

# Strip every forced node from $PREFS, simulating a fresh install where Premiere
# has not written any of them yet.
strip_forced() {
  local node rest
  while IFS='|' read -r node rest; do
    sed -i.bak -E "/<${node//./\\.}>/d" "$PREFS"
  done <<<"$1"
}

@test "every forced pref in the script table is written, respecting its version floor" {
  local rows node value min
  rows="$(forced_prefs)"
  [ -n "$rows" ] # guard: parsing must find at least one row
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    run customise_premiere_pro "$PREFS" "x.kys" "WS" "$v"
    assert_success
    refute_output --partial 'not found and skipped'
    run cat "$PREFS"
    assert_output --partial '<TL.PREFLinkedSelectionState>true</TL.PREFLinkedSelectionState>'
    while IFS='|' read -r node value min; do
      if [ -n "$min" ] && [ "$(premiere_major "$v")" -lt "$min" ]; then
        refute_output --partial "$node" # predates the preference: never written
      else
        assert_output --partial "<$node>$value</$node>"
      fi
    done <<<"$rows"
  done
}

# The forced nodes are absent on a fresh install - they must be created, but only
# on the whitelisted versions.
@test "forced prefs are created when absent on a whitelisted version" {
  local rows node value min
  rows="$(forced_prefs)"
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    strip_forced "$rows"
    run customise_premiere_pro "$PREFS" "x.kys" "WS" "$v"
    assert_success
    refute_output --partial 'not found and skipped'
    run cat "$PREFS"
    while IFS='|' read -r node value min; do
      if [ -n "$min" ] && [ "$(premiere_major "$v")" -lt "$min" ]; then
        refute_output --partial "$node"
      else
        assert_output --partial "<$node>$value</$node>"
      fi
    done <<<"$rows"
    run xmllint --noout "$PREFS"
    assert_success
  done
}

# On a non-whitelisted version an absent node is reported and skipped, leaving
# the file untouched for it.
@test "forced prefs are skipped (not created) on a non-whitelisted version" {
  local rows node rest
  rows="$(forced_prefs)"
  copy_prefs "${PREMIERE_VERSIONS[0]}"
  strip_forced "$rows"
  run customise_premiere_pro "$PREFS" "x.kys" "WS" "0.0"
  assert_success
  assert_output --partial 'not found and skipped'
  assert_output --partial 'TL.PREFShowThroughEditsState'
  run cat "$PREFS"
  while IFS='|' read -r node rest; do
    refute_output --partial "<$node>"
  done <<<"$rows"
}

@test "output prefs is valid XML" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    customise_premiere_pro "$PREFS" "x.kys" "WS" "$v"
    run xmllint --noout "$PREFS"
    assert_success
  done
}

@test "no BOM is introduced" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    customise_premiere_pro "$PREFS" "x.kys" "WS" "$v"
    run head -c 3 "$PREFS"
    assert_output '<?x' # would be the UTF-8 BOM bytes if perl had added one
  done
}

@test "idempotent: second run is byte-identical" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    customise_premiere_pro "$PREFS" "LGG_25.1.kys" "LGG - Single monitor" "$v"
    cp "$PREFS" "$PREFS.first"
    customise_premiere_pro "$PREFS" "LGG_25.1.kys" "LGG - Single monitor" "$v"
    run cmp -s "$PREFS.first" "$PREFS"
    assert_success
  done
}

@test "a renamed node is reported and skipped without corrupting others" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    copy_prefs "$v"
    # simulate a future Premiere renaming one node
    sed -i.bak 's/TL.PREFLinkedSelectionState/TL.PREFLinkedSelectionStateRENAMED/g' "$PREFS"
    run customise_premiere_pro "$PREFS" "LGG_25.1.kys" "LGG - Single monitor" "$v"
    assert_success
    assert_output --partial 'not found and skipped'
    assert_output --partial 'Adobe renamed'
    assert_output --partial 'TL.PREFLinkedSelectionState'
    run xmllint --noout "$PREFS"
    assert_success
    run cat "$PREFS"
    assert_output --partial '<BE.Prefs.AutoSave.Interval>5</BE.Prefs.AutoSave.Interval>'                     # others still applied
    assert_output --partial '<TL.PREFLinkedSelectionStateRENAMED>false</TL.PREFLinkedSelectionStateRENAMED>' # renamed node untouched
  done
}

# set_pref_node is the engine under customise_premiere_pro. Its "no edit = no
# corruption" contract - a missing node leaves the file byte-for-byte untouched -
# is the safety guarantee the rest of the prefs handling relies on, so exercise it
# directly (mirrors load-win.ps1's Set-PrefNode tests).
@test "set_pref_node replaces a present node's value and succeeds" {
  printf '<root><x>old</x></root>' >"$PREFS"
  run set_pref_node "$PREFS" "x" "new"
  assert_success
  run cat "$PREFS"
  assert_output --partial '<x>new</x>'
}

# Guards the EOL-preserving contract documented on set_pref_node: the perl edit
# substitutes within a line and must leave the record separators alone. A CRLF file
# is the shape a normalising rewrite would visibly destroy, so it is what we assert
# on - it also shows the installer can't be what re-ended a synced Windows prefs.
@test "set_pref_node preserves the file's line endings" {
  printf '<root>\r\n<x>old</x>\r\n</root>\r\n' >"$PREFS"
  run set_pref_node "$PREFS" "x" "new"
  assert_success
  # Every ending still CRLF, and the value did change.
  run perl -0777 -ne 'my $crlf=()=/\r\n/g; my $bare=()=/(?<!\r)\n/g; print "crlf=$crlf bare=$bare"' "$PREFS"
  assert_output 'crlf=3 bare=0'
  run grep -c '<x>new</x>' "$PREFS"
  assert_success
}

@test "set_pref_node fails and leaves the file untouched when the node is absent" {
  printf '<root><x>old</x></root>' >"$PREFS"
  cp "$PREFS" "$PREFS.orig"
  run set_pref_node "$PREFS" "missing" "new"
  assert_failure
  run cmp -s "$PREFS.orig" "$PREFS"
  assert_success
}

# The value reaches perl via the SPN_VAL env var precisely so regex/JSON specials
# in it are written literally, not interpreted as substitution metacharacters
# (& = whole match, $1/\1 = capture refs). Guards that escaping contract.
@test "set_pref_node writes a value with regex/JSON specials literally" {
  printf '<root><x>old</x></root>' >"$PREFS"
  local val='R&D $1 \1 {"k":2}'
  run set_pref_node "$PREFS" "x" "$val"
  assert_success
  run cat "$PREFS"
  assert_output --partial "<x>${val}</x>"
}

@test "premiere_workspace_name extracts the UserName" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    run premiere_workspace_name "$DIR/fixtures/$v/UserWorkspace_truncated.xml"
    assert_output 'LGG - Single monitor'
  done
}

# The fixtures are LF because that is what Premiere authors on macOS, but the same
# file is pure CRLF when Premiere authors it on Windows. A surviving \r would be
# written verbatim into the prefs, so the name must come back byte-identical from
# both shapes. Derived from the LF fixture so the two can never drift apart.
@test "premiere_workspace_name is line-ending agnostic (CRLF workspace)" {
  for v in "${PREMIERE_VERSIONS[@]}"; do
    crlf="$BATS_TEST_TMPDIR/ws_crlf_$v.xml"
    perl -pe 's/\n/\r\n/' "$DIR/fixtures/$v/UserWorkspace_truncated.xml" >"$crlf"
    # Guard: the conversion actually produced CRLF, so this can't pass vacuously.
    run grep -c $'\r$' "$crlf"
    assert_success
    run premiere_workspace_name "$crlf"
    assert_output 'LGG - Single monitor'
  done
}

# Both readers slice each AUDACITY_PREFS entry positionally: apply_audacity_prefs
# writes everything before the first "=" as the plist key, and audacity_applied
# compares the rest against what the domain reads back. load-win.ps1 splits the
# same string once more, on the ".", into QSettings' section and key - so an
# entry missing either separator would write to the wrong key on one platform or
# the other. Pin the shape.
@test "every AUDACITY_PREFS entry is a Section.Key=Value triple" {
  [ "${#AUDACITY_PREFS[@]}" -gt 0 ]
  for entry in "${AUDACITY_PREFS[@]}"; do
    assert_regex "$entry" '^[A-Za-z]+\.[A-Za-z]+=[^=.]+$'
  done
}

# The two platform scripts must enforce the same Audacity settings - the shared
# "Section.Key=Value" shape exists so the lists can be compared verbatim. Guards
# against one side being edited alone. (The Windows suite asserts the same thing
# from its end.)
@test "AUDACITY_PREFS matches the list in load-win.ps1" {
  run awk '/^\$AUDACITY_PREFS = @\(/{f=1;next} f&&/^\)/{exit} f&&/"/{
             gsub(/^[ \t]*"|",?[ \t\r]*$/,""); print }' "$DIR/../src/load-win.ps1"
  assert_success
  # Non-empty, so a silently non-matching awk can't make this pass vacuously.
  [ "${#lines[@]}" -gt 0 ]
  assert_equal "$(printf '%s\n' "${lines[@]}")" "$(printf '%s\n' "${AUDACITY_PREFS[@]}")"
}

# audacity_applied backs the checklist line. It must be all-or-nothing: a domain
# carrying only some of the settings is NOT applied, or a partly-configured
# Audacity would report as done and never get the rest. Driven with a two-entry
# list so the loop is actually exercised whatever the real list holds.
@test "audacity_applied is true only when every pref is present" {
  AUDACITY_DOMAIN="$AUDACITY_TEST_DOMAIN"
  AUDACITY_PREFS=("spectrogram.maxFreq=48000" "spectrogram.minFreq=0")
  # Nothing written at all - the domain does not even exist.
  run audacity_applied
  assert_failure
  # Only the first setting.
  defaults write "$AUDACITY_DOMAIN" spectrogram.maxFreq -int 48000
  run audacity_applied
  assert_failure
  # Both.
  defaults write "$AUDACITY_DOMAIN" spectrogram.minFreq -int 0
  run audacity_applied
  assert_success
}

# A value that merely CONTAINS ours must not count: 480000 starts with 48000, and
# a substring match would call it applied and skip the real write.
@test "audacity_applied does not match a value ours is a prefix of" {
  AUDACITY_DOMAIN="$AUDACITY_TEST_DOMAIN"
  AUDACITY_PREFS=("spectrogram.maxFreq=48000")
  defaults write "$AUDACITY_DOMAIN" spectrogram.maxFreq -int 480000
  run audacity_applied
  assert_failure
}

# The key really does contain a dot, which `defaults` must take literally rather
# than as a path into a nested value - the whole scheme rests on it.
@test "audacity_applied reads a dotted key back verbatim" {
  AUDACITY_DOMAIN="$AUDACITY_TEST_DOMAIN"
  AUDACITY_PREFS=("spectrogram.maxFreq=48000")
  defaults write "$AUDACITY_DOMAIN" "${AUDACITY_PREFS[0]%%=*}" -int "${AUDACITY_PREFS[0]#*=}"
  run defaults read "$AUDACITY_DOMAIN" spectrogram.maxFreq
  assert_output '48000'
  run audacity_applied
  assert_success
}
@test "resolve_mode parses flags" {
  run resolve_mode --fast
  assert_output 'fast'
  run resolve_mode --dry-run
  assert_output 'dryrun'
  run resolve_mode
  assert_output ''
  run resolve_mode --fast --dry-run
  assert_output 'fast dryrun'
  run resolve_mode foo
  assert_output ''
  # --full is gone: the bare command is the full run. Passed out of habit, it is
  # ignored like any other unknown argument, so the run is still the full one.
  run resolve_mode --full
  assert_output ''
}

# The bare command used to run the fast pass, then stop and wait for a key
# before the installs. It now runs straight through as the full run.
@test "main never waits on the terminal" {
  run awk '/^main\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-mac.sh"
  assert_output --partial 'run_slow' # guard: body actually captured
  refute_output --partial 'read -'
  refute_output --partial '/dev/tty'
}

@test "there is no --full flag: FULL is simply not --fast" {
  run grep -n -e '--full' "$DIR/../src/load-mac.sh"
  assert_output ''
  run grep -c -x -F '$FAST && FULL=false' "$DIR/../src/load-mac.sh"
  assert_output '1'
}

# Under `set -o pipefail`, `cmd | grep -q` fails when grep finds its match and
# exits while cmd still has output to write: cmd dies of SIGPIPE and its 141
# becomes the pipeline's status, so a match reads as "not there". shellcheck
# 0.12 reports the shape as SC2337. These checks read from a redirect instead;
# the stand-in below keeps writing long after the line that matches.
@test "uv_installed is right when uv has more to say after the match (pipefail)" {
  uv() {
    echo "triplecheck v2.1.0"
    yes "- filler" | head -n 200000
  }
  set -o pipefail
  uv_installed triplecheck
}

# On a repeat run started from a shell that has not loaded its rc files yet,
# `uv tool update-shell` exits 2 with "… is not in PATH, but the <Shell>
# configuration files are already up-to-date". Nothing is wrong and nothing is
# left to do, so that one message is dropped; any other failure still shows.
fake_uv() { # <exit code> <message> — a stand-in uv that prints <message> to stderr
  printf '%s' "$2" >"$BATS_TEST_TMPDIR/uv.msg"
  printf '#!/bin/bash\n[ -s "$0.msg" ] && { cat "$0.msg"; echo; } >&2\nexit %s\n' "$1" >"$BATS_TEST_TMPDIR/uv"
  chmod +x "$BATS_TEST_TMPDIR/uv"
}

@test "uv_update_shell drops uv's 'already up-to-date' complaint" {
  fake_uv 2 'error: The executable directory `/home/me/.local/bin` is not in PATH, but the Bash configuration files are already up-to-date'
  run uv_update_shell "$BATS_TEST_TMPDIR/uv"
  assert_success
  assert_output ''
}

@test "uv_update_shell still shows any other failure, without failing the run" {
  fake_uv 2 'error: Failed to update the shell configuration'
  run uv_update_shell "$BATS_TEST_TMPDIR/uv"
  assert_success
  assert_output 'error: Failed to update the shell configuration'
}

@test "uv_update_shell is silent when uv succeeds" {
  fake_uv 0 ''
  run uv_update_shell "$BATS_TEST_TMPDIR/uv"
  assert_success
  assert_output ''
}

@test "run_slow updates the shell through uv_update_shell" {
  run awk '/^run_slow\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-mac.sh"
  assert_output --partial 'uv_update_shell'
  refute_output --partial 'tool update-shell --quiet'
}

# With no controlling terminal (CI, cron, a one-shot `ssh host cmd`) /dev/tty
# still exists as a device node, so testing for the node let the hand-off go on
# to a prompt and an `su` whose redirects both failed with a raw "Device not
# configured", after which the caller reported an admin install that "didn't
# finish cleanly". It is the clean skip (2) instead. su and the admin lookup are
# stubbed: nothing here may really switch user. The fork + setsid gives the
# child no controlling terminal wherever the tests themselves are run from.
@test "run_machine_via_admin skips cleanly without a controlling terminal" {
  run perl -MPOSIX -e 'if (my $p = fork) { waitpid($p, 0); exit($? >> 8) } setsid(); exec @ARGV' \
    bash -c "LOAD_LIB=1 source '$DIR/../src/load-mac.sh'; su() { echo SU-CALLED; }; brew_admin_owner() { echo someadmin; }; run_machine_via_admin; echo \"rc=\$?\""
  assert_output 'rc=2'
}

# A run that ended with installs still listed as to do used to sign off "You're
# ready to roll!" all the same. The sign-off now follows the checklist: every 🚀
# line it prints is counted, and success is claimed only when there were none.
@test "would_run counts the lines the checklist still lists as to do" {
  CHECKLIST_TODO=0
  would_run "one" >/dev/null
  would_run "two" >/dev/null
  [ "$CHECKLIST_TODO" -eq 2 ]
}

@test "the sign-off only claims success when the checklist left nothing to do" {
  # would_run is also a progress line during the run, so each checklist has to
  # start its own count.
  run awk '/^checklist\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-mac.sh"
  assert_output --partial 'CHECKLIST_TODO=0'
  run awk '/^main\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-mac.sh"
  local body="$output" gate ready
  gate="$(printf '%s\n' "$body" | grep -n 'if \[ "\$CHECKLIST_TODO" -gt 0 \]; then' | cut -d: -f1)"
  ready="$(printf '%s\n' "$body" | grep -n "You're ready to roll" | cut -d: -f1)"
  [ -n "$gate" ] || fail "main() does not consult the checklist's count"
  [ -n "$ready" ] || fail "guard: the success line was not found in main()"
  [ "$gate" -lt "$ready" ] || fail "the success line is printed before the count is consulted"
  [ "$(printf '%s\n' "$body" | sed -n "$((ready - 1))p" | tr -d ' ')" = else ] ||
    fail "the success line is not in the else branch of the count check"
}

# The checklist takes Homebrew, Pro Video Formats and Audacity from preflight,
# which runs before the installs. Left as they were, the summary of a first run
# on a fresh Mac listed everything that run had just installed as still to do,
# and Audacity as "not installed" right after installing and configuring it.
@test "refresh_install_state picks up what the run just installed" {
  BREW_OK=false
  PVF_OK=false
  AUDACITY_OK=false
  brew() { :; }
  pkgutil() { return 0; }
  audacity_present() { return 0; }
  refresh_install_state
  [ "$BREW_OK" = true ]
  [ "$PVF_OK" = true ]
  [ "$AUDACITY_OK" = true ]
}

@test "refresh_install_state leaves a missing install as missing, without failing" {
  BREW_OK=false
  PVF_OK=false
  AUDACITY_OK=false
  pkgutil() { return 1; }
  audacity_present() { return 1; }
  # A PATH with no Homebrew on it. The bare call is the assertion that it
  # returns 0: main() runs under set -e, where a failing status would end the run.
  PATH=/usr/bin:/bin refresh_install_state
  [ "$BREW_OK" = false ]
  [ "$PVF_OK" = false ]
  [ "$AUDACITY_OK" = false ]
}

@test "main re-reads the install state before the summary checklist" {
  run awk '/^main\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-mac.sh"
  local body="$output" refresh summary
  refresh="$(printf '%s\n' "$body" | grep -n '^  refresh_install_state$' | cut -d: -f1)"
  summary="$(printf '%s\n' "$body" | grep -n '^  checklist$' | cut -d: -f1)"
  [ -n "$refresh" ] || fail "main() never calls refresh_install_state"
  [ -n "$summary" ] || fail "guard: the summary checklist call was not found in main()"
  [ "$refresh" -lt "$summary" ] || fail "the install state is re-read after the summary"
}

@test "premiere_set_media_cache sets FolderPath, preserves DatabasePath" {
  defaults write "$MEDIA_CACHE_DOMAIN" "Media Cache" -dict DatabasePath "/orig/db/" FolderPath "/orig/folder/"
  premiere_set_media_cache "$MEDIA_CACHE_DOMAIN" "/Volumes/SCRATCH_X/Cache" # no trailing slash on input
  run defaults read "$MEDIA_CACHE_DOMAIN" "Media Cache"
  assert_output --partial 'FolderPath = "/Volumes/SCRATCH_X/Cache/"'
  assert_output --partial 'DatabasePath = "/orig/db/"'
  # cleanup handled by teardown
}

# tidy_workdir clears the work dir only when the run left nothing behind. The
# no-Premiere run is the case that motivates it: the LUT pack is the only thing
# meant to outlive a run, and it's Premiere-gated, so the folder would otherwise
# be created (and left) empty on every machine without Premiere.
@test "tidy_workdir removes a work dir the run left empty" {
  local wd="$BATS_TEST_TMPDIR/load-mac"
  mkdir -p "$wd"
  tidy_workdir "$wd"
  [ ! -d "$wd" ]
}

# A leftover installer is deliberately kept for the next run to reuse (see the
# ProVideoFormats download), so a non-empty work dir must survive untouched.
@test "tidy_workdir keeps a work dir holding a download" {
  local wd="$BATS_TEST_TMPDIR/load-mac"
  mkdir -p "$wd"
  touch "$wd/ProVideoFormats.dmg"
  tidy_workdir "$wd"
  [ -f "$wd/ProVideoFormats.dmg" ]
}

@test "tidy_workdir keeps a work dir holding LUTs" {
  local wd="$BATS_TEST_TMPDIR/load-mac"
  mkdir -p "$wd/LUTs"
  touch "$wd/LUTs/some.cube"
  tidy_workdir "$wd"
  [ -f "$wd/LUTs/some.cube" ]
}

# --fast on a machine without Premiere never creates the dir at all; tidying a
# path that was never there is normal, not an error (main runs under set -e).
@test "tidy_workdir succeeds when the work dir was never created" {
  run tidy_workdir "$BATS_TEST_TMPDIR/never-made"
  assert_success
}

# Placement contract: the admin sub-run returns early from main(), and its work
# dir (in the ADMIN's home, holding only installers we delete) is exactly the one
# that would be stranded - so the tidy must come before that return.
@test "main tidies the work dir before the MACHINE_ONLY early return" {
  run awk '/^main\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-mac.sh"
  assert_success
  local body="$output"
  local tidy_line machine_line
  tidy_line="$(printf '%s\n' "$body" | grep -n 'tidy_workdir "\$WORKDIR"' | head -1 | cut -d: -f1)"
  machine_line="$(printf '%s\n' "$body" | grep -n 'if \$MACHINE_ONLY; then' | head -1 | cut -d: -f1)"
  [ -n "$tidy_line" ] || fail "main() never calls tidy_workdir"
  [ -n "$machine_line" ] || fail "guard: MACHINE_ONLY return not found in main()"
  [ "$tidy_line" -lt "$machine_line" ] || fail "tidy_workdir runs after the MACHINE_ONLY return"
}

# These hit the network to confirm the hard-coded plugin installer URLs are still
# live. Skip them on an offline run with:  bats --filter-tags '!live' tests/
#
# HEAD first, falling back to a 1-byte ranged GET for servers that reject HEAD;
# redirects are followed and 200/206 are both accepted. --retry rides out a 429
# from a host rate-limiting the CI runners (Digital Anarchy does).
link_status() {
  local url="$1" code
  code="$(curl -sS -o /dev/null -w '%{http_code}' -I -L --max-time 30 --retry 3 --retry-delay 5 "$url")"
  if [ "$code" != 200 ] && [ "$code" != 206 ]; then
    code="$(curl -sS -o /dev/null -w '%{http_code}' -H 'Range: bytes=0-0' -L --max-time 30 --retry 3 --retry-delay 5 "$url")"
  fi
  printf '%s' "$code"
}

# bats test_tags=live
@test "plugin download links are live" {
  run link_status "https://misterhorse.com/downloads/product-manager/osx"
  assert_output --regexp '^(200|206)$' # Mister Horse Product Manager
  run link_status "https://www.digitalanarchy.com/downloads/flickerfree_229_AE.dmg"
  assert_output --regexp '^(200|206)$' # Flicker Free
}

# Confirm every pinned formula/cask still resolves - catches an upstream
# rename/delisting or a local typo before it silently no-ops an install. Uses the
# package lists sourced from load-mac.sh, so the assertion can't drift from what
# the installer actually requests. Hits the network (tagged live); skipped when
# Homebrew is absent.
# bats test_tags=live
@test "all brew formulae resolve (rename/delisting/typo guard)" {
  command -v brew >/dev/null || skip "Homebrew not installed"
  local bad=()
  for f in $CORE_FORMULAE $FULL_FORMULAE; do
    brew info --formula "$f" &>/dev/null || bad+=("$f")
  done
  [ ${#bad[@]} -eq 0 ] || fail "unknown formulae: ${bad[*]}"
}

# bats test_tags=live
@test "all brew casks resolve (rename/delisting/typo guard)" {
  command -v brew >/dev/null || skip "Homebrew not installed"
  local bad=()
  for c in $CORE_CASKS $FULL_CASKS $PREMIERE_CASKS; do
    brew info --cask "$c" &>/dev/null || bad+=("$c")
  done
  [ ${#bad[@]} -eq 0 ] || fail "unknown casks: ${bad[*]}"
}

# The uv tools install from PyPI, so existence is a PyPI lookup (200 = project
# exists, 404 = renamed/delisted/mistyped). Same list the installer uses.
# bats test_tags=live
@test "all uv tools resolve on PyPI (rename/delisting/typo guard)" {
  local bad=()
  for p in $CORE_UV; do
    [ "$(link_status "https://pypi.org/pypi/$p/json")" = 200 ] || bad+=("$p")
  done
  [ ${#bad[@]} -eq 0 ] || fail "unknown PyPI packages: ${bad[*]}"
}
