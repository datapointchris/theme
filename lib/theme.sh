#!/usr/bin/env bash
# theme.sh - Functions for reading theme.yml files
# Sources theme colors into shell variables for use by generators

# The variable contract every generator consumes after
# `eval "$(load_colors ...)"`. Named, never assigned: `export` on its own leaves
# a name unset, so `set -u` still catches a generator that runs without the
# eval, while static analysis can see these are produced here for consumers
# elsewhere, rather than reading them as dead names in this file.
export \
  ANSI_BLACK \
  ANSI_BLUE \
  ANSI_BRIGHT_BLACK \
  ANSI_BRIGHT_BLUE \
  ANSI_BRIGHT_CYAN \
  ANSI_BRIGHT_GREEN \
  ANSI_BRIGHT_MAGENTA \
  ANSI_BRIGHT_RED \
  ANSI_BRIGHT_WHITE \
  ANSI_BRIGHT_YELLOW \
  ANSI_CYAN \
  ANSI_GREEN \
  ANSI_MAGENTA \
  ANSI_RED \
  ANSI_WHITE \
  ANSI_YELLOW \
  SPECIAL_BG \
  SPECIAL_BORDER \
  SPECIAL_CURSOR \
  SPECIAL_CURSOR_TEXT \
  SPECIAL_FG \
  SPECIAL_PANEL \
  SPECIAL_SELECTION_BG \
  SPECIAL_SELECTION_FG \
  SYNTAX_ATTRIBUTE \
  SYNTAX_COMMENT \
  SYNTAX_CONSTANT \
  SYNTAX_FUNCTION \
  SYNTAX_KEYWORD \
  SYNTAX_NUMBER \
  SYNTAX_OPERATOR \
  SYNTAX_PARAMETER \
  SYNTAX_PUNCTUATION \
  SYNTAX_STRING \
  SYNTAX_TAG \
  SYNTAX_TYPE \
  SYNTAX_VARIABLE \
  THEME_AUTHOR \
  THEME_NAME \
  THEME_SLUG \
  THEME_SOURCE \
  THEME_VARIANT

# Read a value from theme.yml using yq
# Usage: theme_get <key> <theme_file>
theme_get() {
  local key="$1"
  local file="$2"
  yq "$key // \"\"" "$file"
}

