#!/bin/sh
# hotplug.t - `hwdp watch` reacts to the DISPLAY SET changing, not just to the
# compositor config file.
#
# The gap this closes was found on real hardware: `watch` inotified wayfire.ini
# and nothing else, generated kanshi's config once at startup and never again.
# A monitor was plugged in and the runtime config still described the panel it
# replaced, four days stale, with `watch` up the whole time. kanshi therefore
# had no profile matching the new arrangement, the new panel kept whatever the
# compositor gave it, and the `changed` hooks never fired.
#
# Driven entirely through a fake DRM tree: connectors are directories, so
# "plugging in a monitor" is `mkdir` and unplugging is `rm -rf`. No compositor,
# no hardware.
. "$(dirname "$0")/harness_lib"
harness_init hotplug

MGR=$HERE/bin/hwdp
mkdir -p "$T/bin" "$T/hooks/changed.d" "$T/run" "$T/home" "$T/drm"

# The watchdog TERMs the supervisor when the compositor socket disappears, so
# it needs a REAL socket to stat.
python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' \
  "$T/run/wayland-test" 2>/dev/null || skip "cannot make a unix socket"

for _c in kanshi inotifywait; do
  printf '#!/bin/sh\nexec sleep 3600\n' > "$T/bin/$_c"
  chmod +x "$T/bin/$_c"
done

# A wlr-randr stub that DERIVES from the same fake DRM tree, so the layout side
# and the panels side cannot disagree about what is plugged in. Without this
# the layout provider answers nothing, cmd/layout writes no config, and the
# "was it regenerated?" assertion degrades to none-vs-something, true by
# accident rather than because a regeneration happened.
cat > "$T/bin/wlr-randr" <<EOF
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
EOF
chmod +x "$T/bin/wlr-randr"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/pkill"; chmod +x "$T/bin/pkill"

cat > "$T/hooks/changed.d/10-record" <<EOF
#!/bin/sh
echo "changed \${HWDP_PREVIOUS_DESK:--} \${HWDP_DESK_NOW:--}" \
  >> "$T/changed.log"
EOF
chmod +x "$T/hooks/changed.d/10-record"

# panel <name> <edid-seed> <mode>: a connector as the DRM provider reads one.
# The edid must hash to something that is neither empty nor the empty-string
# sha, or the provider skips it (see its own GOTCHA note).
panel() {
  mkdir -p "$T/drm/card0-$1"
  printf 'connected\n' > "$T/drm/card0-$1/status"
  printf '%s' "$2" > "$T/drm/card0-$1/edid"
  printf '%s\n' "$3" > "$T/drm/card0-$1/modes"
}
panel DP-1 edid-one 1920x1080

: > "$T/wayfire.ini"

# HOME and the profile paths are pinned into $T for the reason mgr.t records:
# `watch` runs cmd/layout IN PROCESS, so without them a run writes a real
# sticky scale into the developer's own ~/.config.
XDG_RUNTIME_DIR="$T/run" WAYLAND_DISPLAY=wayland-test DISPLAY= \
  HOME="$T/home" XDG_CONFIG_HOME="$T/config" \
  KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
  KANSHI_OUT="$T/kanshi.conf" \
  HWDP_DRM="$T/drm" \
  HWDP_PROVIDER_ROOT="$T/no-providers" \
  HWDP_MACHINE_PROVIDERS="$T/no-providers" \
  HWDP_HOOK_ROOT="$T/hooks" HWDP_MACHINE_HOOKS="$T/no-machine-hooks" \
  WAYFIRE_CONFIG_FILE="$T/wayfire.ini" HWDP_WATCH_DAEMONIZED=1 \
  HWDP_HOTPLUG_POLL=1 \
  PATH="$T/bin:$PATH" "$MGR" watch >"$T/mgr.log" 2>&1 &
_mgr=$!
harness_cleanup "kill $_mgr 2>/dev/null"

