#!/bin/bash

# omanix:summary=Restore displays on wake from idle
# omanix:args=
# omanix:examples=omanix-system-wake

set -euo pipefail

usage() {
  cat <<USAGE
Usage: omanix-system-wake

Best-effort wake handler invoked by the omanix.idle service (and the omanix.lock
plugin) when activity ends an idle cycle. Restores the lock blank's dimmed
displays (and, belt-and-braces, powers on a panel left dark by another route).
USAGE
}

case "${1:-}" in
  -h | --help) usage; exit 0 ;;
  "") ;;
  *) echo "Unknown argument: $1" >&2; exit 1 ;;
esac

# Since 2026-12-31 the lock blanks by dimming the backlight to zero, not by
# DPMS: the dpms disable/enable ping-pong deadlocks Hyprland 0.55.4's commit
# machinery on burrfish's i915 ADL-P panel ("Cannot commit when a page-flip is
# awaiting" — nixos-config docs/hyprland-suspend-wedge.md, incident #8).
# Waking is therefore the restore path: `omanix-brightness-display on`
# re-applies the saved per-monitor levels and dispatches a dpms enable only
# when an active display still reports unlit (e.g. the suspend un-blank
# workaround's state) — no redundant modeset in the normal cycle. The
# sibling's wrapper self-contains the jq/ddcutil/brightnessctl deps; the
# selfPath entry in pkgs/omanix-scripts/default.nix resolves it here.
omanix-brightness-display on >/dev/null 2>&1 || true
