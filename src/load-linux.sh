#!/bin/bash
# Linux workstation setup script Copyright (c) 2026 Luis Gómez Gutiérrez
#
# Usage: bash <(curl -fsSL
# https://raw.githubusercontent.com/lucuma13/load/main/src/load-linux.sh)
#
# Process substitution is the recommended form — flags pass straight through,
# e.g. `bash <(curl -fsSL …) --fast`. The script's work is wrapped in main() and
# invoked on the last line, so bash reads and parses the whole script before
# running anything: a truncated download can't half-execute.

# =============================================================================
# Function library
#
# Everything above the LOAD_LIB guard is side-effect-free definitions, so the
# test suite can `source` this file (with LOAD_LIB=1) to exercise individual
# functions without triggering the installer.
# =============================================================================

# How many 🚀 lines the checklist has printed. At the END of a run each one is a
# step the run set out to apply and did not, so main() reads the count to decide
# whether the sign-off may claim success. would_run is also a progress line
# during the run, which is why checklist() starts the count afresh.
CHECKLIST_TODO=0
would_run() {
  CHECKLIST_TODO=$((CHECKLIST_TODO + 1))
  echo "  🚀  $1"
}
would_skip() { echo "  ⏩  $1"; }
checking() { echo "  Checking $1..."; }

# already_done <line> — an item that needs no work.
#
# checklist() is printed twice over a machine's life: as the --dry-run preview and
# as the post-install summary. The same fact reads differently in each — before
# the run it is one more thing that would be skipped, after it, one more thing
# that is done — so the glyph follows the mode while the text stays put.
already_done() {
  if ${DRY_RUN:-false}; then
    echo "  ⏩  $1"
  else
    echo "  ✅  $1"
  fi
}

# quiet_run <cmd…> — run a command fully silent on success: buffer its combined
# output and echo it only if the command fails, then propagate the failure (so
# set -e still aborts).
quiet_run() {
  local out rc
  out="$("$@" 2>&1)" && rc=0 || rc=$?
  [ "$rc" -eq 0 ] || printf '%s\n' "$out"
  return "$rc"
}

# soft_run <cmd…> — run a command non-fatally so one failure can't abort the
# rest of the pass; quiet_run still surfaces the command's own output on failure.
soft_run() { quiet_run "$@" || true; }

# tty_usable — true when there is a terminal that can actually be opened.
#
# Testing that /dev/tty exists is not enough: the device node is there even when
# the process has no controlling terminal (CI, cron, a one-shot `ssh host cmd`),
# and opening it then fails. A redirect to it is a raw shell error ("No such
# device or address") printed ahead of whatever the caller meant to say.
tty_usable() { { : <>/dev/tty; } 2>/dev/null; }

# uv_update_shell <uv> — put uv's tool directory (~/.local/bin) on PATH for
# future shells, through `uv tool update-shell`. Always returns 0.
#
# On a repeat run started from a shell that has not loaded its rc files yet, uv
# finds the directory missing from PATH and the rc files already carrying the
# line, and reports that as an error (exit 2): "… is not in PATH, but the Bash
# configuration files are already up-to-date" (or Zsh, by shell). Nothing is
# wrong and nothing is left to do, so that one message is dropped. Anything
# else uv says when it fails is still printed.
uv_update_shell() {
  local out
  out="$("$1" tool update-shell --quiet 2>&1)" && return 0
  out="$(printf '%s\n' "$out" | grep -v 'configuration files are already up-to-date' || true)"
  [ -z "$out" ] || printf '%s\n' "$out"
  return 0
}

# resolve_mode <args…> — echo the setup flags present, normalised and deduped (a
# space-separated subset of "fast dryrun"); empty when none were given.
resolve_mode() {
  local arg out=""
  for arg in "$@"; do
    case "$arg" in
    --fast) case " $out " in *" fast "*) ;; *) out="$out fast" ;; esac ;;
    --dry-run) case " $out " in *" dryrun "*) ;; *) out="$out dryrun" ;; esac ;;
    esac
  done
  echo "${out# }"
}

# Managed package lists (apt + uv). Kept above the guard so the test suite can
# source them and confirm every package/tool still resolves.
CORE_APT="mediainfo mediainfo-gui libimage-exiftool-perl ffmpeg vlc"
FULL_APT="audacity"
CORE_UV="triplecheck mhl-suite"
CHROME_DEB_URL="https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb"

