#!/bin/sh
# layout.t - the kanshi adapter, stub-driven. A fake DRM tree ($DRM/<conn>/
# {status,edid}) drives the HWDP (hardware display profile id; headless, SSOT
# the greeter + kanshi + drift-check all key on); a fake wlr-randr drives the
# session-side geometry (capture/emit/shape). Asserts HWDP is a stable 12-hex
# id that excludes disconnected connectors and tracks the connected set, that
# `capture` writes a scale-free profile named by it, and that `emit` selects a
# matching profile (injecting scale) or synthesizes when none exists.
set -eu

. "$(dirname "$0")/harness_lib"
harness_init layout

KA=$HERE/bin/hwdp
mkdir -p "$T/bin" "$T/profiles" "$T/home"

# fake wlr-randr: two Dell portrait panels (session-side geometry for capture/
# emit/shape; the HWDP is a DRM read, so it does not come from here).
cat > "$T/bin/wlr-randr" <<'EOF'
#!/bin/sh
emit_dp1() {
  cat <<'BLK'
DP-1 "Dell Inc. AW2725Q AAA111 (DP-1)"
  Make: Dell Inc.
  Model: AW2725Q
  Serial: AAA111
  Physical size: 590x330 mm
  Enabled: yes
  Modes:
    3840x2160 px, 119.879997 Hz (current)
  Position: 0,0
  Transform: 90
  Scale: 1.000000
BLK
}
emit_dp2() {
  cat <<'BLK'
DP-2 "Dell Inc. AW2725Q BBB222 (DP-2)"
  Make: Dell Inc.
  Model: AW2725Q
  Serial: BBB222
  Physical size: 590x330 mm
  Enabled: yes
  Modes:
    3840x2160 px, 119.879997 Hz (current)
  Position: 2160,0
  Transform: 270
  Scale: 1.000000
BLK
}
emit_dp3() {
  cat <<'BLK'
DP-3 "Dell Inc. AW2725Q CCC333 (DP-3)"
  Make: Dell Inc.
  Model: AW2725Q
  Serial: CCC333
  Physical size: 590x330 mm
  Enabled: yes
  Modes:
    3840x2160 px, 119.879997 Hz (current)
  Position: 4320,0
  Transform: 90
  Scale: 1.000000
BLK
}
emit_dp1; emit_dp2
[ -n "${STUB3:-}" ] && emit_dp3   # a third panel makes it a >=3 wall
EOF
chmod +x "$T/bin/wlr-randr"

# fake DRM tree: the HWDP reads $DRM/<conn>/{status,edid}, NOT wlr-randr,
# so it resolves headless. Two connected panels + one DISCONNECTED (excluded).
# status gates connectedness (sysfs stat size is 0, so the code cannot use
# `[ -s edid ]`); the edid bytes are what get hashed.
mk_conn() {   # <name> <status> [edid-bytes]
  mkdir -p "$T/drm/$1"
  printf '%s' "$2" > "$T/drm/$1/status"
  printf '%s' "${3:-}" > "$T/drm/$1/edid"
}
mk_conn card1-eDP-1 connected    EDID-PANEL-A
mk_conn card1-DP-1  connected    EDID-PANEL-B
mk_conn card1-DP-2  disconnected ''

run() {
  env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" \
    WAYLAND_DISPLAY=wayland-test HWDP_MACHINE_PROVIDERS="$T/no-machine" \
    KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
    KANSHI_OUT="$T/out" HWDP_DRM="${HWDP_DRM_RUN:-$T/drm}" \
    ${STUB3:+STUB3="$STUB3"} ${LODPI_MAX_W:+LODPI_MAX_W="$LODPI_MAX_W"} \
    ${HWDP_TARGET_PPI:+HWDP_TARGET_PPI="$HWDP_TARGET_PPI"} \
    sh "$KA" "$@"
}

# --- HWDP: 12 hex, stable, excludes disconnected, tracks the set -------------
hwdp=$(run id)
case "$hwdp" in
  [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
  *) fail "hwdp not hex: '$hwdp'" ;;
esac
[ "${#hwdp}" = 12 ] || fail "hwdp not 12 chars: '$hwdp'"
[ "$(run id)" = "$hwdp" ] || fail "hwdp not stable across runs"
# a disconnected connector must not contribute: plugging it (status->connected,
# real edid) changes the id; unplugging restores it.
printf connected > "$T/drm/card1-DP-2/status"
printf 'EDID-PANEL-C' > "$T/drm/card1-DP-2/edid"
[ "$(run id)" != "$hwdp" ] \
  || fail "hwdp ignored a newly-connected panel"
