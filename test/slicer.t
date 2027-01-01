#!/bin/sh
# slicer.t - wallpaper-slicer cuts slices that TILE the output layout.
#
# The property that matters is continuity: a feature crossing a bezel has to
# line up, which only holds if every slice is cut from ONE global cover rect
# rather than each output being scaled independently. That is easy to get
# subtly wrong and impossible to see in a single-output session, so it is
# tested against a stubbed two-output layout instead of a real wall.
#
# It also pins the thing the move into hwdp was for: the geometry comes from
# `hwdp geometry` and nothing here parses a compositor.
. "$(dirname "$0")/harness_lib"
harness_init slicer

WS=$HERE/bin/wallpaper-slicer
mkdir -p "$T/bin" "$T/out"

_img=
for _c in magick convert vips; do
  dep_have cmd "$_c" && { _img=$_c; break; }
done
[ -n "$_img" ] || { dep_pkg cmd magick convert vips
  skip "no image tool: magick, convert or vips (install $_dep_pkg)"; }
_img_real=$(command -v "$_img")

# A COUNTING WRAPPER around the image tool, so "did it recut?" is answered by
# observing the work rather than by a proxy. Both obvious proxies are wrong
# here and both were tried: mtime changes on a cache HIT (touch-on-use is
# deliberate, so the crops age with the last lock and not the last recut), and
# the inode survives a recut (ImageMagick truncates in place). Only the crop
# invocation itself distinguishes the two. Dimension reads go through the same
# binary, so count the calls that carry -crop.
cat > "$T/bin/$_img" <<EOF
#!/bin/sh
for _a in "\$@"; do [ "\$_a" = -crop ] && echo crop >> "$T/crops"; done
exec "$_img_real" "\$@"
EOF
chmod +x "$T/bin/$_img"
: > "$T/crops"
_crops() { awk 'END { print NR }' "$T/crops"; }

# Two 1000x1000 outputs side by side: a 2000x1000 union, so a 2000x1000 source
# needs no scaling and each slice is exactly one half. Round numbers on purpose
# A tiling bug should show as a wrong OFFSET, not as a rounding artefact.
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "DP-1 1000 1000 normal 1 0 0 1000 1000 landscape"
echo "DP-2 1000 1000 normal 1 1000 0 1000 1000 landscape"
EOF
chmod +x "$T/bin/hwdp"

# A source with a HARD VERTICAL EDGE at the midpoint: black left, white right.
# If the slices tile, DP-1 is all black and DP-2 all white. If either is cut
# from the wrong offset, the edge lands inside a slice and the means move.
case $_img in
  magick|convert) "$_img" -size 2000x1000 xc:black \
      -fill white -draw "rectangle 1000,0 1999,999" "$T/src.png" ;;
  vips) skip "vips source generation not implemented in this test" ;;
esac
[ -s "$T/src.png" ] || fail "could not build the test source image"

_out=$(PATH="$T/bin:$PATH" "$WS" -o "$T/out" "$T/src.png" 2>&1) \
  || fail "slicer failed on a two-output layout: $_out"

# One TAB-separated NAME<TAB>PATH line per output, in layout order.
[ "$(printf '%s\n' "$_out" | grep -c .)" -eq 2 ] \
  || fail "expected 2 slice lines, got: $_out"
for _o in DP-1 DP-2; do
  printf '%s\n' "$_out" | grep -q "^$_o	" \
    || fail "no slice line for $_o: $_out"
  _p=$(printf '%s\n' "$_out" | sed -n "s/^$_o	//p")
  [ -s "$_p" ] || fail "$_o's slice is missing or empty ($_p)"
done

# THE TILING ASSERTION. Each slice must be its own half of the source, so the
# left one is black and the right one white. A slicer that cover-scaled each
# output independently would put the edge through the middle of BOTH.
_mean() {   # <png> -> mean channel value, 0..1
  case $_img in
    magick|convert) "$_img" "$1" -format '%[fx:mean]' info: ;;
  esac
}
_l=$(_mean "$(printf '%s\n' "$_out" | sed -n 's/^DP-1	//p')")
_r=$(_mean "$(printf '%s\n' "$_out" | sed -n 's/^DP-2	//p')")
awk -v l="$_l" -v r="$_r" 'BEGIN { exit !(l < 0.1 && r > 0.9) }' \
  || fail "slices do not tile: left mean=$_l right mean=$_r (want ~0 and ~1)"

