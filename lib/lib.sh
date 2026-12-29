#!/usr/bin/env bash
# Theme library - core functions for theme management
# Applies themes directly from themes/ directory

THEME_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
THEME_APP_DIR="$(cd "$THEME_LIB_DIR/.." && pwd)"

# Sourced here rather than left to the caller, so this file is self-sufficient
# and there is one definition of detect_platform in play. Every platform
# comparison below compares against its label, and a second definition that
# spelled a platform differently would decide the label by source order. On Arch
# a mismatch silently skips Hyprland, Waybar, ghostty, kitty and the wallpaper.
# storage.sh also owns THEME_STATE_DIR and the history paths, which sync.sh and
# schedule.sh read as they load. apply_theme calls into both of those.
source "$THEME_LIB_DIR/storage.sh"
source "$THEME_LIB_DIR/sync.sh"
source "$THEME_LIB_DIR/schedule.sh"
source "$THEME_LIB_DIR/vivaldi-preferences.sh"
source "$THEME_LIB_DIR/generated-file-markers.sh"

# Always production, unlike THEME_STATE_DIR: apps watch this directory, so dev
# mode must not point them at .dev-data.
THEME_LIVE_DIR="$THEME_STATE_HOME"

THEME_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}/theme"

# The base that every app config path an apply writes is built from. A relative
# XDG_CONFIG_HOME is ignored, as the XDG Base Directory spec asks. The tui-theme
# reader ignores one too, so the install and the reader name the same file.
USER_CONFIG_HOME="${XDG_CONFIG_HOME:-}"
[[ $USER_CONFIG_HOME == /* ]] || USER_CONFIG_HOME="$HOME/.config"
THEME_CONFIG_HOME="$USER_CONFIG_HOME/theme"

# Configuration - themes/ is the single source of truth
THEMES_DIR="$THEME_APP_DIR/themes"

# Live files - always in production so apps respond to changes
CURRENT_THEME_FILE="$THEME_LIVE_DIR/current"

# artifact:label pairs used to report which apps a theme carries configs for.
# Add a row here when adding a generator, or the app stays invisible to
# `theme current` even though `theme apply` is happily deploying it.
THEME_APP_ARTIFACTS=(
  "ghostty.conf:Ghostty"
  "kitty.conf:Kitty"
  "alacritty.toml:Alacritty"
  "tmux.conf:tmux"
  "btop.theme:btop"
  "abtop.theme:abtop"
  "tui-theme.json:tui-theme"
  "bat.tmTheme:bat"
  "delta.conf:delta"
  "flavor.toml:yazi"
  "sioyek.config:sioyek"
  "userChrome.css:Firefox-based"
  "chromium.theme:Chromium"
  "vivaldi.json:Vivaldi"
  "bordersrc:JankyBorders"
  "hyprland.lua:Hyprland"
  "hyprlock.conf:Hyprlock"
  "hyprland-picker.css:HyprlandPicker"
  "waybar.css:Waybar"
  "sketchybar-colors.sh:SketchyBar"
  "walker.css:Walker"
  "swayosd.css:SwayOSD"
  "rofi.rasi:Rofi"
  "dunst.conf:Dunst"
  "mako.conf:Mako"
  "icons.theme:Icons"
  "windows-terminal.json:WindowsTerminal"
  "neovim:Neovim(generated)"
)

# name:platforms rows, one per app that `theme apply` themes, in the order they
# run. The wallpaper is no row here, because apply_theme sets it after the
# reloads. platforms is "all" or a comma list of detect_platform values. The name is what
# APPLIED and SKIPPED report and what reload_apps matches, and the step calls
# apply_<name>, a hyphen spelled as an underscore. apply_theme_to_apps names
# the steps that differ from that. delta follows bat, whose theme cache it reads.
THEME_APPLY_STEPS=(
  "ghostty:macos,arch"
  "kitty:macos,arch"
  "borders:macos"
  "sketchybar:macos"
  "tmux:all"
  "btop:all"
  "abtop:all"
  "tui-theme:all"
  "yazi:all"
  "browsers:all"
  "vivaldi:macos,arch"
  "bat:all"
  "delta:all"
  "sioyek:all"
  "hyprland:arch"
  "waybar:arch"
  "hyprlock:arch"
  "dunst:arch"
  "mako:arch"
  "rofi:arch"
  "windows-terminal:wsl"
)

#==============================================================================
# THEME ACCESS - scans themes/ directory
#==============================================================================

# List all theme directory names (the canonical names)
get_theme_names() {
  if [[ ! -d "$THEMES_DIR" ]]; then
    echo "Error: Themes directory not found: $THEMES_DIR" >&2
    return 1
  fi

  local dir
  for dir in "$THEMES_DIR"/*/; do
    [[ -d "$dir" ]] || continue
    dir="${dir%/}"
    echo "${dir##*/}"
  done
}

# Get theme data from theme.yml
get_theme_by_name() {
  local name="$1"
  local theme_file="$THEMES_DIR/$name/theme.yml"

  if [[ ! -f "$theme_file" ]]; then
    # Try case-insensitive match
    local dir dir_name
    for dir in "$THEMES_DIR"/*/; do
      dir_name="${dir%/}"
      dir_name="${dir_name##*/}"
      if [[ "${dir_name,,}" == "${name,,}" ]]; then
        theme_file="$THEMES_DIR/$dir_name/theme.yml"
        break
      fi
    done
  fi

  if [[ -f "$theme_file" ]]; then
    cat "$theme_file"
  else
    return 1
  fi
}

# Get a specific mapping from theme.yml meta section
get_theme_mapping() {
  local name="$1"
  local app="$2"
  local theme_file="$THEMES_DIR/$name/theme.yml"

  if [[ ! -f "$theme_file" ]]; then
    return 1
  fi

  APP="$app" yq ".meta.$app // \"\"" "$theme_file"
}

# Convert input to canonical theme directory name. One apply calls this for every
# app, so the two passes over the directory names start no process.
theme_name_to_canonical() {
  local input="$1"
  local dir dir_name

  # Exact match against the listing, not `[[ -d "$THEMES_DIR/$input" ]]`. macOS
  # is case-insensitive, so the -d test accepted "Gruvbox-Dark-Hard" as already
  # canonical and returned the user's spelling — which then reached the state
  # file and history.jsonl. History is synced between machines, so a
  # case-sensitive machine receives entries under an id it cannot resolve, and
  # stats split one theme across two names. normalize_theme in storage.sh undoes
  # that damage in existing history.
  for dir in "$THEMES_DIR"/*/; do
    dir_name="${dir%/}"
    dir_name="${dir_name##*/}"
    if [[ "$dir_name" == "$input" ]]; then
      echo "$dir_name"
      return
    fi
  done

  # Try case-insensitive match
  for dir in "$THEMES_DIR"/*/; do
    dir_name="${dir%/}"
    dir_name="${dir_name##*/}"
    if [[ "${dir_name,,}" == "${input,,}" ]]; then
      echo "$dir_name"
      return
    fi
  done

  # Try matching against meta.display_name in theme.yml files
  for dir in "$THEMES_DIR"/*/; do
    local theme_file="$dir/theme.yml"
    if [[ -f "$theme_file" ]]; then
      local meta_name
      meta_name=$(yq '.meta.display_name // ""' "$theme_file" 2>/dev/null || echo "")
      if [[ "${meta_name,,}" == "${input,,}" ]]; then
        basename "$dir"
        return
      fi
    fi
  done

  # Return input as-is if no match
  echo "$input"
}

#==============================================================================
# THEME LISTING
#==============================================================================

# Every theme that is not rejected: what the listings, the pickers and the random
# draw offer. `theme reject` promises a theme is out of rotation, and rejection
# lives in the history rather than on disk, so get_theme_names still names every
# rejected theme. Applying by name resolves against that full set, so a rejected
# theme can still be applied.
list_themes() {
  local rejected
  rejected=$(get_rejected_theme_ids)

  if [[ -z "$rejected" ]]; then
    get_theme_names
    return
  fi

  declare -A rejected_map
  while IFS= read -r theme; do
    [[ -n "$theme" ]] && rejected_map["$theme"]=1
  done <<<"$rejected"

  local theme
  while IFS= read -r theme; do
    [[ -n "${rejected_map[$theme]:-}" ]] && continue
    echo "$theme"
  done < <(get_theme_names)
}

# Reads theme ids on stdin and prints "<id>\x1f<label>" for each, in that order.
# The label is the display name and where the Neovim colorscheme comes from, or
# the bare id for a theme with no theme.yml. One yq reads every theme.yml, so a
# listing costs one process however many themes it holds.
theme_display_rows() {
  local id ids=() theme_files=()
  while IFS= read -r id; do
    [[ -n "$id" ]] || continue
    ids+=("$id")
    if [[ -f "$THEMES_DIR/$id/theme.yml" ]]; then
      theme_files+=("$THEMES_DIR/$id/theme.yml")
    fi
  done
  [[ ${#ids[@]} -gt 0 ]] || return 0

  # yq prints a row per file in the order given, so a row belongs to the next id
  # whose file it names. An id with no row of its own keeps its bare id.
  local theme_file="" display_name="" source_type="" label
  {
    IFS=$'\x1f' read -r theme_file display_name source_type || true
    for id in "${ids[@]}"; do
      label="$id"
      if [[ "$theme_file" == "$THEMES_DIR/$id/theme.yml" ]]; then
        label="${display_name:-$id}"
        case "$source_type" in
          generated) label+=" (Generated)" ;;
          plugin) label+=" (Neovim Plugin)" ;;
        esac
        IFS=$'\x1f' read -r theme_file display_name source_type || true
      fi
      printf '%s\x1f%s\n' "$id" "$label"
    done
  } < <(
    [[ ${#theme_files[@]} -gt 0 ]] || exit 0
    SEPARATOR=$'\x1f' yq -N 'filename + strenv(SEPARATOR) + (.meta.display_name // "")
      + strenv(SEPARATOR) + (.meta.neovim_colorscheme_source // "")' "${theme_files[@]}" 2>/dev/null
  )
}

# One theme's label. A list of themes goes through theme_display_rows instead.
get_theme_display_info() {
  local row
  row=$(theme_display_rows <<<"$1")
  echo "${row#*$'\x1f'}"
}

# Prints one row of a theme listing: the marker, the id padded to width, then
# the label. The id leads because it is what `theme apply` takes, and the label
# carries a kind suffix that no lookup accepts.
# Usage: theme_listing_row <marker> <id> <label> <width>
theme_listing_row() {
  printf '%s %-*s  %s\n' "$1" "$4" "$2" "$3"
}

# Prints the length of the longest id among the arguments.
theme_id_width() {
  local id width=0
  for id in "$@"; do
    ((${#id} > width)) && width=${#id}
  done
  echo "$width"
}

list_themes_with_status() {
  local current
  current=$(get_current_theme 2>/dev/null || echo "")

  local ids=() width
  mapfile -t ids < <(list_themes)
  width=$(theme_id_width "${ids[@]}")

  local theme display_info
  while IFS=$'\x1f' read -r theme display_info; do
    if [[ "$theme" == "$current" ]]; then
      theme_listing_row "●" "$theme" "$display_info (current)" "$width"
    else
      theme_listing_row " " "$theme" "$display_info" "$width"
    fi
  done < <(printf '%s\n' "${ids[@]}" | theme_display_rows)
}

count_themes() {
  list_themes | wc -l | xargs
}

#==============================================================================
# CURRENT THEME
#==============================================================================

get_current_theme() {
  if [[ -f "$CURRENT_THEME_FILE" ]]; then
    cat "$CURRENT_THEME_FILE"
  else
    echo ""
  fi
}

set_current_theme() {
  local theme="$1"
  mkdir -p "$(dirname "$CURRENT_THEME_FILE")"
  echo "$theme" >"$CURRENT_THEME_FILE"
}

# The current theme as schemas/current-show.schema.json describes it. It reads
# the current file and that theme's theme.yml and nothing else, so it never
# syncs and answers offline. The file holds the canonical id that apply wrote,
# so the theme.yml path is built from it directly rather than through
# theme_name_to_canonical, which scans every theme directory.
current_theme_record_json() {
  local id theme_file
  id=$(get_current_theme)
  theme_file="$THEMES_DIR/$id/theme.yml"

  if [[ -z "$id" ]]; then
    jq -n '{schema_version: 1, id: null, display_name: null, neovim_colorscheme_name: null}'
  elif [[ -f "$theme_file" ]]; then
    yq -o=json '.meta | {"display_name": .display_name, "neovim_colorscheme_name": .neovim_colorscheme_name}' "$theme_file" \
      | jq --arg id "$id" '{schema_version: 1, id: $id} + .'
  else
    jq -n --arg id "$id" '{schema_version: 1, id: $id, display_name: null, neovim_colorscheme_name: null}'
  fi
}

#==============================================================================
# APP HANDLERS - Direct application from themes/ directory
#==============================================================================

# Get the theme directory path
get_theme_path() {
  local theme="$1"
  local canonical
  canonical=$(theme_name_to_canonical "$theme")

  local path="$THEMES_DIR/$canonical"
  if [[ -d "$path" ]]; then
    echo "$path"
  else
    echo ""
  fi
}

# A second name for get_theme_path, and the one the app handlers below and
# bin/theme call. Both names are live and resolve the same directory.
get_library_path() {
  get_theme_path "$@"
}

# Install one artifact under the theme's own name and repoint `current` at it.
#
# `current` stays the name every consumer holds, for two reasons that pull the same
# way. An app that can only `source` or `@import` a path needs one that does not
# move. And an app that resolves a theme *by name* often reads its config from a
# symlink into another repo, so writing the name there would write through the
# link and dirty that repo on every apply. The link reconciles both: the payload carries the theme id, so a machine
# says which theme it is running, and every theme ever applied stays beside the
# others instead of overwriting one file forever.
#
# Nothing is pruned. These directories are also where a user's own themes live, and
# an installer that deletes what it does not recognise is worse than a few stale
# kilobytes.
install_themed_artifact() {
  local source="$1" dir="$2" named="$3" pointer="$4"

  mkdir -p "$dir" || return 1
  cp "$source" "$dir/$named" || return 1

  # A `current` that is not a symlink is removed first, because `ln -sfn` onto
  # a real directory links *inside* it rather than replacing it.
  [[ -L "$dir/$pointer" ]] || rm -rf "${dir:?}/${pointer:?}"
  ln -sfn "$named" "$dir/$pointer"
}

# Warnings raised during an apply, printed together at the end.
#
# Every apply_* call in apply_theme_to_apps runs with stderr redirected to
# /dev/null, deliberately — that is what keeps cp and reload noise off the screen.
# So anything written to stderr during an apply is discarded, and a warning nobody
# can see is worse than no warning, because a quiet run reads as a correct one.
# This array is the channel that survives the redirect.
APPLY_WARNINGS=()

apply_warn() {
  APPLY_WARNINGS+=("$1")
}

_print_apply_warnings() {
  [[ ${#APPLY_WARNINGS[@]} -gt 0 ]] || return 0
  {
    echo ""
    echo "  ⚠  APPLIED WITH WARNINGS"
    printf '     %s\n' "${APPLY_WARNINGS[@]}"
  } >&2
}

# Whether there is a controlling terminal to write progress to.
#
# `[[ -w /dev/tty ]]` is the obvious test and the wrong one: it reads the device
# node's permission bits, which are writable whether or not this process has a
# terminal attached. So the guard passed and the very next redirect failed, and
# `theme apply` from cron, a script or an agent session printed
# "/dev/tty: No such device or address" and reported the background step failed.
# Opening it is the only thing that answers the question.
tty_writable() {
  { : >/dev/tty; } 2>/dev/null
}

# Whether Neovim could resolve this colorscheme by name.
#
# `:colorscheme <name>` needs a `colors/<name>.{lua,vim}` somewhere on the
# runtimepath, so that file is what gets looked for rather than asking a particular
# plugin manager where it keeps things — lazy.nvim installs under `nvim/lazy/`,
# vim.pack under `nvim/site/pack/`, and a migration between them must not silently
# turn this check into "always fine".
neovim_colorscheme_available() {
  local name="$1"
  local config_home="$USER_CONFIG_HOME"
  local data_home="${XDG_DATA_HOME:-$HOME/.local/share}"

  local candidate
  for candidate in "$config_home/nvim/colors/$name.lua" "$config_home/nvim/colors/$name.vim"; do
    if [[ -f "$candidate" ]]; then
      return 0
    fi
  done

  # One walk for both names, which ends at the first match. Hidden directories are
  # pruned because a plugin's .git can hold more of them than its code does. -L
  # follows a plugin that is a symlink to a working copy. The second find is for a
  # BSD find without -quit, which exits nonzero there and prints nothing.
  local walk=(-L "$data_home/nvim" -name '.?*' -prune -o
    "(" -path "*/colors/$name.lua" -o -path "*/colors/$name.vim" ")" -print)
  [[ -n "$(find "${walk[@]}" -quit 2>/dev/null || find "${walk[@]}" 2>/dev/null)" ]]
}