printf disconnected > "$T/drm/card1-DP-2/status"
[ "$(run id)" = "$hwdp" ] \
  || fail "hwdp did not exclude the disconnected panel"

# The stub DRM has a laptop panel (eDP-1) beside externals, so this is a DESK:
# its profile is filed under the desk id (see desk_id in probe_lib).
desk=$(run id --desk)
[ -n "$desk" ] && [ "$desk" != "$hwdp" ] \
  || fail "a built-in beside externals must have its own desk id"
# --- capture: writes profiles/<hwdp>.conf, scale-free, both panels -----------
out=$(run capture)
[ "$out" = "$T/profiles/$desk.conf" ] || fail "capture wrote wrong path: $out"
grep -q "profile hwdp-$desk" "$out" || fail "captured profile not named by hwdp"
grep -q 'AW2725Q AAA111' "$out" || fail "captured profile missing panel 1"
grep -q 'AW2725Q BBB222' "$out" || fail "captured profile missing panel 2"
grep -q 'transform 270' "$out" || fail "captured profile lost a transform"

# --- capture never destroys a profile silently -------------------------------
# The file invites hand-editing (its own comments say so), and capture used to
# `> $dst`, truncating BEFORE it built the replacement: a re-capture threw the
# edits away, and a failure part-way left a corrupt file with no original.
#
# Re-capturing an UNCHANGED rig is a no-op: same bytes, and the file is not
# rewritten at all, so even its mtime stands.
_sum=$(cksum < "$out")
_before=$(stat -c %Y "$out")
sleep 1
out2=$(run capture)
[ "$out2" = "$out" ] || fail "re-capture wrote a different path"
[ "$(cksum < "$out")" = "$_sum" ] || fail "an unchanged re-capture rewrote it"
[ "$(stat -c %Y "$out")" = "$_before" ] \
  || fail "an unchanged re-capture touched the profile"
B=$T/home/.local/state/hwdp/profiles/$desk.conf.bak
[ -e "$B" ] && fail "an unchanged re-capture made a needless backup" || :

# When the file DOES differ from what capture would write (a hand edit is the
# case that matters) the old one is kept and the overwrite is announced.
# Editing the file is the direct way to reach that branch; it needs no stub
# gymnastics, and a hand edit is literally the thing being protected.
printf '# my own notes\n' >> "$out"
_edited=$(cksum < "$out")
out3=$(run capture 2>"$T/cap.err") || fail "re-capture over an edit errored"
[ "$out3" = "$out" ] || fail "re-capture wrote a different path"
[ -f "$B" ] || fail "capture destroyed a hand-edited profile"
[ -e "$out.bak" ] && fail "the backup must not sit beside the profile"
[ "$(cksum < "$B")" = "$_edited" ] \
  || fail "the backup is not the file that was replaced"
grep -q 'previous profile kept as' "$T/cap.err" \
  || fail "capture overwrote a profile without saying so"
grep -q 'my own notes' "$out" \
  && fail "the edit survived into the new profile" || :
grep -q "profile hwdp-$desk" "$out" || fail "the rewritten profile is malformed"

# stdout stays JUST the path: the announcement went to stderr, so a caller
# reading the path still gets one clean line.
[ "$(printf '%s' "$out3" | grep -c .)" -eq 1 ] \
  || fail "capture put more than the path on stdout"
rm -f "$B"
grep -q '^ *output .* scale ' "$out" \
  && fail "captured output line must NOT carry a scale"

# --- emit: selects the matching profile and injects scale --------------------
gen=$(run layout)                            # emit prints the OUT path
grep -q "profile hwdp-$desk" "$gen" || fail "emit did not pick the hwdp profile"

# The runtime config is LIVE: kanshi watches it and `hwdp watch` restarts kanshi
# when it changes, so it is generated into a temp beside itself and renamed.
# Two things that has to get right, both of which a direct `> $OUT` got wrong
# or would regress:
# mktemp makes 0600, and kanshi reads this file as the session user, so the
# generated config must be widened back to 0644 before the rename.
[ "$(stat -c %a "$gen")" = 644 ] \
  || fail "the runtime config is mode $(stat -c %a "$gen"), want 644"
