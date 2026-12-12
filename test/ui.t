#!/bin/sh
# ui.t - `hwdp ui`, the per-display sizing resolver.
#
# It had 77 lines of policy and NOTHING asserting its output. probe.t touches
# one key (the headless CURSOR_SIZE regression) and layout.t writes a `.ui`
# file for layout's own purposes; the resolver's own rules were unpinned.
#
# That is the wrong file to leave untested, because its subtleties are what
# cost the most on real hardware:
#   - six override keys were once hand-pinned to the LODPI set on a hi-res
#     panel, and every one of them made something SMALLER, because three keys
#     are shrink-only and empty is their hi-res answer;
#   - `LOCK_RADIUS=` was written expecting it to force an empty answer, which
#     it does not: an empty override value is indistinguishable from an absent
#     one, so the density default stood and nobody could see why.
# Both are behaviours a reader would guess wrong, which is precisely what a
# test is for.
#
# Pinned here: the KEY SET and its order (consumers parse these lines), the two
# calibrated sets and which keys each leaves empty, the LODPI_MAX_W boundary,
# override precedence per key, empty-is-absent, HWDP_TARGET_PPI selecting the
# set outright, and the mixed-DPI warning going to STDERR while a full key set
# still comes out at status 0.
. "$(dirname "$0")/harness_lib"
harness_init ui

KA="$HERE/bin/hwdp"
TAB=$(printf '\t')
mkdir -p "$T/bin" "$T/home" "$T/user/layout" "$T/machine/layout" "$T/profiles"

# One connected panel of a chosen width, via the DRM (panels) provider, so
# every case below resolves HEADLESS and needs no compositor.
set_panel() {   # <width> [edid]
  rm -rf "$T/drm"; mkdir -p "$T/drm/card1-DP-1"
  printf 'connected\n' > "$T/drm/card1-DP-1/status"
  printf '%s' "${2:-EDID-PANEL-A}" > "$T/drm/card1-DP-1/edid"
  printf '%sx1080\n' "$1" > "$T/drm/card1-DP-1/modes"
}

run() {   # hwdp, headless: no WAYLAND_DISPLAY, no DISPLAY
  env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" \
    HWDP_DRM="$T/drm" HWDP_PROVIDER_ROOT="$T/user" \
    HWDP_MACHINE_PROVIDERS="$T/machine" \
    KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
    ${HWDP_TARGET_PPI:+HWDP_TARGET_PPI="$HWDP_TARGET_PPI"} \
    ${BAR_LODPI_MAX_PPI:+BAR_LODPI_MAX_PPI="$BAR_LODPI_MAX_PPI"} \
    KANSHI_OUT="$T/out" sh "$KA" "$@"
}
val() { printf '%s\n' "$1" | sed -n "s/^$2=//p"; }

# --- the KEY SET is a contract: same six keys, same order, every time -------
# Consumers read these lines (term, apply-wayfire-runtime, mako-placement,
# vigilance-lock-argv), and all of them swallow stderr, so a key that stops
# being emitted is a consumer silently keeping its own default.
set_panel 1920
_lo=$(run ui) || fail "ui failed on a 1920 panel: $_lo"
_keys=$(printf '%s\n' "$_lo" | sed 's/=.*//' | tr '\n' ' ')
_want_keys="KITTY_FONT TITLE_FONT MAKO_FONT LOCK_RADIUS CURSOR_SIZE MAGNIFY "
[ "$_keys" = "$_want_keys" ] \
  || fail "the emitted key set/order changed: [$_keys]"
[ "$(printf '%s\n' "$_lo" | grep -c .)" -eq 6 ] \
  || fail "want exactly 6 lines, got: $_lo"
pass "the key set and its order are stable"

# --- lodpi sets every key; hidpi leaves the SHRINK-ONLY ones empty ----------
# This is the asymmetry that produced six bad hand-written pins. KITTY_FONT,
# MAKO_FONT and LOCK_RADIUS exist ONLY to shrink a fixed-pixel default on a
# low-density panel; their hi-res answer is EMPTY, which tells the consumer to
# keep its own config value. TITLE_FONT and CURSOR_SIZE are the opposite:
# always set, so switching back to a hi-res panel RESTORES them rather than
# leaving them shrunk.
for _k in KITTY_FONT TITLE_FONT MAKO_FONT LOCK_RADIUS CURSOR_SIZE MAGNIFY; do
  [ -n "$(val "$_lo" "$_k")" ] || fail "lodpi left $_k empty; it sets all six"