# Warn when Neovim cannot honour the theme being applied.
#
# A plugin theme names a colorscheme this tool does not ship. On a machine that
# never installed it — no network, a locked-down box, a plugin sync that has not
# run — the terminal changes colour and the editor does not, with nothing on screen
# saying so. That silence is the whole reason this exists; a fallback that nobody
# is told about is indistinguishable from the theme having applied.
#
# Only plugin themes are checked. A theme with no `plugin` is either generated here
# or built into Neovim (retrobox), and neither of those can be missing.
check_neovim_colorscheme() {
  local theme="$1"
  local theme_file="$THEMES_DIR/$theme/theme.yml"

  [[ -f "$theme_file" ]] || return 0
  command -v nvim &>/dev/null || return 0

  local plugin
  plugin=$(yq '.meta.plugin // ""' "$theme_file" 2>/dev/null)
  [[ -n "$plugin" ]] || return 0

  local colorscheme
  colorscheme=$(yq '.meta.neovim_colorscheme_name // ""' "$theme_file" 2>/dev/null)
  [[ -n "$colorscheme" ]] || return 0

  neovim_colorscheme_available "$colorscheme" && return 0

  # Named, not just announced: the fallback is only useful to someone who can
  # type it, and it is deliberately not the name the theme advertises. The name
  # is read off the file neovim.py generated, because colorscheme_name_for there
  # is what decides it.
  local generated=("$THEMES_DIR/$theme/neovim/colors/"*.lua)
  if [[ -f "${generated[0]:-}" ]]; then
    local fallback
    fallback=$(basename "${generated[0]}" .lua)
    apply_warn "Neovim colorscheme '$colorscheme' is not installed ($plugin) — falling back to '$fallback', generated from this palette rather than tuned by the theme's author."
  else
    apply_warn "Neovim colorscheme '$colorscheme' is not installed ($plugin) and this theme ships no generated fallback — the editor keeps its previous colours."
  fi
}

# Apply Ghostty theme
# Installs as themes/<id>.conf with themes/current.conf pointing at it
apply_ghostty() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/ghostty.conf" ]]; then
    return 1
  fi

  local ghostty_theme_dir="$USER_CONFIG_HOME/ghostty/themes"

  install_themed_artifact "$lib_path/ghostty.conf" "$ghostty_theme_dir" "$theme.conf" "current.conf" || return 1

  # Referenced from main ghostty config via: gtk-custom-css = themes/current.css
  if [[ -f "$lib_path/ghostty.css" ]]; then
    install_themed_artifact "$lib_path/ghostty.css" "$ghostty_theme_dir" "$theme.css" "current.css" || return 1
  fi

  return 0
}

# Apply Kitty theme (Arch)
apply_kitty() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/kitty.conf" ]]; then
    return 1
  fi

  local kitty_theme_dir="$USER_CONFIG_HOME/kitty/themes"

  # `current-theme.conf` is kitty's own convention — its theme kitten writes
  # exactly that path — so the pointer keeps kitty's spelling rather than ours.
  install_themed_artifact "$lib_path/kitty.conf" "$kitty_theme_dir" "$theme.conf" "current-theme.conf" || return 1

  # Kitty auto-reloads when config changes
  return 0
}

# Apply tmux theme
apply_tmux() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/tmux.conf" ]]; then
    return 1
  fi

  local tmux_theme_dir="$USER_CONFIG_HOME/tmux/themes"

  install_themed_artifact "$lib_path/tmux.conf" "$tmux_theme_dir" "$theme.conf" "current.conf" || return 1

  return 0
}

# Apply btop theme
apply_btop() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/btop.theme" ]]; then
    return 1
  fi

  local btop_theme_dir="$USER_CONFIG_HOME/btop/themes"

  install_themed_artifact "$lib_path/btop.theme" "$btop_theme_dir" "$theme.theme" "current.theme" || return 1

  # A btop that has never run has no config yet. One line is enough, because btop
  # fills in every default and writes the whole file back at exit.
  local btop_config="$USER_CONFIG_HOME/btop/btop.conf"
  if [[ -f "$btop_config" ]] && grep -q "^color_theme" "$btop_config"; then
    sed -i 's|^color_theme.*|color_theme = "current"|' "$btop_config"
  else
    echo 'color_theme = "current"' >>"$btop_config"
  fi

  return 0
}

# abtop's config.toml is expected to set theme = "current" already. It is often
# a symlink into a config repo, which a write here would dirty.
apply_abtop() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/abtop.theme" ]]; then
    return 1
  fi

  local abtop_theme_dir="$USER_CONFIG_HOME/abtop/themes"
  install_themed_artifact "$lib_path/abtop.theme" "$abtop_theme_dir" "$theme.theme" "current.theme"
}

# tui-theme/current.json is where gotermstyle's tuitheme looks unless
# THEME_TUI_FILE names another file, so no reader's config needs a line for it.
# The directory holds only theme files, so each theme sits beside the pointer
# rather than in a themes/.
apply_tui_theme() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/tui-theme.json" ]]; then
    return 1
  fi

  install_themed_artifact "$lib_path/tui-theme.json" "$USER_CONFIG_HOME/tui-theme" "$theme.json" "current.json"
}

# Apply SketchyBar colors (macOS). sketchybarrc and each plugin source the pointer.
apply_sketchybar() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/sketchybar-colors.sh" ]]; then
    return 1
  fi

  install_themed_artifact "$lib_path/sketchybar-colors.sh" "$USER_CONFIG_HOME/sketchybar/themes" "$theme.sh" "current.sh"
}

# Apply JankyBorders theme (macOS)
apply_borders() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/bordersrc" ]]; then
    return 1
  fi

  local borders_theme_dir="$USER_CONFIG_HOME/borders/themes"

  install_themed_artifact "$lib_path/bordersrc" "$borders_theme_dir" "$theme" "current" || return 1
  chmod +x "$borders_theme_dir/$theme"

  # Restart borders if running
  if pgrep -x "borders" &>/dev/null; then
    pkill -x "borders" 2>/dev/null || true
    sleep 0.5
    "$USER_CONFIG_HOME/borders/bordersrc" >/dev/null 2>&1 &
    disown
  fi

  return 0
}

# Apply yazi theme (all platforms)
# Uses flavor system: copies to ~/.config/yazi/flavors/current.yazi/flavor.toml
apply_yazi() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/flavor.toml" ]]; then
    return 1
  fi

  local yazi_dir="$USER_CONFIG_HOME/yazi"
  local flavors_dir="$yazi_dir/flavors"

  # A flavor is a directory rather than a file, so this is the one case
  # install_themed_artifact cannot serve.
  mkdir -p "$flavors_dir/$theme.yazi" || return 1
  cp "$lib_path/flavor.toml" "$flavors_dir/$theme.yazi/flavor.toml" || return 1

  [[ -L "$flavors_dir/current.yazi" ]] || rm -rf "$flavors_dir/current.yazi"
  ln -sfn "$theme.yazi" "$flavors_dir/current.yazi" || return 1

  # yazi names its flavor in theme.toml and *refuses to start* when the named one
  # is absent, so the pointer belongs to whoever knows a theme has been applied —
  # this tool — and not to a config repo that ships it unconditionally. A machine
  # with no theme.toml falls back to yazi's built-in theme and starts clean, which
  # is what makes a fresh install work.
  #
  # Never through a symlink: a theme.toml that is a link points into a config
  # repo that ships its own, and writing through it would dirty that repo. That
  # repo's file is left as it is.
  if [[ ! -L "$yazi_dir/theme.toml" ]]; then
    printf '[flavor]\ndark = "current"\nlight = "current"\n' >"$yazi_dir/theme.toml" || return 1
  fi

  return 0
}

# Apply Firefox-based browser theme (all platforms)
# Copies userChrome.css to detected browser profiles
apply_firefox_based() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/userChrome.css" ]]; then
    return 1
  fi

  # Source browser profiles discovery
  local browser_profiles_lib="$THEME_LIB_DIR/browser-profiles.sh"
  if [[ ! -f "$browser_profiles_lib" ]]; then
    return 1
  fi
  source "$browser_profiles_lib"

  local applied=0
  local row browser
  for row in "${FIREFOX_BASED_BROWSERS[@]}"; do
    browser="${row%%|*}"
    local profile
    if profile=$(find_browser_profile "$browser" 2>/dev/null); then
      local chrome_dir="$profile/chrome"
      mkdir -p "$chrome_dir"
      cp "$lib_path/userChrome.css" "$chrome_dir/userChrome.css"
      applied=$((applied + 1))
    fi
  done

  if [[ $applied -eq 0 ]]; then
    return "$APP_ABSENT"
  fi

  return 0
}

