#!/usr/bin/env bats
# An argument that a command does not read is refused before the command acts.

load "$HOME/.local/lib/bats-support/load.bash"
load "$HOME/.local/lib/bats-assert/load.bash"

setup() {
  load "$BATS_TEST_DIRNAME/helpers.bash"
  isolate_theme_state
  source_theme_libs
}

@test "an argument that a command does not read exits 2 and changes nothing" {
  stub_commands_that_leave_the_sandbox

  local before
  local -a words
  before=$(home_contents)
  while read -ra words; do
    run "$THEME_ROOT/bin/theme" "${words[@]}"
    assert_equal "${words[*]}: $status" "${words[*]}: 2"
    assert_equal "${words[*]}: $(home_contents)" "${words[*]}: $before"
  done <<'EOF'
random --json
apply rose pine
opacity up 10
opacity set 90 80
background list --json
background rank --global --json
background mode none ascii
background mode add ascii lowpoly
sync off now
schedule off now
EOF
}