# Dimensions match the outputs, or the compositor letterboxes what it is given.
if [ "$_img" != vips ]; then
  for _o in DP-1 DP-2; do
    _p=$(printf '%s\n' "$_out" | sed -n "s/^$_o	//p")
    _wh=$("$_img" "$_p" -format '%wx%h' info:)
    [ "$_wh" = 1000x1000 ] || fail "$_o's slice is $_wh, not the output size"
  done
fi

# The first run cut one crop per output, and nothing more.
[ "$(_crops)" -eq 2 ] || fail "first run cut $(_crops) crops, want 2"

# A second run with identical inputs must reuse: ZERO new crops. Recutting on
# every display change is exactly what the cache exists to avoid, and a lock
# screen is where the latency would show.
: > "$T/crops"
_out2=$(PATH="$T/bin:$PATH" "$WS" -o "$T/out" "$T/src.png" 2>&1) \
  || fail "second slicer run failed: $_out2"
[ "$(_crops)" -eq 0 ] || fail "identical inputs recut $(_crops) crops"
[ "$_out2" = "$_out" ] || fail "a cache hit changed the mapping"

# ...but a changed input MUST recut, or the cache is just a stale answer with a
# fingerprint on it. Moving a panel down changes the union, hence every crop.
: > "$T/crops"
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "DP-1 1000 1000 normal 1 0 0 1000 1000 landscape"
echo "DP-2 1000 1000 normal 1 1000 400 1000 1000 landscape"
EOF
chmod +x "$T/bin/hwdp"
_out3=$(PATH="$T/bin:$PATH" "$WS" -o "$T/out" "$T/src.png" 2>&1) \
  || fail "slicer failed after a layout change: $_out3"
[ "$(_crops)" -eq 2 ] || fail "a moved panel recut $(_crops) crops, want 2"

# Fewer than two outputs is a REFUSAL with a reason, not an empty success:
# there is nothing to span, and silently producing one full-size "slice" would
# let a caller think it had a spanned wallpaper.
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "eDP-1 2880 1800 normal 1 0 0 2880 1800 landscape"
EOF
chmod +x "$T/bin/hwdp"
_out=$(PATH="$T/bin:$PATH" "$WS" -o "$T/out1" "$T/src.png" 2>&1) \
  && fail "a single output should not slice: $_out"
case $_out in
  *"fewer than 2 outputs"*) ;;
  *) fail "single-output refusal should say why: $_out" ;;
esac

# --- fit CONTAINS, fill COVERS ----------------------------------------------
# The two modes differ by one flipped comparison in the cover-rect maths, so
# this pins what each actually produces rather than merely that they differ.
#
# A 1000x2000 source over the 2000x1000 union: contained, it scales to 500x1000
# and centres, so the image occupies global x 750..1250 ONLY. DP-1 (x 0..1000)
# therefore shows background across its left 750px and image in its right
# 250px; DP-2 is the mirror. Round numbers on purpose: the boundary lands on
# an exact pixel, so a fractional error shows up rather than hiding in rounding.
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "DP-1 1000 1000 normal 1 0 0 1000 1000 landscape"
echo "DP-2 1000 1000 normal 1 1000 0 1000 1000 landscape"
EOF
chmod +x "$T/bin/hwdp"
"$_img" -size 1000x2000 xc:white "$T/tall.png"

_fit=$(PATH="$T/bin:$PATH" "$WS" -m fit -o "$T/fit" "$T/tall.png" 2>&1) \
  || fail "fit mode failed: $_fit"

# A WHITE source on the default BLACK padding, so mean is the image's share of
# the output: 250 of 1000 columns = 0.25.
_m=$(_mean "$T/fit/DP-1.png")
awk -v m="$_m" 'BEGIN { exit !(m > 0.23 && m < 0.27) }' \
  || fail "fit: DP-1 mean=$_m, want ~0.25 (250 of 1000 columns imaged)"
_m=$(_mean "$T/fit/DP-2.png")
awk -v m="$_m" 'BEGIN { exit !(m > 0.23 && m < 0.27) }' \
  || fail "fit: DP-2 mean=$_m, want ~0.25"