# Apply Vivaldi theme (macOS and Arch)
# Prints "at next launch" when Vivaldi is open, and nothing when installed.
apply_vivaldi() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/vivaldi.json" ]]; then
    return 1
  fi

  local dir
  dir=$(vivaldi_user_data_dir)
  [[ -f "$dir/Local State" ]] || return "$APP_ABSENT"

  if vivaldi_running_pid "$dir" >/dev/null; then
    vivaldi_stage_theme "$lib_path/vivaldi.json" || return 1
    vivaldi_waiter_running || start_detached "$THEME_LIB_DIR/vivaldi-install-after-exit.sh" "$dir"
    echo "at next launch"
    return 0
  fi

  vivaldi_install_theme "$dir" "$lib_path/vivaldi.json" || return 1
  rm -f "$VIVALDI_PENDING_THEME"
}

# Apply sioyek PDF viewer theme (all platforms)
# Splices a marker-delimited managed block into the user's prefs_user.config.
#
# Sioyek has no `include` directive (config.cpp deserializer is key=value only)
# and user_config_paths is a fixed per-platform list, so we have to write into
# the single prefs_user.config file directly. The managed-block pattern keeps
# user-added prefs (use_system_theme, startup_commands, etc.) outside the block
# untouched. Target path is the XDG location, which sioyek supports on both
# Linux and macOS (main.cpp:234-236 explicitly handcrafts an XDG path on mac).
apply_sioyek() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/sioyek.config" ]]; then
    return 1
  fi

  local sioyek_config_dir="$USER_CONFIG_HOME/sioyek"
  local target="$sioyek_config_dir/prefs_user.config"
  mkdir -p "$sioyek_config_dir"

  local block
  block=$(<"$lib_path/sioyek.config")

  if [[ ! -f "$target" ]]; then
    printf '%s\n' "$block" >"$target"
    return 0
  fi

  if grep -qxF "$SIOYEK_MANAGED_BLOCK_BEGIN" "$target"; then
    awk -v block="$block" \
      -v begin="$SIOYEK_MANAGED_BLOCK_BEGIN" -v end="$SIOYEK_MANAGED_BLOCK_END" '
      $0 == begin { print block; in_block=1; next }
      $0 == end && in_block { in_block=0; next }
      !in_block { print }
    ' "$target" >"$target.tmp" && mv "$target.tmp" "$target"
  else
    printf '\n%s\n' "$block" >>"$target"
  fi

  return 0
}

# Apply bat syntax highlighter theme (all platforms)
# Copies .tmTheme to bat themes dir and rebuilds cache
apply_bat() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/bat.tmTheme" ]]; then
    return 1
  fi

  if ! command -v bat &>/dev/null; then
    return "$APP_ABSENT"
  fi

  local bat_themes_dir="$USER_CONFIG_HOME/bat/themes"

  # bat registers a theme under its filename stem, and delta selects out of the
  # same cache by that stem — so `current.tmTheme` has to keep existing or delta
  # silently drops to its bundled default. The link satisfies that while the named
  # copy makes every applied theme selectable as `bat --theme=<id>`.
  install_themed_artifact "$lib_path/bat.tmTheme" "$bat_themes_dir" "$theme.tmTheme" "current.tmTheme" || return 1

  # Rebuild bat cache to register the updated theme. The link above is already
  # moved, so a failed build leaves bat and delta on the previous theme while
  # the tick below says bat applied — nothing else would show it.
  if ! bat cache --build >/dev/null 2>&1; then
    apply_warn "bat cache --build failed — bat and delta keep the previous theme until it succeeds. Run it by hand to see why."
  fi

  return 0
}

# Apply delta git pager theme (all platforms)
# Writes a git config fragment included from the user's gitconfig
apply_delta() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/delta.conf" ]]; then
    return 1
  fi

  # bat is a hard dependency, not a nicety: the generated fragment selects the
  # syntax theme by the name bat registers, and delta warns on every single diff
  # if that cache was never built. So delta without bat is a failure with a fix,
  # where delta alone missing is only an app this machine lacks.
  if ! command -v delta &>/dev/null; then
    return "$APP_ABSENT"
  fi
  if ! command -v bat &>/dev/null; then
    apply_warn "delta needs bat for its syntax theme. Install bat, then run: theme apply $theme"
    return 1
  fi

  local delta_config_dir="$USER_CONFIG_HOME/delta"

  install_themed_artifact "$lib_path/delta.conf" "$delta_config_dir" "$theme.gitconfig" "current.gitconfig" || return 1

  return 0
}

#==============================================================================
# OPACITY MANAGEMENT
#==============================================================================

# Opacity config directories (separate from main config, included via config-file directive)
GHOSTTY_OPACITY_DIR="$USER_CONFIG_HOME/ghostty/opacity"
GHOSTTY_OPACITY_FILE="$GHOSTTY_OPACITY_DIR/current.conf"
KITTY_OPACITY_DIR="$USER_CONFIG_HOME/kitty/opacity"
KITTY_OPACITY_FILE="$KITTY_OPACITY_DIR/current.conf"
WINDOWS_TERMINAL_OPACITY_FILE="$USER_CONFIG_HOME/windows-terminal/opacity.json"
TMUX_OPACITY_FILE="$USER_CONFIG_HOME/tmux/opacity.conf"
WAYBAR_OPACITY_DIR="$USER_CONFIG_HOME/waybar/opacity"
WAYBAR_OPACITY_FILE="$WAYBAR_OPACITY_DIR/current.css"

# Get current opacity from ghostty opacity config
get_ghostty_opacity() {
  if [[ -f "$GHOSTTY_OPACITY_FILE" ]]; then
    grep -E "^background-opacity\s*=" "$GHOSTTY_OPACITY_FILE" 2>/dev/null | sed 's/.*=\s*//' | tr -d ' ' || echo "1.0"
  else
    echo "1.0"
  fi
}

# Open windows keep their opacity until ghostty reloads. On macOS only a full restart applies it.
set_ghostty_opacity() {
  local opacity="$1"
  mkdir -p "$GHOSTTY_OPACITY_DIR"
  echo "background-opacity = $opacity" >"$GHOSTTY_OPACITY_FILE"
  reload_ghostty || true
}

# Get current opacity from kitty opacity config
get_kitty_opacity() {
  if [[ -f "$KITTY_OPACITY_FILE" ]]; then
    grep -E "^background_opacity\s+" "$KITTY_OPACITY_FILE" 2>/dev/null | awk '{print $2}' || echo "1.0"
  else
    echo "1.0"
  fi
}

# A reload applies it only where kitty.conf set dynamic_background_opacity before kitty started.
set_kitty_opacity() {
  local opacity="$1"
  mkdir -p "$KITTY_OPACITY_DIR"
  echo "background_opacity $opacity" >"$KITTY_OPACITY_FILE"
  reload_kitty || true
}

# Get current opacity from windows terminal opacity config
get_windows_terminal_opacity() {
  if [[ -f "$WINDOWS_TERMINAL_OPACITY_FILE" ]]; then
    local pct
    pct=$(jq -r '.opacity // 100' "$WINDOWS_TERMINAL_OPACITY_FILE" 2>/dev/null)
    awk "BEGIN {printf \"%.2f\", $pct / 100}"
  else
    echo "1.0"
  fi
}

# Set windows terminal opacity (stores as 0-100 integer)
set_windows_terminal_opacity() {
  local opacity="$1"
  local pct
  pct=$(awk "BEGIN {printf \"%.0f\", $opacity * 100}")
  mkdir -p "$(dirname "$WINDOWS_TERMINAL_OPACITY_FILE")"
  echo "{\"opacity\": $pct}" >"$WINDOWS_TERMINAL_OPACITY_FILE"

  _apply_windows_terminal_opacity "$pct"
}

# Every Windows profile's folder, where WSL mounts the C: drive.
WINDOWS_USERS_DIR="/mnt/c/Users"

# Globbed rather than asked of cmd.exe, which a systemd unit on WSL has no WSL_INTEROP to start.
# A non-elevated process cannot list another profile's folder, so only the user's own matches.
windows_terminal_settings_file() {
  local settings
  for settings in \
    "$WINDOWS_USERS_DIR"/*/AppData/Local/Packages/Microsoft.WindowsTerminal_8wekyb3d8bbwe/LocalState/settings.json \
    "$WINDOWS_USERS_DIR"/*/AppData/Local/Packages/Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe/LocalState/settings.json \
    "$WINDOWS_USERS_DIR"/*/AppData/Local/Microsoft/"Windows Terminal"/settings.json; do
    if [[ -w "$settings" ]]; then
      echo "$settings"
      return 0
    fi
  done
  return 1
}

# Apply opacity directly to Windows Terminal settings.json
_apply_windows_terminal_opacity() {
  local opacity_pct="$1"

  local wt_settings
  wt_settings=$(windows_terminal_settings_file) || return 1

  cp "$wt_settings" "${wt_settings}.backup"

  if [[ "$opacity_pct" == "100" ]]; then
    jq 'del(.profiles.defaults.opacity) | .profiles.list = [.profiles.list[] | del(.opacity)]' \
      "$wt_settings" >"${wt_settings}.tmp" && mv "${wt_settings}.tmp" "$wt_settings"
  else
    jq --argjson opacity "$opacity_pct" \
      '.profiles.defaults.opacity = $opacity | .profiles.list = [.profiles.list[] | .opacity = $opacity]' \
      "$wt_settings" >"${wt_settings}.tmp" && mv "${wt_settings}.tmp" "$wt_settings"
  fi
}

# Set tmux opacity (uses 'default' bg when < 1.0, otherwise uses theme bg)
set_tmux_opacity() {
  local opacity="$1"
  local tmux_dir
  tmux_dir="$(dirname "$TMUX_OPACITY_FILE")"
  mkdir -p "$tmux_dir"

  if awk "BEGIN {exit !($opacity < 1.0)}"; then
    # Transparent - use default background
    cat >"$TMUX_OPACITY_FILE" <<'EOF'
# Transparent background (inherits from terminal)
set -g window-style 'bg=default'
set -g window-active-style 'bg=default'
EOF
  else
    # Opaque - use theme background (empty file, theme controls bg)
    cat >"$TMUX_OPACITY_FILE" <<'EOF'
# Opaque background (uses theme colors)
# No overrides needed - theme controls background
EOF
  fi

  # Reload tmux if running
  if command -v tmux &>/dev/null && tmux list-sessions &>/dev/null; then
    tmux source-file "$TMUX_OPACITY_FILE" 2>/dev/null || true
  fi
}

# Get current opacity from waybar opacity config
get_waybar_opacity() {
  if [[ -f "$WAYBAR_OPACITY_FILE" ]]; then
    grep -E "^/\* opacity:" "$WAYBAR_OPACITY_FILE" 2>/dev/null | sed 's|.* opacity: \([0-9.]*\).*|\1|' || echo "1.0"
  else
    echo "1.0"
  fi
}

# Set waybar opacity
set_waybar_opacity() {
  local opacity="$1"
  mkdir -p "$WAYBAR_OPACITY_DIR"
  cat >"$WAYBAR_OPACITY_FILE" <<EOF
/* Waybar opacity - managed by theme tool */
/* opacity: $opacity */
@define-color waybar-bg alpha(@bg, $opacity);
EOF

  # Restarted rather than sent SIGUSR2, for the reason reload_waybar gives.
  reload_waybar || true
}

# Get current opacity (from first available terminal)
get_current_opacity() {
  local opacity

  if [[ -f "$GHOSTTY_OPACITY_FILE" ]]; then
    opacity=$(get_ghostty_opacity)
  elif [[ -f "$KITTY_OPACITY_FILE" ]]; then
    opacity=$(get_kitty_opacity)
  elif [[ -f "$WINDOWS_TERMINAL_OPACITY_FILE" ]]; then
    opacity=$(get_windows_terminal_opacity)
  else
    opacity="1.0"
  fi

  echo "$opacity"
}

# Prints a stored opacity fraction (0.85) on the 0-100 scale `opacity set`
# takes (85%), so every opacity command prints the value one way.
format_opacity_percent() {
  awk -v fraction="$1" 'BEGIN { printf "%d%%", int(fraction * 100 + 0.5) }'
}

# Change opacity by delta (e.g., 0.05 or -0.05)
change_opacity() {
  local delta="$1"
  local current
  current=$(get_current_opacity)

  # A step down stops at 0.5, and one from below that stays where it is. A value
  # under the floor was set on purpose, so no step may jump it to the floor.
  local new_opacity
  new_opacity=$(awk -v current="$current" -v delta="$delta" 'BEGIN {
    stepped = current + delta
    if (delta < 0 && stepped < 0.5) stepped = (current < 0.5) ? current : 0.5
    if (stepped > 1) stepped = 1
    printf "%.2f", stepped
  }')

  # Apply to all terminals and waybar
  local applied=()

  set_ghostty_opacity "$new_opacity" && applied+=("ghostty")
  set_kitty_opacity "$new_opacity" && applied+=("kitty")
  set_windows_terminal_opacity "$new_opacity" && applied+=("windows-terminal")
  set_tmux_opacity "$new_opacity" && applied+=("tmux")
  set_waybar_opacity "$new_opacity" && applied+=("waybar")

  echo "$(format_opacity_percent "$current") → $(format_opacity_percent "$new_opacity") (${applied[*]})"
}

