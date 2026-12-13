#!/usr/bin/env bash
# Oh My Debian — Preflight Checks Module
# File: install/modules/00-preflight.sh
# Target: Debian 13 (Trixie), amd64, X11 + i3, Bash 5.x
#
# Read-only environment and compatibility check for Oh My Debian.
# Never installs packages, modifies files, changes services, starts processes,
# or requests elevated privileges.

# ---------------------------------------------------------------------------
# Logging & Exit Code Helpers
# ---------------------------------------------------------------------------
# Exit codes:
#   0 = All required checks passed (or only advisory warnings occurred)
#   1 = Invalid CLI arguments or internal error
#   2 = Critical preflight requirement failed (e.g., non-Debian 13 or missing core tools)

omd_pre_info() {
  printf '[oh-my-debian:preflight] INFO: %s\n' "$1"
}

omd_pre_warn() {
  printf '[oh-my-debian:preflight] WARN: %s\n' "$1" >&2
}

omd_pre_err() {
  printf '[oh-my-debian:preflight] FAIL: %s\n' "$1" >&2
}

omd_pre_usage() {
  cat <<'EOF'
Usage: install/modules/00-preflight.sh [OPTIONS]

Run read-only preflight checks for Oh My Debian on Debian 13 (Trixie).

Options:
  --dry-run                 Explicitly run in read-only inspection mode (default)
  -h, --help                Show this help message and exit

Exit codes:
  0  Preflight checks passed (warnings may still be reported)
  1  Invalid arguments or usage error
  2  Critical preflight requirement failed
EOF
}

# ---------------------------------------------------------------------------
# Detection Helpers (Strictly Read-Only)
# ---------------------------------------------------------------------------

omd_pre_check_os_release() {
  local os_release="/etc/os-release"
  local os_id=""
  local os_codename=""
  local os_version_id=""
  local key=""
  local val=""

  if [ ! -r "$os_release" ]; then
    omd_pre_err "cannot read $os_release; unable to verify Debian 13"
    return 1
  fi

  # Parse key=value entries safely without sourcing arbitrary code
  while IFS='=' read -r key val; do
    case "$key" in
      ID)
        val="${val#\"}"
        val="${val%\"}"
        os_id="$val"
        ;;
      VERSION_CODENAME)
        val="${val#\"}"
        val="${val%\"}"
        os_codename="$val"
        ;;
      VERSION_ID)
        val="${val#\"}"
        val="${val%\"}"
        os_version_id="$val"
        ;;
    esac
  done <"$os_release"

  omd_pre_info "Detected OS: ID=${os_id:-unknown} VERSION_ID=${os_version_id:-unknown} VERSION_CODENAME=${os_codename:-unknown}"

  if [ "$os_id" != "debian" ]; then
    omd_pre_err "expected Debian (ID=debian), found '${os_id:-unknown}'"
    return 1
  fi

  if [ "$os_codename" != "trixie" ] || [ "$os_version_id" != "13" ]; then
    omd_pre_err "Oh My Debian requires Debian 13 (VERSION_ID=13 and VERSION_CODENAME=trixie); found VERSION_ID='${os_version_id:-unknown}' and VERSION_CODENAME='${os_codename:-unknown}'"
    return 1
  fi

  return 0
}

omd_pre_check_arch() {
  local arch=""

  if command -v dpkg >/dev/null 2>&1; then
    arch="$(dpkg --print-architecture 2>/dev/null || true)"
    if [ -n "$arch" ]; then
      omd_pre_info "Detected Debian package architecture (dpkg): ${arch}"
    fi
  fi

  if [ -z "$arch" ]; then
    arch="$(uname -m 2>/dev/null || echo "unknown")"
    omd_pre_info "Detected kernel/machine architecture (uname -m fallback): ${arch}"
  fi

  if [ "$arch" != "amd64" ] && [ "$arch" != "x86_64" ]; then
    omd_pre_warn "architecture '${arch}' is outside the primary amd64 target; compatibility is unverified"
  fi
}

omd_pre_check_session() {
  local session_type="${XDG_SESSION_TYPE:-}"
  local wayland_display="${WAYLAND_DISPLAY:-}"
  local x11_display="${DISPLAY:-}"

  if [ -n "$wayland_display" ] || [ "$session_type" = "wayland" ]; then
    omd_pre_info "Session display hint: Wayland (WAYLAND_DISPLAY=${wayland_display:-set}, XDG_SESSION_TYPE=${session_type:-unset})"
    if [ -z "$x11_display" ]; then
      omd_pre_warn "active session appears to be Wayland without X11 DISPLAY set; Oh My Debian targets X11 + i3"
    fi
  elif [ -n "$x11_display" ] || [ "$session_type" = "x11" ]; then
    omd_pre_info "Session display hint: X11 (DISPLAY=${x11_display:-unset}, XDG_SESSION_TYPE=${session_type:-unset})"
  else
    omd_pre_info "Session display hint: non-graphical or TTY/unset (DISPLAY=${x11_display:-unset}, XDG_SESSION_TYPE=${session_type:-unset})"
  fi
}