# No temp litter beside the destination, or beside the sticky file.
_litter=$(find "$(dirname "$gen")" -maxdepth 1 -name '.hwdp-layout.*' | wc -l)
[ "$_litter" -eq 0 ] || fail "layout left $_litter temp files beside $gen"
_litter=$(find "$(dirname "$T/sticky")" -maxdepth 1 -name '.auto-scale.*' \
  2>/dev/null | wc -l)
[ "$_litter" -eq 0 ] || fail "the sticky write left $_litter temp files"

# Re-emitting is stable: same inputs, same bytes. (The rename must not perturb
# content, and the sticky round-trip must not drift the scale it injects.)
_sum=$(cksum < "$gen")
gen2=$(run layout)
[ "$gen2" = "$gen" ] || fail "a second emit wrote a different path"
[ "$(cksum < "$gen")" = "$_sum" ] \
  || fail "a second emit produced different bytes"
grep -q '^ *output .* scale ' "$gen" || fail "emit did not inject a scale"

# --- emit: the injected scale is ALWAYS 1.00, NEVER a downscale. Even with a
# design area (5760x3600) LARGER than the 4K panel, where the RETIRED sqrt
# model gave 0.65: scale_for floors at 1, so emit injects 1.00. Proves the
# downscale path is gone (the floor policy; see the fixed-pixel gotcha).
scale_of() {   # <file> <serial> -> the scale on that panel's output line
  grep "$2" "$1" | sed -n 's/.* scale \([0-9.]*\).*/\1/p'
}
emit_ds() {   # large design area: the old sqrt path would have downscaled here
  env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" \
    WAYLAND_DISPLAY=wayland-test HWDP_MACHINE_PROVIDERS="$T/no-machine" \
    KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky-ds" \
    KANSHI_OUT="$T/out-ds" HWDP_DRM="$T/drm" \
    KANSHI_DESIGN_W=5760 KANSHI_DESIGN_H=3600 sh "$KA" layout
}
dsgen=$(emit_ds)
[ "$(scale_of "$dsgen" AAA111)" = 1.00 ] \
  || fail "emit scale != 1.00, downscale not retired (got \
'$(scale_of "$dsgen" AAA111)')"
[ "$(scale_of "$dsgen" BBB222)" = 1.00 ] || fail "emit scale != 1.00, panel 2"

# --- resolve stickiness: a hand-edited sticky value SURVIVES a matching output
# signature (override honoured, not clobbered), and a CHANGED signature forces a
# recompute (the panel-swap path). Computed is now 1.00, so a 2.00 override (a
# HiDPI upscale, the only kind that means anything under the >=1 floor) is
# unmistakably distinct from a recompute. --------------------------------------
tab=$(printf '\t')
edid='Dell Inc. AW2725Q AAA111'
printf '%s%s2.00%s3840x2160@590x330\n' "$edid" "$tab" "$tab" > "$T/sticky"
gen=$(run layout)
[ "$(scale_of "$gen" AAA111)" = 2.00 ] \
  || fail "sticky override not honoured on a matching signature"
printf '%s%s2.00%s9999x9999@1x1\n' "$edid" "$tab" "$tab" > "$T/sticky"
gen=$(run layout)
[ "$(scale_of "$gen" AAA111)" = 1.00 ] \
  || fail "changed signature did not recompute (kept the stale override)"
# And the file is REWRITTEN only when its content changes: every run used
# to rewrite it once per output, ~20ms each in every settle (2026-12-11).
# The recompute above wrote it; a second run must leave it exactly alone.
touch -d '2020-01-01' "$T/sticky"
_before=$(cksum < "$T/sticky")
run layout >/dev/null
[ "$(cksum < "$T/sticky")" = "$_before" ] \
  || fail "an unchanged run changed the sticky file"
[ -z "$(find "$T/sticky" -newermt '2021-01-01')" ] \
  || fail "an unchanged run rewrote the sticky file (mtime moved)"

# --- emit: no matching profile -> synthesize ---------------------------------
rm -f "$T/profiles/$desk.conf"
gen=$(run layout)
grep -qi 'no matching layout profile' "$gen" || fail "emit did not synthesize"