# Set opacity to an absolute value (0-100). Returns 2, a usage error, for any
# other value.
set_opacity() {
  local value="$1"

  # Validate input is a number between 0 and 100
  if ! [[ "$value" =~ ^[0-9]+$ ]] || [[ "$value" -lt 0 ]] || [[ "$value" -gt 100 ]]; then
    echo "Error: opacity must be a number between 0 and 100" >&2
    return 2
  fi

  local current
  current=$(get_current_opacity)

  # Convert 0-100 to 0.00-1.00
  local new_opacity
  new_opacity=$(awk "BEGIN {printf \"%.2f\", $value / 100}")

  # Apply to all terminals and waybar
  local applied=()

  set_ghostty_opacity "$new_opacity" && applied+=("ghostty")
  set_kitty_opacity "$new_opacity" && applied+=("kitty")
  set_windows_terminal_opacity "$new_opacity" && applied+=("windows-terminal")
  set_tmux_opacity "$new_opacity" && applied+=("tmux")
  set_waybar_opacity "$new_opacity" && applied+=("waybar")

  echo "$(format_opacity_percent "$current") → $(format_opacity_percent "$new_opacity") (${applied[*]})"
}

# Background cache directory
BACKGROUND_CACHE_DIR="${BACKGROUND_CACHE_DIR:-$THEME_CACHE_HOME/backgrounds}"

# Where the wallpaper handed to the compositor is rendered. Regenerable and
# deleted a minute later — the timestamp in the name exists only to defeat
# macOS's wallpaper cache — so it is cache, not data. It stays out of the
# installed git checkout, where each render would be an untracked file in that
# checkout's `git status`.
BACKGROUND_RENDER_DIR="${BACKGROUND_RENDER_DIR:-$THEME_CACHE_HOME/current}"

# Background sources config file (path references, not copies)
BACKGROUND_SOURCES_FILE="${BACKGROUND_SOURCES_FILE:-$THEME_CONFIG_HOME/background-sources.conf}"

# Current background tracking - always in production so background actually changes
BACKGROUND_CURRENT_FILE="$THEME_LIVE_DIR/background-current"

# Which background types rotate, one per line. "all" enables every type and
# "none" turns backgrounds off, so an apply leaves the desktop picture alone.
BACKGROUND_MODE_FILE="${BACKGROUND_MODE_FILE:-$THEME_CONFIG_HOME/background-mode}"

# Default background resolution
BACKGROUND_WIDTH=3840
BACKGROUND_HEIGHT=2160

# All available generated styles (no source image needed)
BACKGROUND_GENERATED_STYLES=("plasma")

# Source-based transform types (need source images like recolor), as
# name|description rows. The mode list and its help both print from these rows.
BACKGROUND_SOURCE_TYPE_ROWS=(
  "recolor|Recolor images with gowall"
  "ascii|Convert images to ASCII art"
  "lowpoly|Convert images to low-poly triangles"
)
BACKGROUND_SOURCE_TYPES=("${BACKGROUND_SOURCE_TYPE_ROWS[@]%%|*}")

#==============================================================================
# BACKGROUND MODE MANAGEMENT
#==============================================================================

# Print every mode `theme background mode set` accepts, with what each does.
print_background_mode_choices() {
  local style row
  echo "Generated styles (no source image needed):"
  for style in "${BACKGROUND_GENERATED_STYLES[@]}"; do
    echo "  generated:$style"
  done
  echo ""
  echo "Source transforms (need source images):"
  for row in "${BACKGROUND_SOURCE_TYPE_ROWS[@]}"; do
    printf "  %-14s - %s\n" "${row%%|*}" "${row#*|}"
  done
  echo ""
  echo "Shortcuts:"
  echo "  generated      - All generated styles"
  echo "  all            - Everything (default)"
  echo "  none           - No background, where setting one fails (WSL) or you set your own"
}

# List all available background modes/styles
list_available_background_modes() {
  for style in "${BACKGROUND_GENERATED_STYLES[@]}"; do
    echo "generated:$style"
  done
  for type in "${BACKGROUND_SOURCE_TYPES[@]}"; do
    echo "$type"
  done
}

# Get current background mode settings
# Returns: list of enabled modes, one per line, or "all" if not set
get_background_mode() {
  if [[ ! -f "$BACKGROUND_MODE_FILE" ]]; then
    echo "all"
    return
  fi

  local content
  content=$(cat "$BACKGROUND_MODE_FILE")

  if [[ -z "$content" ]]; then
    echo "all"
    return
  fi

  echo "$content"
}

background_is_off() {
  [[ "$(get_background_mode)" == "none" ]]
}

# Set background mode to specific types
# Args: type1 [type2 ...]
# Special values: "all" enables everything, "none" turns backgrounds off
set_background_mode() {
  mkdir -p "$(dirname "$BACKGROUND_MODE_FILE")"

  if [[ "$1" == "all" || "$1" == "none" ]]; then
    echo "$1" >"$BACKGROUND_MODE_FILE"
    return
  fi

  : >"$BACKGROUND_MODE_FILE"
  for mode in "$@"; do
    echo "$mode" >>"$BACKGROUND_MODE_FILE"
  done
}

# Add a mode to current settings
add_background_mode() {
  local mode="$1"
  local current
  current=$(get_background_mode)

  if [[ "$current" == "all" ]]; then
    echo "Already set to 'all' - all modes enabled"
    return
  fi

  if [[ "$current" == "none" ]]; then
    echo "$mode" >"$BACKGROUND_MODE_FILE"
    echo "Added: $mode (backgrounds were off)"
    return
  fi

  if echo "$current" | grep -qxF "$mode"; then
    echo "Mode already enabled: $mode"
    return
  fi

  mkdir -p "$(dirname "$BACKGROUND_MODE_FILE")"
  echo "$mode" >>"$BACKGROUND_MODE_FILE"
  echo "Added: $mode"
}

# Remove a mode from current settings
remove_background_mode() {
  local mode="$1"
  local current
  current=$(get_background_mode)

  if [[ "$current" == "all" ]]; then
    # Switch from "all" to explicit list minus the removed mode
    : >"$BACKGROUND_MODE_FILE"
    while IFS= read -r available; do
      [[ "$available" != "$mode" ]] && echo "$available" >>"$BACKGROUND_MODE_FILE"
    done < <(list_available_background_modes)
    echo "Removed: $mode (expanded from 'all')"
    return
  fi

  if [[ "$current" == "none" ]]; then
    echo "Backgrounds are already off"
    return
  fi

  if ! echo "$current" | grep -qxF "$mode"; then
    echo "Mode not enabled: $mode"
    return
  fi

  { grep -vxF "$mode" "$BACKGROUND_MODE_FILE" || true; } >"${BACKGROUND_MODE_FILE}.tmp"
  mv "${BACKGROUND_MODE_FILE}.tmp" "$BACKGROUND_MODE_FILE"

  # An empty file reads as "all", so the last mode out would turn every type on.
  if ! grep -q '[^[:space:]]' "$BACKGROUND_MODE_FILE"; then
    echo "none" >"$BACKGROUND_MODE_FILE"
    echo "Removed: $mode (no modes left, so backgrounds are off)"
    return
  fi
  echo "Removed: $mode"
}

# Check if a background type is enabled by current mode
# Args: background_id (e.g., "generated:plasma" or "recolor:/path/to/file.jpg")
# Returns: 0 if enabled, 1 if not
is_background_type_enabled() {
  local background_id="$1"
  local current_mode
  current_mode=$(get_background_mode)

  if [[ "$current_mode" == "all" ]]; then
    return 0
  fi

  local bg_type="${background_id%%:*}"
  local bg_value="${background_id#*:}"

  if [[ "$bg_type" == "generated" ]]; then
    # Check exact match (generated:plasma) or category match (generated)
    if echo "$current_mode" | grep -qxF "generated:$bg_value"; then
      return 0
    fi
    if echo "$current_mode" | grep -qxF "generated"; then
      return 0
    fi
  else
    # Source-based types: recolor, ascii, lowpoly
    if echo "$current_mode" | grep -qxF "$bg_type"; then
      return 0
    fi
  fi

  return 1
}

# Check if a source-based type is enabled (recolor, ascii, lowpoly)
is_source_type_enabled() {
  local type="$1"
  local current_mode
  current_mode=$(get_background_mode)

  [[ "$current_mode" == "all" ]] && return 0
  echo "$current_mode" | grep -qxF "$type"
}

# Get list of enabled generated styles based on current mode
get_enabled_generated_styles() {
  local current_mode
  current_mode=$(get_background_mode)

  if [[ "$current_mode" == "all" ]]; then
    printf '%s\n' "${BACKGROUND_GENERATED_STYLES[@]}"
    return
  fi

  # Check for category "generated" (all generated styles)
  if echo "$current_mode" | grep -qxF "generated"; then
    printf '%s\n' "${BACKGROUND_GENERATED_STYLES[@]}"
    return
  fi

  # Check individual generated:style entries
  for style in "${BACKGROUND_GENERATED_STYLES[@]}"; do
    if echo "$current_mode" | grep -qxF "generated:$style"; then
      echo "$style"
    fi
  done
}

# Check if recolor mode is enabled
is_recolor_enabled() {
  local current_mode
  current_mode=$(get_background_mode)

  [[ "$current_mode" == "all" ]] && return 0
  echo "$current_mode" | grep -qxF "recolor"
}

#==============================================================================
# BACKGROUND SOURCE MANAGEMENT (path-based, no copying)
#==============================================================================

# Add a source path (file or directory) for background recoloring
# Stores path reference in background-sources.conf (no copying)
add_background_source() {
  local source_path="$1"

  if [[ ! -e "$source_path" ]]; then
    echo "Error: Path not found: $source_path" >&2
    return 1
  fi

  # Get absolute path
  local abs_path
  abs_path=$(cd "$(dirname "$source_path")" && pwd)/$(basename "$source_path")

  mkdir -p "$(dirname "$BACKGROUND_SOURCES_FILE")"

  if [[ -d "$abs_path" ]]; then
    # Directory source
    local prefix="dir:"
    local entry="${prefix}${abs_path}"

    # -x, so the match is the whole line. Without it this is a substring test:
    # adding ~/pics while ~/pics-old was already a source reported "already
    # added" and silently dropped the new directory.
    if [[ -f "$BACKGROUND_SOURCES_FILE" ]] && grep -qxF "$entry" "$BACKGROUND_SOURCES_FILE" 2>/dev/null; then
      echo "Directory already added: $abs_path"
      return 0
    fi

    # Count images in directory
    local count
    count=$(find "$abs_path" -type f \( -iname "*.jpg" -o -iname "*.jpeg" -o -iname "*.png" -o -iname "*.webp" \) 2>/dev/null | wc -l | xargs)

    echo "$entry" >>"$BACKGROUND_SOURCES_FILE"
    echo "Added directory: $abs_path ($count images)"
  else
    # Single file
    local mime
    mime=$(file --mime-type -b "$abs_path" 2>/dev/null || echo "")
    if [[ ! "$mime" =~ ^image/ ]]; then
      echo "Error: Not an image file: $abs_path" >&2
      return 1
    fi

    local entry="file:${abs_path}"

    # -x for the same reason as the directory branch above: one.png must not
    # match an already-listed one.png.bak.
    if [[ -f "$BACKGROUND_SOURCES_FILE" ]] && grep -qxF "$entry" "$BACKGROUND_SOURCES_FILE" 2>/dev/null; then
      echo "File already added: $abs_path"
      return 0
    fi

    echo "$entry" >>"$BACKGROUND_SOURCES_FILE"
    echo "Added file: $abs_path"
  fi
}

# List configured background sources (the config entries, not expanded images)
list_background_source_entries() {
  if [[ ! -f "$BACKGROUND_SOURCES_FILE" ]]; then
    return 0
  fi
  cat "$BACKGROUND_SOURCES_FILE"
}

# Expand all sources to actual image files (scans directories at runtime)
get_all_background_images() {
  if [[ ! -f "$BACKGROUND_SOURCES_FILE" ]]; then
    return 0
  fi

  while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    [[ "$entry" =~ ^# ]] && continue

    local type="${entry%%:*}"
    local path="${entry#*:}"

    case "$type" in
      file)
        if [[ -f "$path" ]] && [[ -r "$path" ]]; then
          echo "$path"
        fi
        ;;
      dir)
        if [[ -d "$path" ]]; then
          find "$path" -type f \( -iname "*.jpg" -o -iname "*.jpeg" -o -iname "*.png" -o -iname "*.webp" \) 2>/dev/null
        fi
        ;;
    esac
  done <"$BACKGROUND_SOURCES_FILE"
}

