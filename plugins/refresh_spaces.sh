#!/bin/bash
set -euo pipefail

PATH="${PATH:-}:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/opt/homebrew/sbin"

_caller_config_dir="${CONFIG_DIR:-}"
_d="${0%/*}"; [ -z "$_d" ] && _d="."; [ -r "${_d}/lib/common.sh" ] && . "${_d}/lib/common.sh"
if [ -n "$_caller_config_dir" ]; then
  CONFIG_DIR="$_caller_config_dir"
  STATE_FILE="$CONFIG_DIR/state.json"
fi

SKETCHYBAR_BIN="${BARISTA_SKETCHYBAR_BIN:-${SKETCHYBAR_BIN:-}}"
YABAI_BIN="${BARISTA_YABAI_BIN:-$(command -v yabai 2>/dev/null || true)}"
JQ_BIN="${BARISTA_JQ_BIN:-$(command -v jq 2>/dev/null || true)}"
CACHE_FILE="${CONFIG_DIR}/.spaces_cache"
ACTIVE_CACHE_FILE="${CONFIG_DIR}/.spaces_active_cache"
LOCK_DIR="${CONFIG_DIR}/.refresh_spaces.lock"
PENDING_REFRESH_FILE="${CONFIG_DIR}/cache/space_refresh_pending"
PENDING_REFRESH_LOCK_DIR="${CONFIG_DIR}/cache/space_refresh_pending.lock"
SPACE_REFRESH_COALESCE_DELAY="${BARISTA_SPACE_REFRESH_COALESCE_DELAY:-0.12}"
ICON_CACHE_DIR="${CONFIG_DIR}/cache/space_icons"
PERF_STATS_BIN="${CONFIG_DIR}/bin/barista-stats.sh"
SPACE_VISUALS_SCRIPT="${CONFIG_DIR}/plugins/space_visuals.sh"
PERF_CLOCK_BIN="${BARISTA_PERF_CLOCK_BIN:-$CONFIG_DIR/bin/perf_clock}"
BARISTA_REASON="${BARISTA_REASON:-}"
BARISTA_ALL_SPACES_DATA="${BARISTA_ALL_SPACES_DATA:-}"
SPACE_METRICS_FILE=""
EXTERNAL_BAR_HEIGHT_CACHE_FILE="${CONFIG_DIR}/cache/external_bar_height"
SPACE_ITEM_LOOKUP_FILE="${CONFIG_DIR}/cache/space_visuals/space_items"
TOPOLOGY_DIRTY_FILE="${CONFIG_DIR}/cache/space_topology_dirty"
BAR_SPACE_ITEMS_LOOKUP=""
BAR_SPACE_ITEMS_LOADED=0
CURRENT_SPACES_COUNT="0"
CURRENT_SPACE_INDEXES_CSV=""

cached_space_items_count() {
  [ -f "$SPACE_ITEM_LOOKUP_FILE" ] || return 1
  local count=0
  local item=""
  while IFS= read -r item || [ -n "$item" ]; do
    case "$item" in
      space.[0-9]*) count=$((count + 1)) ;;
    esac
  done < "$SPACE_ITEM_LOOKUP_FILE"
  [ "$count" -gt 0 ] || return 1
  printf '%s' "$count"
}

create_metrics_file() {
  [ -n "$SPACE_METRICS_FILE" ] && return 0
  SPACE_METRICS_FILE="$(mktemp "${TMPDIR:-/tmp}/barista-space-topology.XXXXXX")"
}

cleanup_metrics() {
  [ -n "$SPACE_METRICS_FILE" ] || return 0
  rm -f "$SPACE_METRICS_FILE" >/dev/null 2>&1 || true
}