# --- the fallback names only the DRM set the profile choice saw -------------
# A dock's MST panel reached the compositor ~4s before the DRM probe; a
# fallback built from all the compositor's outputs matched them and, first
# in the file, beat the desk's own profile. Control: DP-2 connected in DRM
# too, so both externals are named; then DP-2 not yet in DRM: only DP-1.
_fb() { awk '/^profile autoscale/,/^}/' "$1"; }
mk_conn card1-DP-2 connected EDID-PANEL-C
gen=$(run layout)
_fb "$gen" | grep -q AAA111 && _fb "$gen" | grep -q BBB222 \
  || fail "control: both panels in DRM, the fallback must name both:
$(_fb "$gen")"
mk_conn card1-DP-2 disconnected ''
gen=$(run layout)
_fb "$gen" | grep -q AAA111 || fail "the fallback lost DP-1: $(_fb "$gen")"
_fb "$gen" | grep -q BBB222 && fail "the fallback named DP-2, which the \
DRM set (the profile choice) has not seen: $(_fb "$gen")"
# No DRM panels at all (X11, a nested session): nothing to filter by, so
# every compositor output is named.
mkdir -p "$T/no-drm"
gen=$(HWDP_DRM_RUN="$T/no-drm" run layout)
_fb "$gen" | grep -q AAA111 && _fb "$gen" | grep -q BBB222 \
  || fail "with no DRM panels the fallback must name every output:
$(_fb "$gen")"
pass "the fallback names only the panels the profile choice saw"

# --- shape: the desk kind (two rotated externals; the wall of three) --------
[ "$(run shape)" = EP+EP ] || fail "2 portrait externals should be EP+EP"
[ "$(STUB3=1 run shape)" = EP+EP+EP ] \
  || fail "the 3-panel portrait wall should be EP+EP+EP"

# --- uiprofile: per-display fonts + lock ring; density + HWDP override --------
# The stub panel is 3840 wide, so it reads hi-res under the default 2560
# threshold; RAISING the threshold makes the SAME panel read low-res, exercising
# the density boundary without a second fake panel.
uphas() { printf '%s\n' "$up" | grep -q "$1"; }

# hidpi: the shrink keys are EMPTY (each app's own config value stands) and
# TITLE_FONT is the hidpi default, a strict no-op on a hi-res display.
up=$(run ui)
uphas '^KITTY_FONT=$'  || fail "uiprofile hidpi: KITTY_FONT should be empty"
uphas '^MAKO_FONT=$'   || fail "uiprofile hidpi: MAKO_FONT should be empty"
uphas '^LOCK_RADIUS=$' || fail "uiprofile hidpi: LOCK_RADIUS should be empty"
uphas '^TITLE_FONT=.*Semibold' || fail "uiprofile hidpi: TITLE_FONT missing"
# CURSOR_SIZE is ALWAYS set (like TITLE_FONT): the wall default on hidpi, so a
# mode switch back to hi-res restores it.
uphas '^CURSOR_SIZE=48$' || fail "uiprofile hidpi: CURSOR_SIZE should be 48"

# lodpi (same panel, threshold above its width): every shrink key is non-empty.
up=$(LODPI_MAX_W=5000 run ui)
uphas '^KITTY_FONT=[0-9]'  || fail "uiprofile lodpi: KITTY_FONT unset"
uphas '^MAKO_FONT=..*'     || fail "uiprofile lodpi: MAKO_FONT unset"
uphas '^LOCK_RADIUS=[0-9]' || fail "uiprofile lodpi: LOCK_RADIUS unset"
uphas '^CURSOR_SIZE=32$'   || fail "uiprofile lodpi: CURSOR_SIZE should be 32"

# a >=3 wall is hidpi even below the width threshold (the shape gate wins).
up=$(STUB3=1 LODPI_MAX_W=5000 run ui)
uphas '^KITTY_FONT=$' || fail "uiprofile: a 3-panel wall must resolve hidpi"

# HWDP override wins PER KEY, read LITERALLY (a value with spaces, no quoting);
# an absent key falls through to the density default.
printf 'KITTY_FONT=13\nTITLE_FONT=Custom Face 12\n' > "$T/profiles/$hwdp.ui"
up=$(LODPI_MAX_W=5000 run ui)
uphas '^KITTY_FONT=13$' || fail "uiprofile: HWDP override KITTY_FONT ignored"
uphas '^TITLE_FONT=Custom Face 12$' \
  || fail "uiprofile: HWDP override TITLE_FONT (spaces) not read literally"