# Remove a background source entry
remove_background_source() {
  local input="$1"

  if [[ ! -f "$BACKGROUND_SOURCES_FILE" ]]; then
    echo "Error: No sources configured" >&2
    return 1
  fi

  # A full entry removes exactly that line. Anything else falls through to the
  # fragment match below, which is deliberately loose — but only once the exact
  # reading has been ruled out, so removing "dir:~/pics" cannot also take
  # "dir:~/pics-old" with it.
  if grep -qxF "$input" "$BACKGROUND_SOURCES_FILE" 2>/dev/null; then
    { grep -vxF "$input" "$BACKGROUND_SOURCES_FILE" || true; } >"${BACKGROUND_SOURCES_FILE}.tmp"
    mv "${BACKGROUND_SOURCES_FILE}.tmp" "$BACKGROUND_SOURCES_FILE"
    echo "Removed: $input"
    return 0
  fi

  # Try matching path without prefix
  local match
  match=$(grep -E "(file:|dir:).*${input}" "$BACKGROUND_SOURCES_FILE" 2>/dev/null | head -1 || true)
  if [[ -n "$match" ]]; then
    { grep -vF "$match" "$BACKGROUND_SOURCES_FILE" || true; } >"${BACKGROUND_SOURCES_FILE}.tmp"
    mv "${BACKGROUND_SOURCES_FILE}.tmp" "$BACKGROUND_SOURCES_FILE"
    echo "Removed: $match"
    return 0
  fi

  echo "Error: Source not found: $input" >&2
  return 1
}

# Verify all source paths exist and are readable
verify_background_sources() {
  if [[ ! -f "$BACKGROUND_SOURCES_FILE" ]]; then
    echo "No sources configured."
    return 0
  fi

  local valid=0
  local broken=0

  while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    [[ "$entry" =~ ^# ]] && continue

    local type="${entry%%:*}"
    local path="${entry#*:}"

    case "$type" in
      file)
        if [[ -f "$path" ]] && [[ -r "$path" ]]; then
          echo "  ✓ $entry"
          valid=$((valid + 1))
        else
          echo "  ✗ $entry (missing or unreadable)"
          broken=$((broken + 1))
        fi
        ;;
      dir)
        if [[ -d "$path" ]]; then
          local count
          count=$(find "$path" -type f \( -iname "*.jpg" -o -iname "*.jpeg" -o -iname "*.png" -o -iname "*.webp" \) 2>/dev/null | wc -l | xargs)
          echo "  ✓ $entry ($count images)"
          valid=$((valid + 1))
        else
          echo "  ✗ $entry (directory not found)"
          broken=$((broken + 1))
        fi
        ;;
      *)
        echo "  ? $entry (unknown type)"
        broken=$((broken + 1))
        ;;
    esac
  done <"$BACKGROUND_SOURCES_FILE"

  echo ""
  echo "Valid: $valid, Broken: $broken"
  [[ $broken -eq 0 ]]
}

# Remove broken source entries
clean_background_sources() {
  if [[ ! -f "$BACKGROUND_SOURCES_FILE" ]]; then
    echo "No sources configured."
    return 0
  fi

  local cleaned=0
  local temp_file="${BACKGROUND_SOURCES_FILE}.tmp"
  : >"$temp_file"

  while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    [[ "$entry" =~ ^# ]] && {
      echo "$entry" >>"$temp_file"
      continue
    }

    local type="${entry%%:*}"
    local path="${entry#*:}"
    local keep=true

    case "$type" in
      file)
        if [[ ! -f "$path" ]] || [[ ! -r "$path" ]]; then
          echo "Removing: $entry (file missing)"
          keep=false
          cleaned=$((cleaned + 1))
        fi
        ;;
      dir)
        if [[ ! -d "$path" ]]; then
          echo "Removing: $entry (directory missing)"
          keep=false
          cleaned=$((cleaned + 1))
        fi
        ;;
    esac

    [[ "$keep" == "true" ]] && echo "$entry" >>"$temp_file"
  done <"$BACKGROUND_SOURCES_FILE"

  mv "$temp_file" "$BACKGROUND_SOURCES_FILE"
  echo ""
  echo "Cleaned $cleaned broken entries."
}

# Get a random source image (scans directories at runtime)
get_random_background_source() {
  local images=()

  while IFS= read -r img; do
    [[ -n "$img" ]] && images+=("$img")
  done < <(get_all_background_images)

  if [[ ${#images[@]} -eq 0 ]]; then
    return 1
  fi

  echo "${images[$((RANDOM % ${#images[@]}))]}"
}

# Get current background info
get_current_background() {
  if [[ -f "$BACKGROUND_CURRENT_FILE" ]]; then
    cat "$BACKGROUND_CURRENT_FILE"
  fi
}

# Set current background
set_current_background() {
  local background_id="$1"
  mkdir -p "$(dirname "$BACKGROUND_CURRENT_FILE")"
  echo "$background_id" >"$BACKGROUND_CURRENT_FILE"
}

# Set desktop wallpaper (platform-specific dispatcher)
set_desktop_wallpaper() {
  local background_file="$1"
  local platform
  platform=$(detect_platform)

  case "$platform" in
    macos)
      set_desktop_wallpaper_macos "$background_file"
      ;;
    arch)
      set_desktop_wallpaper_hyprland "$background_file"
      ;;
    wsl)
      set_desktop_wallpaper_wsl "$background_file"
      ;;
    *)
      echo "Warning: Background not supported on platform: $platform" >&2
      return 1
      ;;
  esac
}

# macOS: Set wallpaper via Finder AppleScript
set_desktop_wallpaper_macos() {
  local background_file="$1"

  # Over ssh there is no reachable GUI session, so the Finder AppleScript blocks
  # forever — there is no desktop to set from a remote shell. Skip it. Use :- so
  # this is safe under `set -u` when SSH_CONNECTION is unset (the local case).
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    return 0
  fi

  # Even locally the call can hang on a first-run macOS automation-permission
  # prompt (Terminal controlling Finder). Cap it with a timeout so a theme apply
  # or `theme random` always completes; the wallpaper simply stays unchanged until
  # permission is granted in System Settings > Privacy & Security > Automation.
  if ! timeout 10 osascript -e "tell application \"Finder\" to set desktop picture to POSIX file \"$background_file\"" 2>/dev/null; then
    echo "Warning: could not set wallpaper (grant your terminal Automation access to Finder to enable it)" >&2
    return 1
  fi
}

# Arch/Hyprland: Set wallpaper via hyprpaper IPC
set_desktop_wallpaper_hyprland() {
  local background_file="$1"

  if ! pgrep -x hyprpaper &>/dev/null; then
    echo "Warning: hyprpaper not running" >&2
    return 1
  fi

  # Set wallpaper via IPC (hyprpaper 0.8+ only supports 'wallpaper' request)
  # Format: [monitor],[path],[fit_mode] - empty monitor = all monitors
  hyprctl hyprpaper wallpaper ",$background_file" 2>/dev/null || return 1

  # A stable copy, which a hyprpaper.conf can name as its wallpaper so a
  # restarted hyprpaper comes back on the current background.
  local stable_path="$THEME_LIVE_DIR/background.png"
  mkdir -p "$THEME_LIVE_DIR"
  cp "$background_file" "$stable_path" 2>/dev/null || true
}