# Friendly display names for the apt/uv ids (used by the checklist). Anything
# without a mapping passes through unchanged.
pkg_alias() {
  case "$1" in
  mediainfo) echo "MediaInfo CLI" ;;
  mediainfo-gui) echo "MediaInfo GUI" ;;
  libimage-exiftool-perl) echo "ExifTool" ;;
  ffmpeg) echo "FFmpeg" ;;
  vlc) echo "VLC" ;;
  audacity) echo "Audacity" ;;
  google-chrome-stable) echo "Google Chrome" ;;
  *) echo "$1" ;;
  esac
}

dpkg_installed() {
  command -v dpkg-query &>/dev/null &&
    [ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null || true)" = "installed" ]
}

uv_bin() {
  if command -v uv &>/dev/null; then
    command -v uv
  elif [ -x "$HOME/.local/bin/uv" ]; then
    echo "$HOME/.local/bin/uv"
  fi
}

uv_present() { [ -n "$(uv_bin)" ]; }

# Checks like this read a command's output through `< <(…)` or `<<<`, never a
# pipe. Under `set -o pipefail`, `cmd | grep -q` fails when grep finds its match
# and exits while cmd is still writing: cmd dies of SIGPIPE, its 141 becomes the
# pipeline's status, and a match reads as a miss (shellcheck SC2337).
uv_installed() {
  local bin
  bin="$(uv_bin)"
  [ -n "$bin" ] && grep -Eq "^$1([[:space:]]|$)" < <("$bin" tool list 2>/dev/null)
}

chrome_installed() {
  command -v google-chrome &>/dev/null ||
    command -v google-chrome-stable &>/dev/null ||
    dpkg_installed google-chrome-stable
}

# Google publishes its Linux .deb for x86_64 only; skip Chrome on other
# architectures unless another build of it is already installed.
chrome_supported() {
  chrome_installed || [ "$(uname -m 2>/dev/null || true)" = "x86_64" ]
}

# The Audacity settings we enforce, kept in the shared "Section.Key=Value" shape
# so the test suite can assert cross-platform parity with load-mac.sh and
# load-win.ps1.
AUDACITY_PREFS=(
  "spectrogram.maxFreq=48000"
)

# Audacity 3.x stores its wxFileConfig INI at ~/.config/audacity/audacity.cfg
# and names the spectrogram section/keys in PascalCase ([Spectrum] / MaxFreq);
# Audacity 4 uses Qt QSettings' camelCase. Map each shared Section.Key onto
# Audacity 3's INI coordinates.
audacity_v3_coord() {
  case "$1" in
  spectrogram.maxFreq) echo "Spectrum.MaxFreq" ;;
  spectrogram.minFreq) echo "Spectrum.MinFreq" ;;
  *) echo "$1" ;;
  esac
}

audacity_cfg_path() {
  echo "${AUDACITY_CFG:-${XDG_CONFIG_HOME:-$HOME/.config}/audacity/audacity.cfg}"
}

# get_ini_pref <file> <section> <key> — print the value of <key> under
# [<section>] and return 0, or return 1 when the file, section or key is absent.
# Strips a trailing \r so CRLF and LF files read back identically.
get_ini_pref() {
  local cfg="$1" section="$2" key="$3"
  [ -f "$cfg" ] || return 1
  INI_SEC="$section" INI_KEY="$key" awk '
    { sub(/\r$/, "") }
    /^\[.*\]$/ {
      in_sec = ($0 == "[" ENVIRON["INI_SEC"] "]")
      next
    }
    in_sec {
      eq = index($0, "=")
      if (eq > 0 && substr($0, 1, eq - 1) == ENVIRON["INI_KEY"]) {
        print substr($0, eq + 1)
        found = 1
        exit
      }
    }
    END { exit (found ? 0 : 1) }
  ' "$cfg"
}