_runs() { [ -f "$T/changed.log" ] && wc -l < "$T/changed.log" || echo 0; }
_wait_runs() {   # <target> <seconds>: poll rather than sleep a fixed time
  _i=0; _lim=$(( ${2:-10} * 4 ))
  while [ "$_i" -lt "$_lim" ]; do
    [ "$(_runs)" -ge "$1" ] && return 0
    sleep 0.25; _i=$((_i + 1))
  done
  return 1
}

# Startup fires `changed` once by design.
_wait_runs 1 10 || fail "no startup pass: $(cat "$T/mgr.log" 2>/dev/null)"
kill -0 "$_mgr" 2>/dev/null \
  || fail "supervisor died early: $(cat "$T/mgr.log" 2>/dev/null)"

# --- quiet means QUIET ------------------------------------------------------
# The poller must fire on a CHANGE, not on every tick. A poller that nudged
# each interval would restart kanshi and re-run every hook a few times a
# minute, forever, which is worse than the gap it closes.
_before=$(_runs)
sleep 3                      # three poll intervals with nothing changing
[ "$(_runs)" -eq "$_before" ] \
  || fail "the poller fired with no display change ($_before -> $(_runs))"

# --- plugging a monitor IN fires, and REGENERATES ---------------------------
# The regeneration is the whole point: kanshi's config lists the outputs that
# existed when it was written, so a HUP alone would reload a file that does not
# mention the new panel.
[ -f "$T/kanshi.conf" ] \
  || fail "no runtime config at startup; the regeneration check would be moot"
_cfg_before=$(cksum < "$T/kanshi.conf")
panel DP-2 edid-two 3840x2160
_wait_runs $((_before + 1)) 15 \
  || fail "plugging a panel in fired no changed pass: $(cat "$T/mgr.log")"
grep -q 'display set changed' "$T/mgr.log" \
  || fail "the hotplug was not announced: $(cat "$T/mgr.log")"
sleep 1
[ "$(cksum < "$T/kanshi.conf")" != "$_cfg_before" ] \
  || fail "the kanshi config was not regenerated for the new panel"
grep -q "$(head -1 "$T/drm/card0-DP-2/modes" | cut -dx -f1)" "$T/kanshi.conf" \
  || fail "the regenerated config does not mention the new panel"
# The hooks are told where they came from: the startup pass, nothing (what
# a file held then is another session's); a change, the desk before it.
_first=$(head -1 "$T/changed.log"); _plug=$(tail -1 "$T/changed.log")
case $_first in "changed - "?*) ;; *)
  fail "the startup pass must name no previous desk: $_first" ;; esac
[ "$(echo "$_plug" | cut -d' ' -f2)" = "$(echo "$_first" | cut -d' ' -f3)" ] \
  && [ "$(echo "$_plug" | cut -d' ' -f3)" != \
       "$(echo "$_first" | cut -d' ' -f3)" ] \
  || fail "a plug must name the desk it came from: $_first / $_plug"

# --- and unplugging fires too -----------------------------------------------
# Removal matters as much as arrival: a layout still describing a departed
# panel is what leaves windows stranded off-screen.
_before=$(_runs)
rm -rf "$T/drm/card0-DP-2"
_wait_runs $((_before + 1)) 15 \
  || fail "unplugging a panel fired no changed pass"
_back=$(tail -1 "$T/changed.log")
_d1=$(echo "$_first" | cut -d' ' -f3); _d2=$(echo "$_plug" | cut -d' ' -f3)
[ "$_back" = "changed $_d2 $_d1" ] \
  || fail "the unplug must come from the plugged desk, back to the first:
$_first / $_plug / $_back"

# --- a monitor SWAPPED on one connector counts as a change ------------------
# Status alone would miss this: the connector never leaves `connected`. The
# fingerprint is probe_panels, the same source `hwdp id` hashes, so anything
# that changes the display-profile id also triggers the re-layout.
_before=$(_runs)
printf '%s' edid-replacement > "$T/drm/card0-DP-1/edid"
_wait_runs $((_before + 1)) 15 \
  || fail "swapping the monitor on a connector fired no changed pass"