# WSL: Set Windows wallpaper via PowerShell (experimental, may fail on restricted systems)
set_desktop_wallpaper_wsl() {
  local background_file="$1"

  # Get Windows username (may differ from Linux username)
  local win_user
  # shellcheck disable=SC2016  # $env:USERNAME is a PowerShell variable, not shell
  win_user=$(powershell.exe -NoProfile -Command 'Write-Host -NoNewline $env:USERNAME' 2>/dev/null | tr -d '\r')

  if [[ -z "$win_user" ]]; then
    echo "Warning: Could not determine Windows username" >&2
    return 1
  fi

  # Copy to Windows-accessible location
  local win_dir="/mnt/c/Users/$win_user/Pictures/theme"
  mkdir -p "$win_dir" 2>/dev/null || {
    echo "Warning: Could not create Windows directory: $win_dir" >&2
    return 1
  }

  local win_file="$win_dir/background.png"
  cp "$background_file" "$win_file" 2>/dev/null || {
    echo "Warning: Could not copy background to Windows path" >&2
    return 1
  }

  # Convert to Windows path format
  local win_path="C:\\Users\\$win_user\\Pictures\\theme\\background.png"

  # Set via PowerShell using SystemParametersInfo
  powershell.exe -NoProfile -Command "
    Add-Type -TypeDefinition '
    using System.Runtime.InteropServices;
    public class Wallpaper {
      public const int SPI_SETDESKWALLPAPER = 0x0014;
      public const int SPIF_UPDATEINIFILE = 0x01;
      public const int SPIF_SENDCHANGE = 0x02;
      [DllImport(\"user32.dll\", CharSet=CharSet.Auto)]
      static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
      public static void Set(string path) {
        SystemParametersInfo(SPI_SETDESKWALLPAPER, 0, path, SPIF_UPDATEINIFILE | SPIF_SENDCHANGE);
      }
    }';
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name WallpaperStyle -Value '10'
    Set-ItemProperty -Path 'HKCU:\Control Panel\Desktop' -Name TileWallpaper -Value '0'
    [Wallpaper]::Set('$win_path')
  " 2>/dev/null || {
    echo "Warning: PowerShell wallpaper command failed (may be restricted)" >&2
    return 1
  }
}

# Apply background
# Returns: background_id (e.g., "generated:plasma" or "recolor:/path/to/image.jpg")
# Render one background. Every mode maps to generators/background-<mode>.sh;
# the only difference is that a generated style is drawn from the palette alone
# and takes a target size, while a source type transforms an image it is handed.
# Args: theme.yml, theme_id, bg_type, bg_value, output_file
render_background() {
  local theme_yml="$1" theme_id="$2" bg_type="$3" bg_value="$4" output_file="$5"
  local generators_dir
  generators_dir="$(dirname "${BASH_SOURCE[0]}")/generators"

  if [[ "$bg_type" == "generated" ]]; then
    # Full-resolution renders are slow, so `theme background pre-generate` fills a
    # cache and apply copies from it; a miss falls through to rendering on the spot.
    local cache_file="$BACKGROUND_CACHE_DIR/$theme_id/${bg_value}.png"
    if [[ -f "$cache_file" ]]; then
      cp "$cache_file" "$output_file"
      return 0
    fi
    local generator="$generators_dir/background-${bg_value}.sh"
    [[ -f "$generator" ]] || {
      echo "Error: no generator for style: $bg_value" >&2
      return 1
    }
    _run_background_generator "$generator" "$theme_yml" "$output_file" "$BACKGROUND_WIDTH" "$BACKGROUND_HEIGHT"
    return $?
  fi

  local generator="$generators_dir/background-${bg_type}.sh"
  [[ -f "$generator" ]] || {
    echo "Error: unknown background type: $bg_type" >&2
    return 1
  }
  _run_background_generator "$generator" "$theme_yml" "$bg_value" "$output_file"
}

# Runs a background generator silently unless it fails. A generator's last
# lines on stderr are the ones naming what went wrong (a missing binary, a
# rejected image), so those reach stderr on failure and nothing else does.
_run_background_generator() {
  local err
  err=$(bash "$@" 2>&1 >/dev/null) && return 0
  printf '%s\n' "$err" | tail -n 2 >&2
  return 1
}

apply_background() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/theme.yml" ]]; then
    return 1
  fi

  local background_dir="$BACKGROUND_RENDER_DIR"
  mkdir -p "$background_dir"

  # Use unique filename to bypass macOS background cache
  local timestamp
  timestamp=$(date +%s)
  local background_file="$background_dir/background-${timestamp}.png"

  # Clean up old background files
  find "$background_dir" -name 'background-*.png' -mmin +1 -delete 2>/dev/null || true

  # Build list of available backgrounds based on mode settings
  local available=()

  # Add enabled generated styles
  while IFS= read -r style; do
    [[ -n "$style" ]] && available+=("generated:$style")
  done < <(get_enabled_generated_styles)

  # Add source-based types if enabled and source images exist
  for source_type in "${BACKGROUND_SOURCE_TYPES[@]}"; do
    if is_source_type_enabled "$source_type"; then
      while IFS= read -r img; do
        [[ -n "$img" ]] && available+=("${source_type}:$img")
      done < <(get_all_background_images)
    fi
  done

  if [[ ${#available[@]} -eq 0 ]]; then
    echo "Error: No backgrounds available (check mode settings)" >&2
    return 1
  fi

  # Pick random from available
  local selected="${available[$((RANDOM % ${#available[@]}))]}"
  local bg_type="${selected%%:*}"
  local bg_value="${selected#*:}"
  local background_id="$selected"

  # Progress to the terminal (this function's stdout is captured by the caller).
  # A cache hit copies in ~0s; an on-the-fly render at 4K can take a while, so the
  # live style name + elapsed time make it obvious the apply is working, not hung.
  local gen_start=$SECONDS
  if tty_writable; then
    printf '  Background: %s (%s) ... ' "$bg_value" "$bg_type" >/dev/tty
  fi

  render_background "$lib_path/theme.yml" "$theme" "$bg_type" "$bg_value" "$background_file" || return 1

  if tty_writable; then
    printf 'done (%ds)\n' "$((SECONDS - gen_start))" >/dev/tty
  fi

  # Set as desktop background (platform-specific)
  set_desktop_wallpaper "$background_file" || return 1

  # Track current background
  set_current_background "$background_id"

  # Output the selected style for status display
  if [[ "$bg_type" == "generated" ]]; then
    echo "$bg_value"
  else
    echo "$bg_type ($(basename "$bg_value"))"
  fi
  return 0
}

# Rotate background without changing theme
# Selects a different background than current, applies it
# Args: [rejected_list] [weights_json]
#   rejected_list: newline-separated list of rejected background IDs
#   weights_json: JSON object mapping background ID to weight (default 1.0)
rotate_background() {
  local rejected_list="${1:-}"
  local weights_json="${2:-}"

  local theme
  theme=$(get_current_theme)

  if [[ -z "$theme" ]]; then
    echo "Error: No theme currently applied" >&2
    return 1
  fi

  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/theme.yml" ]]; then
    echo "Error: Theme not found: $theme" >&2
    return 1
  fi

  local background_dir="$BACKGROUND_RENDER_DIR"
  mkdir -p "$background_dir"

  local timestamp
  timestamp=$(date +%s)
  local background_file="$background_dir/background-${timestamp}.png"

  find "$background_dir" -name 'background-*.png' -mmin +1 -delete 2>/dev/null || true

  # Build list of available backgrounds, excluding current and rejected
  local current_background
  current_background=$(get_current_background)

  # Convert rejected list to associative array for O(1) lookup
  declare -A rejected_map
  if [[ -n "$rejected_list" ]]; then
    while IFS= read -r bg; do
      [[ -n "$bg" ]] && rejected_map["$bg"]=1
    done <<<"$rejected_list"
  fi

  local available=()

  # Add enabled generated styles (respects mode setting)
  while IFS= read -r style; do
    [[ -z "$style" ]] && continue
    local bg_id="generated:$style"
    # Skip current and rejected
    [[ "$bg_id" == "$current_background" ]] && continue
    [[ -n "${rejected_map[$bg_id]:-}" ]] && continue
    available+=("$bg_id")
  done < <(get_enabled_generated_styles)

  # Add source-based types if enabled and source images exist
  for source_type in "${BACKGROUND_SOURCE_TYPES[@]}"; do
    if is_source_type_enabled "$source_type"; then
      while IFS= read -r img; do
        [[ -z "$img" ]] && continue
        local bg_id="${source_type}:$img"
        [[ "$bg_id" == "$current_background" ]] && continue
        [[ -n "${rejected_map[$bg_id]:-}" ]] && continue
        available+=("$bg_id")
      done < <(get_all_background_images)
    fi
  done

  if [[ ${#available[@]} -eq 0 ]]; then
    echo "Error: No alternative backgrounds available" >&2
    return 1
  fi

  # One jq for the whole list. A lookup per background costs a process per
  # image, and a configured source directory is mostly images.
  local weights_arg="${weights_json:-}"
  [[ -z "$weights_arg" ]] && weights_arg='{}'

  local selected
  selected=$(printf '%s\n' "${available[@]}" \
    | jq -R -s -r --argjson weights "$weights_arg" '
      split("\n") | map(select(length > 0)) | .[] | "\(.)\t\($weights[.] // 1)"
    ' | weighted_random_choice)

  # Fallback if something went wrong with weighting
  [[ -z "$selected" ]] && selected="${available[0]}"

  local bg_type="${selected%%:*}"
  local bg_value="${selected#*:}"

  render_background "$lib_path/theme.yml" "$theme" "$bg_type" "$bg_value" "$background_file" || return 1

  set_desktop_wallpaper "$background_file" || return 1

  set_current_background "$selected"

  # Output for display
  if [[ "$bg_type" == "generated" ]]; then
    echo "$bg_value"
  else
    echo "$bg_type ($(basename "$bg_value"))"
  fi
  return 0
}

# Apply Hyprland theme (Arch)
apply_hyprland() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/hyprland.lua" ]]; then
    return 1
  fi

  local hypr_theme_dir="$USER_CONFIG_HOME/hypr/themes"

  install_themed_artifact "$lib_path/hyprland.lua" "$hypr_theme_dir" "$theme.lua" "current.lua" || return 1

  return 0
}

# Apply waybar theme (Arch)
apply_waybar() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/waybar.css" ]]; then
    return 1
  fi

  local waybar_theme_dir="$USER_CONFIG_HOME/waybar/themes"

  install_themed_artifact "$lib_path/waybar.css" "$waybar_theme_dir" "$theme.css" "current.css" || return 1

  return 0
}

# Apply hyprlock theme (Arch)
apply_hyprlock() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/hyprlock.conf" ]]; then
    return 1
  fi

  local hyprlock_theme_dir="$USER_CONFIG_HOME/hypr/themes"

  # Suffixed, because hyprland and hyprlock share one themes directory and a bare
  # `<id>.conf` would collide with the window manager's.
  install_themed_artifact "$lib_path/hyprlock.conf" "$hyprlock_theme_dir" "$theme-hyprlock.conf" "hyprlock.conf" || return 1

  return 0
}

# Apply dunst theme (Arch)
# Uses drop-in directory: ~/.config/dunst/dunstrc.d/99-theme.conf
apply_dunst() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/dunst.conf" ]]; then
    return 1
  fi

  local dunst_dropin_dir="$USER_CONFIG_HOME/dunst/dunstrc.d"
  mkdir -p "$dunst_dropin_dir"

  cp "$lib_path/dunst.conf" "$dunst_dropin_dir/99-theme.conf"

  return 0
}

# Apply mako theme (Arch). mako reads it once the user's own config includes
# the pointer.
apply_mako() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/mako.conf" ]]; then
    return 1
  fi

  install_themed_artifact "$lib_path/mako.conf" "$USER_CONFIG_HOME/mako/themes" "$theme.conf" "current.conf"
}

# Apply rofi theme (Arch)
apply_rofi() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/rofi.rasi" ]]; then
    return 1
  fi

  local rofi_theme_dir="$USER_CONFIG_HOME/rofi/themes"

  install_themed_artifact "$lib_path/rofi.rasi" "$rofi_theme_dir" "$theme.rasi" "current.rasi" || return 1

  return 0
}

# Apply Windows Terminal theme (WSL)
apply_windows_terminal() {
  local theme="$1"
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]] || [[ ! -f "$lib_path/windows-terminal.json" ]]; then
    return 1
  fi

  local wt_settings
  wt_settings=$(windows_terminal_settings_file) || return 1

  # Read theme JSON and merge into settings
  local theme_json
  theme_json=$(cat "$lib_path/windows-terminal.json")
  local theme_name
  theme_name=$(echo "$theme_json" | jq -r '.name')

  # Backup settings
  cp "$wt_settings" "${wt_settings}.backup"

  # Remove existing scheme with same name and add new one
  jq --argjson scheme "$theme_json" \
    '.schemes = [.schemes[] | select(.name != $scheme.name)] + [$scheme]' \
    "$wt_settings" >"${wt_settings}.tmp" && mv "${wt_settings}.tmp" "$wt_settings"

  # Set as active colorScheme for defaults AND all profiles
  jq --arg theme "$theme_name" '
    .profiles.defaults.colorScheme = $theme |
    .profiles.list = [.profiles.list[] | .colorScheme = $theme]
  ' "$wt_settings" >"${wt_settings}.tmp" && mv "${wt_settings}.tmp" "$wt_settings"

  # Also apply opacity if configured (to all profiles)
  if [[ -f "$WINDOWS_TERMINAL_OPACITY_FILE" ]]; then
    local opacity_pct
    opacity_pct=$(jq -r '.opacity // 100' "$WINDOWS_TERMINAL_OPACITY_FILE" 2>/dev/null)
    if [[ -n "$opacity_pct" ]] && [[ "$opacity_pct" != "100" ]]; then
      jq --argjson opacity "$opacity_pct" '
        .profiles.defaults.opacity = $opacity |
        .profiles.list = [.profiles.list[] | .opacity = $opacity]
      ' "$wt_settings" >"${wt_settings}.tmp" && mv "${wt_settings}.tmp" "$wt_settings"
    fi
  fi

  return 0
}

#==============================================================================
# MAIN APPLY FUNCTION
#==============================================================================

# An apply function returns this when the app it themes is not on this machine.
# The step is skipped either way, and the line then says why rather than "error".
APP_ABSENT=2

# Usage: _print_app_status <app> <exit status of its apply function>
_print_app_status() {
  local app="$1" status="$2"
  if ((status == 0)); then
    echo "  ✓ $app" >&2
  elif ((status == APP_ABSENT)); then
    echo "  - $app (not installed here)" >&2
  else
    echo "  ✗ $app (error)" >&2
  fi
}

# _apply_step and _apply_vivaldi_step run inside apply_theme_to_apps and record
# their outcome in its applied and skipped arrays, which bash's dynamic scope
# makes theirs.

# Usage: _apply_step <theme> <name> <apply function>
_apply_step() {
  local theme="$1" name="$2" apply_function="$3" status=0
  "$apply_function" "$theme" 2>/dev/null || status=$?
  if ((status == 0)); then
    applied+=("$name")
  else
    skipped+=("$name")
  fi
  _print_app_status "$name" "$status"
}

# Sets the wallpaper on the platforms that have one to set. Leaves its id in
# apply_theme's background_id, through the same dynamic scope.
_apply_background_step() {
  local theme="$1"
  local platform
  platform=$(detect_platform)
  [[ "$platform" == "macos" || "$platform" == "arch" || "$platform" == "wsl" ]] || return 0

  if background_is_off; then
    echo "  - background (skipped: background mode is none)" >&2
    return 0
  fi
  # stderr goes to a file rather than /dev/null so a failure can say why. The
  # style name is this call's stdout, so the reason cannot share it.
  local background_style background_error reason
  background_error=$(mktemp)
  if background_style=$(apply_background "$theme" 2>"$background_error"); then
    _print_app_status "background ($background_style)" 0
    background_id=$(get_current_background)
  else
    _print_app_status "background" 1
    reason=$(paste -sd ' ' "$background_error")
    apply_warn "Background not changed: ${reason:-no reason given}"
  fi
  rm -f "$background_error"
}

_apply_vivaldi_step() {
  local theme="$1"
  local vivaldi_stranded
  if vivaldi_stranded=$(vivaldi_stranded_theme); then
    apply_warn "Vivaldi never got $vivaldi_stranded: it was still open when its waiter stopped. This apply replaces it."
  fi
  local vivaldi_status status=0
  vivaldi_status=$(apply_vivaldi "$theme" 2>/dev/null) || status=$?
  if ((status == 0)); then
    applied+=("vivaldi")
    _print_app_status "vivaldi${vivaldi_status:+ ($vivaldi_status)}" 0
  else
    skipped+=("vivaldi")
    _print_app_status "vivaldi" "$status"
  fi
}

