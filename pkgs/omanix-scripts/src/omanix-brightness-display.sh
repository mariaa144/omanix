#!/usr/bin/env bash

# omanix:summary=Show or adjust brightness on the focused (or named) display
# omanix:args=[--no-osd] [--monitor name] [+N%|N%-|N%|off|on]
# omanix:examples=omanix-brightness-display | omanix-brightness-display --monitor DP-1 50% | omanix-brightness-display off

# Per-monitor brightness for the shell's Display panel. Internal panels
# (eDP/LVDS/DSI) go through brightnessctl on the device omanix-hw-display picks;
# external monitors go through DDC/CI (ddcutil, VCP feature 0x10). With no value
# it prints the current percent, or "unavailable" when there is no controllable
# backlight — the panel greys the slider out on that. This is the panel path;
# omanix-brightness is the separate media-key path.
#
# `off`/`on` are the lock-blank pair: the lock plugin blanks 5 s after
# engaging and omanix-system-wake restores on activity. Since 2026-12-31
# they dim-to-black instead of DPMS-off — the dpms disable/enable
# ping-pong deadlocks Hyprland 0.55.4's commit machinery on burrfish's
# i915 ADL-P panel ("Cannot commit when a page-flip is awaiting", the
# wedge incident family — nixos-config docs/hyprland-suspend-wedge.md,
# incident #8). `off` saves each enabled monitor's level to
# $XDG_STATE_HOME/omanix/display-blank/<monitor> and sets it to zero
# (backlight 0 / DDC 0: visually black, scanout untouched); `on` restores
# the saved levels, then dispatches a dpms enable only when an active
# display still reports unlit (the suspend un-blank path's state).

no_osd=0
monitor=""