# The supervisor must still own no zombies: the poller is a tracked child and
# a mis-handled one would be reaped nowhere (mgr.t's lesson, same shape).
_z=$(ps -eo ppid=,state= 2>/dev/null \
     | awk -v p="$_mgr" '$1 == p && $2 ~ /^Z/' | wc -l)
[ "$_z" -eq 0 ] || fail "supervisor left $_z zombie child(ren)"

kill "$_mgr" 2>/dev/null
# --- nothing the supervisor runs is missing ----------------------------------
# A function called where its library is not sourced fails at every pass and
# the supervisor carries on, so nothing else notices: precut_soon lived in
# displayset_lib, which the supervisor does not load (live, 2026-12-11 20:01,
# "watch: 495: precut_soon: not found"). The shell says so on stderr, which is
# this log.
grep -q 'not found' "$T/mgr.log" \
  && fail "the supervisor ran something that is not there:
$(grep 'not found' "$T/mgr.log")"
# --- the detached supervisor must LOG, not discard ---------------------------
# It daemonizes, so its stdout/stderr used to go to /dev/null and everything it
# reports (the hotplug announcements above, "kanshi gone, restarting", a
# failing hook) was unreachable. A supervisor whose whole job is reacting in
# the background, unobserved, has to leave a record or it cannot be debugged
# after the fact, and display faults are almost always after the fact.
#
# This test runs with HWDP_WATCH_DAEMONIZED=1 (no re-exec), so it checks the
# knob and the default path rather than the redirect itself: that the log
# resolves inside our runtime directory and that the override is honoured.
# It EVALUATES THE SUPERVISOR'S OWN LINES, from `_rt=` through `watch_log=`.
# It used to evaluate a hand-typed copy of them, which kept asserting the flat
# pre-namespace path for as long as the copy existed, whatever the code said.
_paths=$(sed -n '/^_rt=/,/^watch_log=/p' "$HERE/libexec/cmd/watch")
case $_paths in
  *watch_log=*) ;;
  *) fail "cannot find the runtime/log path lines in the supervisor" ;;
esac
_lg=$(HWDP_WATCH_LOG=/tmp/custom.log XDG_RUNTIME_DIR="$T/xrd" \
  sh -c "$_paths"'
echo "$watch_log"')
[ "$_lg" = /tmp/custom.log ] || fail "HWDP_WATCH_LOG not honoured (got $_lg)"
_lg=$(env -u HWDP_WATCH_LOG XDG_RUNTIME_DIR="$T/xrd" sh -c "$_paths"'
echo "$watch_log"')
[ "$_lg" = "$T/xrd/hwdp/watch.log" ] \
  || fail "the default log is not in the runtime directory (got $_lg)"
grep -q 'watch_log' "$HERE/libexec/cmd/watch" \
  || fail "the supervisor has no log at all"
# Scoped to the DAEMONIZE line: >/dev/null is legitimate elsewhere (silencing
# inotifywait, pkill), so a bare grep for it would always fire.
grep -q 'setsid[^|]*>/dev/null' "$HERE/libexec/cmd/watch" \
  && fail "the daemonize still discards the supervisor's output" || :
grep -q 'setsid.*watch_log\|>>"\$watch_log"' "$HERE/libexec/cmd/watch" \
  || fail "the daemonize does not redirect into the log"

# --- the log's milliseconds keep their leading zeros -------------------------
# uutils date (Ubuntu's coreutils) drops them from %3N: 52ms printed as .520,
# so a line could read as later than the next (measured 2026-12-11). This
# stub date answers as uutils does; wlog itself is evaluated from the file.
mkdir -p "$T/uu"
cat > "$T/uu/date" <<'STUB'
#!/bin/sh
case $1 in
  *%3N*) echo '2026-12-11 16:31:48.520' ;;
  *%N*) echo '2026-12-11 16:31:48.052000000' ;;
  *) exec /bin/date "$@" ;;