uphas '^MAKO_FONT=..*' || fail "uiprofile: override dropped the MAKO default"
rm -f "$T/profiles/$hwdp.ui"

# --- SCALE MODEL ------------------------------------------------------------
# Default: 1.00 for every output, whatever its density. Physical differences
# are absorbed by the UI NUMBERS instead (see `hwdp ui`), which is exact for one
# panel or a wall of identical ones, and is what every existing box does, so
# it must not change unless asked for.
_o=$(run layout) || fail "layout failed"
grep -q 'scale 1.00' "$_o" || fail "the default scale model is not 1.00"
grep -qE 'scale [02-9]' "$_o" \
  && fail "the default model emitted a non-1 scale" || :

# HWDP_TARGET_PPI scales each output so its LOGICAL density lands near the
# target. That is what makes MIXED densities work, and it is the only thing
# that can: every consumer of `hwdp ui` has one global config, so there is
# nowhere to put a per-output value, so equalising the logical density instead
# makes one set correct on every panel.
#
# The stub panels are 3840x2160 over 590mm = 165 ppi. At a 96 ppi target that
# is 165/96 = 1.72, snapped to quarter steps -> 1.75. Cross-checked against the
# hardware this was derived on: a Dell AW2725Q measured 1.75, and an HP E243
# (1920 over 530mm = 92 ppi) measured 1.00.
rm -f "$T/sticky"
_o=$(HWDP_TARGET_PPI=96 run layout) || fail "layout failed with a target ppi"
grep -q 'scale 1.75' "$_o" \
  || fail "a 165ppi panel at a 96ppi target should scale 1.75"

# A target ABOVE the panel's density must not scale it below 1 to get there:
# that is the never-downscale rule, and the compositor floors it anyway (a
# wayfire-mods patch, which also guards a wlroots assert on scale 0).
rm -f "$T/sticky"
_o=$(HWDP_TARGET_PPI=300 run layout) || fail "layout failed at a high target"
grep -q 'scale 1.00' "$_o" \
  || fail "a target above the panel density must clamp to 1, not downscale"

# --- a sub-1 scale is CLAMPED and ANNOUNCED ---------------------------------
# Live on manifestor: a 0.65 left in the sticky file by the retired downscale
# model, faithfully re-emitted into kanshi's config on every run. Measured:
# `wlr-randr --scale 0.65` exits 0 and does NOTHING, while 1.25 applies. So the
# config claimed a scale the session never had. Honouring an override that
# cannot take effect is worse than refusing it.
rm -f "$T/sticky"
run layout >/dev/null
awk -F"\t" -v OFS="\t" 'NR==1{$2="0.65"}{print}' "$T/sticky" > "$T/sticky.n"
mv "$T/sticky.n" "$T/sticky"
_o=$(run layout 2>"$T/scale.err") || fail "layout failed on a sub-1 sticky"
grep -q 'scale 0.65' "$_o" && fail "a sub-1 scale reached kanshi's config" || :
grep -q 'scale 1.00' "$_o" || fail "the clamp did not fall back to 1.00"
grep -q 'cannot' "$T/scale.err" \
  || fail "the clamp was silent; it must say the scale cannot render"

# --- MIXED DPI: loud, but the setup still WORKS -----------------------------
# The rule agreed with the user: fail loud, and do not break the session. So a
# mixed pair must (a) say clearly that it is unsupported, (b) still emit a full
# set of keys so no consumer is left guessing, (c) exit 0, and (d) size for the
# DENSEST panel: oversized on a coarse panel is clumsy but readable, whereas
# sizing for the coarse one is microscopic on a dense one.
#
# The stub mirrors the real pair this was found on, because that is what makes
# the assertion discriminate: the density bucket keys on WIDTH, so two panels
# of the SAME width land in the same bucket no matter which one is picked, and
# a test built that way cannot tell "densest" from "coarsest" at all (mine
# could not, until this stub changed).
#   HP E243      1920 over 530mm =  92 ppi  -> lodpi bucket
#   Dell AW2725Q 3840 over 590mm = 165 ppi  -> hidpi bucket
cat > "$T/bin/wlr-randr" <<'EOF'
#!/bin/sh
cat <<'BLK'
DP-1 "HP Inc. HP E243 CNK010312W (DP-1)"
  Make: HP Inc.
  Model: HP E243
  Serial: CNK010312W
  Physical size: 530x300 mm
  Enabled: yes
  Modes:
    1920x1080 px, 60.000000 Hz (current)
  Position: 0,0
  Transform: normal
  Scale: 1.000000