# set_ini_pref <file> <section> <key> <value> — set <key>=<value> inside
# [<section>], creating the directory, file, section or key when absent.
# Preserves the file's existing line endings (LF by default on a new file) and
# never writes a BOM. Values pass through env so regex/perl specials stay
# literal.
set_ini_pref() {
  local cfg="$1" section="$2" key="$3" value="$4" dir
  dir="$(dirname "$cfg")"
  mkdir -p "$dir" || return 1
  if [ ! -f "$cfg" ]; then
    printf '[%s]\n%s=%s\n' "$section" "$key" "$value" >"$cfg"
    return
  fi
  INI_SEC="$section" INI_KEY="$key" INI_VAL="$value" perl -0777 -i -pe '
    my $sec = $ENV{INI_SEC};
    my $key = $ENV{INI_KEY};
    my $val = $ENV{INI_VAL};
    my $nl  = (/\r\n/) ? "\r\n" : "\n";
    my $line = "$key=$val";
    if (/^(\[\Q$sec\E\]\r?\n)/m) {
      s{^(\[\Q$sec\E\]\r?\n)((?:(?!\[)[^\r\n]*\r?\n)*)}{
        my ($hdr, $body) = ($1, $2);
        if ($body =~ s/^\Q$key\E=[^\r\n]*/$line/m) {
          "$hdr$body";
        } else {
          "$hdr$line$nl$body";
        }
      }me;
    } else {
      $_ .= $nl if length($_) && !/\n\z/;
      $_ .= "[$sec]$nl$line$nl";
    }
  ' "$cfg"
}

audacity_present() { command -v audacity &>/dev/null || dpkg_installed audacity; }

audacity_running() { pgrep -ix audacity &>/dev/null; }

audacity_applied() {
  local cfg pref coord section key want got
  cfg="$(audacity_cfg_path)"
  for pref in "${AUDACITY_PREFS[@]}"; do
    coord="$(audacity_v3_coord "${pref%%=*}")"
    section="${coord%%.*}"
    key="${coord#*.}"
    want="${pref#*=}"
    got="$(get_ini_pref "$cfg" "$section" "$key" 2>/dev/null)" || return 1
    [ "$got" = "$want" ] || return 1
  done
}

apply_audacity_prefs() {
  audacity_present || return 0
  if audacity_running; then
    echo "  ⚠️  Audacity is running — spectrogram settings not changed"
    return 0
  fi
  local cfg pref coord section key
  cfg="$(audacity_cfg_path)"
  for pref in "${AUDACITY_PREFS[@]}"; do
    coord="$(audacity_v3_coord "${pref%%=*}")"
    section="${coord%%.*}"
    key="${coord#*.}"
    set_ini_pref "$cfg" "$section" "$key" "${pref#*=}" ||
      echo "  ⚠️  Audacity settings could not be written — ${pref%%=*} not changed"
  done
}

# target_idle_delay <gsettings-range-output> — echo the best "don't blank the
# screen" value allowed by the schema. Stock GNOME declares `type u` (unbounded,
# 0 = Never); managed desktops sometimes clamp the schema with
# `range u <min> <max>` so 0 is rejected as out-of-range — pick 0 when allowed,
# else <max>.
target_idle_delay() {
  local range_spec="${1:-}" min max
  if [[ "$range_spec" =~ ^range[[:space:]]+u[[:space:]]+([0-9]+)[[:space:]]+([0-9]+) ]]; then
    min="${BASH_REMATCH[1]}"
    max="${BASH_REMATCH[2]}"
    if [ "$min" -eq 0 ]; then
      echo 0
    else
      echo "$max"
    fi
  else
    echo 0
  fi
}

GSCHEMAS_CACHE=""

has_gschema() {
  command -v gsettings &>/dev/null || return 1
  if [ -z "$GSCHEMAS_CACHE" ]; then
    GSCHEMAS_CACHE="$(gsettings list-schemas 2>/dev/null || true)"
  fi
  grep -qxF "$1" <<<"$GSCHEMAS_CACHE"
}

gnome_present() {
  [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] && has_gschema org.gnome.desktop.peripherals.keyboard
}

# parse_downloads_sort <gio-info-output> — true when Nautilus's unified folder
# sort metadata on ~/Downloads is set to Last Modified, newest first. Nautilus
# >=43 unified Grid and List view per-folder sorting onto the `icon-view` GVFS
# attributes (`date_modified` + reversed `true`).
parse_downloads_sort() {
  local info="${1:-}"
  grep -Eq '^[[:space:]]*metadata::nautilus-icon-view-sort-by:[[:space:]]*date_modified$' <<<"$info" &&
    grep -Eq '^[[:space:]]*metadata::nautilus-icon-view-sort-reversed:[[:space:]]*true$' <<<"$info"
}

downloads_sort_supported() {
  command -v gio &>/dev/null && [ -d "$HOME/Downloads" ]
}

downloads_sort_applied() {
  downloads_sort_supported || return 0
  local info
  info="$(gio info -a 'metadata::nautilus-icon-view-sort-by,metadata::nautilus-icon-view-sort-reversed' "$HOME/Downloads" 2>/dev/null || true)"
  parse_downloads_sort "$info"
}

prefs_applied() {
  gnome_present || return 1
  local want_idle range_spec
  range_spec="$(gsettings range org.gnome.desktop.session idle-delay 2>/dev/null || true)"
  want_idle="$(target_idle_delay "$range_spec")"
  [ "$(gsettings get org.gnome.desktop.peripherals.keyboard delay 2>/dev/null || true)" = "uint32 225" ] &&
    [ "$(gsettings get org.gnome.desktop.peripherals.keyboard repeat-interval 2>/dev/null || true)" = "uint32 30" ] &&
    [ "$(gsettings get org.gnome.desktop.session idle-delay 2>/dev/null || true)" = "uint32 $want_idle" ] &&
    [ "$(gsettings get org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 2>/dev/null || true)" = "'nothing'" ] ||
    return 1

  if has_gschema org.gnome.nautilus.preferences; then
    [ "$(gsettings get org.gnome.nautilus.preferences default-folder-viewer 2>/dev/null || true)" = "'list-view'" ] &&
      [ "$(gsettings get org.gnome.nautilus.preferences show-hidden-files 2>/dev/null || true)" = "true" ] &&
      [ "$(gsettings get org.gnome.nautilus.list-view use-tree-view 2>/dev/null || true)" = "true" ] &&
      downloads_sort_applied || return 1
  fi
}

tidy_workdir() {
  rmdir "$1" 2>/dev/null || true
}

# Sourced as a library (tests set LOAD_LIB=1): stop here, run nothing below.
[ -n "${LOAD_LIB:-}" ] && return 0 2>/dev/null

set -euo pipefail

# -----------------------------------------------------------------------------
# Resolve the setup mode
# -----------------------------------------------------------------------------

MODES="$(resolve_mode "$@")"

FAST=false
DRY_RUN=false
case " $MODES " in *" fast "*) FAST=true ;; esac
case " $MODES " in *" dryrun "*) DRY_RUN=true ;; esac
# Two modes: --fast (the quick config only) and everything, which is what the
# bare command runs. FULL is simply "not --fast"; it keeps a name of its own
# because the package lists and the checklist ask for it.
FULL=true
$FAST && FULL=false

