#!/bin/sh
# uevent.t - `hwdp watch` checks the panels the moment the kernel announces a
# DRM event, not only when its poll comes round.
#
# Measured 2026-12-11 on dragonfly: the 4s poll saw an undock 2.7s after the
# kernel did, so every later step started that much late. The poll is set to
# a MINUTE here, so a reaction within seconds can only be the wake. A stub
# udevadm turns lines this test appends to a file into the kernel's events.
. "$(dirname "$0")/harness_lib"
harness_init uevent

MGR=$HERE/bin/hwdp
mkdir -p "$T/bin" "$T/hooks/changed.d" "$T/run" "$T/home" "$T/drm"

python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' \
  "$T/run/wayland-test" 2>/dev/null || skip "cannot make a unix socket"

for _c in kanshi inotifywait; do
  printf '#!/bin/sh\nexec sleep 3600\n' > "$T/bin/$_c"
  chmod +x "$T/bin/$_c"
done
printf '#!/bin/sh\nexit 0\n' > "$T/bin/pkill"; chmod +x "$T/bin/pkill"

: > "$T/uevents"
# Python, not `tail -F`: uutils tail exits by itself when its reader goes,
# which hid a leaked udevadm (measured). The real one dies only when it next
# WRITES to a pipe nobody reads, which may be hours; this stub does likewise.
cat > "$T/bin/udevadm" <<STUB
#!/usr/bin/python3
import os, sys, time
open("$T/udevadm.args", "w").write(" ".join(sys.argv[1:]) + "\\n")
open("$T/udevadm.pids", "a").write("%d\\n" % os.getpid())
f = open("$T/uevents")
f.seek(0, 2)
while True:
    line = f.readline()
    if line:
        sys.stdout.write(line)
        sys.stdout.flush()
    else:
        time.sleep(0.05)
STUB
chmod +x "$T/bin/udevadm"

