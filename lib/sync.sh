#!/usr/bin/env bash
# Theme sync layer - transparent GitHub Gist synchronization
# Keeps history synced across machines without user intervention

_SYNC_APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Sync state file (alongside history)
THEME_SYNC_STATE_FILE="${THEME_STATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/theme}/sync-state.json"
THEME_GIST_DESCRIPTION="theme-preferences"

_sync_check_gh() {
  if ! command -v gh &>/dev/null; then
    echo "Error: GitHub CLI (gh) not installed" >&2
    echo "Install with: brew install gh" >&2
    return 1
  fi

  if ! gh auth status &>/dev/null 2>&1; then
    echo "Error: Not authenticated with GitHub" >&2
    echo "Run: gh auth login" >&2
    return 1
  fi

  return 0
}

# Check if sync is enabled (disabled in dev mode)
is_sync_enabled() {
  [[ "${THEME_ENV:-}" == "development" ]] && return 1
  [[ -f "$THEME_SYNC_STATE_FILE" ]] \
    && jq -e '.enabled == true' "$THEME_SYNC_STATE_FILE" &>/dev/null
}

# Why is_sync_enabled said no, on stderr, for the commands a person types. The
# automatic callers check is_sync_enabled first and stay quiet.
_sync_explain_disabled() {
  if [[ "${THEME_ENV:-}" == "development" ]]; then
    echo "Error: sync is disabled in dev mode" >&2
  elif [[ ! -f "$THEME_SYNC_STATE_FILE" ]]; then
    echo "Error: sync is not set up. Run 'theme sync init'." >&2
  else
    echo "Error: sync is off. Run 'theme sync on' to resume it." >&2
  fi
}

_sync_get_gist_id() {
  if [[ -f "$THEME_SYNC_STATE_FILE" ]]; then
    jq -r '.gist_id // empty' "$THEME_SYNC_STATE_FILE"
  fi
}

_sync_update_state() {
  local gist_id="$1"
  local enabled="${2:-true}"

  mkdir -p "$(dirname "$THEME_SYNC_STATE_FILE")"

  local timestamp
  timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)

  jq -n \
    --arg gist_id "$gist_id" \
    --arg last_sync "$timestamp" \
    --argjson enabled "$enabled" \
    '{gist_id: $gist_id, last_sync: $last_sync, enabled: $enabled}' \
    >"$THEME_SYNC_STATE_FILE"
}

# Prints the sync gist's id, or nothing when the account holds none.
#
# Fails when the gists cannot be listed, because sync_init creates a gist when
# this prints nothing, and a second one would split the history. gh's own error
# reaches stderr as the reason.
_sync_find_gist() {
  local listing
  if ! listing=$(gh gist list --limit 100); then
    echo "Error: could not list your gists to look for $THEME_GIST_DESCRIPTION" >&2
    return 1
  fi
  grep -F "$THEME_GIST_DESCRIPTION" <<<"$listing" \
    | head -1 \
    | awk '{print $1}' || true
}

# The gist holds one file per machine, and a machine writes only its own.
#
# A union merge cannot express a deletion: every machine may assert every row, so
# a row removed here is put back by the next machine to sync from a copy that
# still holds it. One writer per file makes removing a row you wrote an ordinary
# edit, and no other machine has standing to undo it.
_sync_history_filename() {
  echo "history-$(_storage_get_machine_id).jsonl"
}

# The whole gist as the API's JSON. One response holds every file's name and
# content, so a sync reads it once and answers each question from it.
#
# Fails when the gist cannot be read, so an unreachable gist is never mistaken
# for one that holds no machine's file yet.
_sync_read_gist() {
  local gist_id="$1"
  local gist

  if ! gist=$(gh api "gists/$gist_id" 2>/dev/null); then
    echo "Error: could not read gist $gist_id. 'theme sync status' checks gh." >&2
    return 1
  fi
  printf '%s\n' "$gist"
}