# WHERE the padding is, not just how much: sample a column deep in the padded
# region and one inside the image. A slicer that centred the image on EACH
# output would pass the mean test above and fail this.
_px() { "$_img" "$1" -format "%[fx:p{$2,$3}.r]" info:; }
_l=$(_px "$T/fit/DP-1.png" 100 500)      # DP-1 x=100  -> padding
_r=$(_px "$T/fit/DP-1.png" 900 500)      # DP-1 x=900  -> image
awk -v l="$_l" -v r="$_r" 'BEGIN { exit !(l < 0.1 && r > 0.9) }' \
  || fail "fit: DP-1 padding is on the wrong side (x100=$_l x900=$_r)"
_l=$(_px "$T/fit/DP-2.png" 100 500)      # DP-2 x=100  -> image
_r=$(_px "$T/fit/DP-2.png" 900 500)      # DP-2 x=900  -> padding
awk -v l="$_l" -v r="$_r" 'BEGIN { exit !(l > 0.9 && r < 0.1) }' \
  || fail "fit: DP-2 padding is on the wrong side (x100=$_l x900=$_r)"

# The padding colour is configurable, and changing it must RECUT rather than
# serve the cached black one.
_fitb=$(WALLPAPER_SLICER_BG=white PATH="$T/bin:$PATH" \
  "$WS" -m fit -o "$T/fit" "$T/tall.png" 2>&1) || fail "fit+bg failed: $_fitb"
_m=$(_mean "$T/fit/DP-1.png")
awk -v m="$_m" 'BEGIN { exit !(m > 0.95) }' \
  || fail "a white pad on a white source should be ~1, got $_m (cache stale?)"

# fill COVERS: the same source fills every output edge to edge, no padding.
_fill=$(PATH="$T/bin:$PATH" "$WS" -m fill -o "$T/fill" "$T/tall.png" 2>&1) \
  || fail "fill mode failed: $_fill"
_m=$(_mean "$T/fill/DP-1.png")
awk -v m="$_m" 'BEGIN { exit !(m > 0.99) }' \
  || fail "fill left padding on a white source (mean=$_m); it must cover"

# --- refusals, each with its reason ------------------------------------------
# Every one of these is a path `set -eu` can turn into a SILENT non-zero exit,
# which is why each asserts the MESSAGE and not just the status.
_bad() {   # <want-status> <want-substring> <args...>
  _w=$1; _m=$2; shift 2
  _o=$(PATH="$T/bin:$PATH" "$WS" "$@" 2>&1); _s=$?
  [ "$_s" = "$_w" ] || fail "'$*' exited $_s, want $_w (said: $_o)"
  case $_o in *"$_m"*) ;; *) fail "'$*' should say '$_m', said: $_o" ;; esac
}
_bad 2 "no source image given"    -o "$T/e"
_bad 2 "must be 'fill' or 'fit'"  -m sideways -o "$T/e" "$T/src.png"
_bad 2 "requires an argument"     -o
_bad 2 "unknown option"           -Z -o "$T/e" "$T/src.png"
_bad 1 "not readable"             -o "$T/e" "$T/nope.png"

# No image tool at all is a refusal, not a crash or an empty success: without
# one there is nothing to cut with, and a caller must be able to tell.
mkdir -p "$T/noimg"
cp "$T/bin/hwdp" "$T/noimg/hwdp"
_o=$(PATH="$T/noimg" "$WS" -o "$T/e" "$T/src.png" 2>&1); _s=$?
[ "$_s" = 1 ] || fail "no image tool should exit 1, got $_s"
case $_o in *"no image tool"*) ;; *) fail "no-image-tool reason: $_o" ;; esac

# --- PHYSICAL layout: the seam must match in millimetres, not pixels --------
# Logical pixels are not a physical measure. Two panels with the SAME logical
# width but different physical widths show a logical-space slice at different
# physical zooms, so a feature crossing the bezel jumps size, measured at
# 1.80x on a real 92ppi/165ppi desk. Laying the image out in MILLIMETRES fixes
# the seam.
#
# The stub makes the two spaces disagree as loudly as possible: identical
# logical sizes (1000x1000 each) and a 2:1 physical ratio (500mm vs 250mm).
#   LOGICAL space  -> each panel gets HALF the image
#   PHYSICAL space -> the wide one gets TWO THIRDS, the narrow one a third
# A source split black for its first two thirds and white for the last third
# therefore comes back all-black / all-white under physical layout, and MIXED
# on the narrow panel under logical layout. One assertion separates them.
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
# NAME MODE_W MODE_H TRANSFORM SCALE POS_X POS_Y LOG_W LOG_H ORIENT MM_W MM_H
echo "WIDE 1000 1000 normal 1 0 0 1000 1000 landscape 500 300"
echo "NARROW 1000 1000 normal 1 1000 0 1000 1000 landscape 250 300"
EOF
chmod +x "$T/bin/hwdp"
"$_img" -size 900x600 xc:black -fill white -draw "rectangle 600,0 899,599" \
  "$T/thirds.png"
