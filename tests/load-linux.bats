#!/usr/bin/env bats
#
# Tests for load-linux.sh.

setup() {
  DIR="$(cd "$(dirname "$BATS_TEST_FILENAME")" >/dev/null 2>&1 && pwd)"
  export BATS_LIB_PATH="$DIR/../node_modules${BATS_LIB_PATH:+:$BATS_LIB_PATH}"
  bats_load_library bats-support
  bats_load_library bats-assert
  LOAD_LIB=1 source "$DIR/../src/load-linux.sh"
  export AUDACITY_CFG="$BATS_TEST_TMPDIR/audacity/audacity.cfg"
}

@test "main is invoked only on the final line (truncation safety)" {
  run awk 'NF{l=$0} END{print l}' "$DIR/../src/load-linux.sh"
  assert_output 'main "$@"'
}

@test "run_fast performs no sudo (the fast pass needs no root)" {
  run awk '/^run_fast\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-linux.sh"
  assert_output --partial 'gsettings set org.gnome.desktop.peripherals.keyboard'
  refute_output --partial 'sudo'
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
  run awk '/^main\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-linux.sh"
  assert_output --partial 'run_slow' # guard: body actually captured
  refute_output --partial 'read -'
  refute_output --partial '/dev/tty'
}

@test "there is no --full flag: FULL is simply not --fast" {
  run grep -n -e '--full' "$DIR/../src/load-linux.sh"
  assert_output ''
  run grep -c -x -F '$FAST && FULL=false' "$DIR/../src/load-linux.sh"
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

@test "has_gschema is right when the match is far from the end of the list (pipefail)" {
  gsettings() { :; }
  GSCHEMAS_CACHE="org.gnome.desktop.session
$(yes org.example.filler | head -n 200000)"
  set -o pipefail
  has_gschema org.gnome.desktop.session
}

@test "parse_downloads_sort is right when gio prints more after the match (pipefail)" {
  local info="  metadata::nautilus-icon-view-sort-by: date_modified
  metadata::nautilus-icon-view-sort-reversed: true
$(yes '  metadata::filler: x' | head -n 200000)"
  set -o pipefail
  parse_downloads_sort "$info"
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
  run awk '/^run_slow\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-linux.sh"
  assert_output --partial 'uv_update_shell'
  refute_output --partial 'tool update-shell --quiet'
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
  run awk '/^checklist\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-linux.sh"
  assert_output --partial 'CHECKLIST_TODO=0'
  run awk '/^main\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-linux.sh"
  local body="$output" gate ready
  gate="$(printf '%s\n' "$body" | grep -n 'if \[ "\$CHECKLIST_TODO" -gt 0 \]; then' | cut -d: -f1)"
  ready="$(printf '%s\n' "$body" | grep -n "You're ready to roll" | cut -d: -f1)"
  [ -n "$gate" ] || fail "main() does not consult the checklist's count"
  [ -n "$ready" ] || fail "guard: the success line was not found in main()"
  [ "$gate" -lt "$ready" ] || fail "the success line is printed before the count is consulted"
  [ "$(printf '%s\n' "$body" | sed -n "$((ready - 1))p" | tr -d ' ')" = else ] ||
    fail "the success line is not in the else branch of the count check"
}

# /dev/tty exists as a device node even when the process has no controlling
# terminal (CI, cron, a one-shot `ssh host cmd`), so testing for the node let the
# sudo prompt's redirect fail with a raw "No such device or address" ahead of
# the real warning. The fork + setsid gives the child no controlling terminal
# wherever the tests themselves are run from.
@test "tty_usable is false, and silent, without a controlling terminal" {
  run perl -MPOSIX -e 'if (my $p = fork) { waitpid($p, 0); exit($? >> 8) } setsid(); exec @ARGV' \
    bash -c "LOAD_LIB=1 source '$DIR/../src/load-linux.sh'; tty_usable; echo \"rc=\$?\""
  assert_output 'rc=1'
}

@test "the sudo prompt is only attempted when a terminal can be opened" {
  run awk '/^run_slow\(\) \{/{c=1} c{print} c&&/^\}/{exit}' "$DIR/../src/load-linux.sh"
  assert_output --partial 'tty_usable && sudo -v <>/dev/tty'
  refute_output --partial '[ -e /dev/tty ]'
}

@test "every AUDACITY_PREFS entry is a Section.Key=Value triple" {
  [ "${#AUDACITY_PREFS[@]}" -gt 0 ]
  for entry in "${AUDACITY_PREFS[@]}"; do
    assert_regex "$entry" '^[A-Za-z]+\.[A-Za-z]+=[^=.]+$'
  done
}

@test "AUDACITY_PREFS matches load-mac.sh and load-win.ps1" {
  local mac win
  mac="$(
    LOAD_LIB=1 source "$DIR/../src/load-mac.sh"
    printf '%s\n' "${AUDACITY_PREFS[@]}"
  )"
  win="$(awk '/^\$AUDACITY_PREFS = @\(/{f=1;next} f&&/^\)/{exit} f&&/"/{
    gsub(/^[ \t]*"|",?[ \t\r]*$/,""); print }' "$DIR/../src/load-win.ps1")"
  [ -n "$mac" ]
  [ -n "$win" ]
  assert_equal "$(printf '%s\n' "${AUDACITY_PREFS[@]}")" "$mac"
  assert_equal "$(printf '%s\n' "${AUDACITY_PREFS[@]}")" "$win"
}

