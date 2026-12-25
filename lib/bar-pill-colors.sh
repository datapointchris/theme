#!/usr/bin/env bash
# Status bar pill colors, shared by the waybar and SketchyBar generators so the
# two desks' bars agree. Outside lib/generators/ because every script there is
# read as a generator.
#
# Every module is a pill on PILL with PILL_FG or an accent as its text.
# base02 is tuned as a selection under the theme's text, not under its accents,
# and some palettes put it near mid-grey, where no saturated red reaches 4.5:1.
# So the pill keeps base02 up to 1.45:1 over bg, the median across the themes,
# and is blended toward bg beyond it. Each color drawn on it is then solved.

# Starts from whichever variant already reads higher on the pill, so the push
# toward white is the smallest the palette allows.
_pill_text() {
  local surface="$1" start="$2" other
  for other in "${@:3}"; do
    if awk -v a="$(contrast_ratio "$other" "$surface")" -v b="$(contrast_ratio "$start" "$surface")" 'BEGIN { exit !(a > b) }'; then
      start="$other"
    fi
  done
  legible "$start" "$surface"
}

# Prints the PILL_* assignments for `eval`, after load_colors and contrast.sh.
bar_pill_colors() {
  local surface
  surface="$(band "$BASE02" "$SPECIAL_BG" 1.45 1)"
  echo "PILL=\"$surface\""
  echo "PILL_FG=\"$(_pill_text "$surface" "$SPECIAL_FG")\""
  echo "PILL_FG_DARK=\"$(_pill_text "$surface" "$BASE04")\""
  echo "PILL_RED=\"$(_pill_text "$surface" "$ANSI_RED" "$ANSI_BRIGHT_RED")\""
  echo "PILL_GREEN=\"$(_pill_text "$surface" "$ANSI_GREEN" "$ANSI_BRIGHT_GREEN")\""
  echo "PILL_YELLOW=\"$(_pill_text "$surface" "$ANSI_YELLOW" "$ANSI_BRIGHT_YELLOW")\""
  echo "PILL_BLUE=\"$(_pill_text "$surface" "$ANSI_BLUE" "$ANSI_BRIGHT_BLUE")\""
  echo "PILL_MAGENTA=\"$(_pill_text "$surface" "$ANSI_MAGENTA" "$ANSI_BRIGHT_MAGENTA")\""
  echo "PILL_CYAN=\"$(_pill_text "$surface" "$ANSI_CYAN" "$ANSI_BRIGHT_CYAN")\""
  echo "PILL_ORANGE=\"$(_pill_text "$surface" "$BASE09")\""
}
