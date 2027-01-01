#!/bin/sh
# precut.t - `hwdp precut` cuts a desk that is NOT attached, from files
# alone, and the session's own check finds that cut when the desk arrives.
#
# The point of the command: the desk tool sets a desk's layout and its
# wallpapers, so its cut can be made then, not at the dock (where it took
# 12-15s and changed the wallpaper twice, dragonfly 2026-12-11). The proof
# is the session's question, asked the way the session asks it: by
# CONNECTOR names, in probe order, against the integrator's own map.
. "$(dirname "$0")/harness_lib"
harness_init precut

if dep_have cmd magick; then _img=magick
elif dep_have cmd convert; then _img=convert
else dep_pkg cmd magick convert; skip "no image tool (install $_dep_pkg)"; fi

MGR=$HERE/bin/hwdp
WS=$HERE/bin/wallpaper-slicer
mkdir -p "$T/profiles" "$T/desks" "$T/walls" "$T/drm"
"$_img" -size 800x400 xc:red "$T/walls/one.png"
"$_img" -size 800x400 xc:blue "$T/walls/two.png"

# Desk A: two panels the sticky file knows. Desk B: one it has never seen.
# o <name> <mode> <transform> <x,y> [scale]: one kanshi output line.
o() {
  printf '    output "%s" mode %s@60.000Hz transform %s position %s%s\n' \
    "$1" "$2" "$3" "$4" "${5:+ scale $5}"
}
{ echo 'profile aaaaaaaaaaaa {'
  o "Acme ONE SN1" 1000x1000 normal 0,0
  o "Acme TWO SN2" 1600x900 90 1000,0
  echo '}'; } > "$T/profiles/aaaaaaaaaaaa.conf"
{ echo 'profile bbbbbbbbbbbb {'
  o "Acme NEW SN9" 1000x1000 normal 0,0
  echo '}'; } > "$T/profiles/bbbbbbbbbbbb.conf"
# The runtime config as `hwdp layout` writes it: every desk renamed
# hwdp-<key>, scales injected (none for a panel it has no scale for).
{ echo 'profile hwdp-aaaaaaaaaaaa {'
  o "Acme ONE SN1" 1000x1000 normal 0,0 1.00
  o "Acme TWO SN2" 1600x900 90 1000,0 1.00
  echo '}'; echo
  echo 'profile hwdp-bbbbbbbbbbbb {'
  o "Acme NEW SN9" 1000x1000 normal 0,0
  echo '}'; } > "$T/layout.config"
# TWO is 16:9 and turned: its millimetres must turn with it.
printf '%s\t1.00\t%s\n' "Acme ONE SN1" 1000x1000@300x300 \
  "Acme TWO SN2" 1600x900@400x225 > "$T/sticky"
for _k in aaaaaaaaaaaa bbbbbbbbbbbb; do
  printf 'grid 2 1\nwallpaper cell 0 0 one.png\nwallpaper cell 1 0 two.png\n' \
    > "$T/desks/$_k.conf"
done

pc() {
  KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
    KANSHI_OUT="$T/layout.config" HWDP_DESKS="$T/desks" HWDP_DRM="$T/drm" \
    HWDP_PROVIDER_ROOT="$T/no-providers" HWDP_WALLPAPER_DIR="$T/walls" \
    WAYLAND_DISPLAY= DISPLAY= "$MGR" precut "$@"
}
# The session's question: connector names, probe order (right panel
# first), the integrator's map naming the cells.
live() {
  printf '0 0  one.png\n1 0  two.png\n' > "$T/live.map"
  WALLPAPER_SLICER_LAYOUT="DP-2 1600 900 90 1 1000 0 900 1600 portrait 225 400
DP-1 1000 1000 normal 1 0 0 1000 1000 landscape 300 300" \
    "$WS" -c -M "$T/live.map" -d "$T/walls"
}

_rc=0; live >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 3 ] || fail "before any cut the session's check said $_rc, not 3"

_out=$(pc --check 2>&1) || fail "precut --check failed: $_out"
printf '%s\n' "$_out" | grep -q ' not cut$' \
  || fail "--check did not say desk A is not cut: $_out"
_rc=0; live >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 3 ] || fail "--check cut something"

_out=$(pc 2>&1) || fail "precut failed: $_out"
[ "$(printf '%s\n' "$_out" | grep -c ' cut$')" = 1 ] \
  || fail "want exactly desk A cut: $_out"
printf '%s\n' "$_out" | grep -q 'skipped (no layout with known scales' \
  || fail "desk B (a panel with no known size) was not skipped: $_out"
_m=$(live) || fail "the session's check did not find the pre-cut: $_out"
grep -q ' DP-1 /' "$_m" && grep -q ' DP-2 /' "$_m" \
  || fail "the manifest must name the session's outputs: $(cat "$_m")"
pass "a desk not attached is cut from its files, and the session finds it"

_out=$(pc 2>&1) || fail "a second precut failed: $_out"
printf '%s\n' "$_out" | grep -q ' current$' \
  || fail "a second precut did not see the cut current: $_out"
_out=$(pc nosuchdesk 2>&1) && fail "an unknown desk was accepted: $_out"
pass "a second run cuts nothing; an unknown desk is refused"