_o=$(PATH="$T/bin:$PATH" "$WS" -o "$T/phys" "$T/thirds.png" 2>&1) \
  || fail "physical-layout slice failed: $_o"

_wm=$(_mean "$T/phys/WIDE.png")
_nm=$(_mean "$T/phys/NARROW.png")
awk -v w="$_wm" 'BEGIN { exit !(w < 0.05) }' \
  || fail "the WIDE panel should be all black under physical layout (mean=$_wm)"
awk -v n="$_nm" 'BEGIN { exit !(n > 0.95) }' \
  || fail "the NARROW panel should be all white under physical layout, not the
mixed result logical layout gives (mean=$_nm)"

# Slices are still written at the PIXEL size, which is independent of the
# millimetres, and that separation is the point.
for _o2 in WIDE NARROW; do
  _wh=$("$_img" "$T/phys/$_o2.png" -format '%wx%h' info:)
  [ "$_wh" = 1000x1000 ] \
    || fail "$_o2 slice is $_wh; pixel size must follow the LOGICAL size"
done

# A panel that reports NO size falls back to logical space for the whole run,
# mixing the two would be incoherent, and some panels genuinely report 0.
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "WIDE 1000 1000 normal 1 0 0 1000 1000 landscape 500 300"
echo "NARROW 1000 1000 normal 1 1000 0 1000 1000 landscape 0 0"
EOF
chmod +x "$T/bin/hwdp"
_o=$(PATH="$T/bin:$PATH" "$WS" -o "$T/nomm" "$T/thirds.png" 2>&1) \
  || fail "fallback slice failed: $_o"
_nm=$(_mean "$T/nomm/NARROW.png")
awk -v n="$_nm" 'BEGIN { exit !(n > 0.05 && n < 0.95) }' \
  || fail "with a sizeless panel it must fall back to LOGICAL halves, giving a
mixed narrow slice (mean=$_nm)"

# --- the same thing on the VERTICAL axis -----------------------------------
# The physical-position derivation has two axes and the first version of this
# file only exercised one: a row. Rows and columns are separate code paths
# (colw/px against rowh/py), so a horizontal-only test ships the vertical half
# unverified, which is exactly what happened, on a desk that is also a row.
#
# Same trick turned 90 degrees: identical logical heights, a 2:1 physical
# ratio, and a source split into thirds top-to-bottom.
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "TALL 1000 1000 normal 1 0 0 1000 1000 landscape 300 500"
echo "SHORT 1000 1000 normal 1 0 1000 1000 1000 landscape 300 250"
EOF
chmod +x "$T/bin/hwdp"
"$_img" -size 600x900 xc:black -fill white -draw "rectangle 0,600 599,899" \
  "$T/vthirds.png"
_o=$(PATH="$T/bin:$PATH" "$WS" -o "$T/vert" "$T/vthirds.png" 2>&1) \
  || fail "vertical physical slice failed: $_o"
_tm=$(_mean "$T/vert/TALL.png")
_sm=$(_mean "$T/vert/SHORT.png")
awk -v t="$_tm" 'BEGIN { exit !(t < 0.05) }' \
  || fail "the TALL panel should be all black under physical layout (mean=$_tm)"
awk -v m="$_sm" 'BEGIN { exit !(m > 0.95) }' \
  || fail "the SHORT panel should be all white; a pixel layout would give it a
mixed slice (mean=$_sm)"

# --- a desk that is NOT a grid ------------------------------------------------
# A smaller panel RIGHT-ALIGNED under a bigger one, at a different logical x:
# the laptop under the U2715H at the new desk. Its true physical place is
# right-aligned under it; a column/row guess put each panel in its own column
# and row, a diagonal staircase, and the lock showed unrelated, magnified
# fragments. Millimetres 500x500 over 300x300, so the union is 500x800 and a
# 500x800 source maps 1:1: white exactly where LOW belongs (x>=200, y>=500).
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "BIG 1000 1000 normal 1 0 0 1000 1000 landscape 500 500"
echo "LOW 600 600 normal 1 400 1000 600 600 landscape 300 300"
EOF
chmod +x "$T/bin/hwdp"
"$_img" -size 500x800 xc:black -fill white -draw "rectangle 200,500 499,799" \
  "$T/corner.png"