# Load all theme colors into shell variables
# Usage: eval "$(load_theme theme.yml)"
# Outputs same variable names as palette.sh for compatibility with generators
load_theme() {
  local file="$1"

  if [[ ! -f "$file" ]]; then
    echo "Error: Theme file not found: $file" >&2
    return 1
  fi

  # One yq process for the whole file.
  #
  # This was one `theme_get` — one yq spawn — per key, about eighty per theme.
  # yq itself takes 30ms, so the reads were nothing and the process spawns were
  # everything: five seconds per load on the Intel machines, paid once by every
  # generator, which is 600 loads in a full regeneration. Adding a key here costs
  # nothing now; adding one as a separate call cost another spawn.
  local raw
  if ! raw=$(yq -r '
    [
      ["THEME_NAME", .meta.display_name],
      ["THEME_AUTHOR", .meta.author],
      ["THEME_VARIANT", .meta.variant],
      ["THEME_SOURCE", .meta.derived_from],
      ["THEME_SLUG", .meta.id],
      ["BASE00", .base16.base00],
      ["BASE01", .base16.base01],
      ["BASE02", .base16.base02],
      ["BASE03", .base16.base03],
      ["BASE04", .base16.base04],
      ["BASE05", .base16.base05],
      ["BASE06", .base16.base06],
      ["BASE07", .base16.base07],
      ["BASE08", .base16.base08],
      ["BASE09", .base16.base09],
      ["BASE0A", .base16.base0A],
      ["BASE0B", .base16.base0B],
      ["BASE0C", .base16.base0C],
      ["BASE0D", .base16.base0D],
      ["BASE0E", .base16.base0E],
      ["BASE0F", .base16.base0F],
      ["ansi_black", .ansi.black],
      ["ansi_red", .ansi.red],
      ["ansi_green", .ansi.green],
      ["ansi_yellow", .ansi.yellow],
      ["ansi_blue", .ansi.blue],
      ["ansi_magenta", .ansi.magenta],
      ["ansi_cyan", .ansi.cyan],
      ["ansi_white", .ansi.white],
      ["bright_black", .ansi.bright_black],
      ["bright_red", .ansi.bright_red],
      ["bright_green", .ansi.bright_green],
      ["bright_yellow", .ansi.bright_yellow],
      ["bright_blue", .ansi.bright_blue],
      ["bright_magenta", .ansi.bright_magenta],
      ["bright_cyan", .ansi.bright_cyan],
      ["bright_white", .ansi.bright_white],
      ["bg", .special.background],
      ["fg", .special.foreground],
      ["cursor", .special.cursor],
      ["cursor_text", .special.cursor_text],
      ["sel_bg", .special.selection_bg],
      ["sel_fg", .special.selection_fg],
      ["border", .special.border],
      ["panel", .special.panel]
    ]
    + ((.extended // {}) | to_entries | map(["EXTENDED_" + (.key | upcase), .value]))
    | map([.[0], (.[1] // "")]) | .[] | @tsv
  ' "$file" 2>&1); then
    echo "Error: could not read theme file: $file" >&2
    echo "$raw" >&2
    return 1
  fi

  # An extended key becomes a variable name in the caller's eval, so a key that
  # is not a shell name is refused before anything is printed.
  local -A field=()
  local key value
  while IFS=$'\t' read -r key value; do
    [[ -n "$key" ]] || continue
    if [[ ! "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      echo "Error: theme file key is not letters, digits and underscores: $key in $file" >&2
      return 1
    fi
    field["$key"]="$value"
  done <<<"$raw"

  # Each line: the variable, the field it reads, and the base16 slot it falls
  # back to when that field is empty. Every value is printed with %q, so the
  # caller's eval assigns theme.yml's text as data and never runs any of it.
  local name read_from fallback
  while read -r name read_from fallback; do
    value="${field[$read_from]}"
    if [[ -z "$value" && -n "$fallback" ]]; then
      value="${field[$fallback]}"
    fi
    printf '%s=%q\n' "$name" "$value"
  done <<'FIELDS'
THEME_NAME THEME_NAME
THEME_AUTHOR THEME_AUTHOR
THEME_VARIANT THEME_VARIANT
THEME_SOURCE THEME_SOURCE
THEME_SLUG THEME_SLUG
BASE00 BASE00
BASE01 BASE01
BASE02 BASE02
BASE03 BASE03
BASE04 BASE04
BASE05 BASE05
BASE06 BASE06
BASE07 BASE07
BASE08 BASE08
BASE09 BASE09
BASE0A BASE0A
BASE0B BASE0B
BASE0C BASE0C
BASE0D BASE0D
BASE0E BASE0E
BASE0F BASE0F
ANSI_BLACK ansi_black BASE00
ANSI_RED ansi_red BASE08
ANSI_GREEN ansi_green BASE0B
ANSI_YELLOW ansi_yellow BASE0A
ANSI_BLUE ansi_blue BASE0D
ANSI_MAGENTA ansi_magenta BASE0E
ANSI_CYAN ansi_cyan BASE0C
ANSI_WHITE ansi_white BASE05
ANSI_BRIGHT_BLACK bright_black BASE03
ANSI_BRIGHT_RED bright_red BASE08
ANSI_BRIGHT_GREEN bright_green BASE0B
ANSI_BRIGHT_YELLOW bright_yellow BASE0A
ANSI_BRIGHT_BLUE bright_blue BASE0D
ANSI_BRIGHT_MAGENTA bright_magenta BASE0E
ANSI_BRIGHT_CYAN bright_cyan BASE0C
ANSI_BRIGHT_WHITE bright_white BASE07
SPECIAL_BG bg BASE00
SPECIAL_FG fg BASE05
SPECIAL_CURSOR cursor BASE05
SPECIAL_CURSOR_TEXT cursor_text BASE00
SPECIAL_SELECTION_BG sel_bg BASE02
SPECIAL_SELECTION_FG sel_fg BASE05
SPECIAL_BORDER border BASE03
SPECIAL_PANEL panel BASE01
FIELDS

  # Extended colors, optional and read by name by individual generators. Already
  # upcased and prefixed by the yq pass above; sorted here only so the emitted
  # block is stable to read, since nothing consumes them in order.
  local extended_key
  while read -r extended_key; do
    [[ -n "$extended_key" ]] || continue
    printf '%s=%q\n' "$extended_key" "${field[$extended_key]}"
  done < <(printf '%s\n' "${!field[@]}" | grep '^EXTENDED_' | sort)
}

# Load colors from theme.yml (alias for load_theme)
load_colors() {
  load_theme "$1"
}

# The syntax roles bat draws with.
#
# A snippet has to read the same in bat as in Neovim. These prefer
# extended.syntax_* from theme.yml, which carries the Neovim colors.
# Call after `eval "$(load_colors ...)"`, whose names the fallbacks read.
resolve_syntax_colors() {
  SYNTAX_COMMENT="${EXTENDED_SYNTAX_COMMENT:-$BASE03}"
  SYNTAX_STRING="${EXTENDED_SYNTAX_STRING:-$BASE0B}"
  SYNTAX_NUMBER="${EXTENDED_SYNTAX_NUMBER:-$BASE09}"
  SYNTAX_CONSTANT="${EXTENDED_SYNTAX_CONSTANT:-$BASE09}"
  SYNTAX_PARAMETER="${EXTENDED_SYNTAX_PARAMETER:-$SPECIAL_FG}"
  SYNTAX_FUNCTION="${EXTENDED_SYNTAX_FUNCTION:-$BASE0D}"
  SYNTAX_KEYWORD="${EXTENDED_SYNTAX_KEYWORD:-$BASE0E}"
  SYNTAX_TYPE="${EXTENDED_SYNTAX_TYPE:-$BASE0A}"
  SYNTAX_OPERATOR="${EXTENDED_SYNTAX_OPERATOR:-$SPECIAL_FG}"
  SYNTAX_PUNCTUATION="${EXTENDED_SYNTAX_PUNCTUATION:-$BASE04}"
  SYNTAX_ATTRIBUTE="${EXTENDED_SYNTAX_ATTRIBUTE:-$BASE0A}"

  # Neovim's @variable is the plain foreground, so a variable is not colored.
  SYNTAX_VARIABLE="${SPECIAL_FG}"

  # Neovim's Tag group draws from syntax_special3, with base0C behind it.
  SYNTAX_TAG="${EXTENDED_SYNTAX_SPECIAL3:-$BASE0C}"
}

# Convert color to uppercase (for btop)
to_upper() {
  echo "$1" | tr '[:lower:]' '[:upper:]'
}
