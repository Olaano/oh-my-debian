#!/usr/bin/env bash
# Oh My Debian — Package Installation Module
# File: install/modules/10-packages.sh
# Target: Debian 13 (Trixie), amd64, X11 + i3
#
# Safely resolves base packages from install/packages.txt plus explicitly
# requested optional profiles from install/profiles/, checks dpkg status, and
# either prints the planned installation (--dry-run, default) or invokes
# `apt-get install --no-install-recommends` after explicit user confirmation.

# ---------------------------------------------------------------------------
# Path Resolution & Constants
# ---------------------------------------------------------------------------

_OMD_PKG_SCRIPT_DIR=""
_OMD_PROJECT_ROOT=""
_OMD_BASE_PKG_FILE=""
_OMD_PROFILES_DIR=""
_OMD_PKG_PATH_INIT_OK=0

if _OMD_PKG_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" && \
   [ -n "$_OMD_PKG_SCRIPT_DIR" ] && \
   _OMD_PROJECT_ROOT="$(cd -- "${_OMD_PKG_SCRIPT_DIR}/../.." && pwd -P)" && \
   [ -n "$_OMD_PROJECT_ROOT" ] && \
   [ -d "$_OMD_PROJECT_ROOT" ]; then
  _OMD_BASE_PKG_FILE="${_OMD_PROJECT_ROOT}/install/packages.txt"
  _OMD_PROFILES_DIR="${_OMD_PROJECT_ROOT}/install/profiles"
  _OMD_PKG_PATH_INIT_OK=1
fi

# ---------------------------------------------------------------------------
# Logging Helpers
# ---------------------------------------------------------------------------

omd_pkg_log() {
  printf '[oh-my-debian:packages] %s\n' "$1"
}

omd_pkg_err() {
  printf '[oh-my-debian:packages] error: %s\n' "$1" >&2
}

omd_pkg_usage() {
  cat <<'EOF'
Usage: install/modules/10-packages.sh [OPTIONS]

Install base Debian 13 packages for Oh My Debian and optional selected profiles.

Options:
  --dry-run                 Show planned packages without making changes (default)
  --apply                   Install missing packages after interactive confirmation
  --yes                     Skip confirmation (for orchestrator use with --apply)
  --profile <name>          Include an optional package profile (repeatable)
                            Supported profiles:
                              amharic-input
                              desktop-effects
  -h, --help                Show this help message and exit
EOF
}

# ---------------------------------------------------------------------------
# Validation & Parsing Helpers
# ---------------------------------------------------------------------------

# Validate Debian package name syntax according to Debian Policy:
# Must start with an alphanumeric character, be at least 2 characters long,
# and contain only lowercase letters [a-z], digits [0-9], plus (+), minus (-),
# or dot (.).
omd_pkg_is_valid_name() {
  local pkg="$1"
  [[ "$pkg" =~ ^[a-z0-9][a-z0-9+.-]+$ ]]
}

# Validate supported profile names against an explicit allowlist to prevent
# path traversal or arbitrary file reads.
omd_pkg_is_allowed_profile() {
  local profile="$1"
  case "$profile" in
    amharic-input|desktop-effects)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Safely read a package list file line-by-line without sourcing or executing it.