_o=$(PATH="$T/bin:$PATH" "$WS" -o "$T/corner" "$T/corner.png" 2>&1) \
  || fail "non-grid physical slice failed: $_o"
_bm=$(_mean "$T/corner/BIG.png")
_lm=$(_mean "$T/corner/LOW.png")
awk -v b="$_bm" -v l="$_lm" 'BEGIN { exit !(b < 0.05 && l > 0.95) }' \
  || fail "a panel right-aligned under another must be placed there in
millimetres: BIG mean=$_bm (want black), LOW mean=$_lm (want white)"

# --- the backends must AGREE ------------------------------------------------
# magick, convert and vips are interchangeable BACKENDS, not shared code: each
# has its own crop/resize/composite calls, so "it works" for one says nothing
# about the others. Until WALLPAPER_SLICER_TOOL existed there was no way to
# reach a non-default one, and on every box here magick wins the probe, so
# the vips branch had never executed at all.
#
# Two independent implementations producing the same pixels is a far stronger
# check than either alone, so run the SAME slice through each backend present
# and diff them. Anything absent is NOTED, never silently passed.
#
# HOW STRONG this is depends on which backends exist. magick and convert share
# render_magick, so agreeing proves the two ImageMagick binaries behave alike
# Worth something, but not much. vips is the one with its own code path
# (extract_area/thumbnail/embed rather than crop/resize/composite), so it is
# vips-vs-ImageMagick that actually cross-checks the ALGORITHM. Until vips is
# installed somewhere this block is a portability check, not a correctness
# one, and the note below says so out loud.
cat > "$T/bin/hwdp" <<'EOF'
#!/bin/sh
[ "$1" = geometry ] || exit 1
echo "DP-1 1000 1000 normal 1 0 0 1000 1000 landscape"
echo "DP-2 1000 1000 normal 1 1000 0 1000 1000 landscape"
EOF
chmod +x "$T/bin/hwdp"

_avail=
for _c in magick convert vips; do
  command -v "$_c" >/dev/null 2>&1 && _avail="$_avail $_c"
done
_ref=
for _mode in fill fit; do
  for _b in $_avail; do
    _o=$T/agree-$_mode-$_b
    if ! _e=$(WALLPAPER_SLICER_TOOL=$_b PATH="$T/bin:$PATH" \
         "$WS" -m "$_mode" -o "$_o" "$T/tall.png" 2>&1); then
      fail "backend $_b failed in $_mode mode: $_e"
    fi
    [ -s "$_o/DP-1.png" ] || fail "backend $_b produced no slice in $_mode"
  done
done

# Compare each backend against the first, per mode. `magick compare -metric AE`
# counts differing pixels; a BYTE compare would be useless here because
# ImageMagick stamps a date into every PNG.
if command -v magick >/dev/null 2>&1; then
  for _mode in fill fit; do
    _ref=
    for _b in $_avail; do
      if [ -z "$_ref" ]; then _ref=$_b; continue; fi
      for _out in DP-1 DP-2; do
        _ae=$(magick compare -metric AE \
          "$T/agree-$_mode-$_ref/$_out.png" \
          "$T/agree-$_mode-$_b/$_out.png" null: 2>&1 | sed 's/ .*//')
        # A handful of pixels can differ on a resampling boundary; a WRONG
        # rectangle differs in thousands. 0.1% of the slice is the line.
        awk -v ae="${_ae:-999999}" 'BEGIN { exit !(ae <= 1000) }' \
          || fail "$_ref and $_b disagree on $_out in $_mode mode: $_ae pixels"
      done
    done
  done
fi

# --- MAP MODE: every cell of a wallpaper map, one layout, one manifest -------
# The one path for the desktop's wallpapers too: `X Y FILE` in, a manifest of
# `X Y OUTPUT SLICE` out, the layout read ONCE (counted), several cuts at
# once, a cell it cannot cut left as its plain line, a cache probe (-c) that
# cuts nothing, and a manifest named by its content.
if [ "$_img" != vips ]; then
  mkdir -p "$T/walls"
  cp "$T/src.png" "$T/walls/split.png"
  "$_img" -size 2000x1000 xc:gray50 "$T/walls/gray.png"
  printf '%s\n' '# a map' '0 0  split.png' '1 0  gray.png' '0 1  gone.png' \
    > "$T/walls.map"
  cat > "$T/bin/hwdp" <<EOF
