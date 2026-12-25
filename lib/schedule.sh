#!/usr/bin/env bash
# A timer that changes the theme while the user is present, one schedule per machine.

[[ -n "${_THEME_SCHEDULE_SOURCED:-}" ]] && return 0
_THEME_SCHEDULE_SOURCED=1

# Turns start at fixed local hours rather than a span after the last apply, so another
# timer on the desktop can keep its changes between them.
THEME_SCHEDULE_TURN_HOURS=4
THEME_SCHEDULE_FIRST_TURN_HOUR=2
# A turn not taken within this window is skipped, so turns missed while away never pile up on return.
THEME_SCHEDULE_WINDOW_MINUTES=60
THEME_SCHEDULE_HOLD_HOURS=12
THEME_SCHEDULE_CHECK_MINUTES=5
# macOS and WSL read idleness directly; on Hyprland the hypridle listener in `theme schedule --help` must use this same timeout.
THEME_SCHEDULE_IDLE_SECONDS=600
# Each terminal's access time moves when it reads a keystroke, and its modify time on output.
THEME_SCHEDULE_TERMINALS_DIR=/dev/pts

# A development checkout gets a timer of its own beside the installed copy's,
# so turning either one on or off never replaces or removes the other.
if [[ "${THEME_ENV:-}" == "development" ]]; then
  THEME_SCHEDULE_UNIT="theme-schedule-dev"
  THEME_SCHEDULE_LABEL="com.datapointchris.theme-schedule-dev"
else
  THEME_SCHEDULE_UNIT="theme-schedule"
  THEME_SCHEDULE_LABEL="com.datapointchris.theme-schedule"
fi
THEME_SCHEDULE_STATE_FILE="$THEME_STATE_DIR/schedule.json"

# The service manager that runs the timer, or nothing. WSL reads presence from its terminals, not logind.
schedule_supervisor() {
  case "$(detect_platform)" in
    macos) echo "launchd" ;;
    wsl)
      if [[ -d /run/systemd/system ]] && command -v systemctl &>/dev/null; then
        echo "systemd"
      fi
      ;;
    *)
      if command -v systemctl &>/dev/null && command -v loginctl &>/dev/null; then
        echo "systemd"
      fi
      ;;
  esac
}

_schedule_systemd_dir() {
  echo "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
}

_schedule_plist() {
  echo "$HOME/Library/LaunchAgents/$THEME_SCHEDULE_LABEL.plist"
}

_schedule_definition_file() {
  case "$(schedule_supervisor)" in
    systemd) echo "$(_schedule_systemd_dir)/$THEME_SCHEDULE_UNIT.timer" ;;
    launchd) _schedule_plist ;;
    *) return 1 ;;
  esac
}

schedule_is_on() {
  local definition
  definition=$(_schedule_definition_file) && [[ -f "$definition" ]]
}

# A weekday alone is ambiguous more than six days away, so those get the date.
_schedule_clock() {
  jq -nr --argjson t "$1" '
    if ($t - now) > -518400 and ($t - now) < 518400 then $t | strflocaltime("%a %H:%M")
    else $t | strflocaltime("%Y-%m-%d %H:%M")
    end'
}

# GNU stat first, then BSD's, since macOS may carry either on PATH.
_schedule_mtime() {
  stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"
}

# The local times turns start, as "02:00, 06:00 and 10:00".
_schedule_turn_times() {
  local hour list=""
  for ((hour = THEME_SCHEDULE_FIRST_TURN_HOUR % THEME_SCHEDULE_TURN_HOURS; hour < 24; hour += THEME_SCHEDULE_TURN_HOURS)); do
    if [[ -n "$list" ]]; then
      if ((hour + THEME_SCHEDULE_TURN_HOURS >= 24)); then list+=" and "; else list+=", "; fi
    fi
    list+=$(printf '%02d:00' "$hour")
  done
  echo "$list"
}