while (($# > 0)); do
  case "$1" in
  --no-osd)
    no_osd=1
    shift
    ;;
  --monitor)
    (($# >= 2)) || exit 1
    monitor="$2"
    shift 2
    ;;
  *)
    break
    ;;
  esac
done

# Percent of the internal backlight device.
backlight_brightness() {
  brightnessctl -d "$1" -m 2>/dev/null | awk -F, '{ gsub("%", "", $4); print $4; found=1 } END{ exit !found }'
}

# Set the internal backlight device $1 to $2 percent. Prefers logind's
# Session.SetBrightness over the system bus (polkit allows it for the
# foreground seat session; burrfish's sysfs node is root:root 0644 with
# no group/ACL, so a plain brightnessctl write fails EPERM there — the
# Display panel slider has been silently broken the same way) and falls
# back to brightnessctl for hosts whose sysfs perms allow it.
set_backlight_pct() {
  local device="$1" pct="$2" line max raw
  line="$(brightnessctl -d "$device" -m 2>/dev/null)" || return 1
  max="$(awk -F, '{print $NF}' <<<"$line")"
  [[ $max =~ ^[0-9]+$ ]] || return 1
  raw=$((max * pct / 100))
  busctl --system call org.freedesktop.login1 /org/freedesktop/login1/session/auto \
    org.freedesktop.login1.Session SetBrightness ssu "backlight" "$device" "$raw" >/dev/null 2>&1 ||
    brightnessctl -d "$device" set "${pct}%" >/dev/null 2>&1
}

# Focused monitor name when none was given.
[[ -n $monitor ]] || monitor="$(hyprctl monitors -j 2>/dev/null | jq -r '.[] | select(.focused == true) | .name' 2>/dev/null || true)"

monitor_is_internal() {
  [[ $monitor =~ ^(eDP|LVDS|DSI)- ]]
}

use_ddc_display() {
  [[ -n $monitor ]] && ! monitor_is_internal && command -v ddcutil >/dev/null 2>&1
}

# Resolve the ddcutil display number for $monitor by matching the DRM connector
# reported by `ddcutil detect`. Falls back to the sole display when only one is
# present, else prints nothing (ambiguous — treated as unavailable).
ddc_display_number() {
  ddcutil detect --terse 2>/dev/null | awk -v mon="$monitor" '
    /^Display / { disp = $2; next }
    /DRM_connector:/ {
      conn = $2
      sub(/^card[0-9]+-/, "", conn)
      if (conn == mon) { print disp; found = 1; exit }
      count++
      last = disp
    }
    END { if (!found && count == 1) print last }
  '
}

ddc_get() {
  local disp="$1"
  ddcutil --display "$disp" getvcp 10 --brief 2>/dev/null |
    awk '$1 == "VCP" { print int($4 * 100 / $5 + 0.5); found = 1 } END { exit !found }'
}

ddc_set() {
  local disp="$1" pct="$2"
  ddcutil --display "$disp" setvcp 10 "$pct" >/dev/null 2>&1
}

# ---- read current brightness (no value argument) ----
if (($# == 0)); then
  if use_ddc_display; then
    disp="$(ddc_display_number)"
    if [[ -n $disp ]] && brightness="$(ddc_get "$disp")"; then
      echo "$brightness"
    else
      echo "unavailable"
    fi
    exit 0
  fi

  device="$(omanix-hw-display)" || {
    echo "unavailable"
    exit 0
  }
  backlight_brightness "$device" || echo "unavailable"
  exit 0
fi

step="$1"

# ---- lock-blank off/on: dim-to-black, no DPMS (2026-12-31) ----
blank_state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/omanix/display-blank"

enabled_monitor_names() {
  hyprctl monitors -j 2>/dev/null |
    jq -r '.[] | select(.disabled == false) | .name' 2>/dev/null
}

# Dim one monitor to black, saving its level first. Never overwrites an
# existing save (a double-`off` would otherwise capture 0 and brick the
# panel at backlight zero after restore); a monitor whose level cannot
# be read is left lit — a visible lock screen beats a wedged compositor.
blank_one() {
  local name="$1" device cur disp
  if [[ $name =~ ^(eDP|LVDS|DSI)- ]]; then
    device="$(omanix-hw-display 2>/dev/null)" || return 0
    cur="$(backlight_brightness "$device")" || return 0
    cur=$((10#$cur))
    [[ -f "$blank_state_dir/$name" ]] || printf '%s\n' "$cur" >"$blank_state_dir/$name"
    set_backlight_pct "$device" 0 || true
  elif command -v ddcutil >/dev/null 2>&1; then
    monitor="$name"
    disp="$(ddc_display_number)" || true
    [[ -n $disp ]] || return 0
    cur="$(ddc_get "$disp")" || return 0
    cur=$((10#$cur))
    [[ -f "$blank_state_dir/$name" ]] || printf '%s\n' "$cur" >"$blank_state_dir/$name"
    ddc_set "$disp" 0 || true
  fi
}

# Restore one monitor's saved level, dropping the state file only once the
# level is re-applied (a failed attempt can be retried by a later `on`).
restore_one() {
  local name="$1" f cur device disp
  f="$blank_state_dir/$name"
  [[ -f $f ]] || return 0
  cur="$(head -n1 "$f")"
  [[ $cur =~ ^[0-9]+$ ]] || {
    rm -f "$f"
    return 0
  }
  cur=$((10#$cur))
  ((cur > 100)) && cur=100
  if [[ $name =~ ^(eDP|LVDS|DSI)- ]]; then
    device="$(omanix-hw-display 2>/dev/null)" || return 0
    set_backlight_pct "$device" "$cur" && rm -f "$f"
  elif command -v ddcutil >/dev/null 2>&1; then
    monitor="$name"
    disp="$(ddc_display_number)" || true
    [[ -n $disp ]] || return 0
    ddc_set "$disp" "$cur" && rm -f "$f"
  else
    rm -f "$f"
  fi
}

if [[ $step == "off" ]]; then
  mkdir -p "$blank_state_dir"
  while IFS= read -r mon; do
    [[ -n $mon ]] && blank_one "$mon"
  done < <(enabled_monitor_names)
  exit 0
elif [[ $step == "on" ]]; then
  if [[ -d $blank_state_dir ]]; then
    for f in "$blank_state_dir"/*; do
      [[ -e $f ]] || continue
      restore_one "${f##*/}"
    done
  fi
  # Belt-and-braces for a panel that went dark by another path (the suspend
  # un-blank workaround's DPMS state): skipped when every active display
  # already reports lit, so the normal dim/restore cycle adds no modeset.
  hyprctl monitors -j 2>/dev/null | jq -e '[.[] | select(.disabled == false)] | length > 0 and all(.dpmsStatus)' >/dev/null 2>&1 && exit 0
  hyprctl dispatch 'hl.dsp.dpms({ action = "enable" })' >/dev/null 2>&1
  exit 0
fi

# Drop overlapping brightness key events so concurrent invocations do not race.
exec {lock_fd}>"${XDG_RUNTIME_DIR:-/tmp}/omanix-brightness-display.lock"
flock -n "$lock_fd" || exit 0

if use_ddc_display; then
  disp="$(ddc_display_number)"
  [[ -n $disp ]] || exit 1
  # DDC only takes an absolute percentage; strip any trailing % or sign.
  pct="${step%\%}"
  pct="${pct#+}"
  pct="${pct%-}"
  [[ $pct =~ ^[0-9]+$ ]] || exit 1
  ((pct > 100)) && pct=100
  ddc_set "$disp" "$pct" || exit 1
  ((no_osd)) || omanix-osd -i brightness -p "$pct"
else
  device="$(omanix-hw-display)" || exit 1
  brightnessctl -d "$device" set "$step" >/dev/null 2>&1 || exit 1
  ((no_osd)) || omanix-osd -i brightness -p "$(backlight_brightness "$device")"
fi
