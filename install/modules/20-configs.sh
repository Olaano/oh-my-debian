#!/usr/bin/env bash
# Oh My Debian — Configuration Deployment Module
# File: install/modules/20-configs.sh
# Target: Debian 13 (Trixie), amd64, X11 + i3, Bash 5.x
# Reference hardware: Intel Core i3 M380, 4 GB RAM
#
# Deploys Oh My Debian desktop configuration files into user configuration
# directories with path/symlink validation, idempotency checks, atomic
# staging + rename, pre-rename pending undo registration, rollback on
# partial failure or INT/TERM/HUP/EXIT signals, and a rollback manifest.
#
# Ownership policy:
# - System/ancestor directories outside managed user roots (e.g., `/`,
#   `/home`, `/home/<user>`, or ancestors of a custom `XDG_CONFIG_HOME`) may
#   have standard system or parent ownership, while symlinks are always rejected.
# - Managed user configuration trees (`$config_home` and `$home_dir/.Xresources`),
#   state/backup directories (`$state_dir`, `$backup_base_dir`), manifest file,
#   and deployed destination files must be owned by the current user UID when
#   they exist.
#
# Crash, signal, and concurrency limitations:
# - Handles INT, TERM, HUP, and EXIT while an apply transaction is active by
#   cleaning staging/partial backup files and attempting rollback while
#   deferring INT/TERM/HUP during critical creation/registration, rollback,
#   and transaction commit finalization.
# - During `backup-replace` operations, `mv -T -f` swaps the staged file onto
#   the destination after pre-rename hash/identity verification; a concurrent
#   external process modifying the destination in the narrow window between
#   verification and `mv -T -f` is a known TOCTOU limitation in shell scripts.
# - Does not protect against SIGKILL (`kill -9`), power loss, or underlying
#   filesystem/hardware failures; any incomplete state or rollback error is
#   reported explicitly.
#
# Never runs as root, never uses sudo or eval, never deletes unrelated files,
# never modifies system-wide settings, and never auto-enables Fcitx 5.

# ---------------------------------------------------------------------------
# Path Resolution
# ---------------------------------------------------------------------------

_OMD_CFG_SCRIPT_DIR=""
_OMD_PROJECT_ROOT=""
_OMD_CONFIG_SRC_DIR=""
_OMD_CFG_PATH_INIT_OK=0

if _OMD_CFG_SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)" && \
   [ -n "$_OMD_CFG_SCRIPT_DIR" ] && \
   _OMD_PROJECT_ROOT="$(cd -- "${_OMD_CFG_SCRIPT_DIR}/../.." && pwd -P)" && \
   [ -n "$_OMD_PROJECT_ROOT" ] && \
   [ -d "$_OMD_PROJECT_ROOT" ]; then
  _OMD_CONFIG_SRC_DIR="${_OMD_PROJECT_ROOT}/config"
  if [ -d "$_OMD_CONFIG_SRC_DIR" ] && [ ! -L "$_OMD_CONFIG_SRC_DIR" ]; then
    _OMD_CFG_PATH_INIT_OK=1
  fi
fi

# ---------------------------------------------------------------------------
# Active Transaction State (Used by Rollback and Signal Trap During Apply)
# ---------------------------------------------------------------------------

_OMD_CFG_TX_ACTIVE=0
_OMD_CFG_TX_IN_ROLLBACK=0
_OMD_CFG_TX_FINALIZED=0
_OMD_CFG_TX_ID=""
_OMD_CFG_TX_TS=""
_OMD_CFG_TX_MANIFEST=""
_OMD_CFG_TX_MANIFEST_CREATED=0
_OMD_CFG_TX_MANIFEST_DEV=""
_OMD_CFG_TX_MANIFEST_INO=""

# Parallel arrays for transaction tracking (avoids delimiter collisions in
# paths containing spaces, colons, pipes, or tabs; never stores control chars).
_OMD_CFG_TX_TEMP_FILES=()
_OMD_CFG_TX_PARTIAL_BACKUPS=()
_OMD_CFG_TX_CREATED_DIRS=()

# Undo operation arrays (indexed 0..N-1 in execution order):
#   op_kind     : "created" | "replaced"
#   op_phase    : "pending" | "committed"
#   op_dest     : destination path
#   op_owned_rt : required ownership root for destination validation
#   op_expected : expected staged/deployed SHA-256 once staged ("-" only if unverified)
#   op_backup   : backup file path ("-" for "created")
#   op_orig_hash: original destination SHA-256 before replacement ("-" for "created")
#   op_orig_mode: original octal mode before replacement ("" for "created")
#   op_orig_id  : original `<dev>:<ino>` before replacement ("-" for "created")
#   op_dep_id   : deployed `<dev>:<ino>` once placed ("-")
_OMD_CFG_TX_UNDO_KIND=()
_OMD_CFG_TX_UNDO_PHASE=()
_OMD_CFG_TX_UNDO_DEST=()
_OMD_CFG_TX_UNDO_OWNED_ROOT=()
_OMD_CFG_TX_UNDO_EXPECTED=()
_OMD_CFG_TX_UNDO_BACKUP=()
_OMD_CFG_TX_UNDO_ORIG_HASH=()
_OMD_CFG_TX_UNDO_ORIG_MODE=()
_OMD_CFG_TX_UNDO_ORIG_ID=()
_OMD_CFG_TX_UNDO_DEP_ID=()

# Delimiter-free parallel arrays for the validated deployment plan (supports
# spaces, pipes, colons, and arbitrary non-control path characters).
_OMD_CFG_PLAN_KIND=()
_OMD_CFG_PLAN_REQUIRED=()
_OMD_CFG_PLAN_COMPONENT=()
_OMD_CFG_PLAN_SRC=()
_OMD_CFG_PLAN_DEST=()
_OMD_CFG_PLAN_OWNED_ROOT=()
_OMD_CFG_PLAN_ACTION=()
_OMD_CFG_PLAN_REASON=()
_OMD_CFG_PLAN_MODE=()

# ---------------------------------------------------------------------------
# Logging & Usage Helpers
# ---------------------------------------------------------------------------

omd_cfg_info() {
  printf '[oh-my-debian:configs] INFO: %s\n' "$1"
}

omd_cfg_warn() {
  printf '[oh-my-debian:configs] WARN: %s\n' "$1" >&2
}

omd_cfg_err() {
  printf '[oh-my-debian:configs] error: %s\n' "$1" >&2
}

omd_cfg_usage() {
  cat <<'EOF'
Usage: install/modules/20-configs.sh [OPTIONS]

Deploy Oh My Debian user desktop configurations safely with backups and a
deployment manifest.

Options:
  --dry-run                 Preview deployment actions without modifying files (default)
  --apply                   Apply planned configuration changes after confirmation
  --yes                     Skip confirmation (for orchestrator use with --apply)
  -h, --help                Show this help message and exit

Exit codes:
  0  Completed successfully (or dry-run / cancelled by user)
  1  Invalid arguments, unsafe environment, validation failure, or apply error
EOF
}

# ---------------------------------------------------------------------------
# Signal Guard Helpers
# ---------------------------------------------------------------------------

# Defer INT/TERM/HUP during critical creation/registration, rollback, or commit
# finalization so signals cannot interrupt mid-registration.
omd_cfg_defer_signals() {
  trap '' INT TERM HUP
}

omd_cfg_restore_apply_signal_traps() {
  if [ "${_OMD_CFG_TX_ACTIVE:-0}" -eq 1 ] && [ "${_OMD_CFG_TX_IN_ROLLBACK:-0}" -eq 1 ]; then
    trap '' INT TERM HUP
    trap - EXIT
  elif [ "${_OMD_CFG_TX_ACTIVE:-0}" -eq 1 ] && [ "${_OMD_CFG_TX_IN_ROLLBACK:-0}" -eq 0 ] && [ "${_OMD_CFG_TX_FINALIZED:-0}" -eq 0 ]; then
    trap 'omd_cfg_on_signal INT' INT
    trap 'omd_cfg_on_signal TERM' TERM
    trap 'omd_cfg_on_signal HUP' HUP
    trap 'omd_cfg_on_exit' EXIT
  else
    trap - INT TERM HUP EXIT
  fi
}

omd_cfg_clear_signal_traps() {
  trap - INT TERM HUP EXIT
}

# ---------------------------------------------------------------------------
# Path Splitting, Validation & Safety Helpers
# ---------------------------------------------------------------------------

omd_cfg_current_uid() {
  local uid=""
  uid="$(id -u 2>/dev/null)" || return 1
  case "$uid" in
    ""|*[!0-9]*) return 1 ;;
    *) printf '%s\n' "$uid" ;;
  esac
}

# Return `<dev>:<ino>` for an existing non-symlink path using `stat`.
omd_cfg_file_dev_ino() {
  local file_path="$1"
  if [ -L "$file_path" ] || [ ! -e "$file_path" ]; then
    return 1
  fi
  local id_str=""
  id_str="$(stat -c '%d:%i' -- "$file_path" 2>/dev/null)" || return 1
  case "$id_str" in
    *:*)
      local d="${id_str%%:*}"
      local i="${id_str#*:}"
      if [ -n "$d" ] && [ -n "$i" ]; then
        printf '%s\n' "$id_str"
        return 0
      fi
      ;;
  esac
  return 1
}

# Check whether a single character contains an ASCII control byte (0x00..0x1F or 0x7F).
omd_cfg_is_control_char() {
  local ch="$1"
  local ord=""
  LC_ALL=C printf -v ord '%d' "'$ch" 2>/dev/null || return 1
  if [ "$ord" -lt 32 ] || [ "$ord" -eq 127 ]; then
    return 0
  fi
  return 1
}