#!/bin/sh
[ "\$1" = geometry ] || exit 1
echo "\$*" >> "$T/geoms"
cat "$T/layout"
EOF
  chmod +x "$T/bin/hwdp"
  printf '%s\n' "DP-1 1000 1000 normal 1 0 0 1000 1000 landscape" \
    "DP-2 1000 1000 normal 1 1000 0 1000 1000 landscape" > "$T/layout"
  mapcut() { PATH="$T/bin:$PATH" "$WS" "$@" -d "$T/walls" -o "$T/mout" \
               -M "$T/walls.map"; }
  : > "$T/crops"; : > "$T/geoms"
  _m=$(mapcut 2>"$T/err") || fail "map mode failed: $(cat "$T/err")"
  [ "$(grep -c . "$T/geoms")" -eq 1 ] \
    || fail "map mode read the layout $(grep -c . "$T/geoms") times, not once"
  [ "$(_crops)" -eq 4 ] || fail "two images on two outputs: $(_crops) crops"
  _cells=$(grep -v '^#' "$_m" | awk '{ print $1, $2, $3 }' | sort | tr '\n' ,)
  [ "$_cells" = "0 0 DP-1,0 0 DP-2,0 1 gone.png,1 0 DP-1,1 0 DP-2," ] \
    || fail "the manifest's cells: $_cells"
  _sl() { awk -v c="$1 $2 $3" '$1 " " $2 " " $3 == c { print $4 }' "$_m"; }
  awk -v l="$(_mean "$(_sl 0 0 DP-1)")" -v r="$(_mean "$(_sl 0 0 DP-2)")" \
    'BEGIN { exit !(l < 0.1 && r > 0.9) }' \
    || fail "map mode's slices do not tile the way a single cut does"
  : > "$T/crops"
  [ "$(mapcut)" = "$_m" ] || fail "a warm run must give the same manifest"
  [ "$(_crops)" -eq 0 ] || fail "a warm run cut $(_crops) crops"
  # -c refuses: the missing image is a cell it cannot cut.
  mapcut -c >/dev/null && fail "-c passed a map with a missing image"
  printf '%s\n' '0 0  split.png' '1 0  gray.png' > "$T/walls.map"
  _m=$(mapcut) || fail "map mode failed on a complete map"
  : > "$T/geoms"
  [ "$(mapcut -c)" = "$_m" ] || fail "-c on a warm cache must give the path"
  # -c reads ONE sample (its caller asks after the layout is applied; a
  # mid-change reading can only miss), a cut waits for a settled one.
  [ "$(cat "$T/geoms")" = "geometry --now" ] \
    || fail "-c must read the layout once, with --now: $(cat "$T/geoms")"
  : > "$T/geoms"; mapcut >/dev/null
  [ "$(cat "$T/geoms")" = geometry ] \
    || fail "a cut must read the settled layout: $(cat "$T/geoms")"
  # The memo is per MAP: the same images in other cells is another answer,
  # or each workspace would show another's wallpaper.
  cp "$T/walls.map" "$T/walls.keep"
  printf '%s\n' '0 0  gray.png' '1 0  split.png' > "$T/walls.map"
  _sw=$(mapcut -c) || fail "-c on the swapped map (both images cut)"
  [ "$_sw" != "$_m" ] || fail "the memo answered a swapped map with the old one"
  [ "$(awk '$1 == 0 && $2 == 0 { print $4; exit }' "$_sw")" \
      = "$(awk '$1 == 1 && $2 == 0 { print $4; exit }' "$_m")" ] \
    || fail "the swapped map's cell 0 0 is not gray's slice"
  cp "$T/walls.keep" "$T/walls.map"
  # The layout moves: -c says so and cuts nothing; the full run cuts, and
  # its manifest is a NEW path with the old one gone.
  printf '%s\n' "DP-1 1000 1000 normal 1 0 0 1000 1000 landscape" \
    "DP-2 1000 1000 normal 1 1000 300 1000 1000 landscape" > "$T/layout"
  : > "$T/crops"
  _rc=0; mapcut -c >/dev/null || _rc=$?
  [ "$_rc" = 3 ] && [ "$(_crops)" -eq 0 ] \
    || fail "-c on a moved layout: rc $_rc, $(_crops) crops (want 3, 0)"
  _m2=$(mapcut) || fail "map mode failed on the moved layout"
  [ "$_m2" != "$_m" ] && [ -s "$_m" ] && [ -s "$_m2" ] \
    || fail "new slices must be a new manifest, the old one KEPT (another" \
      "desk's memo names it): $_m -> $_m2"
  # And BACK: the first layout's cut is still there. A desk change and its
  # reverse (dock, undock) must each find their own cut, not re-cut the
  # images the two maps share (they did, every time: dragonfly 2026-12-11).
  printf '%s\n' "DP-1 1000 1000 normal 1 0 0 1000 1000 landscape" \
    "DP-2 1000 1000 normal 1 1000 0 1000 1000 landscape" > "$T/layout"
  : > "$T/crops"
  _rc=0; _mb=$(mapcut -c) || _rc=$?
  [ "$_rc" = 0 ] && [ "$_mb" = "$_m" ] && [ "$(_crops)" -eq 0 ] \
    || fail "back on the first layout, -c must find its cut: rc $_rc," \
      "$(_crops) crops, '$_mb' (want '$_m')"
  # THE MEMO answers -c without asking each image's cut: with one cut's
  # fingerprint gone, -c still answers from it, and a full run (no memo
  # read) re-cuts that image. Then each way the memo must refuse:
  _fp=$(ls "$T"/mout/img-*/fingerprint | head -1)
  mv "$_fp" "$_fp.away"
  [ "$(mapcut -c)" = "$_m" ] || fail "-c did not answer from the memo"
  mv "$_fp.away" "$_fp"
  # an image edited in place (same path, new mtime and size)
  cp "$T/walls/gray.png" "$T/gray.keep"
  "$_img" -size 2000x1000 xc:gray40 "$T/walls/gray.png"
  _rc=0; mapcut -c >/dev/null || _rc=$?
  [ "$_rc" = 3 ] || fail "-c answered from the memo for an edited image"
  cp "$T/gray.keep" "$T/walls/gray.png"; touch -d '@0' "$T/walls/gray.png"
  mapcut >/dev/null || fail "map mode failed re-cutting the restored image"
  # a slice the memo names, deleted
  _sl=$(awk '!/^#/ && $4 ~ /^\// { print $4; exit }' "$(mapcut -c)")
  rm -f "$_sl"
  _rc=0; mapcut -c >/dev/null || _rc=$?
  [ "$_rc" = 3 ] || fail "-c answered from the memo with a slice gone"
  mapcut >/dev/null || fail "map mode failed re-cutting a deleted slice"
  _m=$(mapcut -c) || fail "-c after the re-cut"
  # THE FORMAT: map mode cuts binary PPM (P6) unless told png (the window,
  # which draws with cairo); asking the other format is a different cut,
  # never the old files answered as the new.
  _sl=$(awk '!/^#/ && $4 ~ /^\// { print $4; exit }' "$_m")
  case $_sl in *.ppm) ;; *) fail "a map-mode slice is not .ppm: $_sl" ;; esac
  [ "$(head -c 2 "$_sl")" = P6 ] || fail "a map-mode slice is not binary P6"
  _rc=0; WALLPAPER_SLICER_FORMAT=png mapcut -c >/dev/null || _rc=$?
  [ "$_rc" = 3 ] || fail "-c answered a png question with the ppm cut"
  _mp=$(WALLPAPER_SLICER_FORMAT=png mapcut) || fail "a png map cut failed"
  _sp=$(awk '!/^#/ && $4 ~ /^\// { print $4; exit }' "$_mp")
  case $_sp in *.png) ;; *) fail "WALLPAPER_SLICER_FORMAT=png gave $_sp" ;;
  esac
  [ "$(head -c 4 "$_sp" | tail -c 3)" = PNG ] || fail "the png slice is not PNG"
  _rc=0; WALLPAPER_SLICER_FORMAT=gif mapcut >/dev/null 2>&1 || _rc=$?
  [ "$_rc" = 2 ] || fail "an unknown format was not refused: rc $_rc"
  [ "$(mapcut -c)" = "$_m" ] || fail "the ppm cut was lost to the png one"
  # A cut unused for 30 days goes; a used one and anything not ours stay.
  mkdir -p "$T/mout/img-1-2" "$T/mout/keep-me"
  touch -d '40 days ago' "$T/mout/img-1-2" "$T/mout/keep-me"
  mapcut >/dev/null || fail "map mode failed with a stale cut beside it"
  [ -e "$T/mout/img-1-2" ] && fail "a cut unused for 40 days was kept"
  [ -d "$T/mout/keep-me" ] || fail "the prune took a dir that is not a cut"
  [ "$(mapcut -c)" = "$_m" ] || fail "the prune took a cut in use"
  # One output: map mode cuts it; the single-image mode still refuses (the
  # lock falls back to a whole image on that).
  echo "eDP-1 1000 1000 normal 1 0 0 1000 1000 landscape" > "$T/layout"
  _m1=$(mapcut) || fail "map mode refused one output"
  [ "$(grep -c ' eDP-1 /' "$_m1")" -eq 2 ] \
    || fail "one output: a slice per cell: $(cat "$_m1")"
  PATH="$T/bin:$PATH" "$WS" -o "$T/one" "$T/src.png" >/dev/null 2>&1 \
    && fail "the single-image mode must still refuse one output"
  # A layout handed in (a desk being edited) is cut for instead, and the
  # live one is never asked for.
  : > "$T/geoms"
  # Its trailing newline matters: a blank line once read as a 0mm panel.
  _lay="AA-1 1000 1000 normal 1 0 0 400 400 landscape 300 300