# Apply theme to all available apps on current platform, one THEME_APPLY_STEPS
# row at a time. Prints an APPLIED: row, a SKIPPED: row, and a WARNING: row per
# warning. apply_theme reads them from a command substitution, a subshell whose
# APPLY_WARNINGS it never sees.
apply_theme_to_apps() {
  local theme="$1"
  local platform
  platform=$(detect_platform)

  local applied=()
  local skipped=()

  APPLY_WARNINGS=()

  # Check if theme exists in library
  local lib_path
  lib_path=$(get_library_path "$theme")

  if [[ -z "$lib_path" ]]; then
    echo "Warning: Theme '$theme' not in library, limited app support" >&2
  fi

  local step name platforms
  for step in "${THEME_APPLY_STEPS[@]}"; do
    name="${step%%:*}"
    platforms=",${step#*:},"
    [[ "$platforms" == ",all," || "$platforms" == *",$platform,"* ]] || continue
    case "$name" in
      vivaldi) _apply_vivaldi_step "$theme" ;;
      # One userChrome.css covers every Firefox-based browser.
      browsers) _apply_step "$theme" browsers apply_firefox_based ;;
      *) _apply_step "$theme" "$name" "apply_${name//-/_}" ;;
    esac
  done

  check_neovim_colorscheme "$theme"

  # Record current theme
  set_current_theme "$theme"

  # Return results
  echo "APPLIED:${applied[*]:-none}"
  echo "SKIPPED:${skipped[*]:-none}"
  if [[ ${#APPLY_WARNINGS[@]} -gt 0 ]]; then
    printf 'WARNING:%s\n' "${APPLY_WARNINGS[@]}"
  fi
}

#==============================================================================
# UTILITY FUNCTIONS
#==============================================================================

# Reads "<name>\t<weight>" lines on stdin and prints one name, chosen with
# probability proportional to its weight. Returns 1 on empty input.
#
# One awk over the whole list, seeded from $RANDOM. awk's bare srand() takes the
# clock in whole seconds, so two picks inside the same second return the same
# name — which a rotation driven by a keybinding hits routinely.
weighted_random_choice() {
  awk -F'\t' -v seed="${RANDOM}$$" '
    {
      name[NR] = $1
      weight[NR] = $2 + 0
      total += weight[NR]
    }
    END {
      if (NR == 0 || total <= 0) exit 1
      srand(seed)
      target = rand() * total
      for (i = 1; i <= NR; i++) {
        cumulative += weight[i]
        if (target <= cumulative) {
          print name[i]
          exit 0
        }
      }
      print name[NR]
    }
  '
}

format_duration() {
  local seconds="$1"

  if [[ "$seconds" -lt 60 ]]; then
    echo "${seconds}s"
  elif [[ "$seconds" -lt 3600 ]]; then
    local mins=$((seconds / 60))
    echo "${mins}m"
  elif [[ "$seconds" -lt 86400 ]]; then
    local hours=$((seconds / 3600))
    local mins=$(((seconds % 3600) / 60))
    if [[ "$mins" -gt 0 ]]; then
      echo "${hours}h ${mins}m"
    else
      echo "${hours}h"
    fi
  else
    local days=$((seconds / 86400))
    local hours=$(((seconds % 86400) / 3600))
    if [[ "$hours" -gt 0 ]]; then
      echo "${days}d ${hours}h"
    else
      echo "${days}d"
    fi
  fi
}

# Format an elapsed number of seconds as a coarse "ago" string for recency.
format_relative() {
  local seconds="$1"

  if [[ "$seconds" -lt 3600 ]]; then
    echo "just now"
  elif [[ "$seconds" -lt 86400 ]]; then
    echo "$((seconds / 3600))h ago"
  else
    echo "$((seconds / 86400))d ago"
  fi
}

reload_tmux() {
  if command -v tmux &>/dev/null && tmux list-sessions &>/dev/null 2>&1; then
    tmux source-file ~/.config/tmux/tmux.conf 2>/dev/null || true
    return 0
  fi
  return 1
}

# SIGUSR2 terminates a process with no handler for it. On Linux each process's
# caught-signal mask (bit 11 is SIGUSR2) says whether it has one. Elsewhere the
# binary on PATH is asked instead, through the check named by $2, given $1.
_signal_reload() {
  local name="$1" binary_handles_usr2="$2"
  local pids pid mask
  pids=$(pgrep -x "$name") || return 1

  if [[ ! -d /proc/self ]]; then
    "$binary_handles_usr2" "$name" || return 1
    pkill -USR2 -x "$name" 2>/dev/null || true
    return 0
  fi

  for pid in $pids; do
    mask=$(awk '/^SigCgt:/ { print $2 }' "/proc/$pid/status" 2>/dev/null) || continue
    if [[ -n "$mask" ]] && (((16#$mask >> 11) & 1)); then
      kill -USR2 "$pid" 2>/dev/null || true
    fi
  done
}

# btop reloads its config and theme on SIGUSR2 from 1.3.1. Compared by hand
# because BSD sort, the one this fallback runs against, has no -V.
_btop_handles_usr2() {
  local version major minor patch
  version=$(btop --version 2>/dev/null | grep -m1 -oE '[0-9]+\.[0-9]+\.[0-9]+') || return 1
  IFS=. read -r major minor patch <<<"$version"
  ((major > 1 || (major == 1 && (minor > 3 || (minor == 3 && patch >= 1)))))
}

# Only abtop's -fork builds reload their theme on SIGUSR2.
_abtop_handles_usr2() {
  [[ "$(abtop --version 2>/dev/null)" == *-fork* ]]
}

reload_btop() { _signal_reload btop _btop_handles_usr2; }
reload_abtop() { _signal_reload abtop _abtop_handles_usr2; }

# The programs that read tui-theme/current.json through gotermstyle, by process
# name.
TUI_THEME_READERS=(fleet slate psyche projects prs read-markdown)

# The Go runtime catches SIGUSR2 and ignores it in a program that never asked
# for it, so an older build, a CLI run and a daemon all survive the signal. A
# same-named program in another language may not, so off Linux the binary on
# PATH has to carry Go's build-info marker.
_go_binary_on_path() {
  local binary
  binary=$(command -v "$1") || return 1
  LC_ALL=C grep -qa 'Go buildinf:' "$binary"
}

reload_tui_theme() {
  local reader
  for reader in "${TUI_THEME_READERS[@]}"; do
    _signal_reload "$reader" _go_binary_on_path || true
  done
}

reload_kitty() {
  if command -v pkill &>/dev/null; then
    pkill -USR1 kitty 2>/dev/null || true
    return 0
  fi
  return 1
}

# Addressing a Ghostty that is not running would start one, hence the pgrep.
reload_ghostty() {
  pgrep -x ghostty &>/dev/null || return 1
  if [[ "$(detect_platform)" == "macos" ]]; then
    _reload_ghostty_macos
  else
    _reload_ghostty_gtk
  fi
}

# The macOS app takes Ghostty action strings through its AppleScript dictionary.
# perform action needs a terminal to run on, though reload_config reloads the app.
_reload_ghostty_macos() {
  command -v osascript &>/dev/null || return 1
  osascript >/dev/null 2>&1 <<'EOF' || true
tell application "Ghostty"
  with timeout of 10 seconds
    if (count terminals) > 0 then perform action "reload_config" on terminal 1
  end timeout
end tell
EOF
}

# The GTK app reloads its config through an action on the session bus.
_reload_ghostty_gtk() {
  command -v gdbus &>/dev/null || return 1
  gdbus call --session --dest com.mitchellh.ghostty --object-path /com/mitchellh/ghostty \
    --method org.gtk.Actions.Activate reload-config '[]' '{}' >/dev/null 2>&1 || true
}

reload_hyprland() {
  if command -v hyprctl &>/dev/null; then
    hyprctl reload >/dev/null 2>&1 || true
    return 0
  fi
  return 1
}

# Restart waybar instead of SIGUSR2 reload.
# Why: when playerctld starts after waybar 0.15.0, its mpris module leaks a
# player whose handlers outlive the module a reload destroys. The next player
# event then calls into freed memory and segfaults waybar. A process started
# while playerctld runs holds no leaked player.
reload_waybar() {
  if pgrep -x waybar &>/dev/null; then
    pkill -x waybar 2>/dev/null || true
    start_session_daemon waybar
    return 0
  fi
  return 1
}

# sketchybarrc reads the colors only as it runs, so the bar runs it again.
reload_sketchybar() {
  pgrep -x sketchybar &>/dev/null || return 1
  sketchybar --reload
}

reload_dunst() {
  if command -v killall &>/dev/null; then
    killall dunst 2>/dev/null || true
    # Dunst auto-restarts on next notification, or start it explicitly
    if command -v dunst &>/dev/null; then
      start_session_daemon dunst
    fi
    return 0
  fi
  return 1
}

# makoctl reaches mako over the session bus, which can start a notification
# daemon to answer the call, so it runs only while mako does.
reload_mako() {
  pgrep -x mako &>/dev/null || return 1
  makoctl reload &>/dev/null || true
}

# Starts a desktop daemon outside the apply's cgroup. Hyprland's child sits where login started
# it, so the daemon lives as if login had started it. start_detached is the fallback.
start_session_daemon() {
  local program="$1"
  if command -v hyprctl &>/dev/null \
    && [[ "$(hyprctl dispatch "hl.dsp.exec_cmd('$program')" 2>/dev/null)" == "ok" ]]; then
    return 0
  fi
  start_detached "$program"
}

# Starts a command that must outlive the apply. systemd kills a scheduled apply's cgroup when the
# oneshot exits, so where a systemd user manager runs, the command gets its own transient scope.
# Elsewhere it gets its own session. On macOS the launchd agent sets AbandonProcessGroup
# (lib/schedule.sh), which spares it.
start_detached() {
  if systemctl --user show-environment &>/dev/null; then
    systemd-run --user --scope --collect --quiet -- "$@" >/dev/null 2>&1 </dev/null &
  elif command -v setsid &>/dev/null; then
    setsid "$@" >/dev/null 2>&1 </dev/null &
  else
    nohup "$@" >/dev/null 2>&1 </dev/null &
  fi
  disown
}

# Reload all applicable apps after theme apply
reload_apps() {
  local platform
  platform=$(detect_platform)
  # Padded so a name matches whole: "btop" must not match "abtop".
  local applied_apps=" ${1:-} "

  # rofi loads its theme on next launch, hyprlock on next lock.
  local reloadable=(tmux btop abtop tui-theme kitty ghostty)
  if [[ "$platform" == "arch" ]]; then
    reloadable+=(hyprland waybar dunst mako)
  elif [[ "$platform" == "macos" ]]; then
    reloadable+=(sketchybar)
  fi

  # A reload returns 1 when its app is not running, which errexit would turn
  # into an aborted apply. An app's name may hold a hyphen, which its reload
  # function spells as an underscore.
  local app
  for app in "${reloadable[@]}"; do
    if [[ "$applied_apps" == *" $app "* ]]; then
      "reload_${app//-/_}" || true
    fi
  done
}

# Usage: apply_theme <theme> [trigger]
# trigger is "manual" unless the schedule is applying, which sets "schedule".
apply_theme() {
  local theme_input="$1"
  local trigger="${2:-manual}"

  if [[ -z "$theme_input" ]]; then
    {
      echo "Error: Theme name required"
      echo "Usage: theme apply <theme>"
      echo ""
      echo "Available themes ($(count_themes)):"
      list_themes
      echo ""
      echo "Pick one with a preview: theme choose"
    } >&2
    exit 2
  fi

  local canonical
  canonical=$(theme_name_to_canonical "$theme_input")

  # Check if theme exists in library
  local lib_path
  lib_path=$(get_library_path "$canonical")

  if [[ -z "$lib_path" ]]; then
    {
      echo "Error: Theme not found: $theme_input"
      echo ""
      echo "Available themes:"
      list_themes_with_status
      echo ""
      echo "Apply one by its id: theme apply <theme>"
    } >&2
    exit 1
  fi

  local display_info
  display_info=$(get_theme_display_info "$canonical")

  echo "Applying theme: $display_info"
  echo ""

  # Apply to all apps
  local result row applied_apps=""
  result=$(apply_theme_to_apps "$canonical")

  APPLY_WARNINGS=()
  while IFS= read -r row; do
    case "$row" in
      APPLIED:*) applied_apps="${row#APPLIED:}" ;;
      WARNING:*) apply_warn "${row#WARNING:}" ;;
    esac
  done <<<"$result"

  # Reload applicable apps
  reload_apps "$applied_apps"

  # Log the theme action
  log_action "apply" "$canonical" "" "$trigger"

  # After the reloads, because rendering a wallpaper can take as long as the rest
  # of the apply, and every open app would wear the old theme until it finished.
  local background_id=""
  _apply_background_step "$canonical"
  if [[ -n "$background_id" ]]; then
    log_background_action "apply" "$background_id" "$canonical"
  fi

  # After every tick, so the last thing on screen is the thing that needs doing
  # rather than a wall of successes it would scroll past.
  _print_apply_warnings

  # A scheduled run pushes in the foreground itself, because its unit ends a backgrounded push.
  [[ "$trigger" == "schedule" ]] || sync_after_action

  echo ""
  echo "Theme applied."
  if schedule_is_on; then
    schedule_next_change_line
  fi
}

# Usage: apply_random [trigger]
apply_random() {
  local trigger="${1:-manual}"
  local candidates
  mapfile -t candidates < <(list_themes)

  if [[ ${#candidates[@]} -eq 0 ]]; then
    echo "Error: No themes found that are not rejected" >&2
    echo "See what is rejected with: theme list --status rejected, and restore one with: theme unreject" >&2
    exit 1
  fi

  # Dropping the current theme only when something else can be picked, so a
  # single-theme install still applies rather than erroring.
  local current
  current=$(get_current_theme 2>/dev/null || echo "")
  if [[ -n "$current" ]] && [[ ${#candidates[@]} -gt 1 ]]; then
    local remaining=()
    local theme
    for theme in "${candidates[@]}"; do
      [[ "$theme" == "$current" ]] && continue
      remaining+=("$theme")
    done
    candidates=("${remaining[@]}")
  fi

  local random_theme
  random_theme=$(printf '%s\n' "${candidates[@]}" | compute_theme_weights | weighted_random_choice)

  if [[ -z "$random_theme" ]]; then
    echo "Error: Could not select a theme" >&2
    echo "Apply one directly: theme apply <theme>, with ids from theme list" >&2
    exit 1
  fi

  local display_info
  display_info=$(get_theme_display_info "$random_theme")
  echo "🎲 Randomly selected: $display_info"
  echo "   (${#candidates[@]} themes, weighted toward the least recently used)"
  echo ""
  apply_theme "$random_theme" "$trigger"
}

# The width to wrap output at: the picker's preview pane, then the terminal, and
# 80 where nothing reports one. The terminal is asked through /dev/tty, because
# stdout is a pipe wherever this is called for a filter.
terminal_width() {
  local columns="${FZF_PREVIEW_COLUMNS:-${COLUMNS:-}}"
  if ! [[ "$columns" =~ ^[1-9][0-9]*$ ]]; then
    columns=$({ stty size </dev/tty | cut -d' ' -f2; } 2>/dev/null || true)
  fi
  if ! [[ "$columns" =~ ^[1-9][0-9]*$ ]]; then
    columns=80
  fi
  echo "$columns"
}

# Wraps plain text from stdin at terminal_width, and only the lines wider than
# it. In a row, the last cell is what follows a run of two spaces or a leading
# "Label: ", and its continuation lines start under it. Other text continues at
# its own indent. A line made to be copied is never broken: one indented by four
# or more, or the command on an Examples line.
wrap_to_terminal_width() {
  awk -v width="$(terminal_width)" '
    /^[A-Z]/ { in_examples = /^Examples?:?$/ }
    {
      match($0, /^ */)
      column = RLENGTH
      if (length($0) <= width || column >= 4) { print; next }

      rest = substr($0, column + 1)
      if (match(rest, /[^ ]  +[^ ]/)) column += RSTART + RLENGTH - 2
      else if (match(rest, / # /) && in_examples) column += RSTART
      else if (in_examples) { print; next }
      else if (match(rest, /^[A-Z][A-Za-z]*( [a-z]+)*: /)) column += RLENGTH

      line = substr($0, 1, column)
      cell = substr($0, column + 1)
      pad = line
      gsub(/./, " ", pad)
      if (cell ~ /^# /) pad = pad "# "

      count = split(cell, words, " ")
      for (i = 1; i <= count; i++) {
        if (i == 1) line = line words[i]
        else if (length(line) + 1 + length(words[i]) <= width) line = line " " words[i]
        else { print line; line = pad words[i] }
      }
      print line
    }'
}

# Render the "About" block (theme.yml metadata) — the theme's identity. Shown
# in the full view. The compact picker preview omits it because the color
# swatch above already carries this same metadata rendered in-palette.
_render_theme_about() {
  local theme="$1"
  local theme_file="$THEMES_DIR/$theme/theme.yml"
  [[ -f "$theme_file" ]] || return 0

  # Single yq pass — key=value lines. Keys never contain '=', so IFS splits clean.
  local author variant derived nvim_name nvim_source plugin_repo
  while IFS='=' read -r key value; do
    case "$key" in
      author) author="$value" ;;
      variant) variant="$value" ;;
      derived) derived="$value" ;;
      nvim_name) nvim_name="$value" ;;
      nvim_source) nvim_source="$value" ;;
      plugin) plugin_repo="$value" ;;
    esac
  done < <(yq '[
    "author="      + (.meta.author // ""),
    "variant="     + (.meta.variant // ""),
    "derived="     + (.meta.derived_from // ""),
    "nvim_name="   + (.meta.neovim_colorscheme_name // .meta.id // ""),
    "nvim_source=" + (.meta.neovim_colorscheme_source // ""),
    "plugin="      + (.meta.plugin // "")
  ] | .[]' "$theme_file")

  echo "About:"
  [[ -n "$author" ]] && printf "  Author: %s\n" "$author"
  local variant_line="$variant"
  [[ -n "$derived" && "$derived" != "null" ]] && variant_line="${variant_line:+$variant_line · }from $derived"
  [[ -n "$variant_line" ]] && printf "  %s\n" "$variant_line"
  [[ -n "$nvim_name" ]] && printf "  Neovim: %s (%s)\n" "$nvim_name" "${nvim_source:-unknown}"
  [[ -n "$plugin_repo" && "$plugin_repo" != "null" ]] && printf "  Plugin: %s\n" "$plugin_repo"
  return 0
}

# Render this theme's action history (the log), oldest to newest.
# Args: $1 theme, $2 limit (0 = all; N = most recent N entries).
_render_theme_history() {
  local theme="$1" limit="$2"

  type -t get_history &>/dev/null || return 0

  local total
  total=$(get_history | jq --arg theme "$theme" '[.[] | select(.theme == $theme)] | length')
  [[ "$total" -eq 0 ]] && return 0

  local label="History"
  if [[ "$limit" -gt 0 && "$total" -gt "$limit" ]]; then
    label="Recent (last $limit of $total)"
  fi

  echo ""
  echo "$label:"
  get_history | jq -r --arg theme "$theme" --argjson limit "$limit" '
    ( map(select(.theme == $theme)) | sort_by(.ts) ) as $all |
    ( if $limit > 0 then $all[-$limit:] else $all end ) |
    .[] |
    .action as $act |
    .ts[0:10] as $date |
    .message as $msg |
    if $act == "apply" then "  \($date)  applied"
    elif $act == "like" then (if $msg then "  \($date)  liked: \($msg)" else "  \($date)  liked" end)
    elif $act == "dislike" then (if $msg then "  \($date)  disliked: \($msg)" else "  \($date)  disliked" end)
    elif $act == "note" then "  \($date)  note: \($msg)"
    elif $act == "reject" then "  \($date)  rejected: \($msg)"
    elif $act == "unreject" then "  \($date)  unrejected"
    else "  \($date)  \($act)"
    end
  ' 2>/dev/null
  return 0
}

# Print a rank line like "<prefix>likes #2 · hours #5 of 40", only if at least
# one position is known. $prefix is the complete label (e.g. "rank: ", "  Rank: ").
_render_theme_rank_line() {
  local prefix="$1" likes_pos="$2" hours_pos="$3" total="$4"
  [[ -z "$likes_pos" && -z "$hours_pos" ]] && return 0

  local line=""
  [[ -n "$likes_pos" ]] && line="likes #${likes_pos}"
  if [[ -n "$hours_pos" ]]; then
    [[ -n "$line" ]] && line="$line · "
    line="${line}hours #${hours_pos}"
  fi
  [[ -n "$total" ]] && line="$line of $total"
  printf "%s%s\n" "$prefix" "$line"
  return 0
}

# Render the stats footer — the numbers, shown last so they summarize after the
# description and history have set context.
_render_theme_stat_footer() {
  local theme="$1" format="$2"

  type -t get_theme_stats &>/dev/null || return 0
  local stats
  stats=$(get_theme_stats "$theme" 2>/dev/null)
  [[ -z "$stats" || "$stats" == "null" || "$stats" == "{}" ]] && return 0

  local total_actions
  total_actions=$(echo "$stats" | jq -r '.total_actions // 0')
  [[ "$total_actions" -eq 0 ]] && return 0

  local score likes dislikes notes applies platforms machines
  score=$(echo "$stats" | jq -r '.score // 0')
  likes=$(echo "$stats" | jq -r '.likes // 0')
  dislikes=$(echo "$stats" | jq -r '.dislikes // 0')
  notes=$(echo "$stats" | jq -r '.notes // 0')
  applies=$(echo "$stats" | jq -r '.applies // 0')
  platforms=$(echo "$stats" | jq -r '.platforms | join(", ") // "none"')
  machines=$(echo "$stats" | jq -r '.machines | join(", ") // "unknown"')

  # Attributed usage time via the same engine rank uses.
  local usage_seconds=0 usage_time="not used"
  if type -t calculate_usage_time &>/dev/null; then
    local current_theme usage_times
    current_theme=$(get_current_theme 2>/dev/null || echo "")
    usage_times=$(calculate_usage_time "$current_theme")
    usage_seconds=$(echo "$usage_times" | jq -r --arg theme "$theme" '.[$theme] // 0')
    [[ "$usage_seconds" -gt 0 ]] && usage_time=$(format_duration "$usage_seconds")
  fi

  # Recency from last apply. Computed in jq to stay portable across BSD/GNU date.
  local seconds_since=""
  seconds_since=$(get_history | jq -r --arg theme "$theme" "$(_jq_parse_ts)"'
    (map(select(.theme == $theme and .action == "apply")) | max_by(.ts) | .ts) as $last |
    if $last == null then "" else ((now | floor) - ($last | parse_ts)) end
  ' 2>/dev/null)
  local recency=""
  [[ -n "$seconds_since" && "$seconds_since" != "null" ]] && recency=$(format_relative "$seconds_since")

  # Rank positions among available themes (likes list and hours list).
  local likes_pos="" hours_pos="" rank_total=""
  if type -t get_theme_rank_positions &>/dev/null; then
    local positions
    positions=$(get_theme_rank_positions "$theme" 2>/dev/null)
    if [[ -n "$positions" ]]; then
      likes_pos=$(echo "$positions" | jq -r '.likes_pos // empty')
      hours_pos=$(echo "$positions" | jq -r '.hours_pos // empty')
      rank_total=$(echo "$positions" | jq -r '.total // empty')
    fi
  fi

  echo ""
  if [[ "$format" == "full" ]]; then
    echo "Stats:"
    printf "  Score: %+d (%d likes, %d dislikes)\n" "$score" "$likes" "$dislikes"
    printf "  Usage time: %s\n" "$usage_time"
    [[ -n "$recency" ]] && printf "  Last used: %s\n" "$recency"
    _render_theme_rank_line "  Rank: " "$likes_pos" "$hours_pos" "$rank_total"
    printf "  Notes: %d\n" "$notes"
    printf "  Times applied: %d\n" "$applies"
    printf "  Platforms: %s\n" "$platforms"
    printf "  Machines: %s\n" "$machines"
  else
    printf "%+d · %d↑ %d↓" "$score" "$likes" "$dislikes"
    [[ "$usage_seconds" -gt 0 ]] && printf " · %s used" "$usage_time"
    echo ""
    printf "%d× applied" "$applies"
    [[ -n "$recency" ]] && printf " · last used %s" "$recency"
    echo ""
    _render_theme_rank_line "rank: " "$likes_pos" "$hours_pos" "$rank_total"
  fi
  return 0
}

# Render available app configs and the Neovim colorscheme wiring (full view).
_render_theme_configs() {
  local theme="$1"
  local theme_dir="$THEMES_DIR/$theme"
  local theme_file="$theme_dir/theme.yml"

  echo ""
  echo "App Configs:"
  local configs=""
  local entry artifact label
  for entry in "${THEME_APP_ARTIFACTS[@]}"; do
    artifact="${entry%%:*}"
    label="${entry#*:}"
    [[ -e "$theme_dir/$artifact" ]] && configs+="$label "
  done
  echo "  Available: ${configs:-none}"

  if [[ -f "$theme_file" ]]; then
    local nvim_name nvim_source plugin_repo
    nvim_name=$(yq '.meta.neovim_colorscheme_name // .meta.id' "$theme_file")
    nvim_source=$(yq '.meta.neovim_colorscheme_source // "unknown"' "$theme_file")
    plugin_repo=$(yq '.meta.plugin // ""' "$theme_file")
    echo "  Neovim colorscheme: $nvim_name ($nvim_source)"
    [[ -n "$plugin_repo" && "$plugin_repo" != "null" ]] && echo "  Plugin: $plugin_repo"
  fi
  return 0
}

# Display theme details. Order mirrors font: About (description) -> History
# (the log) -> Stats footer. The compact picker preview starts at the log
# because the color swatch above already carries the About block in-palette.
# Args: $1 theme id
#       $2 format ("full" for 'theme current', "compact" for the choose picker)
display_theme_details() {
  with_history_read_once _render_theme_details "$1" "${2:-full}" | wrap_to_terminal_width
}

_render_theme_details() {
  local theme="$1" format="$2"

  local display_info
  display_info=$(get_theme_display_info "$theme")

  if [[ "$format" == "full" ]]; then
    # `theme info` renders any theme here, so only the applied one is marked.
    if [[ "$theme" == "$(get_current_theme 2>/dev/null || true)" ]]; then
      display_info+=" (current)"
    fi
    echo ""
    echo "Theme: $display_info"
    echo "   ID: $theme"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
    _render_theme_about "$theme"
    _render_theme_history "$theme" 0
    _render_theme_stat_footer "$theme" "$format"
    _render_theme_configs "$theme"
    echo ""
  else
    _render_theme_history "$theme" 6
    _render_theme_stat_footer "$theme" "$format"
  fi
}