# Split an absolute path into non-empty components without glob expansion or
# unquoted pathname expansion. Rejects control characters and '.' or '..'.
omd_cfg_split_abs_path() {
  local p="$1"
  local -n out_parts_ref="$2"
  out_parts_ref=()

  [ -n "$p" ] || return 1
  [[ "$p" == /* ]] || return 1

  local len="${#p}"
  local i=0
  local seg=""
  local ch=""

  while [ "$i" -lt "$len" ]; do
    ch="${p:i:1}"
    if omd_cfg_is_control_char "$ch"; then
      out_parts_ref=()
      return 1
    fi
    if [ "$ch" = "/" ]; then
      if [ -n "$seg" ]; then
        if [ "$seg" = "." ] || [ "$seg" = ".." ]; then
          out_parts_ref=()
          return 1
        fi
        out_parts_ref+=("$seg")
        seg=""
      fi
    else
      seg+="$ch"
    fi
    i=$((i + 1))
  done

  if [ -n "$seg" ]; then
    if [ "$seg" = "." ] || [ "$seg" = ".." ]; then
      out_parts_ref=()
      return 1
    fi
    out_parts_ref+=("$seg")
  fi

  return 0
}

# Validate that `p` is an absolute path without '.' or '..' segments or
# control characters, and that environment paths (HOME, XDG_CONFIG_HOME,
# XDG_STATE_HOME) do not contain internal delimiters (`|`, `:`). Spaces and
# normal path characters are allowed.
omd_cfg_is_safe_abs_path() {
  local p="$1"
  local strict_env="${2:-0}"
  local -a parts=()

  omd_cfg_split_abs_path "$p" parts || return 1

  if [ "$strict_env" = "1" ]; then
    if [[ "$p" == *"|"* ]] || [[ "$p" == *":"* ]]; then
      return 1
    fi
  fi

  return 0
}

# Normalize an absolute path by collapsing redundant slashes without resolving
# symlinks, returning the canonical string on stdout.
omd_cfg_canonical_abs_path() {
  local p="$1"
  local -a parts=()
  omd_cfg_split_abs_path "$p" parts || return 1

  if [ "${#parts[@]}" -eq 0 ]; then
    printf '/\n'
    return 0
  fi

  local out=""
  local seg=""
  for seg in "${parts[@]}"; do
    out+="/${seg}"
  done
  printf '%s\n' "$out"
}

# Verify that `candidate_path` equals (when allow_exact=1) or lies strictly
# inside `root_dir` without escaping or traversing through symlinks.
omd_cfg_is_within_root() {
  local candidate_path="$1"
  local root_dir="$2"
  local allow_exact="${3:-0}"

  local norm_cand=""
  local norm_root=""
  norm_cand="$(omd_cfg_canonical_abs_path "$candidate_path")" || return 1
  norm_root="$(omd_cfg_canonical_abs_path "$root_dir")" || return 1

  local -a cand_parts=()
  local -a root_parts=()
  omd_cfg_split_abs_path "$norm_cand" cand_parts || return 1
  omd_cfg_split_abs_path "$norm_root" root_parts || return 1

  local r_len="${#root_parts[@]}"
  local c_len="${#cand_parts[@]}"

  if [ "$r_len" -gt 0 ]; then
    if [ "$c_len" -lt "$r_len" ]; then
      return 1
    fi
    local idx=0
    while [ "$idx" -lt "$r_len" ]; do
      if [ "${cand_parts[$idx]}" != "${root_parts[$idx]}" ]; then
        return 1
      fi
      idx=$((idx + 1))
    done
  fi

  if [ "$c_len" -eq "$r_len" ] && [ "$allow_exact" != "1" ]; then
    return 1
  fi

  local cur=""
  if [ "$r_len" -eq 0 ]; then
    cur=""
  else
    local j=0
    while [ "$j" -lt "$r_len" ]; do
      cur+="/${root_parts[$j]}"
      j=$((j + 1))
    done
    if [ -L "$cur" ]; then
      return 1
    fi
  fi

  local k="$r_len"
  while [ "$k" -lt "$c_len" ]; do
    cur+="/${cand_parts[$k]}"
    if [ -L "$cur" ]; then
      return 1
    fi
    if [ ! -e "$cur" ]; then
      break
    fi
    k=$((k + 1))
  done

  return 0
}

# Validate every existing component of `target_path` from '/' downward:
# - Never follows or allows symlinks on any existing prefix or final path.
# - Enforces current-user UID ownership starting at `owned_from_root`
#   (when non-empty), allowing system-owned ancestor paths above it.
# - When `require_private_dir=1`, rejects group- or world-writable
#   directories at or below `owned_from_root`.
omd_cfg_validate_existing_chain() {
  local target_path="$1"
  local owned_from_root="$2"
  local require_private_dir="$3"

  local norm_target=""
  norm_target="$(omd_cfg_canonical_abs_path "$target_path")" || return 1

  local -a target_parts=()
  omd_cfg_split_abs_path "$norm_target" target_parts || return 1

  local expected_uid=""
  expected_uid="$(omd_cfg_current_uid)" || return 1

  local norm_owned_root=""
  local -a owned_parts=()
  local has_owned_root=0
  if [ -n "$owned_from_root" ]; then
    norm_owned_root="$(omd_cfg_canonical_abs_path "$owned_from_root")" || return 1
    omd_cfg_split_abs_path "$norm_owned_root" owned_parts || return 1
    has_owned_root=1
  fi

  local cur=""
  local idx=0
  local total="${#target_parts[@]}"

  while [ "$idx" -lt "$total" ]; do
    cur+="/${target_parts[$idx]}"

    if [ -L "$cur" ]; then
      omd_cfg_err "unexpected symlink in path chain: '$cur'"
      return 1
    fi

    if [ ! -e "$cur" ]; then
      break
    fi

    local in_owned_scope=0
    if [ "$has_owned_root" -eq 1 ]; then
      local o_len="${#owned_parts[@]}"
      local cur_len=$((idx + 1))
      if [ "$o_len" -eq 0 ]; then
        in_owned_scope=1
      elif [ "$cur_len" -ge "$o_len" ]; then
        local match=1
        local m=0
        while [ "$m" -lt "$o_len" ]; do
          if [ "${target_parts[$m]}" != "${owned_parts[$m]}" ]; then
            match=0
            break
          fi
          m=$((m + 1))
        done
        if [ "$match" -eq 1 ]; then
          in_owned_scope=1
        fi
      fi
    fi

    if [ "$in_owned_scope" -eq 1 ]; then
      local st_uid=""
      st_uid="$(stat -c '%u' -- "$cur" 2>/dev/null)" || return 1
      if [ "$st_uid" != "$expected_uid" ]; then
        omd_cfg_err "managed path '$cur' is owned by UID '$st_uid', expected current UID '$expected_uid'"
        return 1
      fi

      if [ "$require_private_dir" = "1" ] && [ -d "$cur" ]; then
        local st_mode=""
        st_mode="$(stat -c '%a' -- "$cur" 2>/dev/null)" || return 1
        local g_digit="${st_mode: -2:1}"
        local o_digit="${st_mode: -1:1}"
        case "$g_digit" in
          2|3|6|7)
            omd_cfg_err "private directory '$cur' is group-writable (mode $st_mode)"
            return 1
            ;;
        esac
        case "$o_digit" in
          2|3|6|7)
            omd_cfg_err "private directory '$cur' is world-writable (mode $st_mode)"
            return 1
            ;;
        esac
      fi
    fi

    idx=$((idx + 1))
  done

  return 0
}

# Find the nearest existing validated ancestor directory for `full_dir`
# (starting at `full_dir` and walking upward to `/` if needed) and verify
# there are no symlinks along the path to `full_dir`. Prints the existing
# nearest ancestor on stdout.
omd_cfg_find_existing_ancestor() {
  local full_dir="$1"
  local norm_full=""
  norm_full="$(omd_cfg_canonical_abs_path "$full_dir")" || return 1

  omd_cfg_validate_existing_chain "$norm_full" "" "0" || return 1

  local -a parts=()
  omd_cfg_split_abs_path "$norm_full" parts || return 1

  local total="${#parts[@]}"
  local len="$total"

  while [ "$len" -gt 0 ]; do
    local cand=""
    local i=0
    while [ "$i" -lt "$len" ]; do
      cand+="/${parts[$i]}"
      i=$((i + 1))
    done

    if [ -L "$cand" ]; then
      omd_cfg_err "unexpected symlink in ancestor path: '$cand'"
      return 1
    fi

    if [ -e "$cand" ]; then
      if [ ! -d "$cand" ]; then
        omd_cfg_err "ancestor '$cand' exists but is not a directory"
        return 1
      fi
      printf '%s\n' "$cand"
      return 0
    fi

    len=$((len - 1))
  done

  if [ ! -d "/" ] || [ -L "/" ]; then
    omd_cfg_err "root directory '/' is missing or invalid"
    return 1
  fi

  printf '/\n'
  return 0
}

# Create directories step-by-step from a validated root, deferring INT/TERM/HUP
# around each `mkdir` + registration step and registering ONLY directories
# newly created by this call (never pre-existing directories).
omd_cfg_safe_mkdir_chain() {
  local base_root="$1"
  local full_dir="$2"
  local mode="$3"
  local owned_from_root="$4"
  local require_private_dir="$5"
  local created_dirs_var="${6:-}"

  local norm_root=""
  local norm_full=""
  norm_root="$(omd_cfg_canonical_abs_path "$base_root")" || return 1
  norm_full="$(omd_cfg_canonical_abs_path "$full_dir")" || return 1

  omd_cfg_is_within_root "$norm_full" "$norm_root" "1" || {
    omd_cfg_err "directory '$norm_full' escapes allowed root '$norm_root'"
    return 1
  }

  omd_cfg_validate_existing_chain "$norm_full" "$owned_from_root" "$require_private_dir" || return 1

  if [ ! -d "$norm_root" ] || [ -L "$norm_root" ]; then
    omd_cfg_err "allowed base root '$norm_root' is missing or is a symlink"
    return 1
  fi

  local -a root_parts=()
  local -a full_parts=()
  omd_cfg_split_abs_path "$norm_root" root_parts || return 1
  omd_cfg_split_abs_path "$norm_full" full_parts || return 1

  local cur=""
  local idx=0
  local r_len="${#root_parts[@]}"
  while [ "$idx" -lt "$r_len" ]; do
    cur+="/${root_parts[$idx]}"
    idx=$((idx + 1))
  done

  local f_len="${#full_parts[@]}"
  while [ "$idx" -lt "$f_len" ]; do
    cur+="/${full_parts[$idx]}"

    if [ -L "$cur" ]; then
      omd_cfg_err "refusing to traverse or replace symlink directory: '$cur'"
      return 1
    fi

    if [ -e "$cur" ]; then
      if [ ! -d "$cur" ]; then
        omd_cfg_err "expected directory at '$cur', but found non-directory"
        return 1
      fi
    else
      omd_cfg_defer_signals
      if ! mkdir -m "$mode" -- "$cur"; then
        omd_cfg_restore_apply_signal_traps
        omd_cfg_err "failed to create directory '$cur'"
        return 1
      fi
      if [ -L "$cur" ] || [ ! -d "$cur" ]; then
        omd_cfg_restore_apply_signal_traps
        omd_cfg_err "directory verification failed after creation: '$cur'"
        return 1
      fi
      if [ -n "$created_dirs_var" ]; then
        local -n out_dirs_ref="$created_dirs_var"
        out_dirs_ref+=("$cur")
      fi
      omd_cfg_restore_apply_signal_traps
    fi

    idx=$((idx + 1))
  done

  return 0
}

# Compute SHA-256 hex digest of a regular file (never following a symlink).
omd_cfg_sha256() {
  local file_path="$1"
  if [ -L "$file_path" ] || [ ! -f "$file_path" ]; then
    return 1
  fi

  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum -- "$file_path" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 -- "$file_path" | awk '{ print $1 }'
  else
    omd_cfg_err "neither sha256sum nor shasum is available for content comparison"
    return 1
  fi
}

# ---------------------------------------------------------------------------
# Manifest Validation & Recording Helpers
# ---------------------------------------------------------------------------

# Validate manifest safety before reading or writing (including dry-run).
# Rejects symlinks, invalid ownership, group/world write permissions, or
# malformed records without sourcing or executing manifest contents.
omd_cfg_validate_manifest() {
  local manifest_file="$1"
  local state_dir="$2"

  omd_cfg_is_within_root "$manifest_file" "$state_dir" "0" || {
    omd_cfg_err "manifest path '$manifest_file' escapes state directory '$state_dir'"
    return 1
  }

  omd_cfg_validate_existing_chain "$manifest_file" "$state_dir" "1" || return 1

  if [ ! -e "$manifest_file" ]; then
    return 0
  fi

  if [ -L "$manifest_file" ] || [ ! -f "$manifest_file" ] || [ ! -r "$manifest_file" ]; then
    omd_cfg_err "manifest '$manifest_file' is a symlink, not a regular file, or not readable"
    return 1
  fi

  local expected_uid=""
  expected_uid="$(omd_cfg_current_uid)" || return 1
  local st_uid=""
  st_uid="$(stat -c '%u' -- "$manifest_file" 2>/dev/null)" || return 1
  if [ "$st_uid" != "$expected_uid" ]; then
    omd_cfg_err "manifest '$manifest_file' owner UID '$st_uid' does not match current UID '$expected_uid'"
    return 1
  fi

  local st_mode=""
  st_mode="$(stat -c '%a' -- "$manifest_file" 2>/dev/null)" || return 1
  local g_digit="${st_mode: -2:1}"
  local o_digit="${st_mode: -1:1}"
  case "$g_digit" in
    2|3|6|7)
      omd_cfg_err "manifest '$manifest_file' is group-writable (mode $st_mode)"
      return 1
      ;;
  esac
  case "$o_digit" in
    2|3|6|7)
      omd_cfg_err "manifest '$manifest_file' is world-writable (mode $st_mode)"
      return 1
      ;;
  esac

  if ! awk -F '\t' '
    NF != 8 { exit 1 }
    $1 != "DEPLOY" && $1 != "CREATE" && $1 != "ROLLBACK_RESTORE" && $1 != "ROLLBACK_REMOVE" && $1 != "ROLLBACK_FAIL" { exit 1 }
  ' "$manifest_file" >/dev/null 2>&1; then
    omd_cfg_err "manifest '$manifest_file' contains malformed or unexpected records"
    return 1
  fi

  return 0
}

# Check whether a prior deployment record exists for dest_path with src_hash.
omd_cfg_manifest_has_entry() {
  local manifest_file="$1"
  local dest_path="$2"
  local src_hash="$3"

  [ -f "$manifest_file" ] && [ ! -L "$manifest_file" ] || return 1

  OMD_CFG_MATCH_DEST="$dest_path" awk -F '\t' -v h="$src_hash" '
    NF == 8 && ($1 == "DEPLOY" || $1 == "CREATE") && $4 == ENVIRON["OMD_CFG_MATCH_DEST"] && $5 == h { found = 1; exit }
    END { exit (found ? 0 : 1) }
  ' "$manifest_file"
}

# Append an 8-field record to the manifest while preserving all prior records:
#   record_type<TAB>tx_id<TAB>timestamp_utc<TAB>dest_path<TAB>content_sha256<TAB>backup_path<TAB>orig_hash<TAB>status
omd_cfg_append_manifest() {
  local manifest_file="$1"
  local state_dir="$2"
  local rec_type="$3"
  local tx_id="$4"
  local ts="$5"
  local dest_path="$6"
  local content_hash="$7"
  local backup_path="$8"
  local orig_hash="$9"
  local status="${10}"

  omd_cfg_validate_manifest "$manifest_file" "$state_dir" || return 1

  if [ ! -e "$manifest_file" ] || [ ! -w "$manifest_file" ]; then
    omd_cfg_err "manifest file is missing or not writable: '$manifest_file'"
    return 1
  fi

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "$rec_type" "$tx_id" "$ts" "$dest_path" "$content_hash" "$backup_path" "$orig_hash" "$status" \
    >>"$manifest_file"
}

# ---------------------------------------------------------------------------
# Deployment Plan Construction & Validation (Delimiter-Free Parallel Arrays)
# ---------------------------------------------------------------------------

omd_cfg_reset_plan() {
  _OMD_CFG_PLAN_KIND=()
  _OMD_CFG_PLAN_REQUIRED=()
  _OMD_CFG_PLAN_COMPONENT=()
  _OMD_CFG_PLAN_SRC=()
  _OMD_CFG_PLAN_DEST=()
  _OMD_CFG_PLAN_OWNED_ROOT=()
  _OMD_CFG_PLAN_ACTION=()
  _OMD_CFG_PLAN_REASON=()
  _OMD_CFG_PLAN_MODE=()
}

omd_cfg_add_plan_item() {
  _OMD_CFG_PLAN_KIND+=("$1")
  _OMD_CFG_PLAN_REQUIRED+=("$2")
  _OMD_CFG_PLAN_COMPONENT+=("$3")
  _OMD_CFG_PLAN_SRC+=("$4")
  _OMD_CFG_PLAN_DEST+=("$5")
  _OMD_CFG_PLAN_OWNED_ROOT+=("$6")
  _OMD_CFG_PLAN_ACTION+=("$7")
  _OMD_CFG_PLAN_REASON+=("$8")
  _OMD_CFG_PLAN_MODE+=("$9")
}

omd_cfg_build_plan() {
  local home_dir="$1"
  local config_home="$2"
  local manifest_file="$3"
  local state_dir="$4"

  omd_cfg_reset_plan

  omd_cfg_is_safe_abs_path "$_OMD_PROJECT_ROOT" "0" || {
    omd_cfg_err "project root contains control characters or invalid path segments: '$_OMD_PROJECT_ROOT'"
    return 1
  }
  omd_cfg_is_safe_abs_path "$_OMD_CONFIG_SRC_DIR" "0" || {
    omd_cfg_err "config source directory contains control characters or invalid path segments: '$_OMD_CONFIG_SRC_DIR'"
    return 1
  }

  # Validate manifest before reading it during planning (including dry-run)
  omd_cfg_validate_manifest "$manifest_file" "$state_dir" || return 1

  # Explicit, verified source-to-destination mappings for supported desktop components.
  # Fcitx 5 snippets are intentionally excluded because Fcitx 5 requires separate opt-in.
  local -a item_kinds=(
    "copy"
    "copy"
    "copy"
    "create"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
    "copy"
  )
  local -a item_required=(
    "1"
    "1"
    "1"
    "1"
    "1"
    "1"
    "1"
    "1"
    "1"
    "1"
    "1"
    "0"
    "1"
    "1"
    "1"
    "1"
    "1"
  )
  local -a item_components=(
    "i3"
    "i3"
    "i3"
    "i3"
    "alacritty"
    "alacritty"
    "polybar"
    "polybar"
    "polybar"
    "dunst"
    "dmenu"
    "picom"
    "x11-xresources"
    "themes"
    "themes"
    "themes"
    "themes"
  )
  local -a item_srcs=(
    "${_OMD_CONFIG_SRC_DIR}/i3/config"
    "${_OMD_CONFIG_SRC_DIR}/i3/autostart.conf"
    "${_OMD_CONFIG_SRC_DIR}/i3/keybindings.conf"
    ""
    "${_OMD_CONFIG_SRC_DIR}/alacritty/alacritty.toml"
    "${_OMD_CONFIG_SRC_DIR}/alacritty/theme.toml"
    "${_OMD_CONFIG_SRC_DIR}/polybar/config.ini"
    "${_OMD_CONFIG_SRC_DIR}/polybar/colors.ini"
    "${_OMD_CONFIG_SRC_DIR}/polybar/launch.sh"
    "${_OMD_CONFIG_SRC_DIR}/dunst/dunstrc"
    "${_OMD_CONFIG_SRC_DIR}/dmenu/dmenu-launch.sh"
    "${_OMD_CONFIG_SRC_DIR}/picom/picom.conf"
    "${_OMD_CONFIG_SRC_DIR}/X11/Xresources"
    "${_OMD_CONFIG_SRC_DIR}/themes/active.env"
    "${_OMD_CONFIG_SRC_DIR}/themes/palettes/tokyo-night.env"
    "${_OMD_CONFIG_SRC_DIR}/themes/palettes/gruvbox.env"
    "${_OMD_CONFIG_SRC_DIR}/themes/palettes/catppuccin-mocha.env"
  )
  local -a item_dests=(
    "${config_home}/i3/config"
    "${config_home}/i3/autostart.conf"
    "${config_home}/i3/keybindings.conf"
    "${config_home}/i3/local.conf"
    "${config_home}/alacritty/alacritty.toml"
    "${config_home}/alacritty/theme.toml"
    "${config_home}/polybar/config.ini"
    "${config_home}/polybar/colors.ini"
    "${config_home}/polybar/launch.sh"
    "${config_home}/dunst/dunstrc"
    "${config_home}/dmenu/dmenu-launch.sh"
    "${config_home}/picom/picom.conf"
    "${home_dir}/.Xresources"
    "${config_home}/oh-my-debian/themes/active.env"
    "${config_home}/oh-my-debian/themes/palettes/tokyo-night.env"
    "${config_home}/oh-my-debian/themes/palettes/gruvbox.env"
    "${config_home}/oh-my-debian/themes/palettes/catppuccin-mocha.env"
  )
  local -a item_owned_roots=(
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${home_dir}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
    "${config_home}"
  )
  local -a item_modes=(
    "0644"
    "0644"
    "0644"
    "0644"
    "0644"
    "0644"
    "0644"
    "0644"
    "0755"
    "0644"
    "0755"
    "0644"
    "0644"
    "0644"
    "0644"
    "0644"
    "0644"
  )

  local idx=0
  local count="${#item_kinds[@]}"

  while [ "$idx" -lt "$count" ]; do
    local kind="${item_kinds[$idx]}"
    local required="${item_required[$idx]}"
    local component="${item_components[$idx]}"
    local src_path="${item_srcs[$idx]}"
    local dest_path="${item_dests[$idx]}"
    local owned_root="${item_owned_roots[$idx]}"
    local mode="${item_modes[$idx]}"

    omd_cfg_is_within_root "$dest_path" "$owned_root" "0" || {
      omd_cfg_err "destination path '$dest_path' for '$component' is outside allowed root '$owned_root'"
      return 1
    }

    omd_cfg_validate_existing_chain "$dest_path" "$owned_root" "0" || return 1

    if [ "$kind" = "create" ]; then
      if [ -e "$dest_path" ]; then
        if [ ! -f "$dest_path" ]; then
          omd_cfg_err "existing non-regular entry at preserved file path: '$dest_path'"
          return 1
        fi
        omd_cfg_add_plan_item "$kind" "$required" "$component" "" "$dest_path" "$owned_root" "skip-preserve" "existing local.conf preserved unconditionally" "$mode"
      else
        omd_cfg_add_plan_item "$kind" "$required" "$component" "" "$dest_path" "$owned_root" "new" "create initial local.conf override file" "$mode"
      fi
      idx=$((idx + 1))
      continue
    fi

    # kind == "copy"
    omd_cfg_is_within_root "$src_path" "$_OMD_CONFIG_SRC_DIR" "0" || {
      omd_cfg_err "source path '$src_path' escapes repository config root '$_OMD_CONFIG_SRC_DIR'"
      return 1
    }

    omd_cfg_validate_existing_chain "$src_path" "" "0" || return 1

    if [ ! -e "$src_path" ]; then
      if [ "$required" = "1" ]; then
        omd_cfg_err "required source file missing for '${component}': '$src_path'"
        return 1
      fi
      omd_cfg_add_plan_item "$kind" "$required" "$component" "$src_path" "$dest_path" "$owned_root" "skip-missing" "optional source file not present" "$mode"
      idx=$((idx + 1))
      continue
    fi

    if [ ! -f "$src_path" ] || [ ! -r "$src_path" ]; then
      omd_cfg_err "source file is not a readable regular file: '$src_path'"
      return 1
    fi

    local src_hash=""
    src_hash="$(omd_cfg_sha256 "$src_path")" || return 1

    if [ -e "$dest_path" ]; then
      if [ ! -f "$dest_path" ]; then
        omd_cfg_err "destination exists but is not a regular file: '$dest_path'"
        return 1
      fi
      if [ ! -r "$dest_path" ]; then
        omd_cfg_err "existing destination file is not readable for backup: '$dest_path'"
        return 1
      fi

      local dest_hash=""
      dest_hash="$(omd_cfg_sha256 "$dest_path")" || return 1

      if [ "$src_hash" = "$dest_hash" ]; then
        if omd_cfg_manifest_has_entry "$manifest_file" "$dest_path" "$src_hash"; then
          omd_cfg_add_plan_item "$kind" "$required" "$component" "$src_path" "$dest_path" "$owned_root" "skip-up-to-date" "content matches source and manifest" "$mode"
        else
          omd_cfg_add_plan_item "$kind" "$required" "$component" "$src_path" "$dest_path" "$owned_root" "skip-up-to-date" "content already identical to source (no backup needed)" "$mode"
        fi
      else
        omd_cfg_add_plan_item "$kind" "$required" "$component" "$src_path" "$dest_path" "$owned_root" "backup-replace" "existing file differs; will back up before update" "$mode"
      fi
    else
      omd_cfg_add_plan_item "$kind" "$required" "$component" "$src_path" "$dest_path" "$owned_root" "new" "new configuration file" "$mode"
    fi

    idx=$((idx + 1))
  done

  return 0
}

omd_cfg_print_plan() {
  local mode="$1"
  local backup_base_dir="$2"
  local manifest_file="$3"

  local new_count=0
  local backup_count=0
  local skip_count=0

  local idx=0
  local count="${#_OMD_CFG_PLAN_KIND[@]}"

  printf '\nOh My Debian Configuration Deployment Plan (%s)\n' "$mode"
  printf 'Backup base dir  : %s/<tx_id>_<n>\n' "$backup_base_dir"
  printf 'Manifest file    : %s\n\n' "$manifest_file"

  while [ "$idx" -lt "$count" ]; do
    local kind="${_OMD_CFG_PLAN_KIND[$idx]}"
    local component="${_OMD_CFG_PLAN_COMPONENT[$idx]}"
    local src_path="${_OMD_CFG_PLAN_SRC[$idx]}"
    local dest_path="${_OMD_CFG_PLAN_DEST[$idx]}"
    local action="${_OMD_CFG_PLAN_ACTION[$idx]}"
    local reason="${_OMD_CFG_PLAN_REASON[$idx]}"

    case "$action" in
      new)
        new_count=$((new_count + 1))
        if [ "$kind" = "create" ]; then
          printf '  [NEW/CREATE]  %s -> %s (%s)\n' "$component" "$dest_path" "$reason"
        else
          printf '  [NEW]         %s -> %s (from %s)\n' "$component" "$dest_path" "$src_path"
        fi
        ;;
      backup-replace)
        backup_count=$((backup_count + 1))
        printf '  [BACKUP+COPY] %s -> %s (from %s; %s)\n' "$component" "$dest_path" "$src_path" "$reason"
        ;;
      skip-up-to-date|skip-preserve|skip-missing)
        skip_count=$((skip_count + 1))
        if [ -n "$src_path" ]; then
          printf '  [SKIP]        %s -> %s (%s; src: %s)\n' "$component" "$dest_path" "$reason" "$src_path"
        else
          printf '  [SKIP]        %s -> %s (%s)\n' "$component" "$dest_path" "$reason"
        fi
        ;;
    esac

    idx=$((idx + 1))
  done

  printf '\nSummary: %d new, %d requiring backup, %d skipped.\n' "$new_count" "$backup_count" "$skip_count"
}

# ---------------------------------------------------------------------------
# Backup Session, Temp Staging & Transactional Apply / Rollback
# ---------------------------------------------------------------------------

# Atomically create a unique, non-clobbering backup session directory with
# mode 0700 under backup_base_dir and register it with signal deferral.
# shellcheck disable=SC2034
omd_cfg_create_backup_session() {
  local backup_base_dir="$1"
  local tx_id="$2"
  local -n out_session_dir="$3"
  local created_dirs_var="${4:-}"

  local attempt=0
  local candidate=""
  while [ "$attempt" -lt 32 ]; do
    candidate="${backup_base_dir}/${tx_id}_${attempt}"
    omd_cfg_defer_signals
    if mkdir -m 0700 -- "$candidate" 2>/dev/null; then
      if [ ! -L "$candidate" ] && [ -d "$candidate" ]; then
        if [ -n "$created_dirs_var" ]; then

# shellcheck disable=SC2178
local -n out_dirs_ref="$created_dirs_var"
          out_dirs_ref+=("$candidate")
        fi
        omd_cfg_restore_apply_signal_traps
        out_session_dir="$candidate"
        return 0
      fi
      omd_cfg_restore_apply_signal_traps
      return 1
    fi
    omd_cfg_restore_apply_signal_traps
    attempt=$((attempt + 1))
  done

  omd_cfg_err "failed to allocate a unique backup session directory under '$backup_base_dir'"
  return 1
}

# Allocate a unique backup file inside `session_backup_dir` using `mktemp`
# with restrictive 0600 permissions and register it immediately in
# `_OMD_CFG_TX_PARTIAL_BACKUPS` while deferring INT/TERM/HUP.
omd_cfg_create_backup_file() {
  local session_backup_dir="$1"
  local dest_path="$2"
  local idx="$3"
# shellcheck disable=SC2034
local -n out_backup_path="$4"

  local -a d_parts=()
  omd_cfg_split_abs_path "$dest_path" d_parts || return 1

  local safe_name=""
  local seg=""
  for seg in "${d_parts[@]}"; do
    if [ -z "$safe_name" ]; then
      safe_name="$seg"
    else
      safe_name="${safe_name}__${seg}"
    fi
  done

  local template="${idx}_${safe_name}.XXXXXX"
  local created_path=""

  omd_cfg_defer_signals
  created_path="$( ( umask 077 && mktemp -p "$session_backup_dir" -- "$template" ) 2>/dev/null )" || {
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "failed to create unique backup file in '$session_backup_dir'"
    return 1
  }

  if [ -z "$created_path" ]; then
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "mktemp returned an empty backup path"
    return 1
  fi

  _OMD_CFG_TX_PARTIAL_BACKUPS+=("$created_path")

  if [ -L "$created_path" ] || [ ! -f "$created_path" ]; then
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "allocated backup file failed safety check: '$created_path'"
    return 1
  fi

  if ! chmod 0600 -- "$created_path"; then
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "failed to set mode 0600 on backup file '$created_path'"
    return 1
  fi

  omd_cfg_restore_apply_signal_traps
# shellcheck disable=SC2034
  out_backup_path="$created_path"
  return 0
}

# Promote a backup file from `_OMD_CFG_TX_PARTIAL_BACKUPS` once verified so it
# is preserved as a verified backup and never deleted by partial-backup cleanup
# or rollback.
omd_cfg_promote_verified_backup() {
  local verified_path="$1"
  local -a remaining=()
  local item=""
  local removed=0

  omd_cfg_defer_signals
  for item in "${_OMD_CFG_TX_PARTIAL_BACKUPS[@]}"; do
    if [ "$removed" -eq 0 ] && [ "$item" = "$verified_path" ]; then
      removed=1
      continue
    fi
    remaining+=("$item")
  done
  _OMD_CFG_TX_PARTIAL_BACKUPS=("${remaining[@]}")
  omd_cfg_restore_apply_signal_traps
}

# Remove any unverified or partial backup files created during the transaction
# when an error occurs. Verified backups are excluded from `_OMD_CFG_TX_PARTIAL_BACKUPS`
# and preserved in the backup session directory.
omd_cfg_cleanup_partial_backups() {
  local err_cnt=0
  local idx="${#_OMD_CFG_TX_PARTIAL_BACKUPS[@]}"

  while [ "$idx" -gt 0 ]; do
    idx=$((idx - 1))
    local b_path="${_OMD_CFG_TX_PARTIAL_BACKUPS[$idx]}"
    if [ -L "$b_path" ]; then
      omd_cfg_err "refusing to remove symlink partial backup path '$b_path'"
      err_cnt=$((err_cnt + 1))
      continue
    fi
    if [ -e "$b_path" ]; then
      if ! rm -f -- "$b_path"; then
        omd_cfg_err "failed to clean up partial backup file '$b_path'"
        err_cnt=$((err_cnt + 1))
      fi
    fi
  done

  _OMD_CFG_TX_PARTIAL_BACKUPS=()
  return "$err_cnt"
}

# Create a unique temporary staging file inside `parent_dir` (same filesystem
# as destination so rename is a single same-filesystem operation) using `mktemp`
# with restrictive 0600 permissions and register it immediately in
# `_OMD_CFG_TX_TEMP_FILES` while deferring INT/TERM/HUP.
# shellcheck disable=SC2034
omd_cfg_create_stage_file() {
  local parent_dir="$1"
  local -n out_tmp_path="$2"

  local created_path=""

  omd_cfg_defer_signals
  created_path="$( ( umask 077 && mktemp -p "$parent_dir" -- ".omd-stage.${_OMD_CFG_TX_ID}.XXXXXX" ) 2>/dev/null )" || {
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "failed to create staging file in '$parent_dir'"
    return 1
  }

  if [ -z "$created_path" ]; then
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "mktemp returned an empty staging path"
    return 1
  fi

  _OMD_CFG_TX_TEMP_FILES+=("$created_path")

  if [ -L "$created_path" ] || [ ! -f "$created_path" ]; then
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "created staging file failed safety check: '$created_path'"
    return 1
  fi

  if ! chmod 0600 -- "$created_path"; then
    omd_cfg_restore_apply_signal_traps
    omd_cfg_err "failed to set mode 0600 on staging file '$created_path'"
    return 1
  fi

  omd_cfg_restore_apply_signal_traps
  out_tmp_path="$created_path"
  return 0
}

# Unregister a staging file after it has been moved onto its destination.
omd_cfg_unregister_stage_file() {
  local moved_tmp_path="$1"
  local -a remaining=()
  local item=""
  local removed=0

  omd_cfg_defer_signals
  for item in "${_OMD_CFG_TX_TEMP_FILES[@]}"; do
    if [ "$removed" -eq 0 ] && [ "$item" = "$moved_tmp_path" ]; then
      removed=1
      continue
    fi
    remaining+=("$item")
  done
  _OMD_CFG_TX_TEMP_FILES=("${remaining[@]}")
  omd_cfg_restore_apply_signal_traps
}

# Remove only temporary staging files created during the current transaction.
omd_cfg_cleanup_temp_files() {
  local cleanup_err=0
  local idx="${#_OMD_CFG_TX_TEMP_FILES[@]}"

  while [ "$idx" -gt 0 ]; do
    idx=$((idx - 1))
    local tmp_path="${_OMD_CFG_TX_TEMP_FILES[$idx]}"
    if [ -L "$tmp_path" ]; then
      omd_cfg_err "refusing to remove symlink staging path '$tmp_path'"
      cleanup_err=1
      continue
    fi
    if [ -e "$tmp_path" ]; then
      if ! rm -f -- "$tmp_path"; then
        omd_cfg_err "failed to remove staging file '$tmp_path'"
        cleanup_err=1
      fi
    fi
  done

  _OMD_CFG_TX_TEMP_FILES=()
  return "$cleanup_err"
}

# Remove only directories created during the current transaction in reverse
# order using `rmdir` so non-empty directories and unrelated files stay intact.
omd_cfg_cleanup_created_dirs() {
  local rmdir_err=0
  local idx="${#_OMD_CFG_TX_CREATED_DIRS[@]}"

  while [ "$idx" -gt 0 ]; do
    idx=$((idx - 1))
    local dir_path="${_OMD_CFG_TX_CREATED_DIRS[$idx]}"
    if [ -L "$dir_path" ]; then
      omd_cfg_err "skipping symlink during created-directory cleanup: '$dir_path'"
      rmdir_err=1
      continue
    fi
    if [ -d "$dir_path" ]; then
      if ! rmdir -- "$dir_path" 2>/dev/null; then
        # Only flag failure if the directory is empty yet rmdir failed;
        # non-empty directories are preserved intentionally.
        if [ -z "$(ls -A -- "$dir_path" 2>/dev/null)" ]; then
          omd_cfg_err "failed to remove empty created directory '$dir_path'"
          rmdir_err=1
        fi
      fi
    fi
  done

  _OMD_CFG_TX_CREATED_DIRS=()
  return "$rmdir_err"
}

# Clear all active transaction tracking arrays and reset transaction state.
# Must be called only after `_OMD_CFG_TX_ACTIVE=0` and signal traps are cleared.
omd_cfg_reset_tx_state() {
  _OMD_CFG_TX_TEMP_FILES=()
  _OMD_CFG_TX_PARTIAL_BACKUPS=()
  _OMD_CFG_TX_CREATED_DIRS=()
  _OMD_CFG_TX_UNDO_KIND=()
  _OMD_CFG_TX_UNDO_PHASE=()
  _OMD_CFG_TX_UNDO_DEST=()
  _OMD_CFG_TX_UNDO_OWNED_ROOT=()
  _OMD_CFG_TX_UNDO_EXPECTED=()
  _OMD_CFG_TX_UNDO_BACKUP=()
  _OMD_CFG_TX_UNDO_ORIG_HASH=()
  _OMD_CFG_TX_UNDO_ORIG_MODE=()
  _OMD_CFG_TX_UNDO_ORIG_ID=()
  _OMD_CFG_TX_UNDO_DEP_ID=()
  _OMD_CFG_TX_ID=""
  _OMD_CFG_TX_TS=""
  _OMD_CFG_TX_MANIFEST=""
  _OMD_CFG_TX_MANIFEST_CREATED=0
  _OMD_CFG_TX_MANIFEST_DEV=""
  _OMD_CFG_TX_MANIFEST_INO=""
  _OMD_CFG_TX_IN_ROLLBACK=0
  _OMD_CFG_TX_FINALIZED=0
}

# Roll back operations tracked in `_OMD_CFG_TX_UNDO_*` in reverse order.
omd_cfg_rollback_active_transaction() {
  if [ "${_OMD_CFG_TX_IN_ROLLBACK:-0}" -eq 1 ]; then
    return 1
  fi
  _OMD_CFG_TX_IN_ROLLBACK=1
  omd_cfg_defer_signals

  local saved_tx_id="${_OMD_CFG_TX_ID:-completed}"
  local rollback_errors=0
  local state_dir=""
  if [ -n "${_OMD_CFG_TX_MANIFEST:-}" ]; then
    state_dir="$(dirname -- "$_OMD_CFG_TX_MANIFEST")"
  fi

  if ! omd_cfg_cleanup_temp_files; then
    rollback_errors=$((rollback_errors + 1))
  fi

  local manifest_can_record=0
  if [ -z "${_OMD_CFG_TX_MANIFEST:-}" ] || [ -z "$state_dir" ]; then
    if [ "${_OMD_CFG_TX_MANIFEST_CREATED:-0}" -eq 1 ]; then
      omd_cfg_err "manifest path missing during rollback after transaction created it"
      rollback_errors=$((rollback_errors + 1))
    fi
  elif [ ! -e "${_OMD_CFG_TX_MANIFEST}" ] && [ ! -L "${_OMD_CFG_TX_MANIFEST}" ]; then
    if [ "${_OMD_CFG_TX_MANIFEST_CREATED:-0}" -eq 1 ]; then
      omd_cfg_err "transaction-created manifest '$_OMD_CFG_TX_MANIFEST' is missing during rollback"
      rollback_errors=$((rollback_errors + 1))
    fi
  else
    if omd_cfg_validate_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir"; then
      manifest_can_record=1
    else
      omd_cfg_err "manifest '$_OMD_CFG_TX_MANIFEST' failed validation during rollback"
      rollback_errors=$((rollback_errors + 1))
    fi
  fi

  local idx="${#_OMD_CFG_TX_UNDO_KIND[@]}"
  while [ "$idx" -gt 0 ]; do
    idx=$((idx - 1))

    local op_kind="${_OMD_CFG_TX_UNDO_KIND[$idx]}"
    local op_phase="${_OMD_CFG_TX_UNDO_PHASE[$idx]}"
    local dest_path="${_OMD_CFG_TX_UNDO_DEST[$idx]}"
    local owned_root="${_OMD_CFG_TX_UNDO_OWNED_ROOT[$idx]}"
    local expected_hash="${_OMD_CFG_TX_UNDO_EXPECTED[$idx]}"
    local backup_path="${_OMD_CFG_TX_UNDO_BACKUP[$idx]}"
    local orig_hash="${_OMD_CFG_TX_UNDO_ORIG_HASH[$idx]}"
    local orig_mode="${_OMD_CFG_TX_UNDO_ORIG_MODE[$idx]}"
    local orig_id="${_OMD_CFG_TX_UNDO_ORIG_ID[$idx]}"
    local dep_id="${_OMD_CFG_TX_UNDO_DEP_ID[$idx]}"

    if ! omd_cfg_is_within_root "$dest_path" "$owned_root" "0" || \
       ! omd_cfg_validate_existing_chain "$dest_path" "$owned_root" "0"; then
      omd_cfg_err "rollback refusal: destination path chain invalid for '$dest_path'"
      rollback_errors=$((rollback_errors + 1))
      if [ "$manifest_can_record" -eq 1 ]; then
        omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "invalid-dest-chain" || rollback_errors=$((rollback_errors + 1))
      fi
      continue
    fi

    if [ "$op_kind" = "created" ]; then
      if [ -L "$dest_path" ]; then
        omd_cfg_err "rollback refusal: '$dest_path' is a symlink; preserving"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "dest-symlink" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ ! -e "$dest_path" ]; then
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_REMOVE" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "not-deployed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ ! -f "$dest_path" ]; then
        omd_cfg_err "rollback refusal: '$dest_path' is not a regular file; preserving"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "not-regular" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ -z "$expected_hash" ] || [ "$expected_hash" = "-" ]; then
        omd_cfg_err "rollback refusal: missing expected staged hash for '$dest_path'; preserving file"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "missing-expected-hash" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      local cur_id=""
      cur_id="$(omd_cfg_file_dev_ino "$dest_path")" || {
        omd_cfg_err "rollback refusal: cannot read device/inode for created file '$dest_path'"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "id-read-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      if [ "$op_phase" = "committed" ] && [ -n "$dep_id" ] && [ "$dep_id" != "-" ] && [ "$cur_id" != "$dep_id" ]; then
        omd_cfg_err "rollback refusal: file identity changed for '$dest_path' (expected '$dep_id', got '$cur_id'); preserving file"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "identity-mismatch" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      local cur_hash=""
      cur_hash="$(omd_cfg_sha256 "$dest_path")" || {
        omd_cfg_err "rollback refusal: cannot hash created file '$dest_path'"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "hash-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      if [ "$cur_hash" != "$expected_hash" ]; then
        omd_cfg_err "rollback refusal: '$dest_path' does not match expected staged hash (phase=$op_phase); preserving file"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_hash" "$backup_path" "$orig_hash" "unexpected-modification" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if ! rm -f -- "$dest_path"; then
        omd_cfg_err "rollback failed to remove newly created file '$dest_path'"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_hash" "$backup_path" "$orig_hash" "remove-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ "$manifest_can_record" -eq 1 ]; then
        omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_REMOVE" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_hash" "$backup_path" "$orig_hash" "removed" || rollback_errors=$((rollback_errors + 1))
      fi

    elif [ "$op_kind" = "replaced" ]; then
      if [ -z "$backup_path" ] || [ -L "$backup_path" ] || [ ! -f "$backup_path" ] || [ ! -r "$backup_path" ]; then
        omd_cfg_err "rollback failed: verified backup missing or unsafe for '$dest_path' ('$backup_path')"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "backup-invalid" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      local actual_backup_hash=""
      actual_backup_hash="$(omd_cfg_sha256 "$backup_path")" || {
        omd_cfg_err "rollback failed: cannot compute SHA-256 of verified backup '$backup_path'"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "backup-hash-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      if [ -z "$orig_hash" ] || [ "$orig_hash" = "-" ] || [ "$actual_backup_hash" != "$orig_hash" ]; then
        omd_cfg_err "rollback failed: verified backup '$backup_path' does not match original hash '$orig_hash'"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "backup-hash-mismatch" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ -L "$dest_path" ]; then
        omd_cfg_err "rollback refusal: destination '$dest_path' is a symlink; preserving"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "dest-symlink" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ ! -e "$dest_path" ]; then
        omd_cfg_err "rollback refusal: destination '$dest_path' is unexpectedly absent"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "dest-missing" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ ! -f "$dest_path" ]; then
        omd_cfg_err "rollback refusal: destination '$dest_path' is not a regular file"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "dest-not-regular" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      local cur_dest_id=""
      cur_dest_id="$(omd_cfg_file_dev_ino "$dest_path")" || {
        omd_cfg_err "rollback refusal: cannot read device/inode of '$dest_path'"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "id-read-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      local cur_dest_hash=""
      cur_dest_hash="$(omd_cfg_sha256 "$dest_path")" || {
        omd_cfg_err "rollback refusal: cannot hash current destination '$dest_path'"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "dest-hash-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      if [ "$op_phase" = "pending" ]; then
        if [ "$cur_dest_hash" = "$orig_hash" ]; then
          if [ -n "$orig_id" ] && [ "$orig_id" != "-" ] && [ "$cur_dest_id" != "$orig_id" ]; then
            omd_cfg_err "rollback refusal: pending destination '$dest_path' inode changed despite matching original hash; preserving"
            rollback_errors=$((rollback_errors + 1))
            if [ "$manifest_can_record" -eq 1 ]; then
              omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_dest_hash" "$backup_path" "$orig_hash" "pending-identity-mismatch" || rollback_errors=$((rollback_errors + 1))
            fi
            continue
          fi
          if [ "$manifest_can_record" -eq 1 ]; then
            omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_RESTORE" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_dest_hash" "$backup_path" "$orig_hash" "unchanged-original" || rollback_errors=$((rollback_errors + 1))
          fi
          continue
        fi

        if [ -z "$expected_hash" ] || [ "$expected_hash" = "-" ] || [ "$cur_dest_hash" != "$expected_hash" ]; then
          omd_cfg_err "rollback refusal: pending destination '$dest_path' matches neither original nor staged hash; preserving file"
          rollback_errors=$((rollback_errors + 1))
          if [ "$manifest_can_record" -eq 1 ]; then
            omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_dest_hash" "$backup_path" "$orig_hash" "unexpected-modification" || rollback_errors=$((rollback_errors + 1))
          fi
          continue
        fi
      else
        if [ -n "$dep_id" ] && [ "$dep_id" != "-" ] && [ "$cur_dest_id" != "$dep_id" ]; then
          omd_cfg_err "rollback refusal: file identity changed for '$dest_path' (expected '$dep_id', got '$cur_dest_id'); preserving file"
          rollback_errors=$((rollback_errors + 1))
          if [ "$manifest_can_record" -eq 1 ]; then
            omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_dest_hash" "$backup_path" "$orig_hash" "identity-mismatch" || rollback_errors=$((rollback_errors + 1))
          fi
          continue
        fi

        if [ -z "$expected_hash" ] || [ "$expected_hash" = "-" ] || [ "$cur_dest_hash" != "$expected_hash" ]; then
          omd_cfg_err "rollback refusal: '$dest_path' changed unexpectedly after deployment; preserving file"
          rollback_errors=$((rollback_errors + 1))
          if [ "$manifest_can_record" -eq 1 ]; then
            omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$cur_dest_hash" "$backup_path" "$orig_hash" "unexpected-modification" || rollback_errors=$((rollback_errors + 1))
          fi
          continue
        fi
      fi

      local dest_parent=""
      dest_parent="$(dirname -- "$dest_path")"
      local restore_tmp=""
      if ! omd_cfg_create_stage_file "$dest_parent" restore_tmp; then
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "stage-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if ! cp -- "$backup_path" "$restore_tmp"; then
        omd_cfg_err "rollback failed to stage verified backup '$backup_path' into '$restore_tmp'"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-copy-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if [ -n "$orig_mode" ]; then
        if ! chmod "$orig_mode" -- "$restore_tmp"; then
          omd_cfg_err "rollback failed to restore permissions '$orig_mode' on '$restore_tmp'"
          rm -f -- "$restore_tmp" 2>/dev/null || true
          omd_cfg_unregister_stage_file "$restore_tmp"
          rollback_errors=$((rollback_errors + 1))
          if [ "$manifest_can_record" -eq 1 ]; then
            omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-chmod-failed" || rollback_errors=$((rollback_errors + 1))
          fi
          continue
        fi
      fi

      local staged_restore_hash=""
      staged_restore_hash="$(omd_cfg_sha256 "$restore_tmp")" || {
        omd_cfg_err "rollback failed to hash staged restore file '$restore_tmp'"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-hash-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      if [ "$staged_restore_hash" != "$actual_backup_hash" ]; then
        omd_cfg_err "rollback staged restore hash mismatch for '$dest_path'"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-verify-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      # Final pre-restoration check: revalidate destination path chain, symlink
      # status, device/inode identity, and SHA-256 before renaming.
      if ! omd_cfg_is_within_root "$dest_path" "$owned_root" "0" || \
         ! omd_cfg_validate_existing_chain "$dest_path" "$owned_root" "0" || \
         [ -L "$dest_path" ] || [ ! -f "$dest_path" ]; then
        omd_cfg_err "rollback refusal: destination '$dest_path' failed final validation before restore rename; preserving"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-pre-rename-invalid" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      local pre_restore_id=""
      pre_restore_id="$(omd_cfg_file_dev_ino "$dest_path")" || {
        omd_cfg_err "rollback refusal: cannot verify device/inode of '$dest_path' before restore rename; preserving"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-final-id-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      if [ "$op_phase" = "committed" ] && [ -n "$dep_id" ] && [ "$dep_id" != "-" ] && [ "$pre_restore_id" != "$dep_id" ]; then
        omd_cfg_err "rollback refusal: destination '$dest_path' identity changed before restore (expected '$dep_id', got '$pre_restore_id'); preserving"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-identity-mismatch" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      local pre_restore_hash=""
      pre_restore_hash="$(omd_cfg_sha256 "$dest_path")" || {
        omd_cfg_err "rollback refusal: cannot compute final pre-restore SHA-256 of '$dest_path'; preserving"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-final-hash-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      }

      if [ "$pre_restore_hash" != "$expected_hash" ]; then
        omd_cfg_err "rollback refusal: destination '$dest_path' changed during rollback (expected '$expected_hash', got '$pre_restore_hash'); preserving"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$pre_restore_hash" "$backup_path" "$orig_hash" "changed-during-rollback" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      if ! mv -T -f -- "$restore_tmp" "$dest_path"; then
        omd_cfg_err "rollback failed to move staged restore '$restore_tmp' to '$dest_path'"
        rm -f -- "$restore_tmp" 2>/dev/null || true
        omd_cfg_unregister_stage_file "$restore_tmp"
        rollback_errors=$((rollback_errors + 1))
        if [ "$manifest_can_record" -eq 1 ]; then
          omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_FAIL" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "-" "$backup_path" "$orig_hash" "restore-rename-failed" || rollback_errors=$((rollback_errors + 1))
        fi
        continue
      fi

      omd_cfg_unregister_stage_file "$restore_tmp"

      if [ "$manifest_can_record" -eq 1 ]; then
        omd_cfg_append_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir" "ROLLBACK_RESTORE" "$saved_tx_id" "$_OMD_CFG_TX_TS" "$dest_path" "$staged_restore_hash" "$backup_path" "$orig_hash" "restored" || rollback_errors=$((rollback_errors + 1))
      fi
    fi
  done

  if ! omd_cfg_cleanup_temp_files; then
    rollback_errors=$((rollback_errors + 1))
  fi

  if ! omd_cfg_cleanup_partial_backups; then
    rollback_errors=$((rollback_errors + 1))
  fi

  if [ "${_OMD_CFG_TX_MANIFEST_CREATED:-0}" -eq 1 ] && [ -n "${_OMD_CFG_TX_MANIFEST:-}" ]; then
    if [ -e "$_OMD_CFG_TX_MANIFEST" ] || [ -L "$_OMD_CFG_TX_MANIFEST" ]; then
      if omd_cfg_validate_manifest "$_OMD_CFG_TX_MANIFEST" "$state_dir"; then
        local cur_dev=""
        local cur_ino=""
        local cur_size=""
        cur_dev="$(stat -c '%d' -- "$_OMD_CFG_TX_MANIFEST" 2>/dev/null || true)"
        cur_ino="$(stat -c '%i' -- "$_OMD_CFG_TX_MANIFEST" 2>/dev/null || true)"
        cur_size="$(stat -c '%s' -- "$_OMD_CFG_TX_MANIFEST" 2>/dev/null || true)"

        if [ -n "$cur_dev" ] && [ "$cur_dev" = "${_OMD_CFG_TX_MANIFEST_DEV:-}" ] && \
           [ -n "$cur_ino" ] && [ "$cur_ino" = "${_OMD_CFG_TX_MANIFEST_INO:-}" ] && \
           [ "$cur_size" = "0" ]; then
          if ! rm -f -- "$_OMD_CFG_TX_MANIFEST"; then
            omd_cfg_err "rollback failed to remove empty transaction-created manifest '$_OMD_CFG_TX_MANIFEST'"
            rollback_errors=$((rollback_errors + 1))
          fi
        fi
      else
        rollback_errors=$((rollback_errors + 1))
      fi
    fi
  fi

  if ! omd_cfg_cleanup_created_dirs; then
    rollback_errors=$((rollback_errors + 1))
  fi

  _OMD_CFG_TX_ACTIVE=0
  _OMD_CFG_TX_FINALIZED=1
  omd_cfg_clear_signal_traps
  omd_cfg_reset_tx_state

  if [ "$rollback_errors" -gt 0 ]; then
    omd_cfg_err "rollback finished with ${rollback_errors} error(s); manual inspection required"
    return 1
  fi

  omd_cfg_warn "rollback succeeded for transaction ${saved_tx_id}."
  return 0
}

omd_cfg_on_signal() {
  local sig_name="$1"
  omd_cfg_defer_signals
  omd_cfg_warn "received signal ${sig_name}; cleaning up staging files and attempting rollback..."
  if [ "${_OMD_CFG_TX_ACTIVE:-0}" -eq 1 ] && [ "${_OMD_CFG_TX_FINALIZED:-0}" -eq 0 ]; then
    omd_cfg_rollback_active_transaction || true
  else
    omd_cfg_cleanup_temp_files || true
    omd_cfg_cleanup_partial_backups || true
    omd_cfg_cleanup_created_dirs || true
    _OMD_CFG_TX_ACTIVE=0
    _OMD_CFG_TX_FINALIZED=1
    omd_cfg_clear_signal_traps
    omd_cfg_reset_tx_state
  fi
  omd_cfg_clear_signal_traps
  exit 130
}

omd_cfg_on_exit() {
  if [ "${_OMD_CFG_TX_ACTIVE:-0}" -eq 1 ] && [ "${_OMD_CFG_TX_FINALIZED:-0}" -eq 0 ] && [ "${_OMD_CFG_TX_IN_ROLLBACK:-0}" -eq 0 ]; then
    omd_cfg_defer_signals
    omd_cfg_warn "unexpected exit during active transaction; cleaning up staging files and attempting rollback..."
    omd_cfg_rollback_active_transaction || true
    omd_cfg_clear_signal_traps
  fi
}

omd_cfg_apply_plan() {
  local home_dir="$1"
  local config_home="$2"
  local state_dir="$3"
  local backup_base_dir="$4"
  local manifest_file="$5"

  local needs_mutation=0
  local needs_backup=0
  local idx=0
  local count="${#_OMD_CFG_PLAN_KIND[@]}"

  while [ "$idx" -lt "$count" ]; do
    case "${_OMD_CFG_PLAN_ACTION[$idx]}" in
      new)
        needs_mutation=1
        ;;
      backup-replace)
        needs_mutation=1
        needs_backup=1
        ;;
    esac
    idx=$((idx + 1))
  done

  if [ "$needs_mutation" -eq 0 ]; then
    omd_cfg_info "No configuration changes needed. Everything is already in place."
    return 0
  fi

  local ts=""
  ts="$(date -u '+%Y%m%dT%H%M%SZ')"
  local rand_suffix="${RANDOM:-0}_$$"
  local tx_id="${ts}_pid${$}_${rand_suffix}"

  _OMD_CFG_TX_ACTIVE=1
  _OMD_CFG_TX_IN_ROLLBACK=0
  _OMD_CFG_TX_FINALIZED=0
  _OMD_CFG_TX_ID="$tx_id"
  _OMD_CFG_TX_TS="$ts"
  _OMD_CFG_TX_MANIFEST="$manifest_file"
  _OMD_CFG_TX_MANIFEST_CREATED=0
  _OMD_CFG_TX_MANIFEST_DEV=""
  _OMD_CFG_TX_MANIFEST_INO=""
  _OMD_CFG_TX_TEMP_FILES=()
  _OMD_CFG_TX_PARTIAL_BACKUPS=()
  _OMD_CFG_TX_CREATED_DIRS=()
  _OMD_CFG_TX_UNDO_KIND=()
  _OMD_CFG_TX_UNDO_PHASE=()
  _OMD_CFG_TX_UNDO_DEST=()
  _OMD_CFG_TX_UNDO_OWNED_ROOT=()
  _OMD_CFG_TX_UNDO_EXPECTED=()
  _OMD_CFG_TX_UNDO_BACKUP=()
  _OMD_CFG_TX_UNDO_ORIG_HASH=()
  _OMD_CFG_TX_UNDO_ORIG_MODE=()
  _OMD_CFG_TX_UNDO_ORIG_ID=()
  _OMD_CFG_TX_UNDO_DEP_ID=()

  omd_cfg_restore_apply_signal_traps

  local state_base_dir=""
  state_base_dir="$(dirname -- "$state_dir")"
  local state_anchor=""
  state_anchor="$(omd_cfg_find_existing_ancestor "$state_base_dir")" || {
    omd_cfg_rollback_active_transaction || true
    return 1
  }

  if ! omd_cfg_safe_mkdir_chain "$state_anchor" "$state_dir" "0700" "$state_dir" "1" "_OMD_CFG_TX_CREATED_DIRS" || \
     ! omd_cfg_safe_mkdir_chain "$state_dir" "$backup_base_dir" "0700" "$state_dir" "1" "_OMD_CFG_TX_CREATED_DIRS"; then
    omd_cfg_rollback_active_transaction || true
    return 1
  fi

  local config_anchor=""
  config_anchor="$(omd_cfg_find_existing_ancestor "$config_home")" || {
    omd_cfg_rollback_active_transaction || true
    return 1
  }

  if ! omd_cfg_safe_mkdir_chain "$config_anchor" "$config_home" "0755" "$config_home" "0" "_OMD_CFG_TX_CREATED_DIRS"; then
    omd_cfg_rollback_active_transaction || true
    return 1
  fi

  if ! omd_cfg_validate_manifest "$manifest_file" "$state_dir"; then
    omd_cfg_rollback_active_transaction || true
    return 1
  fi

  local session_backup_dir=""
  if [ "$needs_backup" -eq 1 ]; then
    if ! omd_cfg_create_backup_session "$backup_base_dir" "$tx_id" session_backup_dir "_OMD_CFG_TX_CREATED_DIRS"; then
      omd_cfg_rollback_active_transaction || true
      return 1
    fi
  fi

  if [ ! -e "$manifest_file" ] && [ ! -L "$manifest_file" ]; then
    omd_cfg_defer_signals
    if ! ( set -o noclobber && umask 077 && : >"$manifest_file" ); then
      omd_cfg_restore_apply_signal_traps
      omd_cfg_err "failed to exclusively create manifest file: '$manifest_file'"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi
    _OMD_CFG_TX_MANIFEST_CREATED=1
    _OMD_CFG_TX_MANIFEST_DEV="$(stat -c '%d' -- "$manifest_file" 2>/dev/null || true)"
    _OMD_CFG_TX_MANIFEST_INO="$(stat -c '%i' -- "$manifest_file" 2>/dev/null || true)"
    if [ -z "$_OMD_CFG_TX_MANIFEST_DEV" ] || [ -z "$_OMD_CFG_TX_MANIFEST_INO" ]; then
      omd_cfg_restore_apply_signal_traps
      omd_cfg_err "failed to capture device/inode identity for manifest file: '$manifest_file'"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi
    if ! chmod 0600 -- "$manifest_file"; then
      omd_cfg_restore_apply_signal_traps
      omd_cfg_err "failed to set 0600 permissions on manifest: '$manifest_file'"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi
    omd_cfg_restore_apply_signal_traps
  fi

  if ! omd_cfg_validate_manifest "$manifest_file" "$state_dir"; then
    omd_cfg_rollback_active_transaction || true
    return 1
  fi

  local backup_idx=0
  local p_idx=0

  while [ "$p_idx" -lt "$count" ]; do
    local kind="${_OMD_CFG_PLAN_KIND[$p_idx]}"
    local required="${_OMD_CFG_PLAN_REQUIRED[$p_idx]}"
    local component="${_OMD_CFG_PLAN_COMPONENT[$p_idx]}"
    local src_path="${_OMD_CFG_PLAN_SRC[$p_idx]}"
    local dest_path="${_OMD_CFG_PLAN_DEST[$p_idx]}"
    local owned_root="${_OMD_CFG_PLAN_OWNED_ROOT[$p_idx]}"
    local action="${_OMD_CFG_PLAN_ACTION[$p_idx]}"
    local mode_octal="${_OMD_CFG_PLAN_MODE[$p_idx]}"

    case "$action" in
      skip-up-to-date|skip-preserve|skip-missing)
        p_idx=$((p_idx + 1))
        continue
        ;;
    esac

    if ! omd_cfg_is_within_root "$dest_path" "$owned_root" "0" || \
       ! omd_cfg_validate_existing_chain "$dest_path" "$owned_root" "0"; then
      omd_cfg_err "aborting: destination '$dest_path' failed validation before deployment"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    local dest_parent=""
    dest_parent="$(dirname -- "$dest_path")"
    if ! omd_cfg_safe_mkdir_chain "$owned_root" "$dest_parent" "0755" "$owned_root" "0" "_OMD_CFG_TX_CREATED_DIRS"; then
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    if [ -L "$dest_path" ]; then
      omd_cfg_err "aborting: destination is a symlink: '$dest_path'"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    local recorded_backup="-"
    local orig_hash="-"
    local orig_mode=""
    local orig_id="-"
    local op_kind="created"

    if [ "$action" = "backup-replace" ]; then
      if [ ! -f "$dest_path" ] || [ ! -r "$dest_path" ]; then
        omd_cfg_err "aborting: existing destination '$dest_path' is missing or unreadable before backup"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      orig_id="$(omd_cfg_file_dev_ino "$dest_path")" || {
        omd_cfg_err "aborting: failed to read device/inode of existing '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      }

      orig_hash="$(omd_cfg_sha256 "$dest_path")" || {
        omd_cfg_err "aborting: failed to compute SHA-256 of existing '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      }

      if ! orig_mode="$(stat -c '%a' -- "$dest_path" 2>/dev/null)" || [ -z "$orig_mode" ]; then
        omd_cfg_err "failed to read original permissions for '$dest_path'; refusing replacement"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      backup_idx=$((backup_idx + 1))
      local backup_file=""
      if ! omd_cfg_create_backup_file "$session_backup_dir" "$dest_path" "$backup_idx" backup_file; then
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      if ! cp -- "$dest_path" "$backup_file"; then
        omd_cfg_err "failed to copy backup for '$dest_path' to '$backup_file'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      if ! chmod 0600 -- "$backup_file"; then
        omd_cfg_err "failed to set mode 0600 on backup file '$backup_file'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      local backup_hash=""
      if [ ! -f "$backup_file" ] || [ -L "$backup_file" ] || ! backup_hash="$(omd_cfg_sha256 "$backup_file")"; then
        omd_cfg_err "backup verification failed for '$backup_file'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      if [ "$backup_hash" != "$orig_hash" ]; then
        omd_cfg_err "backup checksum mismatch for '$backup_file'; refusing to replace '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      omd_cfg_promote_verified_backup "$backup_file"
      recorded_backup="$backup_file"
      op_kind="replaced"
      omd_cfg_info "Backed up and verified '$dest_path' -> '$backup_file'"
    fi

    local stage_file=""
    if ! omd_cfg_create_stage_file "$dest_parent" stage_file; then
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    local expected_src_hash=""
    if [ "$kind" = "create" ]; then
      if [ -e "$dest_path" ]; then
        omd_cfg_err "aborting: file '$dest_path' appeared unexpectedly before create"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      if ! {
        printf '# Oh My Debian — Local i3 Overrides\n'
        printf '# Add personal i3 rules or keybindings below. This file is preserved across updates.\n'
      } >"$stage_file"; then
        omd_cfg_err "failed to write staged local override '$stage_file'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
    else
      if ! omd_cfg_is_within_root "$src_path" "$_OMD_CONFIG_SRC_DIR" "0" || \
         ! omd_cfg_validate_existing_chain "$src_path" "" "0" || \
         [ ! -f "$src_path" ] || [ ! -r "$src_path" ]; then
        omd_cfg_err "aborting: source '$src_path' failed validation during apply"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      expected_src_hash="$(omd_cfg_sha256 "$src_path")" || {
        omd_cfg_err "failed to compute source hash for '$src_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      }

      if ! cp -- "$src_path" "$stage_file"; then
        omd_cfg_err "failed to copy '$src_path' into staging file '$stage_file'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
    fi

    if ! chmod "$mode_octal" -- "$stage_file"; then
      omd_cfg_err "failed to set mode '$mode_octal' on staging file '$stage_file'"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    local staged_hash=""
    staged_hash="$(omd_cfg_sha256 "$stage_file")" || {
      omd_cfg_err "failed to verify SHA-256 of staging file '$stage_file'"
      omd_cfg_rollback_active_transaction || true
      return 1
    }

    if [ "$kind" = "copy" ] && [ "$staged_hash" != "$expected_src_hash" ]; then
      omd_cfg_err "staged file hash mismatch for '$dest_path' (expected '$expected_src_hash', got '$staged_hash')"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    if ! omd_cfg_is_within_root "$dest_path" "$owned_root" "0" || \
       ! omd_cfg_validate_existing_chain "$dest_path" "$owned_root" "0" || \
       [ -L "$dest_path" ]; then
      omd_cfg_err "aborting: destination '$dest_path' failed validation immediately before rename"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    if [ "$kind" = "create" ] || [ "$action" = "new" ]; then
      if [ -e "$dest_path" ]; then
        omd_cfg_err "aborting: destination '$dest_path' appeared unexpectedly immediately before deployment"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
    elif [ "$action" = "backup-replace" ]; then
      if [ ! -f "$dest_path" ] || [ ! -r "$dest_path" ]; then
        omd_cfg_err "aborting: destination '$dest_path' disappeared or became unreadable before replacement"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
      local pre_rename_id=""
      pre_rename_id="$(omd_cfg_file_dev_ino "$dest_path")" || {
        omd_cfg_err "aborting: cannot verify device/inode of '$dest_path' before replacement"
        omd_cfg_rollback_active_transaction || true
        return 1
      }
      if [ "$pre_rename_id" != "$orig_id" ]; then
        omd_cfg_err "aborting: destination '$dest_path' identity changed after backup (expected '$orig_id', got '$pre_rename_id'); preserving file"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
      local pre_rename_hash=""
      pre_rename_hash="$(omd_cfg_sha256 "$dest_path")" || {
        omd_cfg_err "aborting: cannot verify current hash of '$dest_path' before replacement"
        omd_cfg_rollback_active_transaction || true
        return 1
      }
      if [ "$pre_rename_hash" != "$orig_hash" ]; then
        omd_cfg_err "aborting: destination '$dest_path' changed after backup (expected '$orig_hash', got '$pre_rename_hash'); preserving file"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
    fi

    local undo_idx="${#_OMD_CFG_TX_UNDO_KIND[@]}"
    _OMD_CFG_TX_UNDO_KIND+=("$op_kind")
    _OMD_CFG_TX_UNDO_PHASE+=("pending")
    _OMD_CFG_TX_UNDO_DEST+=("$dest_path")
    _OMD_CFG_TX_UNDO_OWNED_ROOT+=("$owned_root")
    _OMD_CFG_TX_UNDO_EXPECTED+=("$staged_hash")
    _OMD_CFG_TX_UNDO_BACKUP+=("$recorded_backup")
    _OMD_CFG_TX_UNDO_ORIG_HASH+=("$orig_hash")
    _OMD_CFG_TX_UNDO_ORIG_MODE+=("$orig_mode")
    _OMD_CFG_TX_UNDO_ORIG_ID+=("$orig_id")
    _OMD_CFG_TX_UNDO_DEP_ID+=("-")

    local dep_id="-"
    if [ "$kind" = "create" ] || [ "$action" = "new" ]; then
      local moved_new=0
      if mv -T -n -- "$stage_file" "$dest_path" 2>/dev/null; then
        if [ ! -e "$stage_file" ] && [ -f "$dest_path" ] && [ ! -L "$dest_path" ]; then
          moved_new=1
        fi
      fi
      if [ "$moved_new" -ne 1 ] && [ -e "$stage_file" ] && [ ! -e "$dest_path" ] && [ ! -L "$dest_path" ]; then
        if ln -T -- "$stage_file" "$dest_path" 2>/dev/null; then
          if rm -f -- "$stage_file" 2>/dev/null && [ -f "$dest_path" ] && [ ! -L "$dest_path" ]; then
            moved_new=1
          fi
        fi
      fi

      if [ "$moved_new" -ne 1 ]; then
        omd_cfg_err "failed no-clobber deployment of new file '$dest_path' from '$stage_file'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      omd_cfg_unregister_stage_file "$stage_file"

      dep_id="$(omd_cfg_file_dev_ino "$dest_path")" || {
        omd_cfg_err "failed to record device/inode of newly deployed '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      }

      local deployed_new_hash=""
      deployed_new_hash="$(omd_cfg_sha256 "$dest_path")" || {
        omd_cfg_err "failed to verify SHA-256 of newly deployed '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      }
      if [ "$deployed_new_hash" != "$staged_hash" ]; then
        omd_cfg_err "deployed hash mismatch on new file '$dest_path' (expected '$staged_hash', got '$deployed_new_hash')"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
    else
      if ! mv -T -f -- "$stage_file" "$dest_path"; then
        omd_cfg_err "failed to move staged file '$stage_file' to '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi

      omd_cfg_unregister_stage_file "$stage_file"

      dep_id="$(omd_cfg_file_dev_ino "$dest_path")" || {
        omd_cfg_err "failed to record device/inode of replaced '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      }

      local deployed_repl_hash=""
      deployed_repl_hash="$(omd_cfg_sha256 "$dest_path")" || {
        omd_cfg_err "failed to verify SHA-256 of replaced '$dest_path'"
        omd_cfg_rollback_active_transaction || true
        return 1
      }
      if [ "$deployed_repl_hash" != "$staged_hash" ]; then
        omd_cfg_err "deployed hash mismatch on replaced file '$dest_path' (expected '$staged_hash', got '$deployed_repl_hash')"
        omd_cfg_rollback_active_transaction || true
        return 1
      fi
    fi

    _OMD_CFG_TX_UNDO_DEP_ID[undo_idx]="$dep_id"
    _OMD_CFG_TX_UNDO_PHASE[undo_idx]="committed"
    local rec_type="DEPLOY"
    if [ "$kind" = "create" ]; then
      rec_type="CREATE"
    fi

    if ! omd_cfg_append_manifest \
      "$manifest_file" \
      "$state_dir" \
      "$rec_type" \
      "$tx_id" \
      "$ts" \
      "$dest_path" \
      "$staged_hash" \
      "$recorded_backup" \
      "$orig_hash" \
      "$action"; then
      omd_cfg_err "failed to record manifest entry for '$dest_path'"
      omd_cfg_rollback_active_transaction || true
      return 1
    fi

    omd_cfg_info "Applied '$dest_path' (${action})"
    p_idx=$((p_idx + 1))
  done

  if ! omd_cfg_cleanup_temp_files; then
    omd_cfg_rollback_active_transaction || true
    return 1
  fi

  # Commit point: defer signals, set `_OMD_CFG_TX_FINALIZED=1` and
  # `_OMD_CFG_TX_ACTIVE=0`, clear traps, and only then clear arrays.
  omd_cfg_defer_signals
  _OMD_CFG_TX_FINALIZED=1
  _OMD_CFG_TX_ACTIVE=0
  omd_cfg_clear_signal_traps
  omd_cfg_reset_tx_state

  omd_cfg_info "Configuration deployment completed cleanly (tx: ${tx_id}, manifest: '${manifest_file}')."
  return 0
}

# ---------------------------------------------------------------------------
# Main Module Entrypoint
# ---------------------------------------------------------------------------

omd_cfg_main() {
  local mode="dry-run"
  local mode_set=""
  local auto_confirm=0

  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dry-run)
        if [ -n "$mode_set" ] && [ "$mode_set" != "dry-run" ]; then
          omd_cfg_err "conflicting mode options: --dry-run cannot be used with --apply"
          return 1
        fi
        mode="dry-run"
        mode_set="dry-run"
        shift
        ;;
      --apply)
        if [ -n "$mode_set" ] && [ "$mode_set" != "apply" ]; then
          omd_cfg_err "conflicting mode options: --apply cannot be used with --dry-run"
          return 1
        fi
        mode="apply"
        mode_set="apply"
        shift
        ;;
      --yes)
        auto_confirm=1
        shift
        ;;
      -h|--help)
        omd_cfg_usage
        return 0
        ;;
      *)
        omd_cfg_err "unknown option: '$1' (use --help for usage)"
        return 1
        ;;
    esac
  done

  if [ "$auto_confirm" -eq 1 ] && [ "$mode" != "apply" ]; then
    omd_cfg_err "--yes can only be used together with --apply"
    return 1
  fi

  # Never run the entire deployment script as root
  if [ "$(id -u)" -eq 0 ]; then
    omd_cfg_err "refusing to run configuration deployment as root (UID 0); run as your normal user"
    return 1
  fi

  if [ "${_OMD_CFG_PATH_INIT_OK:-0}" -ne 1 ] || \
     [ -z "${_OMD_PROJECT_ROOT:-}" ] || \
     [ ! -d "$_OMD_CONFIG_SRC_DIR" ]; then
    omd_cfg_err "failed to resolve Oh My Debian project root or config directory from '${BASH_SOURCE[0]:-unknown}'"
    return 1
  fi

  local home_dir="${HOME:-}"
  if ! omd_cfg_is_safe_abs_path "$home_dir" "1"; then
    omd_cfg_err "HOME must be set to a safe absolute path without control characters or delimiters"
    return 1
  fi

  local xdg_config="${XDG_CONFIG_HOME:-}"
  local config_home=""
  if [ -n "$xdg_config" ]; then
    if omd_cfg_is_safe_abs_path "$xdg_config" "1"; then
      config_home="$(omd_cfg_canonical_abs_path "$xdg_config")" || return 1
    else
      omd_cfg_warn "XDG_CONFIG_HOME is relative or unsafe; falling back to '${home_dir}/.config'"
      config_home="${home_dir}/.config"
    fi
  else
    config_home="${home_dir}/.config"
  fi

  local xdg_state="${XDG_STATE_HOME:-}"
  local state_base=""
  if [ -n "$xdg_state" ]; then
    if omd_cfg_is_safe_abs_path "$xdg_state" "1"; then
      state_base="$(omd_cfg_canonical_abs_path "$xdg_state")" || return 1
    else
      omd_cfg_warn "XDG_STATE_HOME is relative or unsafe; falling back to '${home_dir}/.local/state'"
      state_base="${home_dir}/.local/state"
    fi
  else
    state_base="${home_dir}/.local/state"
  fi

  local omd_state_dir="${state_base}/oh-my-debian"
  local backup_base_dir="${omd_state_dir}/backups"
  local manifest_file="${omd_state_dir}/config-manifest.tsv"

  omd_cfg_build_plan "$home_dir" "$config_home" "$manifest_file" "$omd_state_dir" || return 1

  omd_cfg_print_plan "$mode" "$backup_base_dir" "$manifest_file"

  if [ "$mode" = "dry-run" ]; then
    omd_cfg_info "Dry-run complete. No files or directories were modified."
    return 0
  fi

  if [ "$auto_confirm" -ne 1 ]; then
    if [ ! -t 0 ]; then
      omd_cfg_err "--apply requires an interactive terminal for confirmation"
      return 1
    fi

    local reply=""
    printf 'Apply this configuration deployment plan now? [y/N]: '
    if ! IFS= read -r reply; then
      printf '\n'
      omd_cfg_err "confirmation aborted; no configuration changes were applied"
      return 1
    fi

    case "$reply" in
      y|Y|yes|YES)
        ;;
      *)
        omd_cfg_info "Deployment cancelled by user. No files were modified."
        return 0
        ;;
    esac
  fi

  if ! omd_cfg_apply_plan "$home_dir" "$config_home" "$omd_state_dir" "$backup_base_dir" "$manifest_file"; then
    omd_cfg_err "configuration deployment failed; transaction did not complete cleanly"
    return 1
  fi

  return 0
}

# Only enable strict shell options and execute when invoked directly;
# remain safe and side-effect-free when sourced by another script or test.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  set -u
  set -o pipefail
  omd_cfg_main "$@"
  exit $?
fi