BB-2 1000 1000 normal 1 400 0 400 400 landscape 300 300
"
  _ml=$(WALLPAPER_SLICER_LAYOUT=$_lay \
      PATH="$T/bin:$PATH" "$WS" -d "$T/walls" -o "$T/lout" \
      -M "$T/walls.map") || fail "map mode failed on a layout handed in"
  [ "$(grep -c . "$T/geoms")" -eq 0 ] \
    || fail "with WALLPAPER_SLICER_LAYOUT set the live layout was read"
  [ "$(grep -c ' AA-1 /\| BB-2 /' "$_ml")" -eq 4 ] \
    || fail "the cut is not for the layout handed in: $(cat "$_ml")"
  _px=$("$_img" identify -format '%w' "$(awk '$3 == "AA-1" { print $4; exit }' \
    "$_ml")" 2>/dev/null)
  [ "$_px" = 400 ] || fail "a slice is cut at the layout's size: $_px"
  # THE SAME DESK DESCRIBED ANOTHER WAY shares the cut: other names (EDID
  # names, as a pre-cut for a desk not attached has), lines in another
  # order (probe order is not position order). -c finds it, cuts nothing,
  # and the manifest names the outputs as THIS caller does.
  _lay2="Acme_Right 1000 1000 normal 1 400 0 400 400 landscape 300 300