DP-2 "Dell Inc. AW2725Q HDX05B4 (DP-2)"
  Make: Dell Inc.
  Model: AW2725Q
  Serial: HDX05B4
  Physical size: 590x330 mm
  Enabled: yes
  Modes:
    3840x2160 px, 60.000000 Hz (current)
  Position: 1920,0
  Transform: normal
  Scale: 1.000000
BLK
EOF
chmod +x "$T/bin/wlr-randr"

_out=$(run ui 2>"$T/mixed.err"); _rc=$?
[ "$_rc" -eq 0 ] \
  || fail "mixed DPI exited $_rc; it must not break the session"
grep -qi 'mixed dpi' "$T/mixed.err" \
  || fail "mixed DPI was not announced: $(cat "$T/mixed.err")"
grep -q '165 ppi' "$T/mixed.err" \
  || fail "the warning does not name the dense panel's density"
grep -q '92 ppi' "$T/mixed.err" \
  || fail "the warning does not name the coarse panel's density"
grep -q 'AW2725Q' "$T/mixed.err" \
  || fail "the warning does not name the panels"
grep -q 'HWDP_TARGET_PPI' "$T/mixed.err" \
  || fail "the warning does not point at the thing that fixes it"

# A FULL set of keys, so no consumer is left without a value.
for _k in KITTY_FONT TITLE_FONT MAKO_FONT LOCK_RADIUS CURSOR_SIZE MAGNIFY; do
  printf '%s\n' "$_out" | grep -q "^$_k=" \
    || fail "mixed DPI dropped the $_k key"
done

# Sized for the DENSEST panel: 3840 wide is well over LODPI_MAX_W, so hidpi,
# empty KITTY_FONT (kitty.conf's own stands) and the hidpi cursor.
printf '%s\n' "$_out" | grep -q '^CURSOR_SIZE=48' \
  || fail "mixed DPI did not size for the densest panel: $_out"

# --- with a TARGET, the same pair is SUPPORTED, so no warning ----------------
# layout has equalised their logical density, so there is nothing to warn about
# and the numbers come from the TARGET rather than from any one panel. `ui` and
# `layout` key off the same variable precisely so they cannot disagree, and they
# did once, and that is what put 244ppi fonts on a 92ppi panel.
_out=$(HWDP_TARGET_PPI=96 run ui 2>"$T/tgt.err") \
  || fail "ui failed with a target"
grep -qi 'mixed dpi' "$T/tgt.err" \
  && fail "warned about mixed DPI when scaling had already handled it" || :
printf '%s\n' "$_out" | grep -q '^CURSOR_SIZE=32' \
  || fail "a 96ppi target should use the lodpi calibration: $_out"
_out=$(HWDP_TARGET_PPI=240 run ui 2>/dev/null) \
  || fail "ui failed at a high target"
printf '%s\n' "$_out" | grep -q '^CURSOR_SIZE=48' \
  || fail "a 240ppi target should use the hidpi calibration: $_out"

# IDENTICAL panels must NOT warn, because EDID rounding makes two of the same
# model
# differ slightly, and a warning that cries wolf gets ignored when it matters.
cat > "$T/bin/wlr-randr" <<'EOF'
#!/bin/sh
cat <<'BLK'
DP-1 "Dell Inc. SAME AAA111 (DP-1)"
  Make: Dell Inc.
  Model: SAME
  Serial: AAA111
  Physical size: 590x330 mm
  Enabled: yes
  Modes:
    3840x2160 px, 60.000000 Hz (current)
  Position: 0,0
  Transform: normal
  Scale: 1.000000
DP-2 "Dell Inc. SAME BBB222 (DP-2)"
  Make: Dell Inc.
  Model: SAME
  Serial: BBB222
  Physical size: 597x334 mm
  Enabled: yes
  Modes:
    3840x2160 px, 60.000000 Hz (current)
  Position: 3840,0
  Transform: normal
  Scale: 1.000000
BLK
EOF
chmod +x "$T/bin/wlr-randr"
run ui 2>"$T/same.err" >/dev/null || fail "matched panels failed"
grep -qi 'mixed dpi' "$T/same.err" \
  && fail "two panels of the same density warned: $(cat "$T/same.err")" || :

pass