# The same wlr-randr stub as hotplug.t, derived from the fake DRM tree, so
# the layout side and the panels side agree about what is plugged in.
cat > "$T/bin/wlr-randr" <<STUB
#!/bin/sh
_x=0
for _d in "$T"/drm/card0-*/; do
  [ -d "\$_d" ] || continue
  _n=\$(basename "\$_d"); _n=\${_n#card0-}
  _m=\$(head -1 "\$_d/modes" 2>/dev/null)
  _w=\${_m%%x*}; _h=\${_m##*x}
  _s=\$(cksum < "\$_d/edid" | cut -d' ' -f1)
  echo "\$_n \"Acme Inc. PANEL \$_s (\$_n)\""
  echo "  Make: Acme Inc."
  echo "  Model: PANEL"
  echo "  Serial: \$_s"
  echo "  Physical size: 530x300 mm"
  echo "  Enabled: yes"
  echo "  Modes:"
  echo "    \${_w}x\${_h} px, 60.000000 Hz (current)"
  echo "  Position: \${_x},0"
  echo "  Transform: normal"
  echo "  Scale: 1.000000"
  _x=\$((_x + _w))
done
STUB
chmod +x "$T/bin/wlr-randr"

cat > "$T/hooks/changed.d/10-record" <<STUB
#!/bin/sh
echo changed >> "$T/changed.log"
STUB
chmod +x "$T/hooks/changed.d/10-record"

panel() {   # <name> <edid-seed> <mode>
  mkdir -p "$T/drm/card0-$1"
  printf 'connected\n' > "$T/drm/card0-$1/status"
  printf '%s' "$2" > "$T/drm/card0-$1/edid"
  printf '%s\n' "$3" > "$T/drm/card0-$1/modes"
}
panel DP-1 edid-one 1920x1080
: > "$T/wayfire.ini"
# A panel probe costs what it does on real hardware (~60ms, dragonfly), or
# the fake tree's cheap probe hides a supervisor that probes every event.
mkdir -p "$T/providers/panels"
printf '#!/bin/sh\necho >> "%s"\nsleep 0.06\nexec "%s" "$@"\n' \
  "$T/probes" "$HERE/libexec/providers/panels/10-drm-sysfs" \
  > "$T/providers/panels/05-real-cost"
chmod +x "$T/providers/panels/05-real-cost"

start() {   # <udevadm>: a supervisor whose poll is a minute
  XDG_RUNTIME_DIR="$T/run" WAYLAND_DISPLAY=wayland-test DISPLAY= \
    HOME="$T/home" XDG_CONFIG_HOME="$T/config" \
    KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
    KANSHI_OUT="$T/kanshi.conf" \
    HWDP_DRM="$T/drm" \
    HWDP_PROVIDER_ROOT="$T/providers" \
    HWDP_MACHINE_PROVIDERS="$T/no-providers" \
    HWDP_HOOK_ROOT="$T/hooks" HWDP_MACHINE_HOOKS="$T/no-machine-hooks" \
    WAYFIRE_CONFIG_FILE="$T/wayfire.ini" HWDP_WATCH_DAEMONIZED=1 \
    HWDP_HOTPLUG_POLL=60 HWDP_UDEVADM="$1" HWDP_SETTLE_MAX_MS=1000 \
    PATH="$T/bin:$PATH" exec "$MGR" watch >>"$T/mgr.log" 2>&1
}
( start udevadm ) &
_mgr=$!
harness_cleanup "kill $_mgr 2>/dev/null"

_runs() { [ -f "$T/changed.log" ] && wc -l < "$T/changed.log" || echo 0; }
_wait_runs() {   # <target> <seconds>
  _i=0; _lim=$(( ${2:-10} * 4 ))
  while [ "$_i" -lt "$_lim" ]; do
    [ "$(_runs)" -ge "$1" ] && return 0
    sleep 0.25; _i=$((_i + 1))
  done
  return 1
}
_alive() { kill -0 "$1" 2>/dev/null; }

_wait_runs 1 10 || fail "no startup pass: $(cat "$T/mgr.log")"
_i=0
while [ ! -s "$T/udevadm.pids" ] && [ "$_i" -lt 20 ]; do
  sleep 0.25; _i=$((_i + 1))
done
[ -s "$T/udevadm.pids" ] || fail "the poller never started udevadm"
[ "$(cat "$T/udevadm.args")" = "monitor --kernel --subsystem-match=drm" ] \
  || fail "udevadm asked the wrong question: $(cat "$T/udevadm.args")"

# --- a plug the kernel did NOT announce waits for the poll -------------------
# The control: without it, a fast reaction below could be anything.
_before=$(_runs)
panel DP-2 edid-two 3840x2160
sleep 3
[ "$(_runs)" -eq "$_before" ] \
  || fail "a plug was acted on with no uevent and a minute's poll; the" \
    "wake test below would prove nothing"

# --- the kernel's word wakes it ---------------------------------------------
echo 'KERNEL[1.0] add /devices/x/drm/card0/card0-DP-2 (drm)' >> "$T/uevents"
_wait_runs $((_before + 1)) 5 \
  || fail "a DRM uevent did not wake the poller: $(cat "$T/mgr.log")"

# --- noise fires nothing, and a burst is ONE pass ----------------------------
# A dock is ~25 lines in 0.3s and the settle coalesces them. Lines naming no
# panel change (card0 `change`) must not fire anything at all.
sleep 1
_before=$(_runs)
for _n in 1 2 3 4 5 6 7 8; do
  echo "KERNEL[2.$_n] change /devices/x/drm/card0 (drm)" >> "$T/uevents"
done
sleep 2
[ "$(_runs)" -eq "$_before" ] \
  || fail "uevents with no panel change fired" \
    "$(( $(_runs) - _before )) pass(es)"
rm -rf "$T/drm/card0-DP-2"
for _n in 1 2 3 4 5; do
  echo "KERNEL[3.$_n] remove /devices/x/drm/card0/card0-DP-2 (drm)" \
    >> "$T/uevents"
done
_wait_runs $((_before + 1)) 5 || fail "an unplug's burst fired no pass"
sleep 2
[ "$(_runs)" -eq $((_before + 1)) ] \
  || fail "one unplug burst fired $(( $(_runs) - _before )) passes, not 1"

# --- the kernel still announcing holds a pending settle back -----------------
# A dock's second screen read as connected 0.3s after the first, on a `change`
# event of its own, and the first one's settle had already run for the half
# desk (dragonfly 2026-12-11). Here the second screen lands 0.8s after the
# first, the kernel chattering every 0.2s in between: ONE pass, for both.
uev() { echo "KERNEL[$1] $2 /devices/x/drm/card0${3:+/card0-$3} (drm)" \
  >> "$T/uevents"; }
sleep 1
_before=$(_runs)
panel DP-2 edid-two 3840x2160; uev 4.0 add DP-2
for _n in 1 2 3; do sleep 0.2; uev "4.$_n" change; done
sleep 0.2
panel DP-3 edid-three 2560x1440; uev 4.8 change
_wait_runs $((_before + 1)) 5 || fail "a desk arriving over 0.8s fired no pass"
sleep 2
[ "$(_runs)" -eq $((_before + 1)) ] \
  || fail "a desk arriving over 0.8s, the kernel busy throughout, fired" \
    "$(( $(_runs) - _before )) passes, not 1: $(tail -20 "$T/mgr.log")"
grep -q 2560 "$T/kanshi.conf" && grep -q 3840 "$T/kanshi.conf" \
  || fail "the one pass was not for the whole desk: $(cat "$T/kanshi.conf")"

# --- a queued burst drains at once, not one probe per event ------------------
# Each kernel event used to cost a full panel probe (~60ms), so a dock's
# burst queued for over a second and every late one pushed the settle back
# again (dragonfly 19:11). Forty events written at once: an event whose
# connector files did not change needs no probe. Counted, not timed: the
# probe count is what the pre-check saves, and it does not depend on load.
rm -rf "$T/drm/card0-DP-3"; uev 4.9 remove DP-3
sleep 1.5
_before=$(_runs)
panel DP-3 edid-three 2560x1440
_burst=$(uev 7.0 add DP-3; _n=0; while [ "$_n" -lt 40 ]; do
  echo "KERNEL[7.$_n] change /devices/x/drm/card0 (drm)"; _n=$((_n + 1)); done)
_p0=$(wc -l < "$T/probes")
printf '%s\n' "$_burst" >> "$T/uevents"
_wait_runs $((_before + 1)) 10 || fail "a queued burst fired no pass"
sleep 1
_probes=$(( $(wc -l < "$T/probes") - _p0 ))
# The plug's own probe, the re-generation's and the hooks' are a handful;
# probing every event is forty more.
[ "$_probes" -lt 18 ] || fail "a burst of 40 kernel events cost $_probes" \
  "panel probes; each event was probed"

# --- and only within HWDP_SETTLE_MAX_MS (1s here) ----------------------------
# A link that never stops chattering must not hold the layout off for ever.
# Asserted on the supervisor's own word, not the hook count, which a late
# hook from the case before can move.
_l0=$(grep -c ' runs (' "$T/mgr.log")
rm -rf "$T/drm/card0-DP-3"; uev 5.0 remove DP-3
_n=0
while [ "$_n" -lt 12 ]; do sleep 0.2; uev "5.$_n" change; _n=$((_n + 1)); done
[ "$(grep -c ' runs (' "$T/mgr.log")" -gt "$_l0" ] \
  || fail "2.4s of kernel chatter held the settle past its 1s bound:" \
    "$(tail -5 "$T/mgr.log")"
rm -rf "$T/drm/card0-DP-2"; uev 6.0 remove DP-2
sleep 1.5

# --- the supervisor's end is udevadm's end ----------------------------------
# The poller is a subshell, which does not inherit the supervisor's cleanup
# trap: a udevadm it forgot would listen to the kernel forever.
_u=$(tail -1 "$T/udevadm.pids")
_alive "$_u" || fail "udevadm ($_u) was gone before the supervisor"
kill "$_mgr"
_i=0
while _alive "$_u" && [ "$_i" -lt 20 ]; do sleep 0.25; _i=$((_i + 1)); done
_alive "$_u" && fail "udevadm ($_u) outlived the supervisor"
for _f in "$T"/run/hwdp/*.wake; do
  [ -e "$_f" ] && fail "the wake FIFO was left behind: $_f"
done

# --- no udevadm: the poll carries on alone ----------------------------------
# HWDP_UDEVADM empty is the documented off switch, and what a box without
# udevadm gets in effect.
: > "$T/udevadm.pids"
( start "" ) &
_mgr=$!
harness_cleanup "kill $_mgr 2>/dev/null"
_i=0
while ! grep -q 'poller [0-9]' "$T/mgr.log" && [ "$_i" -lt 20 ]; do
  sleep 0.25; _i=$((_i + 1))
done
grep -q 'poller [0-9]' "$T/mgr.log" \
  || fail "no poller without udevadm: $(tail -5 "$T/mgr.log")"
[ -s "$T/udevadm.pids" ] && fail "HWDP_UDEVADM= still started udevadm"
kill "$_mgr"

pass "a DRM uevent wakes the poller; bursts coalesce; udevadm dies with it"
