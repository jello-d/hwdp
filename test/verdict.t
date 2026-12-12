#!/bin/sh
# verdict.t - a hotplug's settle fires the `changed` hooks on kanshi's OWN
# verdict when kanshi has already applied what the new layout selects, and
# reloads kanshi beside them; otherwise it waits for its reload, as before.
#
# The runtime config carries every desk, so on a dock or an undock kanshi
# applies the new set's profile by itself, and the settle's reload re-applies
# the same layout: measured on dragonfly (2026-12-11) the hooks then waited
# 0.3s at a dock and ~0.9s at an undock for nothing. Pinned here:
#   1. kanshi applied a profile laying the outputs out exactly as the new
#      file's first profile does (another NAME: on an undock it is
#      hwdp-builtin-alone against autoscale): the hooks run BEFORE the
#      reload's verdict, the reload still happens, and the log says why;
#   2. it applied one laid out differently: the hooks wait for the reload;
#   3. a compositor-config event in the same burst: the hooks wait, since a
#      compositor resetting its outputs on reload leaves kanshi's verdict
#      stale.
. "$(dirname "$0")/harness_lib"
harness_init verdict

command -v python3 >/dev/null 2>&1 || skip "needs python3"
command -v flock >/dev/null 2>&1   || skip "needs flock"
# The REAL one: case 3 needs the compositor config's change reported.
command -v inotifywait >/dev/null 2>&1 || skip "inotifywait not installed"
MGR=$HERE/bin/hwdp
mkdir -p "$T/bin" "$T/hooks/changed.d" "$T/run" "$T/drm" "$T/profiles" \
  "$T/home"
python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' \
  "$T/run/wayland-test" 2>/dev/null || skip "cannot make a unix socket"
mkdir -p "$T/cfg"; : > "$T/cfg/wayfire.ini"   # alone: its dir is watched
LOG=$T/watch.log
: > "$LOG"

# The panels, as settle.t makes them: DRM directories, and a wlr-randr that
# describes whatever is there, side by side.
cat > "$T/bin/wlr-randr" <<EOF
#!/bin/sh
_x=0
for _d in "$T"/drm/card0-*/; do
  [ -d "\$_d" ] || continue
  _n=\$(basename "\$_d"); _n=\${_n#card0-}
  _m=\$(head -1 "\$_d/modes")
  _s=\$(cksum < "\$_d/edid" | cut -d' ' -f1)
  echo "\$_n \"Acme Inc. PANEL \$_s (\$_n)\""
  echo "  Make: Acme Inc."
  echo "  Model: PANEL"
  echo "  Serial: \$_s"
  echo "  Physical size: 530x300 mm"
  echo "  Enabled: yes"
  echo "  Modes:"
  echo "    \${_m%%x*}x\${_m##*x} px, 60.000000 Hz (current)"
  echo "  Position: \${_x},0"
  echo "  Transform: normal"
  echo "  Scale: 1.000000"
  _x=\$((_x + \${_m%%x*}))
done
EOF
chmod +x "$T/bin/wlr-randr"
panel() {   # <connector> <edid> <WxH>
  mkdir -p "$T/drm/card0-$1"
  printf 'connected\n' > "$T/drm/card0-$1/status"
  printf '%s' "$2" > "$T/drm/card0-$1/edid"
  printf '%s\n' "$3" > "$T/drm/card0-$1/modes"
}
name_of() {
  echo "Acme Inc. PANEL $(printf "%s" "$1" | cksum | cut -d" " -f1)"
}
N1=$(name_of edid-one); N2=$(name_of edid-two)
panel DP-1 edid-one 1920x1080

# Two other desks for the pair, in every config hwdp writes: `two` lays them
# out as the fallback will (so applying it IS the new layout), `swap` the
# other way round. The sticky file knows DP-2's scale before it arrives.
printf 'profile two {\n    output "%s" mode 1920x1080@60.000Hz position 0,0
    output "%s" mode 2560x1440@60.000Hz position 1920,0\n}\n' "$N1" "$N2" \
  > "$T/profiles/two.conf"
printf 'profile swap {\n    output "%s" mode 2560x1440@60.000Hz position 0,0
    output "%s" mode 1920x1080@60.000Hz position 2560,0\n}\n' "$N2" "$N1" \
  > "$T/profiles/swap.conf"
printf '%s\t1.00\t%s\n' "$N1" 1920x1080@530x300 "$N2" 2560x1440@530x300 \
  > "$T/sticky"

# kanshi: a real process by that name (see applied.t for why python). It
# says it applied its config's first profile when it starts, and 1.5s after
# each HUP ("reloading config" at once, as the real one says); and, like
# the real one meeting a new output, it applies a profile BY ITSELF when
# the test names one in $T/self.
cat > "$T/bin/kanshi" <<STUB
#!/usr/bin/python3
import os, re, signal, sys, time
cfg = sys.argv[sys.argv.index("--config") + 1]
def first():
    m = re.search(r"^profile (\S+)", open(cfg).read(), re.M)
    return m.group(1) if m else "?"
def say(p):
    print("configuration for profile '%s' applied" % p, flush=True)
pending = []
def hup(*a):
    print("reloading config", flush=True)
    pending.append(time.time() + 1.5)
signal.signal(signal.SIGHUP, hup)
time.sleep(0.3)
say(first())
while True:
    time.sleep(0.05)
    while pending and pending[0] <= time.time():
        pending.pop(0)
        say(first())
    try:
        p = open("$T/self").read().strip()
        os.unlink("$T/self")
        say(p)
    except FileNotFoundError:
        pass
