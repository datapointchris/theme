#!/usr/bin/env bash
# Generate SketchyBar colors from theme.yml
# Usage: sketchybar.sh <theme.yml> [output-file]
#
# The bar draws waybar's pills, so each color is the one waybar.css names under
# the same alias, uppercased with underscores: fg-dark is FG_DARK. sketchybarrc
# and its plugins source the file, and SketchyBar reads colors as 0xAARRGGBB.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../theme.sh"
source "$SCRIPT_DIR/../contrast.sh"
source "$SCRIPT_DIR/../bar-pill-colors.sh"

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <theme.yml> [output-file]"
  exit 1
fi

input_file="$1"
output_file="${2:-}"

eval "$(load_colors "$input_file")"
eval "$(bar_pill_colors)"

UI_BORDER="${EXTENDED_UI_BORDER:-$SPECIAL_BORDER}"

argb() {
  local hex="${1#\#}"
  echo "0xff${hex,,}"
}

generate() {
  cat <<EOF
# shellcheck shell=bash
# ${THEME_NAME} - SketchyBar colors
# Generated from theme.yml
# Author: ${THEME_AUTHOR}

export BG=$(argb "$SPECIAL_BG")
export BG_HIGHLIGHT=$(argb "$PILL")
export BORDER=$(argb "$UI_BORDER")

# Each reads at 4.5:1 or more on BG_HIGHLIGHT
export FG=$(argb "$PILL_FG")
export FG_DARK=$(argb "$PILL_FG_DARK")
export RED=$(argb "$PILL_RED")
export GREEN=$(argb "$PILL_GREEN")
export YELLOW=$(argb "$PILL_YELLOW")
export BLUE=$(argb "$PILL_BLUE")
export MAGENTA=$(argb "$PILL_MAGENTA")
export CYAN=$(argb "$PILL_CYAN")
export ORANGE=$(argb "$PILL_ORANGE")
EOF
}

if [[ -n "$output_file" ]]; then
  generate >"$output_file"
  echo "Generated: $output_file"
else
  generate
fi
