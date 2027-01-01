#!/bin/sh
# deps.t - share/deps is the ONLY list of hwdp's system deps, and the
# contract a provisioner reads (shared-notes _install-placement.md, "setup.sh
# deps"):
#   deps      the validated list, exit 0; an option 1; unknown verb 2
#             (2 reads as "not adopted", so nothing else may exit 2)
#   check     a missing runtime dep FAILs naming its package, a missing test
#             dep WARNs, an optional one is counted, never probed; a list
#             that does not parse FAILs with nothing probed
#   deps install [scope...]   sudo apt-get install of the missing ones (the
#             default scope runtime); a bad scope or word 1
#   install   runs deps_ensure first: off a terminal a missing runtime dep
#             fails naming `deps install`, and no apt runs; under an
#             integrator (DEPS_INTEGRATOR) it only warns
#   the tests name no dep the list does not declare
set -eu
. "$(dirname "$0")/harness_lib"
harness_init deps
S=$HERE/setup.sh

# --- the verb ----------------------------------------------------------------
sh "$S" deps >"$T/deps.out" 2>"$T/deps.err" \
  || fail "setup.sh deps failed: $(cat "$T/deps.err")"
. "$HERE/lib/deps_lib"
deps_lines < "$HERE/share/deps" >"$T/want" || fail "share/deps does not parse"
cmp -s "$T/deps.out" "$T/want" \
  || fail "setup.sh deps is not the validated share/deps"
_n=$(awk 'END { print NR }' "$T/deps.out")
[ "$_n" -gt 0 ] || fail "setup.sh deps printed nothing"
_rc=0; sh "$S" deps --all >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps with an option exited $_rc, want 1"
_rc=0; sh "$S" no-such-verb >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 2 ] || fail "an unknown verb exited $_rc, want 2"
printf 'runtime cmd sh\n' >"$T/bad"
_rc=0; HWDP_DEPS_LIST="$T/bad" sh "$S" deps >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps on a malformed list exited $_rc, want 1"
_rc=0; HWDP_DEPS_LIST="$T/none" sh "$S" deps >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps with no list exited $_rc, want 1"
pass "setup.sh deps: $_n deps, an option 1, unknown verb 2, bad list 1"

# --- check renders the list --------------------------------------------------
# Installed into a scratch prefix first, so the rest of check passes and its
# exit status is the deps' alone (setup.t does the same).
PREFIX=$T/local XDG_BIN_HOME=$T/local/bin XDG_DATA_HOME=$T/local/share
export PREFIX XDG_BIN_HOME XDG_DATA_HOME
sh "$S" install >/dev/null 2>&1 || fail "install into the sandbox errored"
chk() {   # <list>: check's output in $T/chk, its exit in _rc
  _rc=0
  PATH="$XDG_BIN_HOME:$PATH" HWDP_DEPS_LIST="$1" sh "$S" check >"$T/chk" 2>&1 \
    || _rc=$?
}
printf '%s\n' 'runtime cmd sh dash' 'test cmd awk mawk' \
  'optional cmd hwdp-no-such-optional pkg-opt' >"$T/good"
chk "$T/good"
[ "$_rc" = 0 ] || fail "check FAILed with every dep present: $(cat "$T/chk")"
grep -q '\[OK\].*2 runtime and test deps present; 1 optional not probed' \
  "$T/chk" || fail "check did not count the deps: $(cat "$T/chk")"
grep -q 'pkg-opt' "$T/chk" && fail "check probed an optional dep"

printf '%s\n' 'runtime cmd hwdp-no-such-runtime pkg-rt' \
  'test cmd hwdp-no-such-test pkg-test' 'runtime cmd sh dash' >"$T/miss"
chk "$T/miss"
[ "$_rc" = 1 ] || fail "a missing runtime dep left check at $_rc, want 1"
_w='[FAIL] missing runtime dep: cmd hwdp-no-such-runtime (install pkg-rt)'
grep -qF "$_w" "$T/chk" \
  || fail "check did not FAIL the runtime dep by package: $(cat "$T/chk")"
grep -q '\[WARN\] missing test dep: cmd hwdp-no-such-test (install pkg-test)' \
  "$T/chk" || fail "check did not WARN the test dep by package: \
$(cat "$T/chk")"
grep -q 'deps present' "$T/chk" && fail "check said OK beside a FAIL"
grep -q 'run: .*setup.sh deps install (it needs root' "$T/chk" \
  || fail "check's runtime FAIL did not name the remedy: $(cat "$T/chk")"

printf '%s\n' 'test cmd hwdp-no-such-test pkg-test' 'runtime cmd sh dash' \
  >"$T/warn"
chk "$T/warn"
[ "$_rc" = 0 ] || fail "a missing TEST dep made check FAIL ($_rc)"

chk "$T/bad"
[ "$_rc" = 1 ] || fail "a malformed list left check at $_rc, want 1"
grep -q '\[FAIL\] [^ ]* is malformed' "$T/chk" \
  || fail "check did not FAIL a malformed list: $(cat "$T/chk")"
pass "check: runtime FAILs by package and remedy, test WARNs, \
optional not probed"

# --- deps install, and install's deps hook (deps_install, deps_ensure) ------
# One runtime dep, a file the stub apt-get creates; sudo and apt only log.
# The paths are baked into the stubs, so the stub sudo can reset the
# environment the way the real one does.
mkdir -p "$T/dstub"
DLOG=$T/dlog DHAVE=$T/dhave
printf '%s\n' '#!/bin/sh' "echo \"apt-get \$*\" >> '$DLOG'" 'shift' \
  "for p; do : > '$DHAVE'-\"\${p#pkg-}\"; done" > "$T/dstub/apt-get"