done

set_panel 3840
_hi=$(run ui) || fail "ui failed on a 3840 panel: $_hi"
for _k in KITTY_FONT MAKO_FONT LOCK_RADIUS; do
  [ -z "$(val "$_hi" "$_k")" ] \
    || fail "$_k is SHRINK-ONLY and must be empty on a hi-res panel, got
'$(val "$_hi" "$_k")', since a consumer would take that as an instruction to
shrink, which is how an 'override' once made every size smaller"
done
for _k in TITLE_FONT CURSOR_SIZE MAGNIFY; do
  [ -n "$(val "$_hi" "$_k")" ] \
    || fail "$_k must ALWAYS be set, or switching back to hi-res leaves the
previous shrunk value in place"
done
pass "hidpi is a no-op for the shrink-only keys, lodpi sets all six"

# --- the bucket boundary is `<`, so LODPI_MAX_W itself is hi-res ------------
set_panel 2559
[ "$(val "$(run ui)" CURSOR_SIZE)" = 32 ] || fail "2559 must bucket lodpi"
set_panel 2560
[ "$(val "$(run ui)" CURSOR_SIZE)" = 48 ] \
  || fail "2560 is LODPI_MAX_W and must bucket HI-res (the test is <, not <=)"
pass "the density boundary is exclusive at LODPI_MAX_W"

# --- an override wins PER KEY, leaving the rest on the calibrated set -------
set_panel 3840
_id=$(run id) || fail "could not resolve an id for the override fixture"
[ -n "$_id" ] || fail "empty id; the override path cannot be exercised"
printf 'KITTY_FONT=10\nCURSOR_SIZE=64\n' > "$T/profiles/$_id.ui"
_ov=$(run ui) || fail "ui failed with an override: $_ov"
[ "$(val "$_ov" KITTY_FONT)" = 10 ] \
  || fail "override did not win for KITTY_FONT"
[ "$(val "$_ov" CURSOR_SIZE)" = 64 ] \
  || fail "override did not win for CURSOR_SIZE"
[ "$(val "$_ov" TITLE_FONT)" = "$(val "$_hi" TITLE_FONT)" ] \
  || fail "an unlisted key must keep the calibrated value"
[ -z "$(val "$_ov" MAKO_FONT)" ] \
  || fail "an unlisted shrink-only key must stay empty"
pass "an override wins per key and leaves the rest on the set"

# --- AN EMPTY OVERRIDE VALUE IS THE SAME AS AN ABSENT ONE ------------------
# Each key is applied only when non-empty, so `KEY=` cannot force an empty
# answer: it is simply ignored. Worth pinning because it reads like the
# obvious way to say "use the consumer's own default", and silently is not.
set_panel 1920
printf 'LOCK_RADIUS=\nCURSOR_SIZE=\n' > "$T/profiles/$_id.ui"
_empty=$(run ui) || fail "ui failed with empty override values: $_empty"
[ "$(val "$_empty" LOCK_RADIUS)" = "$(val "$_lo" LOCK_RADIUS)" ] \
  || fail "an EMPTY override value cleared LOCK_RADIUS; it must be ignored,
leaving the density default: writing 'KEY=' to mean 'use the default' is a
trap, and this test exists so the trap stays documented rather than surprising"
[ "$(val "$_empty" CURSOR_SIZE)" = "$(val "$_lo" CURSOR_SIZE)" ] \
  || fail "an EMPTY override value cleared CURSOR_SIZE"
rm -f "$T/profiles/$_id.ui"
pass "an empty override value is ignored, not honoured as empty"

# --- HWDP_TARGET_PPI selects the SET outright, ignoring panel width --------
# With a target set, every output is scaled toward one logical density, so the
# width of any one panel stops being the question. Below LODPI_MAX_PPI takes
# the lodpi calibration, at or above takes hidpi, on the SAME panel.
set_panel 1920
_t_hi=$(HWDP_TARGET_PPI=200 run ui) || fail "ui failed with a hi target"
[ "$(val "$_t_hi" CURSOR_SIZE)" = 48 ] \
  || fail "a hi HWDP_TARGET_PPI must take the hidpi set on a narrow panel"
