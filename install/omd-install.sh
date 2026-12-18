#!/usr/bin/env bash
# Oh My Debian — Main Installer Entrypoint
# File: install/omd-install.sh
# Target: Debian 13 (Trixie), amd64, X11 + i3, Bash 5.x
#
# Orchestrates existing Oh My Debian installer modules in order:
#   1. install/modules/00-preflight.sh (read-only preflight checks)
#   2. install/modules/10-packages.sh  (package resolution and installation)
#   3. install/modules/20-configs.sh   (configuration deployment)
#
# Defaults to --dry-run. Package installation may use sudo through its module.
# Configuration deployment is handled by the dedicated config module.

# ---------------------------------------------------------------------------
# Path Resolution
# ---------------------------------------------------------------------------

_OMD_INSTALL_SCRIPT_DIR=""
_OMD_PROJECT_ROOT=""
_OMD_PREFLIGHT_MOD=""
_OMD_PACKAGES_MOD=""
_OMD_CONFIGS_MOD=""
_OMD_PATH_INIT_OK=0

if _OMD_INSTALL_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" && \
   [ -n "$_OMD_INSTALL_SCRIPT_DIR" ] && \
   _OMD_PROJECT_ROOT="$(cd -- "${_OMD_INSTALL_SCRIPT_DIR}/.." && pwd -P)" && \
   [ -n "$_OMD_PROJECT_ROOT" ] && \
   [ -d "$_OMD_PROJECT_ROOT" ]; then
  _OMD_PREFLIGHT_MOD="${_OMD_INSTALL_SCRIPT_DIR}/modules/00-preflight.sh"
  _OMD_PACKAGES_MOD="${_OMD_INSTALL_SCRIPT_DIR}/modules/10-packages.sh"
  _OMD_CONFIGS_MOD="${_OMD_INSTALL_SCRIPT_DIR}/modules/20-configs.sh"
  _OMD_PATH_INIT_OK=1
fi

# ---------------------------------------------------------------------------
# Logging & Usage Helpers
# ---------------------------------------------------------------------------

omd_inst_info() {
  printf '[oh-my-debian:install] INFO: %s\n' "$1"
}

omd_inst_err() {
  printf '[oh-my-debian:install] error: %s\n' "$1" >&2
}

omd_inst_usage() {
  cat <<'EOF'
Usage: install/omd-install.sh [OPTIONS]

Run the Oh My Debian installer orchestration flow for Debian 13 (Trixie).

Options:
  --dry-run                 Run preflight, package planning and config planning (default)
  --apply                   Install missing packages, then deploy user configurations
  --profile <name>          Select an optional profile (repeatable)
                            Supported profiles:
                              amharic-input
                              desktop-effects
  -h, --help                Show this help message and exit
EOF
}

# ---------------------------------------------------------------------------
# Validation Helpers
# ---------------------------------------------------------------------------