Acme_Left 1000 1000 normal 1 0 0 400 400 landscape 300 300"
  : > "$T/crops"
  _rc=0
  _m2=$(WALLPAPER_SLICER_LAYOUT=$_lay2 PATH="$T/bin:$PATH" "$WS" -c \
      -d "$T/walls" -o "$T/lout" -M "$T/walls.map") || _rc=$?
  [ "$_rc" = 0 ] && [ "$(_crops)" -eq 0 ] \
    || fail "the same desk named and ordered otherwise was not found cut:" \
      "rc $_rc, $(_crops) crops"
  [ "$(awk '!/^#/ { print $3 }' "$_m2" | sort -u | tr '\n' ' ')" \
      = "Acme_Left Acme_Right " ] \
    || fail "the manifest must name this caller's outputs: $(cat "$_m2")"
  [ "$(awk '$3 == "Acme_Left" { print $4; exit }' "$_m2")" \
      = "$(awk '$3 == "AA-1" { print $4; exit }' "$_ml")" ] \
    || fail "the left output's slice is not the one cut for AA-1"
  pass "map mode: one layout read, tiled, cached, probed, renamed, one panel"
  pass "map mode cuts for WALLPAPER_SLICER_LAYOUT, never asking the session"
fi

_missing=
for _c in magick convert vips; do
  command -v "$_c" >/dev/null 2>&1 || _missing="$_missing $_c"
done
[ -z "$_missing" ] \
  || note "backend(s) not installed, so unverified here:$_missing"

pass "tiling, fit vs fill, cache reuse, refusals, backends agree ($_avail )"