# Strips blank lines and `#` comments, validates package names, and appends
# deduplicated entries to the caller-named array variable.
omd_pkg_parse_file() {
  local file_path="$1"
  local -n out_packages_ref="$2"
  local -n seen_map_ref="$3"

  if [ ! -f "$file_path" ]; then
    omd_pkg_err "package list file not found: $file_path"
    return 1
  fi

  if [ ! -r "$file_path" ]; then
    omd_pkg_err "package list file is not readable: $file_path"
    return 1
  fi

  local line_num=0
  local raw_line=""
  local trimmed=""

  while IFS= read -r raw_line || [ -n "$raw_line" ]; do
    line_num=$((line_num + 1))

    # Strip trailing carriage return if present
    raw_line="${raw_line%$'\r'}"

    # Remove `#` comments
    trimmed="${raw_line%%#*}"

    # Trim leading and trailing whitespace
    trimmed="${trimmed#"${trimmed%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"

    # Skip empty lines
    [ -z "$trimmed" ] && continue

    # Reject lines with internal whitespace or invalid Debian package characters
    if ! omd_pkg_is_valid_name "$trimmed"; then
      omd_pkg_err "invalid package name in ${file_path}:${line_num}: '${trimmed}'"
      return 1
    fi

    # Deduplicate while preserving first-seen order
    if [ -z "${seen_map_ref[$trimmed]+x}" ]; then
      seen_map_ref["$trimmed"]=1
      out_packages_ref+=("$trimmed")
    fi
  done <"$file_path"

  return 0
}

# Return 0 if the package is currently installed (`install ok installed`),
# 1 otherwise.
omd_pkg_is_installed() {
  local pkg="$1"
  local status=""

  status="$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null || true)"
  [ "$status" = "install ok installed" ]
}

# ---------------------------------------------------------------------------
# Main Module Entrypoint
# ---------------------------------------------------------------------------

omd_pkg_main() {
  local mode="dry-run"
  local auto_confirm=0
  local -a selected_profiles=()
  local -A seen_profiles=()

  if [ "${_OMD_PKG_PATH_INIT_OK:-0}" -ne 1 ] || \
     [ -z "${_OMD_PKG_SCRIPT_DIR:-}" ] || \
     [ -z "${_OMD_PROJECT_ROOT:-}" ] || \
     [ ! -d "${_OMD_PROJECT_ROOT}" ]; then
    omd_pkg_err "failed to resolve Oh My Debian project root from script location: ${BASH_SOURCE[0]:-unknown}"
    return 1
  fi

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run)
        mode="dry-run"
        shift
        ;;
      --apply)
        mode="apply"
        shift
        ;;
      --yes)
        auto_confirm=1
        shift
        ;;
      --profile)
        if [ "$#" -lt 2 ] || [ -z "$2" ]; then
          omd_pkg_err "--profile requires a profile name (amharic-input or desktop-effects)"
          return 1
        fi
        if ! omd_pkg_is_allowed_profile "$2"; then
          omd_pkg_err "unsupported profile '$2' (allowed: amharic-input, desktop-effects)"
          return 1
        fi
        if [ -z "${seen_profiles[$2]+x}" ]; then
          seen_profiles["$2"]=1
          selected_profiles+=("$2")
        fi
        shift 2
        ;;
      --profile=*)
        local profile_val="${1#--profile=}"
        if [ -z "$profile_val" ]; then
          omd_pkg_err "--profile requires a profile name (amharic-input or desktop-effects)"
          return 1
        fi
        if ! omd_pkg_is_allowed_profile "$profile_val"; then
          omd_pkg_err "unsupported profile '$profile_val' (allowed: amharic-input, desktop-effects)"
          return 1
        fi
        if [ -z "${seen_profiles[$profile_val]+x}" ]; then
          seen_profiles["$profile_val"]=1
          selected_profiles+=("$profile_val")
        fi
        shift
        ;;
      -h|--help)
        omd_pkg_usage
        return 0
        ;;
      *)
        omd_pkg_err "unknown option: $1 (use --help for usage)"
        return 1
        ;;
    esac
  done

  if [ "$auto_confirm" -eq 1 ] && [ "$mode" != "apply" ]; then
    omd_pkg_err "--yes can only be used together with --apply"
    return 1
  fi

  # Verify required Debian package management tools exist
  if ! command -v dpkg-query >/dev/null 2>&1; then
    omd_pkg_err "required command 'dpkg-query' is not available"
    return 1
  fi

  if ! command -v apt-get >/dev/null 2>&1; then
    omd_pkg_err "required command 'apt-get' is not available"
    return 1
  fi

  # Collect base packages first, followed by any explicitly selected profiles
  local -a all_packages=()
  # shellcheck disable=SC2034 # Modified indirectly through omd_pkg_parse_file nameref.
  local -A seen_packages=()

  omd_pkg_parse_file "$_OMD_BASE_PKG_FILE" all_packages seen_packages || return 1

  local profile=""
  for profile in "${selected_profiles[@]}"; do
    omd_pkg_parse_file "${_OMD_PROFILES_DIR}/${profile}.txt" all_packages seen_packages || return 1
  done

  if [ "${#all_packages[@]}" -eq 0 ]; then
    omd_pkg_err "no valid packages found in selected package lists"
    return 1
  fi

  # Partition packages into already-installed and missing
  local -a installed_packages=()
  local -a missing_packages=()
  local pkg=""

  for pkg in "${all_packages[@]}"; do
    if omd_pkg_is_installed "$pkg"; then
      installed_packages+=("$pkg")
    else
      missing_packages+=("$pkg")
    fi
  done

  omd_pkg_log "Mode: ${mode}"
  omd_pkg_log "Base list: ${_OMD_BASE_PKG_FILE}"
  if [ "${#selected_profiles[@]}" -gt 0 ]; then
    omd_pkg_log "Selected profiles: ${selected_profiles[*]}"
  else
    omd_pkg_log "Selected profiles: none"
  fi
  omd_pkg_log "Total unique requested packages: ${#all_packages[@]} (already installed: ${#installed_packages[@]}, missing: ${#missing_packages[@]})"

  if [ "${#missing_packages[@]}" -eq 0 ]; then
    omd_pkg_log "All requested packages are already installed. Nothing to do."
    return 0
  fi

  printf '\nMissing packages to install (%d):\n' "${#missing_packages[@]}"
  for pkg in "${missing_packages[@]}"; do
    printf '  - %s\n' "$pkg"
  done
  printf '\n'

  if [ "$mode" = "dry-run" ]; then
    omd_pkg_log "Dry-run complete. No system changes were made."
    omd_pkg_log "Planned command: sudo apt-get install --no-install-recommends ${missing_packages[*]}"
    return 0
  fi

  # Standalone apply mode requires explicit user confirmation.
  if [ "$auto_confirm" -ne 1 ]; then
    if [ ! -t 0 ]; then
      omd_pkg_err "--apply requires an interactive terminal for confirmation"
      return 1
    fi

    local reply=""
    printf 'Proceed with installing these %d missing package(s) via apt-get? [y/N]: ' "${#missing_packages[@]}"
    if ! IFS= read -r reply; then
      printf '\n'
      omd_pkg_err "confirmation aborted; no packages were installed"
      return 1
    fi

    case "$reply" in
      y|Y|yes|YES)
        ;;
      *)
        omd_pkg_log "Installation cancelled by user. No changes were made."
        return 0
        ;;
    esac
  fi

  # Check privilege escalation only after user confirms installation
  if [ "$(id -u)" -eq 0 ]; then
    omd_pkg_log "Refreshing APT package indexes..."
    if ! apt-get update; then
      omd_pkg_err "apt-get update failed; no packages were installed"
      return 1
    fi

    if ! apt-get install --no-install-recommends -- "${missing_packages[@]}"; then
      omd_pkg_err "apt-get install failed"
      return 1
    fi
  else
    if ! command -v sudo >/dev/null 2>&1; then
      omd_pkg_err "'sudo' is required to install packages as a non-root user, but was not found"
      return 1
    fi

    omd_pkg_log "Requesting sudo authorization..."
    if ! sudo -v; then
      omd_pkg_err "sudo authorization failed; aborting installation"
      return 1
    fi

    omd_pkg_log "Refreshing APT package indexes..."
    if ! sudo apt-get update; then
      omd_pkg_err "sudo apt-get update failed; no packages were installed"
      return 1
    fi

    if ! sudo apt-get install --no-install-recommends -- "${missing_packages[@]}"; then
      omd_pkg_err "apt-get install failed"
      return 1
    fi
  fi

  omd_pkg_log "Package installation completed successfully."
  return 0
}

# Only enable strict shell options and execute when invoked directly;
# remain safe and side-effect-free if sourced by another script or test suite.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  set -u
  set -o pipefail
  omd_pkg_main "$@"
  exit $?
fi
