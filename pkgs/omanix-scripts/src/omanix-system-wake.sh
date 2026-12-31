#!/bin/bash

# omanix:summary=Restore displays on wake from idle
# omanix:args=
# omanix:examples=omanix-system-wake

set -euo pipefail

usage() {
  cat <<USAGE
Usage: omanix-system-wake

Best-effort wake handler invoked by the omanix.idle service (and the omanix.lock
plugin) when activity ends an idle cycle. Ensures displays are powered back on.
USAGE
}

case "${1:-}" in
  -h | --help) usage; exit 0 ;;
  "") ;;
  *) echo "Unknown argument: $1" >&2; exit 1 ;;
esac

# Omanix's Hyprland evaluates `hyprctl dispatch` arguments as Lua (hl.dsp.*),
# so the classic string dispatcher is a Lua syntax error there. Use the Lua
# form and fall back to the classic dispatcher for a non-Lua Hyprland (same
# pattern as omanix-launch-screensaver). The classic form silently no-ops on
# every wake otherwise.
hyprctl dispatch "hl.dsp.dpms('on')" >/dev/null 2>&1 || hyprctl dispatch dpms on >/dev/null 2>&1 || true