[ -z "$(val "$_t_hi" KITTY_FONT)" ] \
  || fail "a hi target must leave the shrink-only keys empty"
set_panel 3840
_t_lo=$(HWDP_TARGET_PPI=90 run ui) || fail "ui failed with a lo target"
[ "$(val "$_t_lo" CURSOR_SIZE)" = 32 ] \
  || fail "a lo HWDP_TARGET_PPI must take the lodpi set on a WIDE panel"
pass "HWDP_TARGET_PPI selects the calibrated set, overriding panel width"

# --- mixed DPI warns on STDERR and still answers ---------------------------
# Two panels more than 25% apart in physical density. There is nowhere to put
# a per-output value (every consumer has one global config), so it sizes for
# the densest, SAYS so, and still exits 0 with a full key set: a consumer that
# swallows stderr must still get six usable numbers.
cat > "$T/user/layout/10-stub" <<'EOF'
#!/bin/sh
# name conn mode_w mode_h mm_w mm_h rate transform scale x y enabled
printf 'DP-1\tc1\t3840\t2160\t600\t340\t60\tnormal\t1\t0\t0\t1\n'
printf 'DP-2\tc2\t1920\t1080\t530\t300\t60\tnormal\t1\t1920\t0\t1\n'
EOF
chmod +x "$T/user/layout/10-stub"
_err=$T/mixed.err
_mx=$(run ui 2>"$_err") || fail "ui must still answer on a mixed desk: $_mx"
grep -q "MIXED DPI" "$_err" || fail "no mixed-DPI warning: $(cat "$_err")"
grep -q "HWDP_TARGET_PPI" "$_err" \
  || fail "the warning must name the lever that fixes it"
[ "$(printf '%s\n' "$_mx" | grep -c .)" -eq 6 ] \
  || fail "a mixed desk must still emit all six keys, got: $_mx"
# Sized for the DENSEST panel (3840 wide => hi-res), not the coarsest.
[ "$(val "$_mx" CURSOR_SIZE)" = 48 ] \
  || fail "mixed DPI must size for the densest panel"
pass "mixed DPI warns on stderr and still answers with a full key set"

# --- a target SUPPRESSES the warning, because it removes the difference ----
_err2=$T/mixed2.err
HWDP_TARGET_PPI=110 run ui 2>"$_err2" >/dev/null \
  || fail "ui failed with a target on a mixed desk"
grep -q "MIXED DPI" "$_err2" \
  && fail "with HWDP_TARGET_PPI set the panels are scaled to ONE density, so
the mixed-DPI warning is stale advice and must not fire"
pass "HWDP_TARGET_PPI suppresses the mixed-DPI warning"

# --- a WALL of three or more never takes the low-density set ----------------
# Three 1920 panels are each narrow, and the lodpi set would shrink a wall
# that was calibrated with the hidpi one. This rule rode on `hwdp shape`
# answering `single` until the shape became a desk kind (BL, EL+EP, ...);
# it is a panel COUNT now, and two panels must still read lodpi.
set_wall() {   # <panel count>, each 1920 wide
  rm -rf "$T/drm"
  _i=1
  while [ "$_i" -le "$1" ]; do
    mkdir -p "$T/drm/card1-DP-$_i"
    printf 'connected\n' > "$T/drm/card1-DP-$_i/status"
    printf 'EDID-WALL-%s' "$_i" > "$T/drm/card1-DP-$_i/edid"
    printf '1920x1080\n' > "$T/drm/card1-DP-$_i/modes"
    _i=$((_i + 1))
  done
}
# Headless, so the kernel decides: the mixed-DPI section above left a fake
# compositor in the user provider root, and it would answer for the wall.
rm -f "$T/user/layout/10-stub"
set_wall 3
_w=$(run ui 2>/dev/null) || fail "ui failed on a wall of three"
[ "$(val "$_w" CURSOR_SIZE)" = 48 ] \
  || fail "a wall of three narrow panels must take hidpi: $_w"
[ -z "$(val "$_w" KITTY_FONT)" ] || fail "a wall must not shrink kitty: $_w"
set_wall 2
_w=$(run ui 2>/dev/null) || fail "ui failed on two narrow panels"
[ "$(val "$_w" CURSOR_SIZE)" = 32 ] \
  || fail "two narrow panels are not a wall and take lodpi: $_w"