queue_coalesced_refresh() {
  local reason="${BARISTA_REASON:-${SENDER:-coalesced_refresh}}"
  local kind="topology"
  case "$reason" in
    space_changed) kind="active" ;;
    display_added|display_removed) kind="display" ;;
    space_topology_repair) kind="repair" ;;
  esac
  mkdir -p "$(dirname "$PENDING_REFRESH_FILE")" >/dev/null 2>&1 || true
  # Separate atomic markers prevent a later focus event from overwriting a
  # display/topology repair. Every burst occupies at most four empty markers.
  mkdir "$PENDING_REFRESH_FILE.$kind" 2>/dev/null || true
  if [ "${BARISTA_SPACE_ACTIVE_PENDING:-0}" = "1" ]; then
    mkdir "$PENDING_REFRESH_FILE.active" 2>/dev/null || true
  fi
  if [ "${BARISTA_TOPOLOGY_APPLY_RETRY:-0}" = "1" ]; then
    mkdir "$PENDING_REFRESH_FILE.repair" 2>/dev/null || true
  fi

  if ! mkdir "$PENDING_REFRESH_LOCK_DIR" 2>/dev/null; then
    return 0
  fi

  (
    trap 'rmdir "$PENDING_REFRESH_LOCK_DIR" >/dev/null 2>&1 || true' EXIT
    sleep "$SPACE_REFRESH_COALESCE_DELAY"
    local tries=0
    while [ -d "$LOCK_DIR" ] && [ "$tries" -lt 80 ]; do
      sleep 0.05
      tries=$((tries + 1))
    done
    # Open the waiter slot before consuming markers or sampling live state.
    # Events arriving after consumption can then queue another serialized pass.
    rmdir "$PENDING_REFRESH_LOCK_DIR" >/dev/null 2>&1 || true
    trap - EXIT
    local pending_reason=""
    local pending_active=0
    local pending_retry=0
    local pending_kind
    for pending_kind in active topology display repair; do
      if rmdir "$PENDING_REFRESH_FILE.$pending_kind" 2>/dev/null; then
        case "$pending_kind" in
          active) pending_reason="space_changed"; pending_active=1 ;;
          topology) pending_reason="coalesced_refresh" ;;
          display) pending_reason="display_added" ;;
          repair) pending_retry=1 ;;
        esac
      fi
    done
    if [ "$pending_retry" -eq 1 ] && [ -z "$pending_reason" ]; then
      pending_reason="space_topology_repair"
    fi
    [ -n "$pending_reason" ] || exit 0
    BARISTA_REASON="$pending_reason" SENDER="$pending_reason" \
      BARISTA_SPACE_ACTIVE_PENDING="$pending_active" \
      BARISTA_TOPOLOGY_APPLY_RETRY="$pending_retry" BARISTA_ALL_SPACES_DATA="" \
      CONFIG_DIR="$CONFIG_DIR" "$0" >/dev/null 2>&1 || true
  ) >/dev/null 2>&1 &
}

update_external_bar_if_needed() {
  local bar_height="${1:-}"
  local cached_height=""
  local should_update=0

  [ -n "$bar_height" ] || return 0
  if command -v resolve_scripts_dir >/dev/null 2>&1; then resolve_scripts_dir; fi
  [ -x "$SCRIPTS_DIR/update_external_bar.sh" ] || return 0

  cached_height="$(cat "$EXTERNAL_BAR_HEIGHT_CACHE_FILE" 2>/dev/null || true)"
  if [ -z "$cached_height" ] || [ "$cached_height" != "$bar_height" ]; then
    should_update=1
  fi

  # Yabai re-tiles every visible space on external_bar, so focus-only
  # display_changed events must not force it.
  case "${BARISTA_REASON:-${SENDER:-}}" in
    display_added|display_removed)
      should_update=1
      ;;
  esac

  if [ "$should_update" -eq 1 ]; then
    mkdir -p "$(dirname "$EXTERNAL_BAR_HEIGHT_CACHE_FILE")" 2>/dev/null || true
    "$SCRIPTS_DIR/update_external_bar.sh" "$bar_height" || return 0
    printf '%s' "$bar_height" > "$EXTERNAL_BAR_HEIGHT_CACHE_FILE" 2>/dev/null || true
  fi
}