@test "CORE_UV matches load-mac.sh" {
  local mac_uv
  mac_uv="$(
    LOAD_LIB=1 source "$DIR/../src/load-mac.sh"
    printf '%s' "$CORE_UV"
  )"
  [ -n "$mac_uv" ]
  assert_equal "$CORE_UV" "$mac_uv"
}

@test "set_ini_pref creates missing file, section and key with LF and no BOM" {
  run set_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq" "48000"
  assert_success
  run head -c 4 "$AUDACITY_CFG"
  assert_output '[Spe'
  run get_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq"
  assert_output '48000'
}

@test "set_ini_pref updates in place without clobbering sibling keys or sections" {
  mkdir -p "$(dirname "$AUDACITY_CFG")"
  cat >"$AUDACITY_CFG" <<'INI'
[GUI]
Theme=dark

[Spectrum]
MinFreq=0
MaxFreq=20000
WindowSize=2048

[AudioIO]
Host=ALSA
INI
  run set_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq" "48000"
  assert_success
  run get_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq"
  assert_output '48000'
  run get_ini_pref "$AUDACITY_CFG" "Spectrum" "MinFreq"
  assert_output '0'
  run get_ini_pref "$AUDACITY_CFG" "Spectrum" "WindowSize"
  assert_output '2048'
  run get_ini_pref "$AUDACITY_CFG" "GUI" "Theme"
  assert_output 'dark'
  run get_ini_pref "$AUDACITY_CFG" "AudioIO" "Host"
  assert_output 'ALSA'
}

@test "set_ini_pref preserves CRLF line endings" {
  mkdir -p "$(dirname "$AUDACITY_CFG")"
  printf '[Spectrum]\r\nMaxFreq=8000\r\n' >"$AUDACITY_CFG"
  run set_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq" "48000"
  assert_success
  run perl -0777 -ne 'my $crlf=()=/\r\n/g; my $bare=()=/(?<!\r)\n/g; print "crlf=$crlf bare=$bare"' "$AUDACITY_CFG"
  assert_output 'crlf=2 bare=0'
  run get_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq"
  assert_output '48000'
}

@test "set_ini_pref writes regex and perl specials literally" {
  local val='R&D $1 \1 {"k":2}'
  run set_ini_pref "$AUDACITY_CFG" "Spectrum" "Custom" "$val"
  assert_success
  run get_ini_pref "$AUDACITY_CFG" "Spectrum" "Custom"
  assert_output "$val"
}

@test "set_ini_pref is idempotent (second run is byte-identical)" {
  set_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq" "48000"
  cp "$AUDACITY_CFG" "$AUDACITY_CFG.first"
  set_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq" "48000"
  run cmp -s "$AUDACITY_CFG.first" "$AUDACITY_CFG"
  assert_success
}

