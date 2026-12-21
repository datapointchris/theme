#!/usr/bin/env bash
# browser-profiles.sh - Profile discovery for Firefox-based browsers
# Finds default profiles for Zen, Librewolf, Firefox, and Thunderbird

source "$(dirname "${BASH_SOURCE[0]}")/generated-file-markers.sh"

#==============================================================================
# PROFILE LOCATIONS BY PLATFORM
#==============================================================================

# The Firefox-based browsers theme writes userChrome.css into, in the order they
# are reported. Each row is name|label|macOS root|Linux root, the roots relative
# to $HOME. Every caller iterates this table, so a browser is added here alone.
# A plain assignment rather than declare, because this file is sourced inside
# functions, where declare would make the table local to the caller.
FIREFOX_BASED_BROWSERS=(
  "zen|Zen Browser|Library/Application Support/zen|.zen"
  "librewolf|Librewolf|Library/Application Support/librewolf|.librewolf"
  "firefox|Firefox|Library/Application Support/Firefox|.mozilla/firefox"
  "thunderbird|Thunderbird|Library/Thunderbird|.thunderbird"
)

# The directory holding a browser's profiles.ini on a platform (uname -s).
_firefox_based_browser_root() {
  local browser="$1" platform="$2"
  local row name mac_root linux_root
  for row in "${FIREFOX_BASED_BROWSERS[@]}"; do
    IFS='|' read -r name _ mac_root linux_root <<<"$row"
    [[ "$name" == "$browser" ]] || continue
    case "$platform" in
      Darwin) echo "$HOME/$mac_root" ;;
      Linux) echo "$HOME/$linux_root" ;;
      *) return 1 ;;
    esac
    return 0
  done
  return 1
}

# Get profile directory for a browser. macOS keeps profiles in a Profiles
# subdirectory of the root; Linux keeps them in the root itself.
# Args: browser (a FIREFOX_BASED_BROWSERS name), [platform]
# Returns: path to profiles directory or empty string
get_browser_profiles_dir() {
  local browser="$1"
  local platform="${2:-$(uname -s)}"
  local root
  root=$(_firefox_based_browser_root "$browser" "$platform") || return 1

  if [[ "$platform" == "Darwin" ]]; then
    echo "$root/Profiles"
  else
    echo "$root"
  fi
}

# Get profiles.ini location for a browser
# Args: browser (a FIREFOX_BASED_BROWSERS name), [platform]
# Returns: path to profiles.ini or empty string
get_profiles_ini() {
  local browser="$1"
  local platform="${2:-$(uname -s)}"
  local root
  root=$(_firefox_based_browser_root "$browser" "$platform") || return 1
  echo "$root/profiles.ini"
}

#==============================================================================
# PROFILE DISCOVERY
#==============================================================================

# Parse profiles.ini and find the default profile
# Args: profiles_ini_path
# Returns: profile directory name (e.g., "abc123.default-release")
parse_default_profile() {
  local ini_file="$1"

  if [[ ! -f "$ini_file" ]]; then
    return 1
  fi

  # Parse INI file to find profile marked as Default=1
  # profiles.ini format:
  # [Profile0]
  # Name=default
  # IsRelative=1
  # Path=abc123.default
  # Default=1

  local current_section=""
  local current_path=""
  local current_is_default=""

  while IFS= read -r line || [[ -n "$line" ]]; do
    # Trim whitespace
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"

    # Skip empty lines and comments
    [[ -z "$line" ]] && continue
    [[ "$line" =~ ^# ]] && continue

    # Check for section header
    if [[ "$line" =~ ^\[([^\]]+)\]$ ]]; then
      # Before moving to new section, check if previous section was default
      if [[ "$current_is_default" == "1" ]] && [[ -n "$current_path" ]]; then
        echo "$current_path"
        return 0
      fi
      # shellcheck disable=SC2034  # current_section tracked for context
      current_section="${BASH_REMATCH[1]}"
      current_path=""
      current_is_default=""
      continue
    fi

    # Parse key=value
    if [[ "$line" =~ ^([^=]+)=(.*)$ ]]; then
      local key="${BASH_REMATCH[1]}"
      local value="${BASH_REMATCH[2]}"

      case "$key" in
        Path) current_path="$value" ;;
        Default) current_is_default="$value" ;;
      esac
    fi
  done <"$ini_file"

  # Check last section
  if [[ "$current_is_default" == "1" ]] && [[ -n "$current_path" ]]; then
    echo "$current_path"
    return 0
  fi

  return 1
}