resolve_external_bar_height() {
  local fallback_height="${1:-}"
  local live_height=""

  if [ -n "$SKETCHYBAR_BIN" ] && [ -n "$JQ_BIN" ]; then
    live_height="$("$SKETCHYBAR_BIN" --query bar 2>/dev/null | "$JQ_BIN" -r '.height // empty' 2>/dev/null || true)"
    if [ -n "$live_height" ] && [ "$live_height" -eq "$live_height" ] 2>/dev/null; then
      printf '%s' "$live_height"
      return 0
    fi
  fi

  if [ -n "$fallback_height" ] && [ "$fallback_height" != "null" ] && [ "$fallback_height" -eq "$fallback_height" ] 2>/dev/null; then
    printf '%s' "$fallback_height"
    return 0
  fi

  if [ -n "$JQ_BIN" ] && [ -f "$STATE_FILE" ]; then
    fallback_height="$("$JQ_BIN" -r '.appearance.bar_height // empty' "$STATE_FILE" 2>/dev/null || true)"
    if [ -n "$fallback_height" ] && [ "$fallback_height" != "null" ] && [ "$fallback_height" -eq "$fallback_height" ] 2>/dev/null; then
      printf '%s' "$fallback_height"
      return 0
    fi
  fi

  printf '28'
}

now_ms() {
  local native_ms=""
  if [ "${BARISTA_LUA_ONLY:-0}" != "1" ] && [ -x "$PERF_CLOCK_BIN" ]; then
    if native_ms="$("$PERF_CLOCK_BIN" 2>/dev/null)"; then
      case "$native_ms" in
        ''|*[!0-9]*) ;;
        *)
          printf '%s\n' "$native_ms"
          return
          ;;
      esac
    fi
  fi
  if command -v perl >/dev/null 2>&1; then
    perl -MTime::HiRes=time -e 'printf("%d\n", time() * 1000)'
    return
  fi
  if command -v python3 >/dev/null 2>&1; then
    python3 - <<'PY'
import time
print(time.time_ns() // 1_000_000)
PY
    return
  fi
  date +%s | awk '{print $1 "000"}'
}

normalize_int() {
  case "${1:-}" in
    ''|*[!0-9-]*)
      printf '0'
      ;;
    *)
      printf '%s' "$1"
      ;;
  esac
}

START_MS="$(now_ms)"