RUN_FAST=true
RUN_SLOW=true
$FAST && RUN_SLOW=false

# -----------------------------------------------------------------------------
# Preflight
# -----------------------------------------------------------------------------

GNOME_OK=false
gnome_present && GNOME_OK=true

APT_OK=false
command -v apt-get &>/dev/null && APT_OK=true

WORKDIR="$HOME/Downloads/load-linux"

# -----------------------------------------------------------------------------
# Checklist — live state of every action, used for both --dry-run and summary
# -----------------------------------------------------------------------------

checklist() {
  CHECKLIST_TODO=0 # each checklist is its own count — see would_run
  echo ""

  # Audacity — preferences (spectrogram frequency range).
  local audacity_line="Audacity (preferences)"
  if ! audacity_present; then
    would_skip "$audacity_line — not installed"
  elif audacity_running; then
    would_skip "$audacity_line — Audacity is open"
  elif audacity_applied; then
    already_done "$audacity_line"
  else
    would_run "$audacity_line"
  fi

  # GNOME Desktop, Files (Nautilus) & Text Editor preferences.
  local prefs_line="System, Files & Text Editor preferences"
  if ! $GNOME_OK; then
    would_skip "$prefs_line — GNOME session not available"
  elif prefs_applied; then
    already_done "$prefs_line"
  else
    would_run "$prefs_line"
  fi

  # Install or update — uv, apt packages, Google Chrome and uv tools.
  local apt_list="$CORE_APT"
  $FULL && apt_list="$apt_list $FULL_APT"

  local apps_all="" apps_done="" apps_todo="" pkg name

  name="uv"
  apps_all="$apps_all, $name"
  if ! $FAST; then
    if uv_present; then apps_done="$apps_done, $name"; else apps_todo="$apps_todo, $name"; fi
  fi

  if $APT_OK; then
    for pkg in $apt_list; do
      name="$(pkg_alias "$pkg")"
      apps_all="$apps_all, $name"
      if ! $FAST; then
        if dpkg_installed "$pkg"; then apps_done="$apps_done, $name"; else apps_todo="$apps_todo, $name"; fi
      fi
    done
    if $FULL && chrome_supported; then
      name="$(pkg_alias google-chrome-stable)"
      apps_all="$apps_all, $name"
      if ! $FAST; then
        if chrome_installed; then apps_done="$apps_done, $name"; else apps_todo="$apps_todo, $name"; fi
      fi
    fi
  fi

  for pkg in $CORE_UV; do
    name="$(pkg_alias "$pkg")"
    apps_all="$apps_all, $name"
    if ! $FAST; then
      if uv_installed "$pkg"; then apps_done="$apps_done, $name"; else apps_todo="$apps_todo, $name"; fi
    fi
  done

  apps_all="${apps_all#, }"
  apps_done="${apps_done#, }"
  apps_todo="${apps_todo#, }"

  if $FAST; then
    would_skip "Install or update (--fast) — $apps_all"
  else
    [ -n "$apps_done" ] && already_done "Install or update: $apps_done"
    [ -n "$apps_todo" ] && would_run "Install or update: $apps_todo"
  fi

  echo ""
}