esac
STUB
chmod +x "$T/uu/date"
_wl=$(sed -n '/^wlog() {/,/^}$/p' "$HERE/libexec/cmd/watch")
[ -n "$_wl" ] || fail "cannot find wlog in the supervisor"
_got=$(PATH="$T/uu:$PATH" sh -c "$_wl"'
wlog probe' 2>&1)
[ "$_got" = "2026-12-11 16:31:48.052 hwdp watch: probe" ] \
  || fail "a 52ms stamp did not log as .052: '$_got'"

# --- with NO config file to watch: no restart per event ---------------------
# The real inotifywait exits at once on a path that does not exist. The
# poller kept running past that (a dead child stays a zombie, and kill -0
# answers for a zombie) until the supervisor's next command substitution
# reaped it, which happens while handling an event: then the poller exited,
# the loop restarted the watcher, and the new poller took a FRESH baseline,
# so a second monitor change landing in that gap was absorbed and never
# reported. Measured with the real tool on the old code: one restart per
# event (1 -> 2 -> 3 -> 4 over three hotplugs). Fixed by watching only what
# exists, so nothing exits: the watcher must start ONCE and stay up.
# The stub above never exits, which is why nothing above could see this; this
# one hands off to the REAL inotifywait, logging each start, so the file
# appearing later is a real inotify event too.
_real=$(PATH=$(printf '%s' "$PATH" | sed "s|$T/bin:||") \
  command -v inotifywait) || _real=
if [ -z "$_real" ]; then
  echo "  skip hotplug: no real inotifywait; the no-config-file cases need one"
else
cat > "$T/bin/inotifywait" <<EOF
#!/bin/sh
echo start >> "$T/inotify.starts"
exec "$_real" "\$@"
EOF
chmod +x "$T/bin/inotifywait"
sup() {   # <runtime dir> <config file>: a supervisor there; sets _sup
  mkdir -p "$1"
  python3 -c 'import socket,sys
s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])' "$1/wayland-test"
  XDG_RUNTIME_DIR="$1" WAYLAND_DISPLAY=wayland-test DISPLAY= \
    HOME="$T/home" XDG_CONFIG_HOME="$T/config" \
    KANSHI_PROFILES="$T/profiles" KANSHI_STICKY="$T/sticky" \
    KANSHI_OUT="$1/kanshi.conf" HWDP_DRM="$T/drm" \
    HWDP_PROVIDER_ROOT="$T/no-providers" \
    HWDP_MACHINE_PROVIDERS="$T/no-providers" \
    HWDP_HOOK_ROOT="$T/hooks" HWDP_MACHINE_HOOKS="$T/no-machine-hooks" \
    WAYFIRE_CONFIG_FILE="$2" HWDP_WATCH_DAEMONIZED=1 HWDP_HOTPLUG_POLL=1 \
    PATH="$T/bin:$PATH" "$MGR" watch >"$1/mgr.log" 2>&1 &
  _sup=$!
  harness_cleanup "kill $_sup 2>/dev/null"
}
_starts() { [ -f "$T/inotify.starts" ] && wc -l < "$T/inotify.starts" \
  || echo 0; }
unplug() {   # <name>: the connector's files, then its empty directory
  rm -f "$T/drm/card0-$1/status" "$T/drm/card0-$1/edid" \
    "$T/drm/card0-$1/modes"
  rmdir "$T/drm/card0-$1"
}
# event <what> <log>: one hotplug, which must be SEEN and must NOT restart
# the watcher (counted a few poll ticks after it was handled)
event() {
  _s0=$(_starts); _before=$(_runs)
  eval "$1"
  _wait_runs $((_before + 1)) 15 \
    || fail "not seen with no config file ($1): $(cat "$2")"
  sleep 3
  [ "$(_starts)" -eq "$_s0" ] || fail "the watcher restarted \
$(($(_starts) - _s0)) time(s) after one event ($1), so the poller lost its \
baseline"
}