record_perf() {
  local spaces_count="${1:-0}"
  [ -x "$PERF_STATS_BIN" ] || return 0
  local total_duration followup_duration topology_ms visual_call_ms
  local strategy="active_only"
  local added="0"
  local removed="0"
  local updated="0"
  local topology_ms="0"
  local prepare_ms="0"
  local apply_ms="0"
  local discovery_ms="0"
  local build_ms="0"
  local decision_ms="0"
  local visual_call_ms="${2:-0}"
  local line key value

  if [ -n "$SPACE_METRICS_FILE" ] && [ -f "$SPACE_METRICS_FILE" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      key="${line%%=*}"
      value="${line#*=}"
      case "$key" in
        strategy) strategy="$value" ;;
        added) added="$value" ;;
        removed) removed="$value" ;;
        updated) updated="$value" ;;
        topology_ms) topology_ms="$value" ;;
        prepare_ms) prepare_ms="$value" ;;
        apply_ms) apply_ms="$value" ;;
        discovery_ms) discovery_ms="$value" ;;
        build_ms) build_ms="$value" ;;
        decision_ms) decision_ms="$value" ;;
      esac
    done < "$SPACE_METRICS_FILE"
  fi
  added="$(normalize_int "$added")"
  removed="$(normalize_int "$removed")"
  updated="$(normalize_int "$updated")"
  topology_ms="$(normalize_int "$topology_ms")"
  prepare_ms="$(normalize_int "$prepare_ms")"
  apply_ms="$(normalize_int "$apply_ms")"
  discovery_ms="$(normalize_int "$discovery_ms")"
  build_ms="$(normalize_int "$build_ms")"
  decision_ms="$(normalize_int "$decision_ms")"
  visual_call_ms="$(normalize_int "$visual_call_ms")"

  total_duration=$(( $(now_ms) - START_MS ))
  if [ "$total_duration" -lt 0 ]; then
    total_duration=0
  fi
  followup_duration=$((total_duration - topology_ms - visual_call_ms))
  if [ "$followup_duration" -lt 0 ]; then
    followup_duration=0
  fi

  if [ -n "$JQ_BIN" ]; then
    if [ "$topology_ms" -gt 0 ]; then
      BARISTA_EVENT_META_JSON="$("$JQ_BIN" -cn \
        --arg strategy "$strategy" \
        --argjson spaces "$spaces_count" \
        --argjson added "$added" \
        --argjson removed "$removed" \
        --argjson updated "$updated" \
        --argjson prepare_ms "$prepare_ms" \
        --argjson apply_ms "$apply_ms" \
        --argjson discovery_ms "$discovery_ms" \
        --argjson build_ms "$build_ms" \
        --argjson decision_ms "$decision_ms" \
        '{strategy: $strategy, spaces: $spaces, added: $added, removed: $removed, updated: $updated, prepare_ms: $prepare_ms, apply_ms: $apply_ms, discovery_ms: $discovery_ms, build_ms: $build_ms, decision_ms: $decision_ms}')" \
        "$PERF_STATS_BIN" event space_topology_refresh "$topology_ms" \
          "spaces=$spaces_count strategy=$strategy added=$added removed=$removed updated=$updated prepare_ms=$prepare_ms apply_ms=$apply_ms discovery_ms=$discovery_ms build_ms=$build_ms decision_ms=$decision_ms" >/dev/null 2>&1 || true
    fi
    BARISTA_EVENT_META_JSON="$("$JQ_BIN" -cn \
      --arg strategy "${strategy:-active_only}" \
      --argjson spaces "$spaces_count" \
      --argjson total_ms "$total_duration" \
      --argjson visual_call_ms "$visual_call_ms" \
      '{strategy: $strategy, spaces: $spaces, total_ms: $total_ms, visual_call_ms: $visual_call_ms}')" \
      "$PERF_STATS_BIN" event space_refresh_overhead "$followup_duration" \
        "spaces=$spaces_count strategy=${strategy:-active_only} total_ms=$total_duration visual_call_ms=$visual_call_ms" >/dev/null 2>&1 || true
  else
    if [ "$topology_ms" -gt 0 ]; then
      "$PERF_STATS_BIN" event space_topology_refresh "$topology_ms" \
        "spaces=$spaces_count strategy=$strategy added=$added removed=$removed updated=$updated prepare_ms=$prepare_ms apply_ms=$apply_ms discovery_ms=$discovery_ms build_ms=$build_ms decision_ms=$decision_ms" >/dev/null 2>&1 || true
    fi
    "$PERF_STATS_BIN" event space_refresh_overhead "$followup_duration" \
      "spaces=$spaces_count strategy=${strategy:-active_only} total_ms=$total_duration visual_call_ms=$visual_call_ms" >/dev/null 2>&1 || true
  fi
}

refresh_space_visuals() {
  local sender="${1:-space_visual_refresh}"
  local spaces_data="${2:-}"
  if [ -x "$SPACE_VISUALS_SCRIPT" ]; then
    NAME="space_runtime" SENDER="$sender" BARISTA_ALL_SPACES_DATA="$spaces_data" \
      "$SPACE_VISUALS_SCRIPT" >/dev/null 2>&1 || true
  else
    [ -n "$SKETCHYBAR_BIN" ] || return 0
    "$SKETCHYBAR_BIN" --trigger space_visual_refresh >/dev/null 2>&1 || true
  fi
}