omd_inst_is_allowed_profile() {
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

omd_inst_verify_modules() {
  if [ "${_OMD_PATH_INIT_OK:-0}" -ne 1 ] || \
     [ -z "${_OMD_INSTALL_SCRIPT_DIR:-}" ] || \
     [ -z "${_OMD_PROJECT_ROOT:-}" ] || \
     [ ! -d "$_OMD_PROJECT_ROOT" ]; then
    omd_inst_err "failed to resolve project root from script path: ${BASH_SOURCE[0]:-unknown}"
    return 1
  fi

  if [ ! -f "$_OMD_PREFLIGHT_MOD" ] || [ ! -r "$_OMD_PREFLIGHT_MOD" ]; then
    omd_inst_err "preflight module not found or unreadable: $_OMD_PREFLIGHT_MOD"
    return 1
  fi

  if [ ! -f "$_OMD_PACKAGES_MOD" ] || [ ! -r "$_OMD_PACKAGES_MOD" ]; then
    omd_inst_err "package module not found or unreadable: $_OMD_PACKAGES_MOD"
    return 1
  fi

  if [ ! -f "$_OMD_CONFIGS_MOD" ] || [ ! -r "$_OMD_CONFIGS_MOD" ]; then
    omd_inst_err "configuration module not found or unreadable: $_OMD_CONFIGS_MOD"
    return 1
  fi

  return 0
}

# ---------------------------------------------------------------------------
# Main Orchestration Entrypoint
# ---------------------------------------------------------------------------

omd_inst_main() {
  local mode="dry-run"
  local mode_set=""
  local -a profiles=()
  local -A seen_profiles=()

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run)
        if [ -n "$mode_set" ] && [ "$mode_set" != "dry-run" ]; then
          omd_inst_err "conflicting mode options: --dry-run cannot be combined with --apply"
          return 1
        fi
        mode="dry-run"
        mode_set="dry-run"
        shift
        ;;
      --apply)
        if [ -n "$mode_set" ] && [ "$mode_set" != "apply" ]; then
          omd_inst_err "conflicting mode options: --apply cannot be combined with --dry-run"
          return 1
        fi
        mode="apply"
        mode_set="apply"
        shift
        ;;
      --profile)
        if [ "$#" -lt 2 ] || [ -z "$2" ]; then
          omd_inst_err "--profile requires a profile name (amharic-input or desktop-effects)"
          return 1
        fi
        if ! omd_inst_is_allowed_profile "$2"; then
          omd_inst_err "unsupported profile '$2' (allowed: amharic-input, desktop-effects)"
          return 1
        fi
        if [ -z "${seen_profiles[$2]+x}" ]; then
          seen_profiles["$2"]=1
          profiles+=("$2")
        fi
        shift 2
        ;;
      --profile=*)
        local profile_val="${1#--profile=}"
        if [ -z "$profile_val" ]; then
          omd_inst_err "--profile requires a profile name (amharic-input or desktop-effects)"
          return 1
        fi
        if ! omd_inst_is_allowed_profile "$profile_val"; then
          omd_inst_err "unsupported profile '$profile_val' (allowed: amharic-input, desktop-effects)"
          return 1
        fi
        if [ -z "${seen_profiles[$profile_val]+x}" ]; then
          seen_profiles["$profile_val"]=1
          profiles+=("$profile_val")
        fi
        shift
        ;;
      -h|--help)
        omd_inst_usage
        return 0
        ;;
      *)
        omd_inst_err "unknown option: $1 (use --help for usage)"
        return 1
        ;;
    esac
  done

  omd_inst_verify_modules || return 1

  # Step 1: Run read-only preflight checks first; stop on any nonzero exit code.
  omd_inst_info "Starting preflight module: $_OMD_PREFLIGHT_MOD"
  local preflight_rc=0
  bash -- "$_OMD_PREFLIGHT_MOD" --dry-run
  preflight_rc=$?

  if [ "$preflight_rc" -ne 0 ]; then
    omd_inst_err "preflight check failed with exit code ${preflight_rc}; aborting before package phase"
    return "$preflight_rc"
  fi

  # Step 2: Show the package plan without making system changes.
  local -a pkg_plan_args=(--dry-run)
  local prof=""
  for prof in "${profiles[@]}"; do
    pkg_plan_args+=(--profile "$prof")
  done

  omd_inst_info "Showing package installation plan: $_OMD_PACKAGES_MOD"
  local packages_rc=0
  bash -- "$_OMD_PACKAGES_MOD" "${pkg_plan_args[@]}"
  packages_rc=$?

  if [ "$packages_rc" -ne 0 ]; then
    omd_inst_err "package planning failed with status ${packages_rc}"
    return "$packages_rc"
  fi

  # Step 3: Show the configuration plan without making changes.
  omd_inst_info "Showing configuration deployment plan: $_OMD_CONFIGS_MOD"
  local configs_rc=0
  bash -- "$_OMD_CONFIGS_MOD" --dry-run
  configs_rc=$?

  if [ "$configs_rc" -ne 0 ]; then
    omd_inst_err "configuration planning failed with status ${configs_rc}"
    return "$configs_rc"
  fi

  # Dry-run ends after both plans have been displayed.
  if [ "$mode" = "dry-run" ]; then
    omd_inst_info "Dry-run completed. No system or configuration changes were made."
    return 0
  fi

  # Apply mode asks for one confirmation covering both operations.
  if [ ! -t 0 ]; then
    omd_inst_err "--apply requires an interactive terminal for confirmation"
    return 1
  fi

  local reply=""
  printf '\nProceed with the complete Oh My Debian installation? [y/N]: '
  if ! IFS= read -r reply; then
    printf '\n'
    omd_inst_err "confirmation aborted; no changes were made"
    return 1
  fi

  case "$reply" in
    y|Y|yes|YES)
      ;;
    *)
      omd_inst_info "Installation cancelled. No changes were made."
      return 0
      ;;
  esac

  # Step 4: Install packages after confirmation.
  local -a pkg_apply_args=(--apply --yes)
  for prof in "${profiles[@]}"; do
    pkg_apply_args+=(--profile "$prof")
  done

  omd_inst_info "Installing packages: $_OMD_PACKAGES_MOD"
  bash -- "$_OMD_PACKAGES_MOD" "${pkg_apply_args[@]}"
  packages_rc=$?

  if [ "$packages_rc" -ne 0 ]; then
    omd_inst_err "package installation failed with status ${packages_rc}; configuration deployment was not started"
    return "$packages_rc"
  fi

  # Step 5: Deploy configuration after successful package installation.
  omd_inst_info "Deploying configuration: $_OMD_CONFIGS_MOD"
  bash -- "$_OMD_CONFIGS_MOD" --apply --yes
  configs_rc=$?

  if [ "$configs_rc" -ne 0 ]; then
    omd_inst_err "configuration deployment failed with status ${configs_rc}; installed packages are not automatically rolled back"
    return "$configs_rc"
  fi

  omd_inst_info "Orchestration completed successfully."
  return 0
}

# Only enable strict shell options and execute when run directly;
# remain safe and side-effect-free when sourced.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  set -u
  set -o pipefail
  omd_inst_main "$@"
  exit $?
fi
