#!/usr/bin/env bash
# Generate all app configs for all themes in parallel
#
# Usage: lib/generate-all.sh [--themes <pattern>] [--generators <pattern>]
#
# Examples:
#   lib/generate-all.sh                          # All themes, all generators
#   lib/generate-all.sh --themes "everforest*"   # Only everforest themes
#   lib/generate-all.sh --generators ghostty     # Only ghostty generator

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
THEME_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
GENERATORS_DIR="$THEME_DIR/lib/generators"
THEMES_DIR="$THEME_DIR/themes"

# Check for GNU parallel
if ! command -v parallel &>/dev/null; then
  echo "Error: GNU parallel is required but not installed." >&2
  echo "Install with: brew install parallel" >&2
  exit 1
fi

# Generator -> output filename mapping.
#
# Every subscript is quoted, and must stay quoted. Unquoted, shfmt reads a
# subscript as an arithmetic expression and reformats [ghostty-css] into
# [ghostty - css] — a legal associative key, spaces and all, whose generator path
# then resolves to "lib/generators/ghostty - css.sh". That file does not exist, so
# the job was dropped by the existence check below and four generators
# (ghostty-css, windows-terminal, firefox-based, hyprland-picker) stopped running
# with the script still reporting every job successful.
declare -A GENERATOR_OUTPUT=(
  ["ghostty"]="ghostty.conf"
  ["ghostty-css"]="ghostty.css"
  ["kitty"]="kitty.conf"
  ["alacritty"]="alacritty.toml"
  ["tmux"]="tmux.conf"
  ["btop"]="btop.theme"
  ["abtop"]="abtop.theme"
  ["borders"]="bordersrc"
  ["hyprland"]="hyprland.lua"
  ["hyprlock"]="hyprlock.conf"
  ["waybar"]="waybar.css"
  ["rofi"]="rofi.rasi"
  ["dunst"]="dunst.conf"
  ["mako"]="mako.conf"
  ["walker"]="walker.css"
  ["swayosd"]="swayosd.css"
  ["windows-terminal"]="windows-terminal.json"
  ["icons"]="icons.theme"
  ["hyprland-picker"]="hyprland-picker.css"
  ["chromium"]="chromium.theme"
  ["vivaldi"]="vivaldi.json"
  ["firefox-based"]="userChrome.css"
  ["bat"]="bat.tmTheme"
  ["sioyek"]="sioyek.config"
  ["yazi"]="flavor.toml"
  # The one generator whose output is a directory rather than a file, and one
  # of two written in Python. Both are incidental to the job runner, which only
  # ever passes this through as the second argument.
  ["neovim"]="neovim"
  # The file terminal programs on gotermstyle read their colors from. Its
  # markdown and syntax share neovim's highlight table, lib/neovim_highlights.py.
  ["tui-theme"]="tui-theme.json"
  # delta resolves its syntax theme through bat's cache, but the config fragment
  # itself is generated from theme.yml alone — no ordering constraint here.
  ["delta"]="delta.conf"
)

# Parse arguments
THEME_PATTERN=""
GENERATOR_PATTERN=""

while [[ $# -gt 0 ]]; do
  case $1 in
    --themes)
      THEME_PATTERN="$2"
      shift 2
      ;;
    --generators)
      GENERATOR_PATTERN="$2"
      shift 2
      ;;
    -h | --help)
      echo "Usage: $0 [--themes <pattern>] [--generators <pattern>]"
      echo ""
      echo "Options:"
      echo "  --themes <pattern>      Only process themes matching pattern (glob)"
      echo "  --generators <pattern>  Only run generators matching pattern (glob)"
      echo ""
      echo "Available generators:"
      printf "  %s\n" "${!GENERATOR_OUTPUT[@]}" | sort
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