trigger_space_mode_refresh() {
  [ -n "$SKETCHYBAR_BIN" ] || return 0
  "$SKETCHYBAR_BIN" --trigger space_mode_refresh >/dev/null 2>&1 || true
}

dispatch_space_active_refresh_if_needed() {
  [ "$BARISTA_REASON" = "space_changed" ] \
    || [ "${BARISTA_SPACE_ACTIVE_PENDING:-0}" = "1" ] || return 0
  [ -n "$SKETCHYBAR_BIN" ] || return 0
  "$SKETCHYBAR_BIN" --trigger space_active_refresh >/dev/null 2>&1 || true
}

fast_active_refresh_from_cache() {
  [ ! -f "$TOPOLOGY_DIRTY_FILE" ] || return 1
  [ "${BARISTA_TOPOLOGY_APPLY_RETRY:-0}" != "1" ] || return 1
  [ "$BARISTA_REASON" = "space_changed" ] || return 1
  [ -f "$CACHE_FILE" ] || return 1
  [ -f "$ACTIVE_CACHE_FILE" ] || return 1

  local spaces_count visual_refresh_start_ms visual_refresh_duration_ms
  spaces_count="$(cached_space_items_count 2>/dev/null || true)"
  [ -n "$spaces_count" ] || return 1

  visual_refresh_start_ms="$(now_ms)"
  refresh_space_visuals "space_active_refresh"
  dispatch_space_active_refresh_if_needed
  visual_refresh_duration_ms=$(( $(now_ms) - visual_refresh_start_ms ))
  if [ "$visual_refresh_duration_ms" -lt 0 ]; then
    visual_refresh_duration_ms=0
  fi
  record_perf "$spaces_count" "$visual_refresh_duration_ms"
  exit 0
}

space_items_present() {
  [ -n "$CURRENT_SPACE_INDEXES_CSV" ] || return 1

  local found_space=0
  local space_index=""
  if [ "$BAR_SPACE_ITEMS_LOADED" -eq 0 ]; then
    BAR_SPACE_ITEMS_LOADED=1
    if [ "${BARISTA_REASON:-}" = "space_changed" ] && [ -f "$SPACE_ITEM_LOOKUP_FILE" ]; then
      local bar_items=""
      bar_items="$(tr -d '\r' < "$SPACE_ITEM_LOOKUP_FILE" 2>/dev/null || true)"
      if [ -n "$bar_items" ]; then
        BAR_SPACE_ITEMS_LOOKUP=$'\n'"$bar_items"$'\n'
      fi
    elif [ -n "$SKETCHYBAR_BIN" ] && [ -n "$JQ_BIN" ]; then
      local bar_items=""
      bar_items="$("$SKETCHYBAR_BIN" --query bar 2>/dev/null | "$JQ_BIN" -r '.items[] | select(test("^space\\.[0-9]+$"))' 2>/dev/null || true)"
      if [ -n "$bar_items" ]; then
        BAR_SPACE_ITEMS_LOOKUP=$'\n'"$bar_items"$'\n'
        mkdir -p "$(dirname "$SPACE_ITEM_LOOKUP_FILE")" 2>/dev/null || true
        printf '%s\n' "$bar_items" > "$SPACE_ITEM_LOOKUP_FILE" 2>/dev/null || true
      fi
    elif [ -f "$SPACE_ITEM_LOOKUP_FILE" ]; then
      local bar_items=""
      bar_items="$(tr -d '\r' < "$SPACE_ITEM_LOOKUP_FILE" 2>/dev/null || true)"
      if [ -n "$bar_items" ]; then
        BAR_SPACE_ITEMS_LOOKUP=$'\n'"$bar_items"$'\n'
      fi
    fi
  fi
  [ -n "$BAR_SPACE_ITEMS_LOOKUP" ] || return 1
  IFS=',' read -r -a current_space_indexes <<< "$CURRENT_SPACE_INDEXES_CSV"
  for space_index in "${current_space_indexes[@]}"; do
    [ -n "$space_index" ] || continue
    found_space=1
    case "$BAR_SPACE_ITEMS_LOOKUP" in
      *$'\n'"space.$space_index"$'\n'*) ;;
      *) return 1 ;;
    esac
  done

  [ "$found_space" -eq 1 ]
}

