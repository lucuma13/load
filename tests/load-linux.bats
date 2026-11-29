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
  run resolve_mode --full
  assert_output 'full'
  run resolve_mode --dry-run
  assert_output 'dryrun'
  run resolve_mode
  assert_output ''
  run resolve_mode --full --dry-run
  assert_output 'full dryrun'
  run resolve_mode foo
  assert_output ''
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