STUB
chmod +x "$T/bin/kanshi"

# The hook records how long the log was when it ran.
printf '#!/bin/sh\nwc -l < "%s" >> "%s/hooked"\n' "$LOG" "$T" \
  > "$T/hooks/changed.d/10-record"
chmod +x "$T/hooks/changed.d/10-record"

XDG_RUNTIME_DIR="$T/run" WAYLAND_DISPLAY=wayland-test DISPLAY= \
  HOME="$T/home" XDG_CONFIG_HOME="$T/config" \
  KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
  KANSHI_OUT="$T/kanshi.conf" HWDP_DRM="$T/drm" HWDP_HOTPLUG_POLL=0.2 \
  HWDP_SETTLE_S=0.8 HWDP_PROVIDER_ROOT="$T/no-providers" \
  HWDP_MACHINE_PROVIDERS="$T/no-providers" \
  HWDP_HOOK_ROOT="$T/hooks" HWDP_MACHINE_HOOKS="$T/no-machine-hooks" \
  WAYFIRE_CONFIG_FILE="$T/cfg/wayfire.ini" HWDP_WATCH_DAEMONIZED=1 \
  HWDP_WATCH_LOG="$LOG" PATH="$T/bin:$PATH" \
  sh -c 'exec "$1" watch' _ "$MGR" >>"$LOG" 2>&1 &
_sv=$!
harness_cleanup "kill $_sv 2>/dev/null; pkill -f '$T/bin/kanshi' 2>/dev/null"

hooks() { { wc -l < "$T/hooked"; } 2>/dev/null || echo 0; }
await_hooks() {   # <count>: wait (10s) for that many hook runs
  _i=0
  while [ "$(hooks)" -lt "$1" ] && [ "$_i" -lt 200 ]; do
    sleep 0.05; _i=$((_i + 1))
  done
  [ "$(hooks)" -ge "$1" ] || fail "no hook run $1: $(cat "$LOG")"
}
await_log() {   # <ERE> <from line>: wait (10s) for it after that line
  _i=0
  until tail -n +"$2" "$LOG" | grep -q -E "$1"; do
    _i=$((_i + 1)); [ "$_i" -lt 200 ] || return 1; sleep 0.05
  done
}
# plug <profile kanshi applies by itself> [config]: plug DP-2 and let
# kanshi apply that profile once the supervisor has seen it, as a compositor
# meeting the new output would; with `config`, a compositor-config event
# lands in the same burst. Leaves _from, the log's length before, and waits
# for the pass's hooks and its reload's verdict.
plug() {
  _from=$(($(wc -l < "$LOG") + 1)); _n=$(($(hooks) + 1))
  panel DP-2 edid-two 2560x1440
  await_log 'display set changed' "$_from" || fail "not seen: $(cat "$LOG")"
  printf '%s\n' "$1" > "$T/self"
  [ -n "${2:-}" ] && printf 'x\n' >> "$T/cfg/wayfire.ini"
  await_hooks "$_n"
  _r=$(tail -n +"$_from" "$LOG" | grep -n '^reloading config' | tail -n 1 \
    | cut -d: -f1)
  [ -n "$_r" ] || fail "kanshi was not reloaded: $(cat "$LOG")"
  await_log '^configuration for profile' "$((_from + _r))" \
    || fail "the reload had no verdict: $(cat "$LOG")"
  # The line of the reload's verdict, and how long the log was at the hook.
  _v=$(($(tail -n +"$((_from + _r))" "$LOG" | grep -n '^configuration' \
    | head -n 1 | cut -d: -f1) + _from + _r - 1))
  _h=$(tail -n 1 "$T/hooked")
}
unplug() {
  _n=$(($(hooks) + 1))
  rm -rf "$T/drm/card0-DP-2"
  await_hooks "$_n"
  sleep 1.8   # the reload's verdict, so the next case starts quiet
}
early() { tail -n +"$_from" "$LOG" | grep -q 'has already applied'; }

await_hooks 1

plug hwdp-two
early || fail "kanshi had applied the new layout and the settle waited \
anyway: $(tail -n +"$_from" "$LOG")"
[ "$_h" -lt "$_v" ] || fail "the hooks ran after the reload's verdict \
(log at $_h lines, verdict line $_v): $(tail -n +"$_from" "$LOG")"
grep -q "already applied 'hwdp-two'" "$LOG" \
  || fail "the log does not name the profile: $(tail -n +"$_from" "$LOG")"
pass "kanshi applied the new layout (by another name): hooks before the reload"

unplug
plug hwdp-swap
early && fail "kanshi applied a DIFFERENT layout and the hooks did not wait: \
$(tail -n +"$_from" "$LOG")"
[ "$_h" -ge "$_v" ] || fail "the hooks ran before the reload's verdict \
(log at $_h lines, verdict line $_v): $(tail -n +"$_from" "$LOG")"
pass "kanshi applied a different layout: the hooks wait for the reload"

unplug
plug hwdp-two config
early && fail "a config event was in the burst and the hooks did not wait: \
$(tail -n +"$_from" "$LOG")"
[ "$_h" -ge "$_v" ] || fail "the hooks ran before the reload's verdict \
(log at $_h lines, verdict line $_v): $(tail -n +"$_from" "$LOG")"
pass "a compositor-config event in the burst: the hooks wait for the reload"