resolve_space_item_height() {
  local bar_height=""

  if [ -n "$SKETCHYBAR_BIN" ] && [ -n "$JQ_BIN" ]; then
    bar_height="$("$SKETCHYBAR_BIN" --query bar 2>/dev/null | "$JQ_BIN" -r '.height // empty' 2>/dev/null || true)"
  fi
  if [ -z "$bar_height" ] && [ -n "$JQ_BIN" ] && [ -f "$CONFIG_DIR/state.json" ]; then
    bar_height="$("$JQ_BIN" -r '.appearance.bar_height // empty' "$CONFIG_DIR/state.json" 2>/dev/null || true)"
  fi
  if [ -z "$bar_height" ] || ! [ "$bar_height" -eq "$bar_height" ] 2>/dev/null; then
    bar_height=28
  fi

  local space_height=$((bar_height - 8))
  if [ "$space_height" -lt 20 ]; then
    space_height=20
  fi
  printf '%s' "$space_height"
}

space_items_match_expected_height() {
  local expected_height=""
  local space_index=""
  local item_height=""

  [ -n "$CURRENT_SPACE_INDEXES_CSV" ] || return 1
  [ -n "$SKETCHYBAR_BIN" ] || return 1
  [ -n "$JQ_BIN" ] || return 1

  expected_height="$(resolve_space_item_height)"
  [ -n "$expected_height" ] || return 1

  IFS=',' read -r -a current_space_indexes <<< "$CURRENT_SPACE_INDEXES_CSV"
  for space_index in "${current_space_indexes[@]}"; do
    [ -n "$space_index" ] || continue
    item_height="$("$SKETCHYBAR_BIN" --query "space.$space_index" 2>/dev/null | "$JQ_BIN" -r '.geometry.background.height // empty' 2>/dev/null || true)"
    [ -n "$item_height" ] || return 1
    [ "$item_height" = "$expected_height" ] || return 1
    return 0
  done

  return 1
}

# Simple lock to avoid overlapping refreshes from rapid display events
# Auto-recover stale locks older than 10 seconds (e.g. from killed processes)
if [ -d "$LOCK_DIR" ]; then
  lock_age=0
  if stat -f %m "$LOCK_DIR" >/dev/null 2>&1; then
    lock_mtime=$(stat -f %m "$LOCK_DIR" 2>/dev/null || echo 0)
    now=$(date +%s)
    lock_age=$((now - lock_mtime))
  fi
  if [ "$lock_age" -gt 10 ]; then
    rmdir "$LOCK_DIR" 2>/dev/null || true
  fi
fi
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  queue_coalesced_refresh
  exit 0
fi
cleanup_lock() {
  rmdir "$LOCK_DIR" 2>/dev/null || true
  cleanup_metrics
}
trap cleanup_lock EXIT

fast_active_refresh_from_cache || true

# Skip work if neither display topology nor space mapping changed
# PERF: Single yabai query, derive all three signatures via jq
current_display_state=""
current_space_state=""
current_active_state=""
if [ -n "$YABAI_BIN" ] && [ -n "$JQ_BIN" ]; then
  ALL_SPACES_DATA="$("$YABAI_BIN" -m query --spaces 2>/dev/null || true)"
  if [ -n "$ALL_SPACES_DATA" ]; then
    current_state_values="$(printf '%s' "$ALL_SPACES_DATA" | "$JQ_BIN" -r '[
      ([.[].display] | unique | sort | join(",")),
      ([.[] | "\(.display)-\(.index)"] | sort | join(",")),
      ([.[] | select(."is-visible" == true) | "\(.display):\(.index)"] | sort | join(",")),
      (length | tostring),
      ([.[].index | tostring] | join(","))
    ] | @tsv' 2>/dev/null || true)"
    if [ -n "$current_state_values" ]; then
      IFS=$'\t' read -r current_display_state current_space_state current_active_state CURRENT_SPACES_COUNT CURRENT_SPACE_INDEXES_CSV <<< "$current_state_values"
    fi
  fi