# -----------------------------------------------------------------------------
# Phase functions
# -----------------------------------------------------------------------------

run_fast() {
  if $GNOME_OK; then
    # Keyboard repeat: 225 ms initial delay + 30 ms repeat interval matches
    gsettings set org.gnome.desktop.peripherals.keyboard repeat true
    gsettings set org.gnome.desktop.peripherals.keyboard delay 225
    gsettings set org.gnome.desktop.peripherals.keyboard repeat-interval 30

    if has_gschema org.gnome.desktop.peripherals.touchpad; then
      gsettings set org.gnome.desktop.peripherals.touchpad tap-to-click true
      gsettings set org.gnome.desktop.peripherals.touchpad natural-scroll true
    fi

    # Power / idle ("Caffeine"): never auto-suspend on AC, and disable or
    # maximise the screen-blank idle delay within the schema's allowed range.
    if has_gschema org.gnome.desktop.session; then
      local range_spec idle_target
      range_spec="$(gsettings range org.gnome.desktop.session idle-delay 2>/dev/null || true)"
      idle_target="$(target_idle_delay "$range_spec")"
      soft_run gsettings set org.gnome.desktop.session idle-delay "$idle_target"
    fi
    if has_gschema org.gnome.settings-daemon.plugins.power; then
      soft_run gsettings set org.gnome.settings-daemon.plugins.power sleep-inactive-ac-type 'nothing'
    fi

    # Ubuntu Dock / Dash-to-Dock (when present): bottom, auto-hide, 48 px icons.
    if has_gschema org.gnome.shell.extensions.dash-to-dock; then
      soft_run gsettings set org.gnome.shell.extensions.dash-to-dock dock-position 'BOTTOM'
      soft_run gsettings set org.gnome.shell.extensions.dash-to-dock dock-fixed false
      soft_run gsettings set org.gnome.shell.extensions.dash-to-dock dash-max-icon-size 48
      soft_run gsettings set org.gnome.shell.extensions.dash-to-dock show-trash false
    fi

    # Files (Nautilus): list view, Finder-style expandable folders, hidden files,
    # directory item counts, local-only search, and ~/Downloads newest-first.
    if has_gschema org.gnome.nautilus.preferences; then
      gsettings set org.gnome.nautilus.preferences default-folder-viewer 'list-view'
      gsettings set org.gnome.nautilus.preferences show-hidden-files true
      gsettings set org.gnome.nautilus.preferences show-directory-item-counts 'always'
      gsettings set org.gnome.nautilus.preferences recursive-search 'local-only'
    fi
    if has_gschema org.gnome.nautilus.list-view; then
      gsettings set org.gnome.nautilus.list-view use-tree-view true
    fi
    if has_gschema org.gtk.gtk4.Settings.FileChooser; then
      soft_run gsettings set org.gtk.gtk4.Settings.FileChooser show-hidden true
    fi
    if has_gschema org.gtk.Settings.FileChooser; then
      soft_run gsettings set org.gtk.Settings.FileChooser show-hidden true
    fi

    # Quit Nautilus's background service before updating GVFS metadata so an
    # in-memory directory view doesn't overwrite our sort on close — guarded by
    # downloads_sort_applied so re-runs don't close open Files windows.
    if downloads_sort_supported && ! downloads_sort_applied; then
      command -v nautilus &>/dev/null && nautilus -q 2>/dev/null || true
      sleep 1
      soft_run gio set "$HOME/Downloads" metadata::nautilus-icon-view-sort-by 'date_modified'
      soft_run gio set "$HOME/Downloads" metadata::nautilus-icon-view-sort-reversed 'true'
      soft_run gio set "$HOME/Downloads" metadata::nautilus-list-view-sort-column 'date_modified'
      soft_run gio set "$HOME/Downloads" metadata::nautilus-list-view-sort-reversed 'true'
    fi

    # GNOME Text Editor: disable spellcheck to match macOS TextEdit setup.
    if has_gschema org.gnome.TextEditor; then
      soft_run gsettings set org.gnome.TextEditor spellcheck false
    fi
  fi

  # Audacity — spectrogram frequency range (catches a pre-existing install).
  apply_audacity_prefs
}