# Neither the file nor its directory: nothing to watch at all.
_before=$(_runs); sup "$T/run-nodir" "$T/no-such-dir/wayfire.ini"
_wait_runs $((_before + 1)) 10 \
  || fail "no startup pass with no config dir: $(cat "$T/run-nodir/mgr.log")"
event 'panel DP-3 edid-three 2560x1440' "$T/run-nodir/mgr.log"
event 'unplug DP-3' "$T/run-nodir/mgr.log"
event 'panel DP-3 edid-three 2560x1440' "$T/run-nodir/mgr.log"
kill "$_sup" 2>/dev/null

# The directory but not the file: watched through the directory, so the
# file arriving later is a config change.
mkdir -p "$T/cfgdir"
_s_init=$(_starts)
_before=$(_runs); sup "$T/run-nofile" "$T/cfgdir/wayfire.ini"
_wait_runs $((_before + 1)) 10 \
  || fail "no startup pass with no config file"
# The startup pass runs BEFORE the loop arms its first watcher, so wait for
# that arming: counted after the first event, it read as a restart.
_i=0
while [ "$(_starts)" -le "$_s_init" ] && [ "$_i" -lt 40 ]; do
  sleep 0.25; _i=$((_i + 1))
done
[ "$(_starts)" -gt "$_s_init" ] || fail "the directory was never watched"
event 'unplug DP-3' "$T/run-nofile/mgr.log"
event 'panel DP-3 edid-three 2560x1440' "$T/run-nofile/mgr.log"
_before=$(_runs); : > "$T/cfgdir/wayfire.ini"
_wait_runs $((_before + 1)) 10 || fail "the config file appearing in its \
watched directory was not a config change: $(cat "$T/run-nofile/mgr.log")"
kill "$_sup" 2>/dev/null
pass "no config file or dir: plugs seen, the watcher never restarts, and a
  file that appears later is a config change"

# A CHANGE DURING STARTUP, before any poller exists: a one-shot `changed`
# hook unplugs DP-3 inside the startup pass. A poller that baselined when it
# STARTED took the panel's absence as normal and never acted on it (the
# supervisor's own startup layout still had DP-3); the baseline is taken
# before the layout now, so this must be a second pass.
_once=$T/unplug-once; : > "$_once"
cat > "$T/hooks/changed.d/50-unplug-once" <<EOF
#!/bin/sh
[ -f "$_once" ] || exit 0
rm -f "$_once" "$T/drm/card0-DP-3/status" "$T/drm/card0-DP-3/edid" \
  "$T/drm/card0-DP-3/modes"
rmdir "$T/drm/card0-DP-3"
EOF
chmod +x "$T/hooks/changed.d/50-unplug-once"
[ -d "$T/drm/card0-DP-3" ] || fail "DP-3 must be plugged before this case"
_before=$(_runs); sup "$T/run-race" "$T/cfgdir/wayfire.ini"
_wait_runs $((_before + 1)) 10 || fail "no startup pass (race case)"
# 10-record writes the line just waited for, and 50-unplug-once runs AFTER
# it in the same pass: polled, or a loaded box fails this between the two.
_i=0
while [ -f "$_once" ] && [ "$_i" -lt 40 ]; do
  sleep 0.25; _i=$((_i + 1))
done
[ -f "$_once" ] && fail "the one-shot hook did not run at startup"
_wait_runs $((_before + 2)) 15 || fail "a panel unplugged DURING the \
startup pass was never acted on: $(cat "$T/run-race/mgr.log")"
kill "$_sup" 2>/dev/null
rm -f "$T/hooks/changed.d/50-unplug-once"
pass "a panel unplugged during the startup pass is still acted on"
fi

pass "hotplug: in, out, swapped, quiet when still, and the supervisor logs"