omd_pre_check_commands() {
  local critical_status=0
  local cmd=""

  # Critical package tools required for inspection and installation
  for cmd in dpkg-query apt-get; do
    if command -v "$cmd" >/dev/null 2>&1; then
      omd_pre_info "Command available: ${cmd}"
    else
      omd_pre_err "Required command missing: ${cmd}"
      critical_status=1
    fi
  done

  # Privilege helper check (non-root users typically rely on sudo)
  if [ "$(id -u)" -eq 0 ]; then
    omd_pre_info "Running as root (UID 0); sudo not needed for root execution"
  elif command -v sudo >/dev/null 2>&1; then
    omd_pre_info "Command available: sudo"
  else
    omd_pre_warn "Command 'sudo' not found for non-root user; package installation will require root or sudo"
  fi

  # Window manager and X11 utilities (warn if not yet installed)
  for cmd in i3 xrandr xrdb xdpyinfo; do
    if command -v "$cmd" >/dev/null 2>&1; then
      omd_pre_info "Desktop/X11 tool available: ${cmd}"
    else
      omd_pre_warn "Desktop/X11 tool not yet installed: ${cmd}"
    fi
  done

  return "$critical_status"
}

omd_pre_check_resources() {
  local mem_total_kb=""
  local mem_avail_kb=""
  local mem_total_mib=""
  local mem_avail_mib=""
  local home_dir="${HOME:-}"
  local target_dir=""
  local disk_info=""

  if [ -r /proc/meminfo ]; then
    mem_total_kb="$(awk '/^MemTotal:[[:space:]]*[0-9]+/ { print $2; exit }' /proc/meminfo 2>/dev/null || true)"
    mem_avail_kb="$(awk '/^MemAvailable:[[:space:]]*[0-9]+/ { print $2; exit }' /proc/meminfo 2>/dev/null || true)"

    if [ -n "$mem_total_kb" ]; then
      mem_total_mib=$((mem_total_kb / 1024))
      if [ -n "$mem_avail_kb" ]; then
        mem_avail_mib=$((mem_avail_kb / 1024))
        omd_pre_info "Memory: ${mem_total_mib} MiB total, ${mem_avail_mib} MiB available"
      else
        omd_pre_info "Memory: ${mem_total_mib} MiB total"
      fi

      if [ "$mem_total_mib" -lt 2048 ]; then
        omd_pre_warn "total RAM (${mem_total_mib} MiB) is below 2048 MiB; keep background apps minimal"
      fi
    else
      omd_pre_warn "could not parse MemTotal from /proc/meminfo"
    fi
  else
    omd_pre_warn "/proc/meminfo not readable; skipping RAM report"
  fi

  if [ -n "$home_dir" ] && [ -d "$home_dir" ]; then
    target_dir="$home_dir"
  else
    target_dir="/"
  fi

  if command -v df >/dev/null 2>&1; then
    disk_info="$(df -hP "$target_dir" 2>/dev/null | awk 'NR==2 { printf "%s available on %s (%s)", $4, $6, $5 }' || true)"
    if [ -n "$disk_info" ]; then
      omd_pre_info "Disk space: ${disk_info}"
    else
      omd_pre_warn "could not determine disk space for ${target_dir}"
    fi
  else
    omd_pre_warn "command 'df' not available; skipping disk space report"
  fi
}

omd_pre_check_existing_configs() {
  local home_dir="${HOME:-}"
  local xdg_config="${XDG_CONFIG_HOME:-}"
  local config_home=""
  local rel_path=""
  local entry_kind=""

  if [ -z "$home_dir" ]; then
    omd_pre_warn "HOME is unset; skipping user configuration conflict check"
    return 0
  fi

  if [ -n "$xdg_config" ]; then
    case "$xdg_config" in
      /*)
        config_home="$xdg_config"
        ;;
      *)
        omd_pre_warn "XDG_CONFIG_HOME is not an absolute path; falling back to ${home_dir}/.config"
        config_home="${home_dir}/.config"
        ;;
    esac
  else
    config_home="${home_dir}/.config"
  fi

  # Check existing user configuration paths that OMD may interact with later
  for rel_path in \
    "${config_home}/i3" \
    "${config_home}/alacritty" \
    "${config_home}/polybar" \
    "${config_home}/dunst" \
    "${config_home}/picom" \
    "${config_home}/fcitx5" \
    "${home_dir}/.Xresources" \
    "${home_dir}/.xsessionrc" \
    "${home_dir}/.xinputrc"
  do
    entry_kind=""
    if [ -L "$rel_path" ]; then
      entry_kind="symlink"
    elif [ -d "$rel_path" ]; then
      entry_kind="directory"
    elif [ -f "$rel_path" ]; then
      entry_kind="regular file"
    elif [ -e "$rel_path" ]; then
      entry_kind="other special entry"
    fi

    if [ -n "$entry_kind" ]; then
      omd_pre_warn "existing ${entry_kind} detected: ${rel_path} (back up before applying OMD configs)"
    fi
  done
}

# ---------------------------------------------------------------------------
# Entrypoint
# ---------------------------------------------------------------------------

omd_pre_main() {
  local critical_failures=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run)
        shift
        ;;
      -h|--help)
        omd_pre_usage
        return 0
        ;;
      *)
        omd_pre_err "unknown option: $1 (use --help for usage)"
        return 1
        ;;
    esac
  done

  omd_pre_info "Running read-only preflight checks (dry-run / inspection mode)"

  if ! omd_pre_check_os_release; then
    critical_failures=$((critical_failures + 1))
  fi

  omd_pre_check_arch
  omd_pre_check_session

  if ! omd_pre_check_commands; then
    critical_failures=$((critical_failures + 1))
  fi

  omd_pre_check_resources
  omd_pre_check_existing_configs

  if [ "$critical_failures" -gt 0 ]; then
    omd_pre_err "preflight failed with ${critical_failures} critical issue(s)"
    return 2
  fi

  omd_pre_info "Preflight checks completed with no blocking errors"
  return 0
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  set -u
  set -o pipefail
  omd_pre_main "$@"
  exit $?
fi