# Find the default profile path for a browser
# Args: browser (zen|librewolf|firefox|thunderbird)
# Returns: full path to profile directory or empty string
find_browser_profile() {
  local browser="$1"

  local ini_file
  ini_file=$(get_profiles_ini "$browser" 2>/dev/null) || return 1

  if [[ ! -f "$ini_file" ]]; then
    return 1
  fi

  local profile_dir
  profile_dir=$(parse_default_profile "$ini_file") || return 1

  if [[ -z "$profile_dir" ]]; then
    return 1
  fi

  local profiles_base
  profiles_base=$(get_browser_profiles_dir "$browser" 2>/dev/null) || return 1

  # Check if path is relative (most common) or absolute
  if [[ "$profile_dir" == /* ]]; then
    # Absolute path
    if [[ -d "$profile_dir" ]]; then
      echo "$profile_dir"
      return 0
    fi
  else
    # Relative path - resolve relative to profiles directory parent
    local parent_dir
    parent_dir=$(dirname "$profiles_base")
    local full_path="$parent_dir/$profile_dir"

    if [[ -d "$full_path" ]]; then
      echo "$full_path"
      return 0
    fi

    # Try relative to profiles directory itself (some browsers)
    full_path="$profiles_base/$profile_dir"
    if [[ -d "$full_path" ]]; then
      echo "$full_path"
      return 0
    fi
  fi

  return 1
}

#==============================================================================
# USERCHROME STATUS
#==============================================================================

# Check if userChrome.css customization is enabled for a profile
# Args: profile_path
# Returns: 0 if enabled, 1 if not enabled or can't determine
is_userchrome_enabled() {
  local profile_path="$1"
  local prefs_file="$profile_path/prefs.js"

  if [[ ! -f "$prefs_file" ]]; then
    return 1
  fi

  # Look for the setting in prefs.js
  # user_pref("toolkit.legacyUserProfileCustomizations.stylesheets", true);
  if grep -q 'toolkit.legacyUserProfileCustomizations.stylesheets.*true' "$prefs_file" 2>/dev/null; then
    return 0
  fi

  return 1
}

# Check if userChrome.css exists in a profile
# Args: profile_path
# Returns: 0 if exists, 1 if not
has_userchrome() {
  local profile_path="$1"
  [[ -f "$profile_path/chrome/userChrome.css" ]]
}

# Get current theme from userChrome.css comment header
# Args: profile_path
# Returns: theme name or empty string
get_userchrome_theme() {
  local profile_path="$1"
  local chrome_file="$profile_path/chrome/userChrome.css"

  if [[ ! -f "$chrome_file" ]]; then
    return 1
  fi

  # The header firefox-based.sh writes, from the same marker declarations.
  local theme
  theme=$(grep -m1 -F -- "$USERCHROME_THEME_HEADER_PREFIX" "$chrome_file" 2>/dev/null) || theme=""
  [[ "$theme" == "$USERCHROME_THEME_HEADER_PREFIX"* ]] || theme=""
  theme="${theme#"$USERCHROME_THEME_HEADER_PREFIX"}"
  theme="${theme%"$USERCHROME_THEME_HEADER_SUFFIX"}"

  if [[ -n "$theme" ]]; then
    echo "$theme"
    return 0
  fi

  return 1
}

#==============================================================================
# DIAGNOSTIC HELPERS
#==============================================================================

# List all detected browsers with their profile status
list_detected_browsers() {
  local row browser
  for row in "${FIREFOX_BASED_BROWSERS[@]}"; do
    browser="${row%%|*}"
    local profile
    if profile=$(find_browser_profile "$browser" 2>/dev/null); then
      local enabled=""
      if is_userchrome_enabled "$profile"; then
        enabled="enabled"
      else
        enabled="disabled"
      fi

      local themed=""
      if has_userchrome "$profile"; then
        local theme_name
        if theme_name=$(get_userchrome_theme "$profile" 2>/dev/null); then
          themed="($theme_name)"
        else
          themed="(unknown theme)"
        fi
      else
        themed="(not configured)"
      fi

      printf "%-12s %s [userChrome: %s] %s\n" "$browser" "$profile" "$enabled" "$themed"
    fi
  done
}