printf '%s\n' '#!/bin/sh' "echo \"sudo \$*\" >> '$DLOG'" \
  'exec env -i PATH="$PATH" HOME="$HOME" "$@"' > "$T/dstub/sudo"
chmod +x "$T/dstub/apt-get" "$T/dstub/sudo"
printf 'runtime file %s-a pkg-a\n' "$DHAVE" > "$T/dlist"
di() {   # setup.sh with the stubs first on PATH and the list a seam
  ( PATH="$T/dstub:$PATH" HWDP_DEPS_LIST="$T/dlist"
    export PATH HWDP_DEPS_LIST
    sh "$S" "$@" )
}
_rc=0; di deps install bogus >/dev/null 2>&1 || _rc=$?
[ "$_rc" = 1 ] || fail "deps install took a bad scope (exit $_rc)"
[ ! -e "$DLOG" ] || fail "a refused deps install ran apt: $(cat "$DLOG")"
di deps install > "$T/di.out" 2>&1 \
  || fail "deps install failed: $(cat "$T/di.out")"
[ -e "$DHAVE-a" ] || fail "deps install did not install the missing dep"
_who=sudo; [ "$(id -u)" != 0 ] || _who=
grep -qx "${_who:+sudo }apt-get install pkg-a" "$DLOG" \
  || fail "deps install was not one ${_who:-root} apt-get: $(cat "$DLOG")"
[ -n "$_who" ] || skip_note=" (as root: no sudo)"
[ -z "$_who" ] || grep -q 'needs root' "$T/di.out" \
  || fail "deps install did not say root is needed: $(cat "$T/di.out")"
rm -f "$DLOG" "$DHAVE-a"
_o=$(di install 2>&1 </dev/null) \
  && fail "an install off a terminal with a dep missing passed: $_o"
case $_o in *'deps install (it needs root'*) ;;
  *) fail "the failed install did not name the command: $_o" ;; esac
[ ! -e "$DLOG" ] || fail "an install off a terminal ran apt"
_o=$(DEPS_INTEGRATOR=drydock di install 2>&1 </dev/null) \
  || fail "under an integrator, a missing dep failed the install: $_o"
case $_o in *'WARNING: missing runtime dep'*) ;;
  *) fail "under an integrator, the miss was not named: $_o" ;; esac
[ ! -e "$DLOG" ] || fail "an install under an integrator ran apt"
pass "deps install: bad word 1, one ${_who:-root} apt-get${skip_note:-}, \
install fails off a terminal, warns under an integrator"

# --- the names the code uses are the list's ----------------------------------
# Every literal dep a test asks for (dep_need / dep_have / dep_pkg), and
# every image tool setup.sh's check tries, must be declared.
_used=$(awk '{
  for (i = 1; i < NF; i++) if ($i ~ /^dep_(need|have|pkg)$/ && $(i+1) == "cmd")
    for (j = i + 2; j <= NF; j++) {
      t = $j; e = sub(/;$/, "", t)
      if (t !~ /^[a-z][a-z0-9.-]*$/) break
      print t
      if (e) break
    } }' "$HERE"/test/*.t | sort -u)
[ -n "$_used" ] || fail "found no dep_need/dep_have in the tests: fix this test"
_und=
for _a in $_used $(sed -n 's/^DEPS_IMAGE="\(.*\)"$/\1/p' "$S"); do
  awk -v a="$_a" '$2 == "cmd" && $3 == a { f = 1 } END { exit !f }' \
    "$T/want" || _und="$_und $_a"
done
[ -z "$_und" ] || fail "used but not in share/deps:$_und"
_img=$(sed -n 's/^DEPS_IMAGE="\(.*\)"$/\1/p' "$S")
[ -n "$_img" ] || fail "setup.sh no longer says DEPS_IMAGE: fix this test"
_nu=$(printf '%s\n' $_used $_img | sort -u | awk 'END { print NR }')
pass "all $_nu deps the tests and check name are declared"

# --- a test's skip names the package from the list ---------------------------
# In a child shell whose PATH has no bc (declared test dep, package bc) and
# no hwdp-no-such (declared nowhere): the first skips naming bc's package,
# the second is a test bug and fails. HWDP_TEST_KEEP=0: nothing to keep.
mkdir -p "$T/pbin"
for _c in sh awk sort; do ln -s "$(command -v "$_c")" "$T/pbin/$_c"; done
need() {   # <arg>: dep_need cmd <arg> in a child; its output in $T/need
  _rc=0
  PATH="$T/pbin" HWDP_TEST_KEEP=0 HERE="$HERE" TEST_NAME=probe \
    sh -c '. "$HERE/test/harness_lib"; dep_need cmd "$1"; echo went-on' \
    need "$1" >"$T/need" 2>&1 || _rc=$?
}
need bc
[ "$_rc" = 0 ] || fail "dep_need on a missing dep exited $_rc: $(cat "$T/need")"
[ "$(cat "$T/need")" = "skip probe (needs cmd bc (install bc))" ] \
  || fail "dep_need's skip did not name the package: $(cat "$T/need")"
need sh
[ "$_rc" = 0 ] && [ "$(cat "$T/need")" = went-on ] \
  || fail "dep_need on a present dep did not go on: $(cat "$T/need")"
need hwdp-no-such
[ "$_rc" = 1 ] && grep -q 'share/deps does not declare it' "$T/need" \
  || fail "dep_need on an undeclared dep did not fail: $(cat "$T/need")"
pass "dep_need: skips naming the package, goes on, fails an undeclared dep"