pass "a wall of three takes the hi-res set; two narrow panels do not"

# ...but only with NO target. A target means layout scaled every panel to
# it, so three DIFFERENT panels (laptop + two externals) at ~108 ppi take the
# set the target is nearer, as one or two would. Found by --explain.
set_wall 3
_w=$(HWDP_TARGET_PPI=108 run ui 2>/dev/null) || fail "ui failed, wall+target"
[ "$(val "$_w" CURSOR_SIZE)" = 32 ] \
  || fail "a target below the midpoint must take lodpi on three panels: $_w"
_w=$(HWDP_TARGET_PPI=200 run ui 2>/dev/null) || fail "ui failed, wall+target"
[ "$(val "$_w" CURSOR_SIZE)" = 48 ] \
  || fail "a target above the midpoint takes hidpi on three panels: $_w"
pass "a target decides the set outright, even for three or more panels"

# --- --outputs: a bar height PER DISPLAY, from its logical density ---------
# The desk it was calibrated at: a 108ppi U2715H wants 32, a 163ppi 4K (here
# portrait, so its millimetres swap) and a 244ppi laptop panel 48. Its own
# fake compositor, removed after, so no later case inherits it.
mkdir -p "$T/user/layout"
cat > "$T/user/layout/10-desk" <<'STUB'
#!/bin/sh
# name conn mode_w mode_h mm_w mm_h rate transform scale x y enabled
printf 'U2715H\tDP-9\t2560\t1440\t600\t340\t60\tnormal\t1\t320\t225\t1\n'
printf 'P2721Q\tDP-7\t3840\t2160\t600\t340\t60\t270\t1\t2880\t0\t1\n'
printf 'Samsung\teDP-1\t2880\t1800\t300\t190\t120\tnormal\t1\t0\t1665\t1\n'
printf 'NoSize\tDP-3\t1920\t1080\t0\t0\t60\tnormal\t1\t9000\t0\t1\n'
printf 'Off\tDP-4\t1920\t1080\t530\t300\t60\tnormal\t1\t0\t0\t0\n'
STUB
chmod +x "$T/user/layout/10-desk"
_o=$(run ui --outputs 2>&1) || fail "ui --outputs failed: $_o"
_want='DP-9 BAR_H=32 PPI=108
DP-7 BAR_H=48 PPI=161
eDP-1 BAR_H=48 PPI=244
DP-3 BAR_H=48 PPI=0'
[ "$_o" = "$_want" ] || fail "ui --outputs: expected
$_want
got
$_o"
_o=$(BAR_LODPI_MAX_PPI=170 run ui --outputs 2>&1)
printf '%s\n' "$_o" | grep -q '^DP-7 BAR_H=32 ' \
  || fail "the ppi boundary must be a knob: $_o"
rm -f "$T/user/layout/10-desk"
pass "--outputs: 32 under 130 logical ppi, else 48; no size is 48; off is out"
_o=$(run ui --bogus 2>&1) && fail "an unknown argument must be refused"
pass "ui refuses an unknown argument"

# --- --explain: the same decision as a report, showing the alignment -------
# The user's ask (2026-12-12): show how the sizes line up across panels by
# density. Pinned: each panel's built and shown ppi and what the bar and the
# cursor measure on it; the spread; the what-if a target gives, through
# layout's own scale_for; the wall rule overruling that what-if; a live scale
# that differs from the target's; the reason for the set; where each key
# came from; and that plain `hwdp ui` is untouched (the key tests above).
desk_stub() {   # <lines of the layout record>
  mkdir -p "$T/user/layout"
  printf '#!/bin/sh\nprintf "%%b" "%s"\n' "$1" > "$T/user/layout/10-desk"
  chmod +x "$T/user/layout/10-desk"
}
U='U2715H\tDP-9\t2560\t1440\t600\t340\t60\tnormal\t1\t320\t225\t1\n'
P='P2721Q\tDP-7\t3840\t2160\t600\t340\t60\t270\t1\t2880\t0\t1\n'
L='Samsung\teDP-1\t2880\t1800\t300\t190\t120\tnormal\t1\t0\t1665\t1\n'
set_wall 3
desk_stub "$U$P$L"
_e=$(run ui --explain 2>"$T/ex.err") || fail "--explain failed: $_e"
[ -s "$T/ex.err" ] && fail "--explain wrote to stderr: $(cat "$T/ex.err")"
row() { printf '%s\n' "$_e" | awk -v c="$1" '$1 == c'; }
row DP-9 | grep -q '600 *108 *1.00 *108 *32 7.5mm *48 11.2mm' \
  || fail "DP-9's row: $(row DP-9)"