run_slow() {
  # Per-user uv + CLI tools first so they always complete even without sudo.
  if ! uv_present; then
    would_run "Installing uv…"
    quiet_run sh -c 'curl -LsSf https://astral.sh/uv/install.sh | sh'
  else
    checking "uv"
    soft_run "$(uv_bin)" self update --quiet
  fi

  local uv_exe
  uv_exe="$(uv_bin)"
  if [ -n "$uv_exe" ]; then
    checking "uv tools"
    local pkg
    for pkg in $CORE_UV; do "$uv_exe" tool install "$pkg" --upgrade --quiet; done
    uv_update_shell "$uv_exe"
    export PATH="$HOME/.local/bin:$PATH"
  fi

  # Machine-wide apt packages.
  if $APT_OK; then
    local apt_list="$CORE_APT" need_chrome=false
    if $FULL; then
      apt_list="$apt_list $FULL_APT"
      chrome_supported && ! chrome_installed && need_chrome=true
    fi

    local sudo_cmd=()
    if [ "$(id -u)" -ne 0 ]; then
      sudo_cmd=(sudo)
    fi

    if [ "${#sudo_cmd[@]}" -eq 0 ] || sudo -n true 2>/dev/null || { tty_usable && sudo -v <>/dev/tty; }; then
      checking "apt packages"
      soft_run "${sudo_cmd[@]}" apt-get update -qq
      soft_run "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $apt_list

      if $need_chrome; then
        mkdir -p "$WORKDIR"
        local deb="$WORKDIR/google-chrome-stable_current_amd64.deb"
        checking "Google Chrome"
        curl -fsSL -o "$deb" "$CHROME_DEB_URL"
        soft_run "${sudo_cmd[@]}" env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$deb"
        rm -f "$deb"
      fi
    else
      echo "  ⚠️  sudo unavailable — skipping apt package installs ($apt_list)"
    fi
  fi

  # Second pass for Audacity in case the full run just installed it above.
  apply_audacity_prefs
}

# -----------------------------------------------------------------------------
# Dispatch — wrapped in main() and invoked only on the very last line, so a
# truncated download fails to parse and runs nothing that touches the system.
# -----------------------------------------------------------------------------

main() {
  if $DRY_RUN; then
    echo ""
    echo "  🔍  Dry run — nothing will be changed."
    checklist
    echo "  🔍  Nothing was changed. Re-run without --dry-run to do the above."
    echo ""
    exit 0
  fi

  if $RUN_FAST; then run_fast; fi

  if $RUN_SLOW; then run_slow; fi

  tidy_workdir "$WORKDIR"

  # A 🚀 line left in the summary is a step this run set out to apply and did
  # not (an install that failed, sudo that was not available), so the sign-off
  # claims success only when the checklist printed none.
  checklist
  if [ "$CHECKLIST_TODO" -gt 0 ]; then
    echo "  ⚠️  Not everything applied — the 🚀 lines above are still to do."
  else
    echo "  🛼  You're ready to roll!"
  fi
  echo ""
}

main "$@"
