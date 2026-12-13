#!/usr/bin/env bash
# Oh My Debian — Safe Idempotent Polybar Launcher
# Leaves an active, verified OMD bar running on i3 reloads without killing
# unrelated processes or relying on polling loops.

set -u
set -o pipefail

if ! command -v polybar >/dev/null 2>&1; then
  printf 'oh-my-debian: polybar is not installed; skipping bar launch\n' >&2
  exit 0
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
config_file="${OMD_POLYBAR_CONFIG:-${script_dir}/config.ini}"

if [ ! -r "$config_file" ]; then
  printf 'oh-my-debian: polybar config not readable: %s\n' "$config_file" >&2
  exit 1
fi

bar_name="omd"

# Prefer a user-owned XDG_RUNTIME_DIR; fall back to ~/.cache
home_dir="${HOME:-$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6)}"
if [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ] && [ -O "$XDG_RUNTIME_DIR" ]; then
  state_dir="${XDG_RUNTIME_DIR}/omd-polybar"
elif [ -n "$home_dir" ]; then
  state_dir="${home_dir}/.cache/omd-polybar"
else
  printf 'oh-my-debian: cannot determine runtime or cache directory\n' >&2
  exit 1
fi

umask 077

if ! mkdir -p "$state_dir"; then
  printf 'oh-my-debian: cannot create state directory: %s\n' "$state_dir" >&2
  exit 1
fi

if ! chmod 700 "$state_dir"; then
  printf 'oh-my-debian: cannot secure state directory: %s\n' "$state_dir" >&2
  exit 1
fi

pid_file="${state_dir}/${bar_name}.pid"
meta_file="${state_dir}/${bar_name}.cmdline"

# Returns:
#   0 = PID is alive and /proc/<pid>/cmdline verifies it is the OMD Polybar instance
#   1 = PID is missing, invalid, or no longer alive (stale)
#   2 = PID is alive, but /proc verification is unavailable or inconclusive
_omd_verify_existing_bar() {
  local target_pid="$1"
  local expected_cmdline="$2"
  local proc_cmdline=""

  [ -n "$target_pid" ] || return 1
  case "$target_pid" in
    *[!0-9]*) return 1 ;;
  esac

  if ! kill -0 "$target_pid" 2>/dev/null; then
    return 1
  fi

  if [ ! -r "/proc/${target_pid}/cmdline" ]; then
    return 2
  fi

  proc_cmdline="$(tr '\0' ' ' <"/proc/${target_pid}/cmdline" 2>/dev/null || true)"
  [ -n "$proc_cmdline" ] || return 2

  case "$proc_cmdline" in
    *polybar*) ;;
    *) return 2 ;;
  esac

  if [ -n "$expected_cmdline" ]; then
    [ "$proc_cmdline" = "$expected_cmdline" ] && return 0
    return 2
  fi

  case "$proc_cmdline" in
    *"${config_file}"*"${bar_name}"*) return 0 ;;
    *) return 2 ;;
  esac
}

if [ -r "$pid_file" ]; then
  old_pid="$(cat "$pid_file" 2>/dev/null || true)"
  old_cmdline=""
  if [ -r "$meta_file" ]; then
    old_cmdline="$(cat "$meta_file" 2>/dev/null || true)"
  fi

  _omd_verify_existing_bar "$old_pid" "$old_cmdline"
  verify_status=$?

  case "$verify_status" in
    0)
      # Healthy OMD Polybar instance is already running; keep it intact.
      exit 0
      ;;
    1)
      # Stale PID file; clean up and proceed to launch a new instance.
      rm -f "$pid_file" "$meta_file"
      ;;
    *)
      # Alive PID could not be verified safely; fail without terminating anything.
      printf 'oh-my-debian: cannot verify existing PID %s safely; refusing to terminate or duplicate\n' "$old_pid" >&2
      exit 1
      ;;
  esac
fi

nohup polybar -c "$config_file" "$bar_name" >/dev/null 2>&1 &
new_pid=$!

if ! kill -0 "$new_pid" 2>/dev/null; then
  printf 'oh-my-debian: polybar failed to start\n' >&2
  exit 1
fi

new_cmdline=""
if [ -r "/proc/${new_pid}/cmdline" ]; then
  new_cmdline="$(tr '\0' ' ' <"/proc/${new_pid}/cmdline" 2>/dev/null || true)"
fi

printf '%s\n' "$new_pid" >"$pid_file"
printf '%s\n' "$new_cmdline" >"$meta_file"
