#!/bin/sh
# alongside.t - a hook named `*_alongside` starts with the edge, beside the
# ordered hooks, and the edge still completes only when it has finished.
#
# Why: the window placer waited 2.1s after a desk change for a hook it
# needed only the first step of (dragonfly, 2026-12-11). The contract:
#   1. every `_alongside` hook starts BEFORE the ordered ones end, and is told
#      HWDP_ALONGSIDE=1; an ordered one is not told it, even if the caller
#      had it in its environment;
#   2. the ordered ones still run one at a time, machine root first, by name;
#   3. the edge (here `hwdp apply`) returns only after an alongside hook has
#      finished, so a caller waiting for the reaction still waits for all of
#      it;
#   4. an alongside hook that fails is counted like any other (apply exits
#      non-zero and names it), and one not executable is reported, not run;
#   5. it runs with fds 8 and 9 closed, as every hook does.
. "$(dirname "$0")/harness_lib"
harness_init alongside

MGR=$HERE/bin/hwdp
mkdir -p "$T/user/changed.d" "$T/machine/changed.d"

# ev <tag>: one line in the shared record, `<tag> <ms>`.
ev='echo "$1 $(date +%s%N | cut -c1-13)" >> "'$T'/ev"'
hook() {   # <path> <body>
  printf '#!/bin/sh\nev() { %s; }\n%s\n' "$ev" "$2" > "$T/$1"
  chmod +x "$T/$1"
}
hook machine/changed.d/10-m 'ev m-start; sleep 0.4; ev m-end'
hook user/changed.d/20-u 'ev u-start; sleep 0.4; ev u-end
echo "u ${HWDP_ALONGSIDE:-unset}" >> "'"$T"'/env"'
hook user/changed.d/40-place_alongside 'ev a-start
echo "a ${HWDP_ALONGSIDE:-unset} $HWDP_HOOK" >> "'"$T"'/env"
for _f in 8 9; do [ -e /proc/self/fd/$_f ] && echo "fd$_f" >> "'"$T"'/fd"
done
sleep 1.2; ev a-end'

run_apply() {   # fds 8 and 9 held, as the supervisor's settle holds them
  HWDP_ALONGSIDE=1 HWDP_HOOK_ROOT="$T/user" HWDP_MACHINE_HOOKS="$T/machine" \
    "$MGR" apply "$@" 8>"$T/lock8" 9>"$T/lock9"
}
at() { awk -v t="$1" '$1 == t { print $2 }' "$T/ev"; }

# Into a FILE: a command substitution waits for every writer of its pipe,
# a backgrounded hook included, and would hide an edge that did not wait.
run_apply >"$T/out" 2>&1 || fail "apply failed with every hook passing: \
$(cat "$T/out")"
_done=$(date +%s%N | cut -c1-13)
_as=$(at a-start); _ae=$(at a-end); _me=$(at m-end); _us=$(at u-start)
_ms=$(at m-start)
[ -n "$_as" ] || fail "the alongside hook never ran: $(cat "$T/out")"
# Overlap, not order: run serially it would still START first.
[ -n "$_ae" ] && [ "$_ms" -lt "$_ae" ] || fail "the first ordered hook \
started ($_ms) only after the alongside one ended ($_ae): it waited its turn"
pass "an alongside hook starts with the edge"

[ "$_us" -ge "$_me" ] || fail "the ordered hooks overlapped: u started \
$_us before m ended $_me"
# The ORDERED hooks' order only. The alongside one is launched first, but
# whether its first line lands before m's is a race between two new
# processes (it lost ~1 run in 6); the overlap check above is its contract.
order=$(awk '/^[mu]-start/ { sub(/-start/, "", $1); printf "%s ", $1 }' \
  "$T/ev")
[ "$order" = "m u " ] || fail "ordered start order '$order', want 'm u '"
pass "the ordered hooks still run one at a time, machine root first"

[ -n "$_ae" ] && [ "$_ae" -le "$_done" ] \
  || fail "apply returned before the alongside hook finished: $(cat "$T/ev")"
pass "the edge completes only when the alongside hook has"

grep -qx 'a 1 changed.d/40-place_alongside' "$T/env" \
  || fail "the alongside hook was not told: $(cat "$T/env")"
grep -qx 'u unset' "$T/env" \
  || fail "an ordered hook was told it runs alongside: $(cat "$T/env")"
[ -e "$T/fd" ] && fail "an alongside hook inherited $(cat "$T/fd")"
pass "it is told HWDP_ALONGSIDE=1 (the others are not), fds 8 and 9 closed"

hook user/changed.d/30-bad_alongside 'sleep 0.2; exit 3'
printf '#!/bin/sh\n' > "$T/user/changed.d/35-inert_alongside"
: > "$T/ev"
_rc=0; run_apply >"$T/out" 2>&1 || _rc=$?
out=$(cat "$T/out")
[ "$_rc" = 1 ] || fail "a failing alongside hook left apply at $_rc: $out"
case $out in *"30-bad_alongside failed"*) ;;
  *) fail "the failing alongside hook was not named: $out" ;; esac
case $out in *"35-inert_alongside is NOT EXECUTABLE"*) ;;
  *) fail "a non-executable alongside hook was not reported: $out" ;; esac
[ -n "$(at u-end)" ] || fail "a failing alongside hook stopped the others"
pass "an alongside hook failing, or not executable, is counted and named"