# Every other machine's rows, out of the per-machine files and never the gist's
# "history.jsonl". A machine on an older release still writes the whole merged
# set there, and reading it back would restore rows another machine removed.
#
# The API cuts a large file short and marks it truncated, and its raw_url holds
# the whole of it. Fails when any file cannot be read, because merging without
# it would drop that machine's rows from the local history.
#
# Args: <gist_json> <own_filename>
_sync_peer_records() {
  local gist="$1" own_file="$2"
  local peers raw_urls raw_url

  peers=$(jq -c --arg own "$own_file" '
    [.files[] | select(.filename != $own and (.filename | test("^history-.+\\.jsonl$")))]
  ' <<<"$gist") || return 1
  jq -r '.[] | select(.truncated | not) | .content' <<<"$peers" || return 1
  raw_urls=$(jq -r '.[] | select(.truncated) | .raw_url' <<<"$peers") || return 1

  while IFS= read -r raw_url; do
    [[ -z "$raw_url" ]] && continue
    gh api "$raw_url" 2>/dev/null || return 1
    echo ""
  done <<<"$raw_urls"
}

# This machine's rows, normalized and sorted — what its file in the gist holds.
_sync_own_records() {
  local machine_id="$1"

  [[ -f "$THEME_HISTORY_FILE" ]] || return 0

  jq -s -c --arg me "$machine_id" "$(_jq_normalize_history)
    map(normalize) | map(select(.machine == \$me)) | sort_by(.ts) | .[]
  " "$THEME_HISTORY_FILE"
}

_sync_create_gist() {
  local tmpdir seed
  tmpdir=$(mktemp -d)
  seed="$tmpdir/$(_sync_history_filename)"

  _sync_own_records "$(_storage_get_machine_id)" >"$seed"
  [[ -s "$seed" ]] || echo "{}" >"$seed"

  local gist_url
  gist_url=$(gh gist create "$seed" --desc "$THEME_GIST_DESCRIPTION" 2>/dev/null)

  echo "$gist_url" | grep -oE '[a-f0-9]{32}' | head -1

  rm -rf "$tmpdir"
}

# Every other machine's file, as it stands in the gist, plus this machine's own
# rows from the local file.
#
# Taking the remote as authoritative for the others is what lets a deletion made
# on another machine arrive here. Keeping local for this machine is what lets one
# made here survive until the next push.
#
# Args: <local_file> <machine_id> [remote_content]
_sync_merge_histories() {
  local local_file="$1"
  local machine_id="$2"
  local remote_content="${3:-}"

  local jq_defs
  jq_defs=$(_jq_normalize_history)

  {
    if [[ -f "$local_file" ]]; then
      jq -s -c --arg me "$machine_id" "$jq_defs
        map(normalize) | map(select(.machine == \$me)) | .[]
      " "$local_file"
    fi

    if [[ -n "$remote_content" ]]; then
      printf '%s\n' "$remote_content" | jq -s -c --arg me "$machine_id" "$jq_defs
        flatten |
        map(select(. != null and . != {} and type == \"object\")) |
        map(normalize) | map(select(.machine != \$me)) | .[]
      "
    fi
    # unique_by survives the split. A machine whose id drifts writes a second
    # file, and both then carry the same rows under one normalized name.
  } | jq -s -c 'unique_by([.ts, .machine, .theme, .action]) | sort_by(.ts) | .[]'
}

sync_init() {
  if [[ "${THEME_ENV:-}" == "development" ]]; then
    echo "✗ Sync is disabled in dev mode" >&2
    return 1
  fi

  echo "Initializing theme sync..."

  if ! _sync_check_gh; then
    return 1
  fi

  local gist_id
  gist_id=$(_sync_find_gist) || return 1

  if [[ -n "$gist_id" ]]; then
    echo "Found existing gist: $gist_id"

    # Saved before the pull, which reads the gist id from the state file and
    # refuses while sync is not enabled.
    _sync_update_state "$gist_id" true

    echo "Merging with local history..."
    if sync_pull; then
      echo "✓ Merged remote history"
    else
      echo "✗ Could not merge remote history. Sync is on, and the next pull retries." >&2
      return 1
    fi
  else
    echo "Creating new gist..."
    gist_id=$(_sync_create_gist)

    if [[ -z "$gist_id" ]]; then
      echo "Error: Failed to create gist" >&2
      return 1
    fi

    echo "Created gist: $gist_id"
    _sync_update_state "$gist_id" true
  fi

  echo ""
  echo "✓ Sync initialized!"
  echo "  Gist ID: $gist_id"
  echo "  History will sync automatically."
}

# Fails, leaving the local history as it was, when sync is off or any machine's
# file cannot be read.
sync_pull() {
  if ! is_sync_enabled; then
    _sync_explain_disabled
    return 1
  fi

  local gist_id
  gist_id=$(_sync_get_gist_id)

  if [[ -z "$gist_id" ]]; then
    echo "Error: no gist id in $THEME_SYNC_STATE_FILE. Run 'theme sync init'." >&2
    return 1
  fi

  local gist
  gist=$(_sync_read_gist "$gist_id") || return 1
  _sync_merge_gist "$gist_id" "$gist"
}

# Merges a gist already read into the local history.
# Args: <gist_id> <gist_json>
_sync_merge_gist() {
  local gist_id="$1" gist="$2"

  # Every machine's file but this one's. This machine's rows come from local,
  # which is what lets a row written since the last push survive a pull.
  local remote_content
  if ! remote_content=$(_sync_peer_records "$gist" "$(_sync_history_filename)"); then
    echo "Error: could not read every machine's file in gist $gist_id" >&2
    return 1
  fi

  local merged
  if ! merged=$(_sync_merge_histories "$THEME_HISTORY_FILE" "$(_storage_get_machine_id)" "$remote_content"); then
    echo "Error: could not merge gist $gist_id into $THEME_HISTORY_FILE" >&2
    return 1
  fi

  # Written only when the merge holds rows, so no failure that leaves it empty
  # can truncate the history.
  if [[ -n "$merged" ]]; then
    echo "$merged" >"$THEME_HISTORY_FILE"
  fi

  if [[ -f "$THEME_SYNC_STATE_FILE" ]]; then
    local timestamp
    timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    local state
    state=$(cat "$THEME_SYNC_STATE_FILE")
    echo "$state" | jq --arg ts "$timestamp" '.last_sync = $ts' >"$THEME_SYNC_STATE_FILE"
  fi

  return 0
}

# Pulls, then uploads this machine's rows to its own file in the gist, and prints
# which of the two outcomes it reached: rows sent, or none to send. Fails when
# sync is off, the gist cannot be read, or the upload is refused.
sync_push() {
  if ! is_sync_enabled; then
    _sync_explain_disabled
    return 1
  fi

  local gist_id
  gist_id=$(_sync_get_gist_id)

  if [[ -z "$gist_id" ]]; then
    echo "Error: no gist id in $THEME_SYNC_STATE_FILE. Run 'theme sync init'." >&2
    return 1
  fi

  if [[ ! -f "$THEME_HISTORY_FILE" ]] || [[ ! -s "$THEME_HISTORY_FILE" ]]; then
    echo "Nothing to push: the local history is empty"
    return 0
  fi

  local gist
  gist=$(_sync_read_gist "$gist_id") || return 1
  _sync_merge_gist "$gist_id" "$gist" || return 1

  local own_file tmpdir slice
  own_file=$(_sync_history_filename)
  tmpdir=$(mktemp -d)
  slice="$tmpdir/$own_file"
  _sync_own_records "$(_storage_get_machine_id)" >"$slice"

  if [[ ! -s "$slice" ]]; then
    rm -rf "$tmpdir"
    echo "Nothing to push: the local history holds no rows from this machine"
    return 0
  fi

  # --filename replaces a file the gist already has; --add is the only way to
  # create one, and it names it after the local file's basename.
  local -a edit_args
  if jq -e --arg own "$own_file" '.files | has($own)' <<<"$gist" >/dev/null; then
    edit_args=(--filename "$own_file" "$slice")
  else
    edit_args=(--add "$slice")
  fi

  local gh_error
  if ! gh_error=$(gh gist edit "$gist_id" "${edit_args[@]}" 2>&1 >/dev/null); then
    rm -rf "$tmpdir"
    echo "Error: could not write $own_file to gist $gist_id: $gh_error" >&2
    return 1
  fi
  rm -rf "$tmpdir"

  if [[ -f "$THEME_SYNC_STATE_FILE" ]]; then
    local timestamp
    timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    local state
    state=$(cat "$THEME_SYNC_STATE_FILE")
    echo "$state" | jq --arg ts "$timestamp" '.last_sync = $ts' >"$THEME_SYNC_STATE_FILE"
  fi

  echo "✓ Pushed to remote"
}

# What `theme sync status --json` prints, as schemas/sync-status.schema.json
# describes. It reads the state file and reaches no network.
sync_status_json() {
  local development=false state='{}'
  [[ "${THEME_ENV:-}" == "development" ]] && development=true
  [[ -f "$THEME_SYNC_STATE_FILE" ]] && state=$(cat "$THEME_SYNC_STATE_FILE")
  jq -n --argjson development "$development" --argjson initialized "$([[ -f "$THEME_SYNC_STATE_FILE" ]] && echo true || echo false)" \
    --argjson state "$state" \
    '{schema_version: 1, initialized: $initialized,
      enabled: ($initialized and ($development | not) and ($state.enabled == true)),
      development: $development, gist_id: ($state.gist_id // null), last_sync: ($state.last_sync // null)}'
}

sync_status() {
  case "${1:-}" in
    "") ;;
    --json)
      sync_status_json
      return
      ;;
    *)
      echo "Error: theme sync status: unknown option: $1" >&2
      echo "Usage: theme sync status [--json]" >&2
      return 2
      ;;
  esac

  echo ""
  echo "Theme Sync Status"
  echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
  echo ""

  if [[ "${THEME_ENV:-}" == "development" ]]; then
    echo "Status: Disabled (dev mode)"
    echo ""
    echo "Sync is disabled in development mode to prevent"
    echo "test data from polluting production history."
    return
  fi

  if [[ ! -f "$THEME_SYNC_STATE_FILE" ]]; then
    echo "Status: Not initialized"
    echo ""
    echo "Run 'theme sync init' to set up sync."
    return
  fi

  local state
  state=$(cat "$THEME_SYNC_STATE_FILE")

  local enabled
  enabled=$(echo "$state" | jq -r '.enabled // false')

  local gist_id
  gist_id=$(echo "$state" | jq -r '.gist_id // "none"')

  local last_sync
  last_sync=$(echo "$state" | jq -r '.last_sync // "never"')

  if [[ "$enabled" == "true" ]]; then
    echo "Status: Enabled ✓"
  else
    echo "Status: Disabled"
  fi

  echo "Gist ID: $gist_id"
  echo "Last sync: $last_sync"
  echo ""

  if _sync_check_gh &>/dev/null; then
    echo "GitHub CLI: Authenticated ✓"
  else
    echo "GitHub CLI: Not authenticated"
  fi

  if [[ -f "$THEME_HISTORY_FILE" ]]; then
    local entry_count
    entry_count=$(wc -l <"$THEME_HISTORY_FILE" | xargs)
    echo "Local entries: $entry_count"
  fi
}

sync_off() {
  if [[ -f "$THEME_SYNC_STATE_FILE" ]]; then
    local state
    state=$(cat "$THEME_SYNC_STATE_FILE")
    echo "$state" | jq '.enabled = false' >"$THEME_SYNC_STATE_FILE"
    echo "✓ Sync disabled"
    echo ""
    echo "Run 'theme sync on' to re-enable."
  else
    echo "Sync was not initialized."
  fi
}

sync_on() {
  if [[ -f "$THEME_SYNC_STATE_FILE" ]]; then
    local state
    state=$(cat "$THEME_SYNC_STATE_FILE")
    echo "$state" | jq '.enabled = true' >"$THEME_SYNC_STATE_FILE"
    echo "✓ Sync enabled"

    if ! sync_pull || ! sync_push; then
      echo "✗ The first sync failed. Sync stays on, and the next action retries." >&2
      return 1
    fi
  else
    echo "Sync was not initialized."
    echo "Run 'theme sync init' first."
  fi
}

# For a command that logs an action. The push runs in the background, so its
# result is never known here, and the line says only that it started.
sync_after_action() {
  if is_sync_enabled; then
    echo "Syncing to GitHub Gist in the background"
    sync_push &>/dev/null &
    disown 2>/dev/null || true
  fi
}

# For a command about to read the history. A failed pull leaves the local
# history as it was, and the command goes on with that.
sync_before_read() {
  if is_sync_enabled; then
    if sync_pull &>/dev/null; then
      echo "✓ Synced via GitHub Gist"
    else
      echo "✗ Could not sync with GitHub Gist; showing local history" >&2
    fi
  fi
}