fi

if [ -n "$current_display_state$current_space_state" ]; then
  combined_state="${current_display_state}|${current_space_state}"
  cached_state="$(cat "$CACHE_FILE" 2>/dev/null || true)"
  if [ "$combined_state" = "$cached_state" ] \
    && [ "${BARISTA_TOPOLOGY_APPLY_RETRY:-0}" != "1" ] && [ ! -f "$TOPOLOGY_DIRTY_FILE" ]; then
    if space_items_present && space_items_match_expected_height; then
      case "${BARISTA_REASON:-${SENDER:-}}" in
        display_added|display_removed)
          update_external_bar_if_needed "$(resolve_external_bar_height "${1:-}")"
          ;;
      esac
      spaces_count="${CURRENT_SPACES_COUNT:-0}"
      cached_active_state="$(cat "$ACTIVE_CACHE_FILE" 2>/dev/null || true)"
      if [ -n "$current_active_state" ] \
        && { [ "$current_active_state" != "$cached_active_state" ] || [ "${BARISTA_SPACE_ACTIVE_PENDING:-0}" = "1" ]; }; then
        printf '%s' "$current_active_state" >"$ACTIVE_CACHE_FILE" || true
        visual_refresh_start_ms="$(now_ms)"
        refresh_space_visuals "space_active_refresh"
        dispatch_space_active_refresh_if_needed
        visual_refresh_duration_ms=$(( $(now_ms) - visual_refresh_start_ms ))
        if [ "$visual_refresh_duration_ms" -lt 0 ]; then
          visual_refresh_duration_ms=0
        fi
        record_perf "$spaces_count" "$visual_refresh_duration_ms"
        exit 0
      fi
      record_perf "$spaces_count"
      exit 0
    fi
  fi
  cached_space_state=""
  case "$cached_state" in
    *"|"*) cached_space_state="${cached_state#*|}" ;;
  esac
  if [ -n "$cached_space_state" ] && [ "$cached_space_state" != "$current_space_state" ]; then
    if [ -d "$ICON_CACHE_DIR" ]; then
      rm -f "$ICON_CACHE_DIR"/* 2>/dev/null || true
    fi
  fi
fi

# OPTIMIZED: Removed sleep - the cache check above provides sufficient debouncing

create_metrics_file
BARISTA_SPACE_METRICS_FILE="$SPACE_METRICS_FILE" BARISTA_ALL_SPACES_DATA="${ALL_SPACES_DATA:-}" "$CONFIG_DIR/plugins/simple_spaces.sh"

# A failed apply must not make later focus events trust the uncommitted map.
if [ -n "${combined_state:-}" ]; then
  printf '%s' "$combined_state" >"$CACHE_FILE" || true
  printf '%s' "$current_active_state" >"$ACTIVE_CACHE_FILE" || true
fi

dispatch_space_active_refresh_if_needed
trigger_space_mode_refresh
visual_refresh_start_ms="$(now_ms)"
refresh_space_visuals "${SENDER:-${BARISTA_REASON:-space_topology_refresh}}" "${ALL_SPACES_DATA:-}"
visual_refresh_duration_ms=$(( $(now_ms) - visual_refresh_start_ms ))
if [ "$visual_refresh_duration_ms" -lt 0 ]; then
  visual_refresh_duration_ms=0
fi

spaces_count="${CURRENT_SPACES_COUNT:-0}"
record_perf "$spaces_count" "$visual_refresh_duration_ms"

bar_height="$(resolve_external_bar_height "${1:-}")"
update_external_bar_if_needed "$bar_height"
