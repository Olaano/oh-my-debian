#!/usr/bin/env bash
# Oh My Debian — dmenu / j4-dmenu-desktop Launcher Wrapper
# Target: Debian 13 (Trixie), X11, i3-wm, suckless-tools dmenu, j4-dmenu-desktop
# Theme: Tokyo Night defaults

set -u
set -o pipefail

if ! command -v dmenu >/dev/null 2>&1; then
  printf 'oh-my-debian: dmenu not found; install the Debian package "suckless-tools" to use the launcher\n' >&2
  exit 1
fi

dmenu_cmd=(
  dmenu
  -i
  -l 8
  -fn "DejaVu Sans:size=10"
  -p "Launch:"
  -nb "#1a1b26"
  -nf "#c0caf5"
  -sb "#7aa2f7"
  -sf "#1a1b26"
)

if command -v j4-dmenu-desktop >/dev/null 2>&1; then
  dmenu_cmd_str='dmenu -i -l 8 -fn "DejaVu Sans:size=10" -p "Launch:" -nb "#1a1b26" -nf "#c0caf5" -sb "#7aa2f7" -sf "#1a1b26"'
  j4_args=(
    --dmenu "$dmenu_cmd_str"
  )

  if command -v alacritty >/dev/null 2>&1; then
    j4_args+=(--term-mode alacritty)
  elif command -v xterm >/dev/null 2>&1; then
    j4_args+=(--term-mode xterm)
  fi

  exec j4-dmenu-desktop "${j4_args[@]}"
fi

if ! command -v dmenu_run >/dev/null 2>&1; then
  printf 'oh-my-debian: dmenu_run not found; check your "suckless-tools" installation\n' >&2
  exit 1
fi

dmenu_run_cmd=("${dmenu_cmd[@]}")
dmenu_run_cmd[0]="dmenu_run"

exec "${dmenu_run_cmd[@]}"
