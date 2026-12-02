#!/usr/bin/env bash
set -euo pipefail

# Reload live Conky overlays owned by this checkout after git updates that touch
# runtime files. Never fails the calling git operation.

case "${CONKY_SKIP_GIT_HOOK_RELOAD:-0}" in
  1|true|TRUE|yes|YES|on|ON) exit 0 ;;
esac

# Strip git hook environment variables so our own git calls and any spawned
# git-status fetch loops never target the wrong repository or index.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY \
  GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_PREFIX \
  GIT_IMPLICIT_WORK_TREE GIT_SUPER_PREFIX

HOOK_NAME="${1:-}"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CACHE_DIR="$ROOT/cache"
LOG_PATH="$CACHE_DIR/conky-linear.log"

log_hook() {
  mkdir -p "$CACHE_DIR"
  printf '[%s] reload_overlays_if_running: %s\n' "$(date --iso-8601=seconds)" "$*" >> "$LOG_PATH"
}

git_operation_in_progress() {
  local git_dir
  git_dir="$(git -C "$ROOT" rev-parse --git-dir 2>/dev/null || true)"
  [[ -n "$git_dir" ]] || return 1
  [[ "$git_dir" == /* ]] || git_dir="$ROOT/$git_dir"
  [[ -e "$git_dir/rebase-merge" \
    || -e "$git_dir/rebase-apply" \
    || -e "$git_dir/MERGE_HEAD" \
    || -e "$git_dir/CHERRY_PICK_HEAD" \
    || -e "$git_dir/BISECT_LOG" ]]
}

old_ref=""
new_ref=""

case "$HOOK_NAME" in
  post-checkout)
    prev_head="${2:-}"
    next_head="${3:-}"
    branch_flag="${4:-0}"
    [[ "$branch_flag" == "1" ]] || exit 0
    if git_operation_in_progress; then
      exit 0
    fi
    if [[ -z "$prev_head" || "$prev_head" =~ ^0+$ ]]; then
      exit 0
    fi
    old_ref="$prev_head"
    new_ref="$next_head"
    ;;
  post-merge)
    old_ref="$(git -C "$ROOT" rev-parse --verify -q ORIG_HEAD 2>/dev/null || true)"
    new_ref="$(git -C "$ROOT" rev-parse --verify -q HEAD 2>/dev/null || true)"
    ;;
  post-rewrite)
    rewrite_cmd="${2:-}"
    [[ "$rewrite_cmd" == "rebase" ]] || exit 0
    old_ref="$(git -C "$ROOT" rev-parse --verify -q ORIG_HEAD 2>/dev/null || true)"
    new_ref="$(git -C "$ROOT" rev-parse --verify -q HEAD 2>/dev/null || true)"
    if [[ -z "$old_ref" && ! -t 0 ]]; then
      IFS=' ' read -r old_ref _ || true
    fi
    ;;
  *)
    exit 0
    ;;
esac

if [[ -n "$old_ref" && -n "$new_ref" ]] \
    && git -C "$ROOT" rev-parse --verify -q "$old_ref^{commit}" >/dev/null 2>&1 \
    && git -C "$ROOT" rev-parse --verify -q "$new_ref^{commit}" >/dev/null 2>&1; then
  [[ "$old_ref" != "$new_ref" ]] || exit 0
  runtime_changed=0
  while IFS= read -r changed_path; do
    case "$changed_path" in
      conky/*|scripts/*|assets/*|pyproject.toml|uv.lock)
        runtime_changed=1
        break
        ;;
    esac
  done < <(git -C "$ROOT" diff --name-only "$old_ref" "$new_ref" 2>/dev/null || true)
  (( runtime_changed == 1 )) || exit 0
fi

# Resolved from this script's absolute directory.
# shellcheck disable=SC1091
source "$SCRIPT_DIR/conky_lifecycle.sh"

mapfile -t owned_conky_pids < <(matching_conky_pids "$ROOT/conky/" prefix)
if (( ${#owned_conky_pids[@]} == 0 )) && ! any_owned_fetch_loop_running "$ROOT"; then
  exit 0
fi

import_display_env_from_pid() {
  local pid="$1"
  local entry
  local key
  local value
  local -a entries=()

  [[ -r "/proc/$pid/environ" ]] || return 1
  mapfile -d '' -t entries < "/proc/$pid/environ" || return 1
  for entry in "${entries[@]}"; do
    [[ "$entry" == *"="* ]] || continue
    key="${entry%%=*}"
    value="${entry#*=}"
    case "$key" in
      DISPLAY|XAUTHORITY|WAYLAND_DISPLAY|XDG_RUNTIME_DIR|DBUS_SESSION_BUS_ADDRESS)
        if [[ -z "${!key:-}" && -n "$value" ]]; then
          export "$key=$value"
        fi
        ;;
    esac
  done
  [[ -n "${DISPLAY:-}" ]]
}

if [[ -z "${DISPLAY:-}" ]]; then
  for pid in "${owned_conky_pids[@]}"; do
    if import_display_env_from_pid "$pid"; then
      break
    fi
  done
fi

if [[ -z "${DISPLAY:-}" ]]; then
  log_hook "skipped reload after $HOOK_NAME (DISPLAY unavailable)"
  printf 'conky-linear-HUP: skipped live overlay reload (%s): DISPLAY is unset\n' "$HOOK_NAME" >&2
  exit 0
fi

mkdir -p "$CACHE_DIR"
log_hook "reloading live overlays after $HOOK_NAME"
if env CONKY_LIFECYCLE_LOCKED=0 "$ROOT/scripts/start_conky_overlays.sh" </dev/null >> "$LOG_PATH" 2>&1; then
  log_hook "reloaded live overlays after $HOOK_NAME"
  printf 'conky-linear-HUP: reloaded live overlays (%s)\n' "$HOOK_NAME" >&2
else
  log_hook "failed to reload live overlays after $HOOK_NAME"
  printf 'conky-linear-HUP: failed to reload live overlays (%s); see %s\n' "$HOOK_NAME" "$LOG_PATH" >&2
fi
exit 0