@test "audacity_applied is true only when every pref is present with exact value" {
  AUDACITY_PREFS=("spectrogram.maxFreq=48000" "spectrogram.minFreq=0")
  run audacity_applied
  assert_failure

  set_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq" "480000"
  set_ini_pref "$AUDACITY_CFG" "Spectrum" "MinFreq" "0"
  run audacity_applied
  assert_failure

  set_ini_pref "$AUDACITY_CFG" "Spectrum" "MaxFreq" "48000"
  run audacity_applied
  assert_success
}

@test "apply_audacity_prefs writes settings when installed and skips when running" {
  audacity_present() { return 0; }
  audacity_running() { return 0; }
  run apply_audacity_prefs
  assert_success
  assert_output --partial 'Audacity is running'
  [ ! -f "$AUDACITY_CFG" ]

  audacity_running() { return 1; }
  run apply_audacity_prefs
  assert_success
  run audacity_applied
  assert_success
}

@test "target_idle_delay chooses 0 when allowed and max when clamped by policy" {
  run target_idle_delay "type u"
  assert_output '0'
  run target_idle_delay "range u 0 900"
  assert_output '0'
  run target_idle_delay "range u 30 900"
  assert_output '900'
  run target_idle_delay ""
  assert_output '0'
}

@test "parse_downloads_sort checks Nautilus sort-by and reversed attributes" {
  local good="attributes:
  metadata::nautilus-icon-view-sort-by: date_modified
  metadata::nautilus-icon-view-sort-reversed: true"
  run parse_downloads_sort "$good"
  assert_success

  local wrong_col="attributes:
  metadata::nautilus-icon-view-sort-by: name
  metadata::nautilus-icon-view-sort-reversed: true"
  run parse_downloads_sort "$wrong_col"
  assert_failure

  local not_reversed="attributes:
  metadata::nautilus-icon-view-sort-by: date_modified
  metadata::nautilus-icon-view-sort-reversed: false"
  run parse_downloads_sort "$not_reversed"
  assert_failure

  run parse_downloads_sort ""
  assert_failure
}

@test "tidy_workdir removes empty dir, keeps non-empty dir, and tolerates missing dir" {
  local wd="$BATS_TEST_TMPDIR/load-linux"
  run tidy_workdir "$wd"
  assert_success

  mkdir -p "$wd"
  tidy_workdir "$wd"
  [ ! -d "$wd" ]

  mkdir -p "$wd"
  touch "$wd/chrome.deb"
  tidy_workdir "$wd"
  [ -f "$wd/chrome.deb" ]
}

link_status() {
  local url="$1" code
  code="$(curl -sS -o /dev/null -w '%{http_code}' -I -L --max-time 30 --retry 3 --retry-delay 5 "$url")"
  if [ "$code" != 200 ] && [ "$code" != 206 ]; then
    code="$(curl -sS -o /dev/null -w '%{http_code}' -H 'Range: bytes=0-0' -L --max-time 30 --retry 3 --retry-delay 5 "$url")"
  fi
  printf '%s' "$code"
}

# bats test_tags=live
@test "Google Chrome .deb download link is live" {
  run link_status "$CHROME_DEB_URL"
  assert_output --regexp '^(200|206)$'
}

# bats test_tags=live
@test "all uv tools resolve on PyPI (rename/delisting/typo guard)" {
  local bad=() p
  for p in $CORE_UV; do
    [ "$(link_status "https://pypi.org/pypi/$p/json")" = 200 ] || bad+=("$p")
  done
  [ "${#bad[@]}" -eq 0 ] || fail "unknown PyPI packages: ${bad[*]}"
}

# bats test_tags=live
@test "all apt packages resolve when apt-cache is present" {
  command -v apt-cache >/dev/null || skip "apt-cache not available on this OS"
  local bad=() p
  for p in $CORE_APT $FULL_APT; do
    apt-cache show "$p" >/dev/null 2>&1 || bad+=("$p")
  done
  [ "${#bad[@]}" -eq 0 ] || fail "unknown apt packages: ${bad[*]}"
}
