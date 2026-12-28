#!/bin/sh
# panelids.t - `hwdp layout` records which EDID hash is which panel, off
# its critical path, and `hwdp desks --panels` publishes each desk's panels
# by that hash, with rotation, logical rect and flags; a desk with a panel
# never seen is skipped, said on stderr.
. "$(dirname "$0")/harness_lib"
harness_init panelids

MGR=$HERE/bin/hwdp
mkdir -p "$T/bin" "$T/desks" "$T/profiles" "$T/run" "$T/surf"
for _c in eDP-1:LAP DP-1:ONE; do
  mkdir -p "$T/drm/card1-${_c%:*}"
  printf connected > "$T/drm/card1-${_c%:*}/status"
  printf 'EDID-%s' "${_c#*:}" > "$T/drm/card1-${_c%:*}/edid"
done
_hl=$(printf 'EDID-LAP' | sha256sum | cut -d' ' -f1)
_h1=$(printf 'EDID-ONE' | sha256sum | cut -d' ' -f1)
# The session: the laptop at 0,0, a turned external beside it.
cat > "$T/bin/backend" <<'EOF'
#!/bin/sh
printf 'Acme LAP SN0\teDP-1\t1000\t600\t300\t180\t60\tnormal\t1\t0\t0\t1\n'
printf 'Acme ONE SN1\tDP-1\t1600\t900\t400\t225\t60\t90\t1\t1000\t0\t1\n'
EOF
chmod +x "$T/bin/backend"
run() {
  KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
    KANSHI_OUT="$T/layout.config" HWDP_DESKS="$T/desks" HWDP_DRM="$T/drm" \
    HWDP_SURFACES_NAMES="$T/surf/names" \
    HWDP_GEOM_BACKEND="$T/bin/backend" HWDP_PROVIDER_ROOT="$T/no-providers" \
    HWDP_MACHINE_PROVIDERS="$T/no-machine" XDG_RUNTIME_DIR="$T/run" \
    HWDP_HOOK_ROOT="$T/hooks" HWDP_MACHINE_HOOKS="$T/no-hooks" \
    HWDP_PRECUT= WAYLAND_DISPLAY=wayland-test DISPLAY= "$MGR" "$@"
}
REG=$T/desks/panel-ids
waitreg() {   # the registry is written in the background
  _i=0
  while [ "$_i" -lt 50 ]; do
    [ -f "$REG" ] && [ "$(grep -vc '^#' "$REG")" = "$1" ] && return 0
    sleep 0.1; _i=$((_i + 1))
  done
  fail "the registry never reached $1 panels: $(cat "$REG" 2>&1)"
}

run layout >/dev/null 2>"$T/err" || fail "layout failed: $(cat "$T/err")"
waitreg 2
grep -qx "$_hl	builtin	Acme LAP SN0" "$REG" \
  || fail "the laptop's line is wrong: $(cat "$REG")"
grep -qx "$_h1	external	Acme ONE SN1" "$REG" \
  || fail "the external's line is wrong: $(cat "$REG")"

[ "$(stat -c %a "$REG")" = 644 ] \
  || fail "the registry is mode $(stat -c %a "$REG"), not 644 like the desks"

# Nothing new: not rewritten (an integrator carrying the file sees no churn).
_before=$(ls -i "$REG")
run layout >/dev/null 2>&1 || fail "second layout failed"
sleep 1
[ "$(ls -i "$REG")" = "$_before" ] || fail "an unchanged registry was rewritten"

# A desk for the attached set: the default surface on the external.
_key=$(run id --desk)
printf 'side: Side\n' > "$T/surf/names"
printf 'grid 1 1\nsurface side "Acme ONE SN1" cell 0 0 full\n' \
  > "$T/desks/$_key.conf"
printf 'default side "Acme ONE SN1" full\n' >> "$T/desks/$_key.conf"
_out=$(run desks --panels 2>"$T/err") || fail "--panels failed: $(cat "$T/err")"
_want=$(printf '%s %s normal 0 0 1000 600 builtin\n' "$_key" "$_hl"
  printf '%s %s 90 1000 0 900 1600 default' "$_key" "$_h1")
[ "$_out" = "$_want" ] || fail "--panels said:
$_out
want:
$_want"

# A panel the registry never saw: the desk is skipped, and says which.
grep -v 'Acme ONE' "$REG" > "$REG.x" && mv "$REG.x" "$REG"
_out=$(run desks --panels 2>"$T/err")
[ -z "$_out" ] || fail "a desk with an unseen panel was published: $_out"
grep -q 'skipped (panel Acme_ONE_SN1 never seen' "$T/err" \
  || fail "the skip did not name the panel: $(cat "$T/err")"
_rc=0; run desks --panels nosuchdesk >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown desk exited $_rc, not 2"
pass "registry from layout, unchanged not rewritten; --panels by hash, flags,\
 skip"