# Turned: its millimetres along x are the panel's height, 340.
row DP-7 | grep -q '340 *163 *1.00 *161 *48 7.6mm *48 7.6mm' \
  || fail "DP-7 (portrait) row: $(row DP-7)"
row eDP-1 | grep -q '300 *244 *1.00 *244 *48 5.0mm *48 5.0mm' \
  || fail "eDP-1's row: $(row eDP-1)"
pass "--explain: built and shown ppi, and the bar and cursor in mm, per panel"

printf '%s\n' "$_e" | grep -q '2.26x apart' || fail "no spread: $_e"
printf '%s\n' "$_e" | grep -q 'MIXED' || fail "not called mixed: $_e"
for _w in 'DP-9 *scale 1.00 -> 1.00, shown 108 -> 108' \
    'DP-7 *scale 1.00 -> 1.50, shown 161 -> 108' \
    'eDP-1 *scale 1.00 -> 2.25, shown 244 -> 108'; do
  printf '%s\n' "$_e" | grep -q "$_w" || fail "what-if missing [$_w]: $_e"
done
printf '%s\n' "$_e" | grep -q 'would then take the lodpi set' \
  || fail "a 108 target decides the set even on three panels: $_e"
printf '%s\n' "$_e" | grep -q 'with no target, three or more' \
  || fail "with no target the wall rule must be the reason: $_e"
pass "--explain: the spread, and what a target at the coarsest would do"

# Two panels: the densest decides, and the what-if's set can change.
set_wall 2
desk_stub "$U$L"
_e=$(run ui --explain 2>&1) || fail "--explain on two panels: $_e"
printf '%s\n' "$_e" | grep -q 'densest panel, eDP-1, is 2880px wide, at' \
  || fail "the reason must name the densest panel: $_e"
printf '%s\n' "$_e" | grep -q 'would then take the lodpi set' \
  || fail "a 108 target on two panels takes lodpi: $_e"
pass "--explain: two panels say which decided, and the target's set"

# A target with every panel still at 1.00: each one off the rule is named.
_e=$(HWDP_TARGET_PPI=108 run ui --explain 2>&1) || fail "with a target: $_e"
printf '%s\n' "$_e" \
  | grep -q 'eDP-1 runs at 1.00 where the rule computes 2.25' \
  || fail "a scale off the target's must be named: $_e"
printf '%s\n' "$_e" | grep -q 'DP-9 runs at' \
  && fail "DP-9 is at the target's scale already: $_e"
printf '%s\n' "$_e" | grep -q 'HWDP_TARGET_PPI=108 is below 168' \
  || fail "the reason must name the target: $_e"
pass "--explain: under a target, a panel off its scale is named"

# The override, key by key.
_id=$(run id)
printf 'CURSOR_SIZE=40\n' > "$T/profiles/$_id.ui"
_e=$(run ui --explain 2>&1) || fail "with an override: $_e"
printf '%s\n' "$_e" | grep -q 'CURSOR_SIZE=40 *from the override' \
  || fail "an overridden key must say so: $_e"
printf '%s\n' "$_e" | grep -q 'MAGNIFY=3 *the hidpi set' \
  || fail "the rest come from the set: $_e"
rm -f "$T/profiles/$_id.ui"
pass "--explain: each key says where it came from"

# Headless: no millimetres, so it says so and width decides.
rm -f "$T/user/layout/10-desk"
set_panel 1920
_e=$(run ui --explain 2>&1) || fail "--explain headless: $_e"
printf '%s\n' "$_e" | grep -q 'NO SESSION' || fail "headless not said: $_e"
printf '%s\n' "$_e" | grep -q 'the panel is 1920px wide, under 2560' \
  || fail "headless reason: $_e"
pass "--explain: headless, width decides and it says so"