# Collect themes
themes=()
for theme_dir in "$THEMES_DIR"/*/; do
  theme=$(basename "$theme_dir")
  # shellcheck disable=SC2053  # Intentional glob matching for pattern filter
  if [[ -f "$theme_dir/theme.yml" ]]; then
    if [[ -z "$THEME_PATTERN" ]]; then
      themes+=("$theme")
    elif [[ "$theme" == $THEME_PATTERN ]]; then
      themes+=("$theme")
    fi
  fi
done

# Collect generators
generators=()
# shellcheck disable=SC2053  # Intentional glob matching for pattern filter
for gen in "${!GENERATOR_OUTPUT[@]}"; do
  if [[ -z "$GENERATOR_PATTERN" ]]; then
    generators+=("$gen")
  elif [[ "$gen" == $GENERATOR_PATTERN ]]; then
    generators+=("$gen")
  fi
done

# Count totals
total_themes=${#themes[@]}
total_generators=${#generators[@]}
total_jobs=$((total_themes * total_generators))

if [[ $total_jobs -eq 0 ]]; then
  echo "No matching themes or generators found." >&2
  exit 1
fi

echo "Regenerating configs..."
echo "  Themes: $total_themes"
echo "  Generators: $total_generators"
echo "  Total jobs: $total_jobs"
echo ""

# Create temp files
job_list=$(mktemp)
results=$(mktemp)
trap 'rm -f "$job_list" "$results"' EXIT

# Build job list: script|input|output|theme|gen
for theme in "${themes[@]}"; do
  theme_yml="$THEMES_DIR/$theme/theme.yml"
  for gen in "${generators[@]}"; do
    output_file="$THEMES_DIR/$theme/${GENERATOR_OUTPUT[$gen]}"
    generator_script=""
    for candidate in "$GENERATORS_DIR/${gen}.sh" "$GENERATORS_DIR/${gen}.py"; do
      if [[ -f "$candidate" ]]; then
        generator_script="$candidate"
        break
      fi
    done
    # A mapped generator with no script is a broken map, not a job to skip.
    # Skipping is how four generators went missing for a month while every run
    # reported success: the totals above are computed from the map, so even the
    # job count looked right.
    if [[ -z "$generator_script" ]]; then
      echo "Error: generator '$gen' is in GENERATOR_OUTPUT but $GENERATORS_DIR/$gen.{sh,py} does not exist" >&2
      exit 1
    fi
    echo "$generator_script|$theme_yml|$output_file|$theme|$gen"
  done
done >"$job_list"

actual_jobs=$(wc -l <"$job_list" | tr -d ' ')

# Use all available cores
cores=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)

echo "Running $actual_jobs jobs with $cores parallel workers..."
echo ""

# Runs one job and prints its result as status|theme|generator|microseconds.
# EPOCHREALTIME without its decimal separator is a whole number of microseconds,
# so bash subtracts it and no job starts a process to time itself.
run_job() {
  IFS='|' read -r script input output theme gen <<<"$1"

  job_start=${EPOCHREALTIME/[.,]/}
  status=ok
  "$script" "$input" "$output" >/dev/null 2>&1 || status=fail
  job_end=${EPOCHREALTIME/[.,]/}

  echo "$status|$theme|$gen|$((job_end - job_start))"
}
export -f run_job

# Reads results as jobs finish and prints a line for each. Counting them here
# numbers them in finishing order, which parallel's own job number does not.
print_progress() {
  local status theme gen microseconds hundredths mark note finished=0
  while IFS='|' read -r status theme gen microseconds; do
    finished=$((finished + 1))
    hundredths=$(((microseconds + 5000) / 10000))
    mark="✓" note=""
    [[ "$status" == "ok" ]] || mark="✗" note=" FAILED"
    printf "%s %-30s %-18s %3d.%02ds  [%d/%d %3d%%]%s\n" "$mark" "$theme" "$gen" \
      "$((hundredths / 100))" "$((hundredths % 100))" \
      "$finished" "$total_jobs" "$((finished * 100 / total_jobs))" "$note"
  done
}

# The 20 largest total times, summed over one field of the results.
# Args: <field number> <name width>
print_largest_times() {
  awk -F'|' -v field="$1" -v width="$2" '
    BEGIN { row = "  %-" width "s %8.2fs\n" }
    { microseconds[$field] += $4 }
    END {
      for (name in microseconds)
        printf row, name, microseconds[name] / 1000000
    }' "$results" | sort -k2,2nr | head -20
}

started=$(date +%s.%N)

# Run with GNU parallel
parallel --jobs "$cores" run_job <"$job_list" | tee "$results" | print_progress

ended=$(date +%s.%N)
total_elapsed=$(awk "BEGIN {printf \"%.2f\", $ended - $started}")

# grep exits 1 on a count of zero, which errexit would take for a failure.
success=$(grep -c '^ok|' "$results" || true)
failed=$(grep -c '^fail|' "$results" || true)

echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo "RESULTS"
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
printf "  ✓ Success: %d\n" "$success"
printf "  ✗ Failed:  %d\n" "$failed"
printf "  Total time: %.2fs (wall clock with %d parallel workers)\n" "$total_elapsed" "$cores"
echo ""

echo "TIME PER GENERATOR (cumulative across all themes):"
echo "──────────────────────────────────────────────────"
print_largest_times 3 20
echo ""

echo "TIME PER THEME (cumulative across all generators):"
echo "──────────────────────────────────────────────────"
print_largest_times 2 30
echo ""

echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

if [[ $failed -gt 0 ]]; then
  echo ""
  echo "FAILED JOBS:"
  awk -F'|' '$1 == "fail" { print "  - " $2 "/" $3 }' "$results" | sort
  exit 1
fi