# This machine's latest apply as {theme, trigger, at}. A row with no trigger was applied by hand.
schedule_last_apply() {
  get_history | jq -c --arg machine "$(_storage_get_machine_id)" "$(_jq_parse_ts)"'
    map(select(.action == "apply" and .machine == $machine)) | last // empty
    | {
        theme,
        trigger: (.trigger // "manual"),
        at: (.ts | parse_ts)
      }'
}

# The start of the next turn at epoch $1: the first after the last apply, or its hold, still open.
schedule_next_turn() {
  local now="$1" last
  last=$(schedule_last_apply)
  jq -nr --argjson now "$now" --argjson last "${last:-null}" \
    --argjson turn "$((THEME_SCHEDULE_TURN_HOURS * 3600))" \
    --argjson first "$((THEME_SCHEDULE_FIRST_TURN_HOUR * 3600))" \
    --argjson window "$((THEME_SCHEDULE_WINDOW_MINUTES * 60))" \
    --argjson hold "$((THEME_SCHEDULE_HOLD_HOURS * 3600))" '
    (if $last == null then null
     elif $last.trigger == "schedule" then $last.at + 1
     else $last.at + $hold end) as $earliest
    | ([$earliest, $now - $window + 1] | max) as $from
    | (($from | localtime | mktime) - $from) as $offset
    | (($from + $offset - $first) / $turn | ceil) * $turn + $first - $offset'
}

# Seconds since any of the user's terminals read a keystroke, or nothing when none is open.
_schedule_terminal_idle_seconds() {
  local terminals=("$THEME_SCHEDULE_TERMINALS_DIR"/*)
  [[ -e "${terminals[0]}" ]] || return 0
  stat -c '%u %X' "${terminals[@]}" 2>/dev/null \
    | awk -v uid="$(id -u)" -v now="$(date +%s)" '
        $1 == uid && $2 > newest { newest = $2 }
        END { if (newest) print now - newest }' || true
}

# Prints why the user counts as away and succeeds, or prints "active" and fails.
schedule_away_reason() {
  local platform idle
  platform=$(detect_platform)
  if [[ "$platform" == "macos" ]]; then
    idle=$(ioreg -c IOHIDSystem 2>/dev/null | awk '/HIDIdleTime/ { print int($NF / 1000000000); exit }' || true)
    if [[ "${idle:-0}" -ge "$THEME_SCHEDULE_IDLE_SECONDS" ]]; then
      echo "no input for $(format_duration "$idle")"
      return 0
    fi
  elif [[ "$platform" == "wsl" ]]; then
    # Windows input is unreadable from a timer: the unit cannot start a Windows program.
    idle=$(_schedule_terminal_idle_seconds)
    if [[ -z "$idle" ]]; then
      echo "no terminal open"
      return 0
    fi
    if [[ "$idle" -ge "$THEME_SCHEDULE_IDLE_SECONDS" ]]; then
      echo "no terminal input for $(format_duration "$idle")"
      return 0
    fi
  else
    local session hints
    session=$(loginctl show-user "$(id -u)" -p Display --value 2>/dev/null || true)
    if [[ -z "$session" ]]; then
      echo "no display session"
      return 0
    fi
    hints=$(loginctl show-session "$session" -p IdleHint -p LockedHint 2>/dev/null || true)
    if [[ "$hints" == *"LockedHint=yes"* ]]; then
      echo "session $session is locked"
      return 0
    fi
    if [[ "$hints" == *"IdleHint=yes"* ]]; then
      echo "session $session is idle"
      return 0
    fi
  fi

  echo "active"
  return 1
}

# Prints "<verdict>\t<due epoch>\t<reason>" at a moment in epoch seconds.
# The verdict is waiting, away (due but nobody present) or due.
schedule_decide() {
  local now="$1"
  local due
  due=$(schedule_next_turn "$now")

  if [[ "$now" -lt "$due" ]]; then
    printf 'waiting\t%s\t\n' "$due"
    return 0
  fi

  local reason
  if reason=$(schedule_away_reason); then
    printf 'away\t%s\t%s\n' "$due" "$reason"
    return 0
  fi

  printf 'due\t%s\t\n' "$due"
}

# Replaced through a rename, so `theme schedule status` never reads half a file.
_schedule_record() {
  local outcome="$1" detail="$2"
  mkdir -p "$THEME_STATE_DIR"
  local partial="$THEME_SCHEDULE_STATE_FILE.$$"
  jq -nc \
    --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg outcome "$outcome" \
    --arg detail "$detail" \
    '{ts: $ts, outcome: $outcome, detail: $detail}' >"$partial"
  mv "$partial" "$THEME_SCHEDULE_STATE_FILE"
}

# The user manager carries only what the session imported. Without these, the restarted bar exits.
# macOS and WSL restart nothing that draws through a Linux display server.
_schedule_missing_desktop_env() {
  case "$(detect_platform)" in macos | wsl) return 0 ;; esac
  local missing=()
  [[ -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]] || missing+=(WAYLAND_DISPLAY DISPLAY)
  if command -v hyprctl &>/dev/null && pgrep -u "$(id -u)" -x Hyprland &>/dev/null \
    && ! hyprctl version &>/dev/null; then
    missing+=(HYPRLAND_INSTANCE_SIGNATURE)
  fi
  echo "${missing[*]}"
}

schedule_run() {
  local verdict due reason
  IFS=$'\t' read -r verdict due reason < <(schedule_decide "$(date +%s)")

  case "$verdict" in
    waiting)
      _schedule_record waiting "next change due $(_schedule_clock "$due")"
      echo "waiting: next change due $(_schedule_clock "$due")"
      return 0
      ;;
    away)
      _schedule_record away "due since $(_schedule_clock "$due"), $reason"
      echo "away: due since $(_schedule_clock "$due"), $reason"
      return 0
      ;;
  esac

  local missing
  missing=$(_schedule_missing_desktop_env)
  if [[ -n "$missing" ]]; then
    local blocked="no usable $missing, so a change could not reach the desktop."
    blocked+=" From a terminal on the desktop, run: systemctl --user import-environment $missing"
    _schedule_record blocked "$blocked"
    echo "blocked: $blocked" >&2
    return 1
  fi

  # Pull first so the weighted random draw counts other machines' recent applies.
  sync_pull &>/dev/null || true

  local started status=0
  started=$(date +%s)
  # Backgrounded and waited on: called in a condition, the apply would run with errexit off.
  apply_random schedule &
  wait "$!" || status=$?

  # The history row is what the apply produced, so it decides the outcome.
  local last
  last=$(schedule_last_apply)
  if [[ -n "$last" ]] \
    && [[ "$(jq -r '.trigger' <<<"$last")" == "schedule" ]] \
    && [[ "$(jq -r '.at' <<<"$last")" -ge "$started" ]]; then
    _schedule_record applied "$(jq -r '.theme' <<<"$last")"
    # In the foreground, because the unit ends any process left behind.
    sync_push &>/dev/null || true
    return 0
  fi

  _schedule_record failed "the apply exited $status without writing its history row"
  echo "failed: the apply exited $status without writing its history row" >&2
  return 1
}

# The line `theme apply` prints while the schedule is on.
schedule_next_change_line() {
  local due
  due=$(schedule_next_turn "$(date +%s)")
  echo "Schedule: next turn $(_schedule_clock "$due"), taken if you are active $(_schedule_window_close "$due")"
}

_schedule_window_close() {
  jq -nr --argjson t "$(($1 + THEME_SCHEDULE_WINDOW_MINUTES * 60))" '$t | strflocaltime("before %H:%M")'
}

_schedule_write_systemd() {
  local dir
  dir=$(_schedule_systemd_dir)
  mkdir -p "$dir"

  # The enabling shell's PATH, since the user manager's lacks where jq, yq and gh
  # usually live. THEME_ENV carries dev mode, so a timer turned on from a
  # development checkout reads and writes .dev-data like every other command.
  local environment="Environment=\"PATH=$PATH\""
  if [[ "${THEME_ENV:-}" == "development" ]]; then
    environment+=$'\nEnvironment="THEME_ENV=development"'
  fi

  cat >"$dir/$THEME_SCHEDULE_UNIT.service" <<EOF
[Unit]
Description=Change the theme when its scheduled turn is due

[Service]
Type=oneshot
$environment
ExecStart="$THEME_APP_DIR/bin/theme" schedule run
EOF

  cat >"$dir/$THEME_SCHEDULE_UNIT.timer" <<EOF
[Unit]
Description=Check every $THEME_SCHEDULE_CHECK_MINUTES minutes whether the theme's turn is due

[Timer]
OnCalendar=*:0/$THEME_SCHEDULE_CHECK_MINUTES

[Install]
WantedBy=timers.target
EOF
}

_schedule_write_launchd() {
  local plist
  plist=$(_schedule_plist)
  mkdir -p "$(dirname "$plist")"

  local environment="    <key>PATH</key>
    <string>$PATH</string>"
  if [[ "${THEME_ENV:-}" == "development" ]]; then
    environment+="
    <key>THEME_ENV</key>
    <string>development</string>"
  fi

  # AbandonProcessGroup stops launchd killing what the apply restarted when the job exits.
  cat >"$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$THEME_SCHEDULE_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$THEME_APP_DIR/bin/theme</string>
    <string>schedule</string>
    <string>run</string>
  </array>
  <key>EnvironmentVariables</key>
  <dict>
$environment
  </dict>
  <key>StartInterval</key>
  <integer>$((THEME_SCHEDULE_CHECK_MINUTES * 60))</integer>
  <key>AbandonProcessGroup</key>
  <true/>
  <key>StandardErrorPath</key>
  <string>$THEME_STATE_DIR/schedule.log</string>
</dict>
</plist>
EOF
}

_schedule_unsupported() {
  if [[ "$(detect_platform)" == "wsl" ]]; then
    echo "Error: the schedule on WSL needs systemd running as the distro's init" >&2
    echo "  Set systemd=true under [boot] in /etc/wsl.conf, then run wsl.exe --shutdown from Windows." >&2
    return 1
  fi
  echo "Error: the schedule needs systemd and logind, or launchd on macOS" >&2
  return 1
}

schedule_on() {
  case "$(schedule_supervisor)" in
    systemd)
      _schedule_write_systemd
      systemctl --user daemon-reload
      systemctl --user --quiet enable "$THEME_SCHEDULE_UNIT.timer"
      systemctl --user restart "$THEME_SCHEDULE_UNIT.timer"
      ;;
    launchd)
      _schedule_write_launchd
      launchctl bootout "gui/$(id -u)/$THEME_SCHEDULE_LABEL" 2>/dev/null || true
      launchctl bootstrap "gui/$(id -u)" "$(_schedule_plist)"
      ;;
    *)
      _schedule_unsupported
      return 1
      ;;
  esac

  echo "✓ Schedule on, checking every $THEME_SCHEDULE_CHECK_MINUTES minutes"
  echo "  The theme changes at $(_schedule_turn_times), at the first check"
  echo "  within $THEME_SCHEDULE_WINDOW_MINUTES minutes that finds you active. One applied by hand holds $THEME_SCHEDULE_HOLD_HOURS h."
  _schedule_warn_idle_hint
}

schedule_off() {
  case "$(schedule_supervisor)" in
    systemd)
      local dir
      dir=$(_schedule_systemd_dir)
      systemctl --user --quiet disable --now "$THEME_SCHEDULE_UNIT.timer" 2>/dev/null || true
      rm -f "$dir/$THEME_SCHEDULE_UNIT.service" "$dir/$THEME_SCHEDULE_UNIT.timer"
      systemctl --user daemon-reload
      ;;
    launchd)
      launchctl bootout "gui/$(id -u)/$THEME_SCHEDULE_LABEL" 2>/dev/null || true
      rm -f "$(_schedule_plist)"
      ;;
    *)
      _schedule_unsupported
      return 1
      ;;
  esac

  echo "✓ Schedule off"
}

# IdleSinceHint 0 means IdleHint has not changed since login, which is how an unset hint looks.
_schedule_warn_idle_hint() {
  [[ "$(schedule_supervisor)" == "systemd" && "$(detect_platform)" != "wsl" ]] || return 0

  local session since
  session=$(loginctl show-user "$(id -u)" -p Display --value 2>/dev/null || true)
  [[ -n "$session" ]] || return 0
  since=$(loginctl show-session "$session" -p IdleSinceHint --value 2>/dev/null || true)
  if [[ "$since" == "0" ]]; then
    echo "  ! IdleHint has not changed since login, so every check may read you as active."
    echo "    An idle daemon has to set it: see theme schedule --help"
  fi
}

_schedule_timer_state() {
  case "$(schedule_supervisor)" in
    systemd)
      echo "timer $(systemctl --user is-active "$THEME_SCHEDULE_UNIT.timer" 2>/dev/null || true)"
      ;;
    launchd)
      if launchctl print "gui/$(id -u)/$THEME_SCHEDULE_LABEL" &>/dev/null; then
        echo "agent loaded"
      else
        echo "agent not loaded"
      fi
      ;;
  esac
}

# No recorded check has two causes: a timer that stopped firing, and runs that
# die before they record, such as a unit whose program was deleted. schedule.json
# cannot tell them apart, so the supervisor's record of the runs decides.
# Args: $1 seconds since the last check, $2 epoch seconds a recent run would follow.
_schedule_explain_quiet() {
  local quiet="$1" since="$2"
  local failing=""

  case "$(schedule_supervisor)" in
    systemd)
      local fired
      fired=$(systemctl --user show "$THEME_SCHEDULE_UNIT.timer" -p LastTriggerUSec --value 2>/dev/null || true)
      if [[ -n "$fired" && "$fired" != "n/a" ]] \
        && [[ "$(date -d "$fired" +%s 2>/dev/null || echo 0)" -ge "$since" ]]; then
        failing="journalctl --user -u $THEME_SCHEDULE_UNIT.service"
      fi
      ;;
    launchd)
      local code
      code=$(launchctl print "gui/$(id -u)/$THEME_SCHEDULE_LABEL" 2>/dev/null \
        | awk -F' = ' '/last exit code/ { print $2; exit }' || true)
      if [[ "$code" =~ ^[0-9]+$ && "$code" != "0" ]]; then
        failing="$THEME_STATE_DIR/schedule.log"
      fi
      ;;
  esac

  if [[ -n "$failing" ]]; then
    echo "  ! No check recorded for $(format_duration "$quiet"), though the timer runs: each run fails first."
    echo "    Its errors are in: $failing"
  else
    echo "  ! No check for $(format_duration "$quiet"), so the timer is not running."
  fi
}

# What `theme schedule status --json` prints, as schemas/schedule-status.schema.json
# describes. It reads the timer and the last check's record, and decides nothing.
schedule_status_json() {
  local supervisor on=false last_check=null
  supervisor=$(schedule_supervisor)
  [[ -n "$supervisor" ]] && schedule_is_on && on=true
  if [[ -f "$THEME_SCHEDULE_STATE_FILE" ]]; then
    last_check=$(jq -c '{at: .ts, outcome, detail}' "$THEME_SCHEDULE_STATE_FILE")
  fi
  jq -n --arg supervisor "$supervisor" --argjson on "$on" \
    --argjson check_minutes "$THEME_SCHEDULE_CHECK_MINUTES" --argjson last_check "$last_check" \
    '{schema_version: 1, supervisor: (if $supervisor == "" then null else $supervisor end),
      on: $on, check_minutes: $check_minutes, last_check: $last_check}'
}

schedule_status() {
  case "${1:-}" in
    "") ;;
    --json)
      schedule_status_json
      return
      ;;
    *)
      echo "Error: theme schedule status: unknown option: $1" >&2
      echo "Usage: theme schedule status [--json]" >&2
      return 2
      ;;
  esac

  echo ""
  echo "Theme Schedule"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo ""

  if [[ -z "$(schedule_supervisor)" ]]; then
    echo "Status: not supported on $(detect_platform)"
    return 0
  fi

  local on=false
  schedule_is_on && on=true
  if [[ "$on" == true ]]; then
    echo "Status: On ✓ ($(_schedule_timer_state))"
  else
    echo "Status: Off"
  fi

  local last now
  last=$(schedule_last_apply)
  now=$(date +%s)
  if [[ -n "$last" ]]; then
    local theme at how="by hand"
    theme=$(jq -r '.theme' <<<"$last")
    at=$(jq -r '.at' <<<"$last")
    [[ "$(jq -r '.trigger' <<<"$last")" == "schedule" ]] && how="by the schedule"
    echo "Current: $(get_theme_display_info "$theme"), applied $how $(_schedule_clock "$at")"
  fi
  if [[ "$on" == true ]]; then
    local due
    due=$(schedule_next_turn "$now")
    if [[ "$now" -lt "$due" ]]; then
      echo "Next change: $(_schedule_clock "$due"), if you are active $(_schedule_window_close "$due")"
    else
      echo "Next change: due since $(_schedule_clock "$due"), at the first check $(_schedule_window_close "$due") while you are active"
    fi
    echo "Turns: $(_schedule_turn_times)"
  fi

  local reason
  if reason=$(schedule_away_reason); then
    echo "Presence: away ($reason)"
  else
    echo "Presence: active"
  fi
  _schedule_warn_idle_hint

  local last_seen=0
  if [[ -f "$THEME_SCHEDULE_STATE_FILE" ]]; then
    local outcome detail
    last_seen=$(jq -r '.ts | fromdateiso8601' "$THEME_SCHEDULE_STATE_FILE")
    outcome=$(jq -r '.outcome' "$THEME_SCHEDULE_STATE_FILE")
    detail=$(jq -r '.detail' "$THEME_SCHEDULE_STATE_FILE")
    echo "Last check: $(_schedule_clock "$last_seen"), $outcome: $detail"
  elif [[ "$on" == true ]]; then
    echo "Last check: none yet"
  fi

  # A check from before the timer was installed says nothing about whether it runs.
  if [[ "$on" == true ]]; then
    local installed quiet window=$((THEME_SCHEDULE_CHECK_MINUTES * 60 * 3))
    installed=$(_schedule_mtime "$(_schedule_definition_file)")
    [[ "$installed" -gt "$last_seen" ]] && last_seen=$installed
    quiet=$((now - last_seen))
    if [[ "$quiet" -gt "$window" ]]; then
      _schedule_explain_quiet "$quiet" "$((now - window))"
      # A timer that is on but records no check needs a person, so this is the
      # check verbs' issue code rather than a failure of the status command.
      return 3
    fi
  fi

  if [[ "$on" == false ]]; then
    echo ""
    echo "Turn it on with: theme schedule on"
  fi
}
