#!/bin/sh
# setup.sh - install / uninstall / check / test the HWDP display suite: hardware
# display-profile detection + monitor-set layout/autoscale. The SINGLE entry
# point a consumer or provisioning layer uses.
#
# bin/hwdp is the display-state command, dispatching to libexec/cmd/:
#   id shape ui        display-profile queries (these answer HEADLESS)
#   geometry           one line per enabled output (stable contract)
#   layout capture     the kanshi adapter: emit the runtime config / snapshot
#   watch              supervise the layout, fire display-change HOOKS
#   apply              fire the changed hooks NOW, for a change no display
#                      event would ever announce (a <id>.ui override edit)
# The other two commands are hwdp CLIENTS rather than subcommands: each does
# something TO something else, using `hwdp geometry` the way any consumer would.
#   run-scaled        wrap an APPLICATION in a nested gamescope window
#   wallpaper-slicer  cut an IMAGE into per-output slices that tile a layout
#
#   ./setup.sh install     symlink the tools (+ man) into ~/.local
#   ./setup.sh uninstall   remove the symlinks
#   ./setup.sh check       every tool + dependency present; [OK]/[FAIL] markers
#   ./setup.sh deps        the system deps (share/deps, validated), the ONLY
#                          list: an integrator installs from it
#   ./setup.sh test        run the in-repo test suite (test/run)
#   ./setup.sh version     the packaged version
#   ./setup.sh system-tools which commands are SHARED (one per line, possibly
#                          none), so an integrator asks THIS rather than reading
#                          what is already on disk, since an install artifact
#                          can be stale while this answer cannot
#
# POSIX sh, non-privileged. Honors PREFIX (default ~/.local) + XDG_* so a test
# sandboxes it. `hwdp watch` is autostarted by the compositor, not a systemd
# unit, so there is no `service` verb.
set -eu

PKG=hwdp
VERSION=0.1.0
_root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# HOME is not guaranteed in every context this runs from (a provisioner, a
# service, cloud-init's runcmd), and under `set -eu` an unset HOME aborts before
# the first message. Derive it rather than assume it.
if [ -z "${HOME:-}" ]; then
  HOME=$(getent passwd "$(id -u)" 2>/dev/null | cut -d: -f6 || true)
  if [ -z "$HOME" ]; then
    echo "$PKG: HOME unset and not derivable from passwd" >&2; exit 1
  fi
  export HOME
fi

PREFIX=${PREFIX:-$HOME/.local}
_bin=${XDG_BIN_HOME:-$PREFIX/bin}
_shr=${XDG_DATA_HOME:-$PREFIX/share}
_man=$_shr/man
# The shared probe library and its providers. Linked as ONE directory symlink
# (not file by file) so a provider added upstream appears without a re-install,
# which is what `head`-tracked packaging expects. The tools find it from their
# own real path anyway; this is for anyone who wants it at a predictable place.
_lib=$PREFIX/libexec

# THE PAYLOAD, in user mode only. The rule is `_install-placement.md` and the
# recipe `_place-conversion.md`; what follows is only what is SPECIFIC here.
#
# WHY A DEPARTED PACKAGE CANNOT SYMLINK INTO ITS CLONE: this installs from
# ~/.cache/tackup/pkgs/hwdp, which is re-cloned on every sweep and wiped on
# demand, so every link into it dangles the moment that happens.
#
# THIS IS THE RECIPE'S CANONICAL DIRECTION, confirmed by RUNNING it rather than
# reading it: `bin/hwdp` resolves its own real path and reads a SIBLING tree,
#
#   HWDP_LIBEXEC=$(dirname "$(dirname "$_self")")/libexec
#
# so with ~/.local/bin/hwdp linked at <payload>/bin/hwdp it lands on
# <payload>/libexec. `hwdp shape` answered through exactly that layout
# before any of this was written. Nothing inside libexec/ looks back at bin/,
# so the dependency is one-directional and bin + libexec + man are the whole
# payload (there is no share/ in this repo).
_pay=$_shr/$PKG

# Does <entry-point> sit at bin/<cmd> with a SIBLING libexec/<pkg>? That is the
# whole of self-location: `readlink -f "$0"` then `../libexec`. Resolving first
# means a symlink chain is followed to the real file, which is the thing that
# has to be at the right depth.
_resolves_libexec() {   # <entry-point>
  _rl=$(readlink -f "$1" 2>/dev/null) || return 1
  [ -n "$_rl" ] || return 1
  _rr=$(dirname "$(dirname "$_rl")")
  [ -d "$_rr/libexec" ] && [ -d "$_rr/lib" ]
}

# Is <cmd> one this package declares SHARED? Reads SYSTEM_TOOLS, the same single
# source of truth the `system-tools` verb publishes, so an integrator and this
# check can never disagree about which commands may legitimately be absent from
# the user prefix.
_is_system_tool() {   # <cmd>
  for _st in $SYSTEM_TOOLS; do [ "$1" = "$_st" ] && return 0; done
  return 1
}

# A SHAPE GUARD, because the next thing this path meets is `rm -rf` and the
# house rule is that no variable reaches that command unchecked. Keyed on SHAPE
# rather than on a literal $HOME prefix: the conversion is verified under a
# scratch PREFIX, and the recipe's own example guard would refuse exactly the
# safe rehearsal it prescribes.
_pay_sane() {
  case ${_pay:-} in
    /*/"$PKG") [ "$(dirname "$_pay")" != / ] ;;
    *)         return 1 ;;
  esac
}

# What we last placed in $_bin. In COPY mode an installed file carries no
# marker pointing home, so a departed tool cannot be recognised from its target
# the way a dangling symlink can, and at a ROOT prefix that would strand a
# root-owned binary nobody can account for. Kept BESIDE the libexec tree, since
# a copying install rm -rf's the tree itself.
#
# AND IT DELIBERATELY DOES NOT MOVE INTO THE PAYLOAD, which is the same hazard
# the recipe records for a venv: the payload is restaged and swapped on every
# install, so a manifest inside it would be destroyed every time and the prune
# history with it. `_prune_stale` exists because five links survived the
# collapse to a single `hwdp` command, so losing that record silently reinstates
# the bug it was written to fix.
#
# IT STAYS IN $_lib RATHER THAN BESIDE THE PAYLOAD, measured rather than
# assumed: ~/.local/libexec is SHARED, and charon, severance and valet-key all
# still have entries there, so the directory persists whatever hwdp does. Moving
# the manifest would buy tidiness at the price of a migration that can only lose
# prune history. The struck path is libexec/<pkg>, not libexec itself.
# USER MODE PUTS IT IN XDG STATE, not in the struck libexec root. "What we
# last placed" is per-package STATE, which the placement rule already homes at
# ~/.local/state/<pkg> (root state goes to /var/lib/<pkg>), and leaving it in
# ~/.local/libexec kept that struck root alive for one hidden file. The comment
# here used to justify staying by saying charon, severance and valet-key still
# had entries there; measured 2026-10-02 on BOTH boxes, they have all converted
# and `.hwdp-installed` was the ONLY thing left, so the justification had
# expired and hwdp alone was holding the directory open.
#
# COPY MODE IS UNCHANGED, and deliberately: that prefix is root-owned and
# root-visible (/opt/<pkg>), which is the whole reason it exists, and root
# cannot read a manifest inside an encrypted home.
#
# IT STILL DOES NOT MOVE INTO THE PAYLOAD, which is the hazard the recipe
# records for a venv: the payload is restaged and swapped on every install, so
# a manifest inside it would be destroyed every time and the prune history with
# it. `_prune_stale` exists because five links survived the collapse to a single
# `hwdp` command, so losing that record silently reinstates the bug it fixed.
if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
  _manifest=$_lib/.$PKG-installed
else
  _manifest=${XDG_STATE_HOME:-$PREFIX/state}/$PKG/installed
fi
_manifest_old=$_lib/.$PKG-installed
# The system deps are share/deps, read only through lib/deps_lib (the shared
# grammar, vendored). HWDP_DEPS_LIST points a test at another list.
DEPS_LIST=${HWDP_DEPS_LIST:-$_root/share/deps}
. "$_root/lib/deps_lib"
# wallpaper-slicer needs ONE of these, in ITS order, which the list's
# grammar cannot say, hence its own check below; their packages are the
# list's (deps.t fails on a name it does not declare).
DEPS_IMAGE="magick convert vips"
RC=0

# marker contract: plain [OK]/[FAIL]/[WARN] an integrator styles in its palette;
# self-coloured at a terminal, plain when piped or under NO_COLOR.
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  _G=$(printf '\033[32m'); _R=$(printf '\033[31m')
  _Y=$(printf '\033[33m'); _O=$(printf '\033[0m')
else _G=; _R=; _Y=; _O=; fi
# "$*", not "$1": these are called with the message split across continuation
# lines, which passes SEPARATE arguments. Using $1 printed the first fragment
# and silently dropped the rest, and the soft-dep warning had been ending
# mid-sentence, without even its closing paren, for as long as it has existed.
# $* joins them with a space, which is what the wrapped call sites intend.
ok()   { printf '  %s[OK]%s   %s\n' "$_G" "$_O" "$*"; }
bad()  { printf '  %s[FAIL]%s %s\n' "$_R" "$_O" "$*"; RC=1; }
warn() { printf '  %s[WARN]%s %s\n' "$_Y" "$_O" "$*"; }

_man_pages() { for _m in "$_root"/man/man*/*.[0-9]; do
  [ -e "$_m" ] && printf '%s\n' "$_m"; done; }

# WHICH commands belong at a SHARED prefix. Classification is PER COMMAND and
# never per package: the greeter runs `hwdp` for the display id and the
# per-panel sizing, and nothing root-side runs `run-scaled`, which is a
# session launcher, invoked from a keybind or a menu by the person sitting
# there. Installing it system-side would put a second copy of a user-only tool
# on PATH, which is precisely the shadow the single-copy rule forbids.
# `-`, NOT `:-`, so an integrator can declare that NOTHING is shared. The verb
# contract above says an EMPTY answer is a real answer, and `:-` substitutes on
# NULL as well as unset, so `SYSTEM_TOOLS=` handed back `hwdp` and the one
# statement the contract calls meaningful could not be made. Same empty-is-not-
# absent trap this package already documents for a `<id>.ui` override key.
SYSTEM_TOOLS=${SYSTEM_TOOLS-hwdp}

# _wanted_at_prefix <tool>: is this tool wanted at the prefix being installed
# to? Keyed on COPY MODE, which is already defined as "what a shared prefix
# needs", so a symlinking install into a user prefix still gets everything.
_wanted_at_prefix() {
  [ "${HWDP_INSTALL_COPY:-0}" = 1 ] || return 0
  for _w in $SYSTEM_TOOLS; do [ "$1" = "$_w" ] && return 0; done
  return 1
}

# _place <src> <dst>: symlink, or COPY when HWDP_INSTALL_COPY=1.
#
# Copy mode is what a SHARED/SYSTEM prefix needs. The clone this installs from
# lives under a user's home (0750, and ~/.cache is 0700), so a symlink from
# /usr/local into it is unreadable by any other account, and a greeter following
# one gets nothing. A copy can drift from the clone, so a copying install
# RE-COPIES every run; the install sweep runs on every provision.
#
# --remove-destination so replacing a RUNNING binary cannot fail with ETXTBSY:
# the old inode is unlinked and any live process keeps it.
#
# THE CHOWN IS NOT OPTIONAL, and this is vigilance's hard-won lesson rather than
# ours: `cp -a` implies --preserve=all, which carries the SOURCE's ownership
# across even when the copy runs as root. Installing from a clone in a user's
# home therefore produced a system binary owned by the LOGIN USER, one the
# greeter executes and the unprivileged account can rewrite at will. When root
# is installing, root owns the result.
# _place <src> <dst>: copy in COPY mode, symlink otherwise.
#
# BOTH THE OWNER AND THE MODE, and the mode half was missing. `cp -a` is
# --preserve=all, so it carries the SOURCE's mode across even when the copy runs
# as root, and the clone sits in a user's home under a umask leaving 775. So a
# root install produced root-owned but GROUP-WRITABLE files.
#
# MEASURED, AFTER A FIX THAT MISSED THIS: adding `chmod -R go-w` to the staged
# lib/libexec copy took /opt/hwdp from 22 group-writable entries to 2 on both
# boxes, and the two left were exactly the paths _place handles, bin/hwdp and
# share/man/man1/hwdp.1. Fixing one of two routes into the same prefix is the
# one-gap-invisible-in-two-places shape this repo has worn before; vigilance's
# own _place has done both for a while, which is why its tree reads 0.
#
# IT MATTERS BECAUSE THE GREETER EXECUTES THIS TREE: the boot resolver reads the
# display set through bin/hwdp as `_greetd`, and "Install placement" bans a tree
# another security context runs being writable by the login user. Nothing was
# other-writable and only root is normally in the root group, so this was not a
# live escalation; it is the condition the rule exists to prevent.
_place() {
  if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
    cp -a --remove-destination "$1" "$2"
    # ONE VERB PER LINE, at line start: no test here runs as root, so the static
    # guard in test/setup.t reading these is the branch's only coverage.
    if [ "$(id -u)" = 0 ]; then
      chown -R root:root "$2"
      chmod -R go-w "$2"
    fi
  else
    ln -sfn "$1" "$2"
  fi
}

# _unplace <installed-path> <clone-source>: remove what _place put there. A
# symlink is only ours if it still points at our clone; a copy carries no such
# marker, so copy mode removes by path.
_unplace() {
  if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
    rm -f "$1"
  else
    [ "$(readlink "$1" 2>/dev/null)" = "$2" ] && rm -f "$1" || :
  fi
}

# Reclaim links THIS package left behind. `install` only ever created links for
# the tools that exist now, so a tool that departed in a later version left its
# link on PATH forever, dangling, and five of them survived the collapse to a
# single `hwdp` command, and a stale `hwprofile` link would have SHADOWED the
# real one had ~/.local/bin sorted before ~/bin. Scoped to symlinks that point
# into our own bin/, so another package's binary can never be touched.
_prune_stale() {
  # Symlink mode: ours if it points into our own bin/ and no longer resolves.
  #
  # BOTH BINS COUNT NOW, and missing that would have silently re-broken the bug
  # this function exists to fix. It recognised its own links by them pointing
  # into the CLONE, and the conversion repoints them at the payload, so after it
  # every link would have looked like somebody else's and nothing would ever be
  # pruned again: a departed tool's link left on PATH for ever, which is exactly
  # the state five of them were in before this existed.
  #
  # THE CLONE FORM STAYS, because a box converts on its next install and the
  # links it is reclaiming were placed by the version before that one. Dropping
  # it would strand every pre-conversion crumb permanently.
  for _l in "$_bin"/*; do
    [ -L "$_l" ] || continue
    _lt=$(readlink "$_l") || continue
    case $_lt in
      "$_root/bin/"*) ;;
      "$_pay/bin/"*) ;;
      *) continue ;;
    esac
    [ -e "$_lt" ] && continue
    rm -f "$_l" && echo "$PKG: pruned stale link $(basename "$_l")"
  done
  # Either mode: anything we recorded placing that we no longer ship.
  [ -f "$_manifest" ] || return 0
  while IFS= read -r _n; do
    [ -n "$_n" ] && [ ! -e "$_root/bin/$_n" ] || continue
    [ -e "$_bin/$_n" ] || continue
    rm -f "$_bin/$_n" && echo "$PKG: pruned departed $_n"
  done < "$_manifest"
}

# Record what we ACTUALLY placed, so the next install can prune a tool that
# departs. Honours _wanted_at_prefix: at a shared prefix the manifest must not
# claim a session tool we deliberately did not install, or it describes a
# prefix that never existed.
# ADOPT A MANIFEST LEFT AT THE OLD PATH, then retire it. The record is prune
# history: `_prune_stale` uses it to recognise a tool this package placed and
# later stopped shipping, so losing it silently reinstates the dangling-link bug
# it was written for. Moving rather than rewriting keeps that history across the
# layout change, and the old file is removed so the struck root can go with it.
_adopt_old_manifest() {
  [ "${HWDP_INSTALL_COPY:-0}" = 1 ] && return 0
  [ "$_manifest" != "$_manifest_old" ] || return 0
  [ -f "$_manifest_old" ] || return 0
  [ -f "$_manifest" ] && { rm -f "$_manifest_old"; return 0; }
  mkdir -p "$(dirname "$_manifest")"
  cp -p "$_manifest_old" "$_manifest" || return 1
  rm -f "$_manifest_old"
  echo "$PKG: moved the install manifest to $_manifest"
  # And take the struck root with it when nothing else is using it. rmdir, never
  # rm -rf: it refuses a non-empty directory, so another package's entry is safe
  # by construction rather than by a check that could be wrong.
  rmdir "$_lib" 2>/dev/null \
    && echo "$PKG: retired the struck libexec root ($_lib)" || :
}

_write_manifest() {
  mkdir -p "$(dirname "$_manifest")"
  : > "$_manifest"
  for _t in "$_root"/bin/*; do
    _n=$(basename "$_t")
    _wanted_at_prefix "$_n" && printf '%s\n' "$_n" >> "$_manifest"
  done
  [ "$(id -u)" = 0 ] && chown root:root "$_manifest" || :
}

# STAGE BESIDE THE LIVE TREE AND SWAP, never write into it. A copying install
# re-runs on every provision sweep, so it must be idempotent, and a half-written
# payload is worse than an old one: `hwdp` resolves its providers out of this
# tree and the greeter runs the published copy of it. Staging means the live
# tree is only ever replaced by a complete one.
_payload_stage() {
  if ! _pay_sane; then
    echo "$PKG: refusing to stage a payload at '${_pay:-}'" >&2
    return 1
  fi
  # DERIVED FROM A PATH JUST GUARDED, which is the only form in which these two
  # names may reach `rm -rf`. The guard is immediately above on purpose.
  _paynew=$_pay.new
  _payold=$_pay.old
  rm -rf -- "$_paynew" "$_payold"
  mkdir -p "$_paynew"
  for _pd in bin lib libexec man; do
    if [ -d "$_root/$_pd" ]; then cp -R "$_root/$_pd" "$_paynew/$_pd"; fi
  done
  mkdir -p "$(dirname "$_pay")"
  if [ -e "$_pay" ]; then mv -- "$_pay" "$_payold"; fi
  mv -- "$_paynew" "$_pay"
  rm -rf -- "$_payold"
}

do_install() {
  # A PAYLOAD IN USER MODE ONLY. Copy mode is the SHARED/system install, which
  # copies into a root-owned prefix and already satisfies place-not-link; giving
  # it a payload too would mean two copies and a second thing to keep in step.
  # So this leaves the /opt behaviour the greeter depends on byte-identical.
  _adopt_old_manifest || return 1
  _srcroot=$_root
  if [ "${HWDP_INSTALL_COPY:-0}" != 1 ]; then
    _payload_stage || return 1
    _srcroot=$_pay
  fi
  # $_lib ONLY IN COPY MODE. In user mode it is the STRUCK top-level
  # libexec root, and creating it here undid the retirement a few lines
  # below in the same run: the rmdir reported success and the directory was
  # back before install returned. A mkdir is as much a part of a layout as
  # the files in it.
  mkdir -p "$_bin"
  [ "${HWDP_INSTALL_COPY:-0}" = 1 ] && mkdir -p "$_lib" || :
  for _t in "$_root"/bin/*; do
    _n=$(basename "$_t")
    if _wanted_at_prefix "$_n"; then
      _place "$_srcroot/bin/$_n" "$_bin/$_n"
    elif [ -e "$_bin/$_n" ] || [ -L "$_bin/$_n" ]; then
      # SWEEP what an earlier over-install left at a shared prefix. A stale
      # shadow is worse than a missing tool: the missing one fails loudly,
      # the shadow quietly does the old thing.
      rm -f "$_bin/$_n"
      echo "$PKG: removed $_bin/$_n (session tool, not shared)"
    fi
  done
  _prune_stale
  # rm first, in BOTH modes, because BOTH placement commands nest instead of
  # replacing when the destination is a real directory. `cp -a` of a directory
  # onto an existing one puts it one level down; `ln -sfn` does exactly the
  # same, which the symlink branch used to miss. That is not hypothetical: a
  # prefix that once held a COPY install keeps a real libexec/<pkg>/ tree, so
  # the next SYMLINK install buried its link at libexec/hwdp/hwdp and left the
  # stale Sep-11 tree resolving in front of it (found on manifold 2026-09-15
  # by check's own WARN, which is the drift-detection earning its keep).
  rm -rf "$_lib/$PKG"
  if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
    # BOTH implementation dirs, and flat. lib/ is SOURCED and libexec/
    # EXECUTED (FHS); a COPY prefix that took only one leaves every cmd
    # unable to source its libs. The prefix is package-private (/opt/hwdp),
    # so neither dir needs the old <pkg>/ namespacing inside it.
    # STAGED, THEN SWAPPED, so a failure never destroys a working tree. The old
    # form was `rm -rf` then `cp` onto the live path, and vigilance's identical
    # shape is how a half-finished privileged install left /opt flat while the
    # rendered units still named the previous layout: the box ended up worse
    # than before the install ran. The window shrinks to two renames rather
    # than the length of a recursive copy; it does not close, which would need
    # a symlink flip nobody wants under a wired path.
    #
    # NO GENERATION IS KEPT: rolling back is a re-install from the clone at the
    # last proven ref, so a retained `.old` would be a second answer to "what
    # was good", free to disagree with the first.
    for _cd in lib libexec; do
      _cdst=$PREFIX/$_cd
      case $_cdst in
      /*/"$_cd") ;;
      *) echo "$PKG: refusing to replace '$_cdst'" >&2; return 1 ;;
      esac
      # DERIVED FROM A PATH JUST GUARDED, which is the only form in which these
      # names may reach `rm -rf`: the guard is immediately above.
      _cnew=$_cdst.new
      _cold=$_cdst.old
      rm -rf -- "$_cnew" "$_cold"
      if ! cp -a "$_root/$_cd" "$_cnew"; then
        echo "$PKG: could not stage $_cd; $_cdst left as it was" >&2
        rm -rf -- "$_cnew"; return 1
      fi
      if [ "$(id -u)" = 0 ]; then
        # AND go-w IS STRIPPED, not only ownership. `cp -a` preserves the
        # SOURCE mode, and the clone sits in a user's home under a umask that
        # leaves 775, so a root install produced a root-owned but GROUP-writable
        # tree: measured 22 such entries under /opt/hwdp, /opt/hwdp/bin/hwdp
        # among them. Nothing is other-writable and only root is normally in the
        # root group, so this was not a live escalation; it is the condition
        # "Install placement" bans for a tree the GREETER executes, which this
        # is (the boot resolver reads the display set through it).
        _hard=0
        chown -R root:root "$_cnew" || _hard=1
        chmod -R go-w "$_cnew" || _hard=1
        if [ "$_hard" != 0 ]; then
          echo "$PKG: could not harden the staged $_cd; $_cdst left as it was"\
" (a tree the greeter executes must be root-owned and not group-writable)" >&2
          rm -rf -- "$_cnew"; return 1
        fi
      fi
      if [ -e "$_cdst" ] && ! mv -- "$_cdst" "$_cold"; then
        echo "$PKG: could not move the live $_cd aside; left as it was" >&2
        rm -rf -- "$_cnew"; return 1
      fi
      if ! mv -- "$_cnew" "$_cdst"; then
        echo "$PKG: the $_cd swap failed; restoring the previous tree" >&2
        [ -e "$_cold" ] && mv -- "$_cold" "$_cdst"
        return 1
      fi
      rm -rf -- "$_cold"
    done
  else
    # THE STRUCK ROOT IS NOT RECREATED. `~/.local/libexec/<pkg>` was a symlink
    # into the clone, so it dangled on every re-clone; the tools resolve their
    # libexec out of the payload now, which `check` asserts. The `rm -rf` above
    # is what retires an existing one, and it runs in BOTH modes, so a box takes
    # the retirement on the very next install rather than waiting for an
    # uninstall that may never come.
    #
    # NOTHING REPLACES IT. The comment this branch used to carry said the link
    # was "for anyone who wants it at a predictable place", and the predictable
    # place is now <payload>/libexec, which is also where the tools
    # genuinely look.
    :
  fi
  _man_pages | while IFS= read -r _m; do
    _d=$_man/$(basename "$(dirname "$_m")")
    mkdir -p "$_d"
    _place "$_srcroot/${_m#"$_root"/}" "$_d/$(basename "$_m")"; done
  _write_manifest
  if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
    echo "$PKG: COPIED the tools (+ libexec, man) into $PREFIX"
  else
    echo "$PKG: linked the tools (+ libexec, man) into $PREFIX"
  fi
}

do_uninstall() {
  # BOTH TARGETS, for the reason `_unplace` only removes a link whose target
  # MATCHES: that match is what stops it deleting an integrator's own link of
  # the same name. Handed only the clone path it matches nothing after a
  # conversion,
  # so uninstall would silently leave every link behind. A box may legitimately
  # carry either form, since only an uninstall from this version clears the old.
  _unsrc=$_root
  if [ "${HWDP_INSTALL_COPY:-0}" != 1 ]; then _unsrc=$_pay; fi
  for _t in "$_root"/bin/*; do
    _n=$(basename "$_t")
    _unplace "$_bin/$_n" "$_unsrc/bin/$_n"
    _unplace "$_bin/$_n" "$_t"
  done
  _prune_stale
  # -L BEFORE -d, since a symlink TO a directory satisfies both.
  if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
    # Both FHS dirs the copy install placed, plus the legacy nested one so a
    # box installed before the flattening is left clean either way.
    rm -rf "$_lib/$PKG"
    for _cd in lib libexec; do
      _cdst=$PREFIX/$_cd
      case $_cdst in
      /*/"$_cd") rm -rf -- "$_cdst" ;;
      *) echo "$PKG: refusing to remove '$_cdst'" >&2 ;;
      esac
    done
  elif [ -L "$_lib/$PKG" ]; then
    [ "$(readlink "$_lib/$PKG")" = "$_root/libexec/$PKG" ] \
      && rm -f "$_lib/$PKG" || :
  elif [ -d "$_lib/$PKG" ] && [ -f "$_manifest" ]; then
    # A REAL tree where a symlink belongs: an earlier COPY install at this same
    # prefix. Left behind, it is exactly the crumb a mode switch is supposed
    # not to leave, and worse, the next symlinking install would nest its
    # link INSIDE it. The manifest beside it is what says this prefix is ours;
    # without that signal we would be rm -rf'ing a directory we never made.
    rm -rf "$_lib/$PKG"
    echo "$PKG: removed a stale copy-mode libexec tree at $_lib/$PKG"
  fi
  _man_pages | while IFS= read -r _m; do
    _l=$_man/$(basename "$(dirname "$_m")")/$(basename "$_m")
    _unplace "$_l" "$_unsrc/${_m#"$_root"/}"
    _unplace "$_l" "$_m"
  done
  rm -f "$_manifest" "$_manifest_old"
  # Take the state dir and the struck root if they are now empty. rmdir refuses
  # a non-empty directory, so neither can remove somebody else's file.
  rmdir "$(dirname "$_manifest")" 2>/dev/null || :
  rmdir "$_lib" 2>/dev/null || :
  # AND THE PAYLOAD, the only directory this version creates. Guarded, then
  # removed through a value that cannot be anything else: the house rule is that
  # no unchecked variable reaches `rm -rf`, and this is the one place here
  # that deletes a TREE under a user prefix.
  if [ "${HWDP_INSTALL_COPY:-0}" != 1 ]; then
    if [ -d "$_pay" ] && _pay_sane; then
      rm -rf -- "$_pay"
      echo "$PKG: removed the payload at $_pay"
    elif [ -e "$_pay" ] && ! _pay_sane; then
      echo "$PKG: refusing to remove '$_pay' (not a payload-shaped path)" >&2
    fi
  fi
  echo "$PKG: removed the install from $PREFIX"
}

do_check() {
  echo "== $PKG (display detect / layout / autoscale) =="
  # Derived from what is SHIPPED, not a hand-kept list: adding a command to
  # bin/ should not also require remembering to name it here, which is how a
  # check comes to pass while a tool it never looked at is missing.
  # TWO questions, not one, because they have different OWNERS. Whether the
  # command was INSTALLED where we said is ours and is a failure. Whether that
  # location is on the caller's PATH is the caller's and is a warning: an
  # integrator running this from a non-login context (an ssh command, a cron,
  # an agent) has no ~/.local/bin on PATH by construction, so failing there is
  # a false finding it cannot clear. Seen 2026-09-24, where a remote check
  # reported it against a box whose own provision had just verified clean.
  #
  # `command -v` alone could not tell the two apart, so a missing install and
  # a short PATH produced the same message and the same verdict.
  # AND IT MAY NOT BE IN OUR OWN PREFIX. An integrator may PUBLISH a command
  # system-wide (/usr/local/bin -> /opt/<pkg>) and delete the ~/.local copy so
  # only ONE lands on PATH; tackup does exactly that for `hwdp` itself. So look
  # in both places before concluding anything is missing, because an earlier
  # version
  # of this loop checked only $_bin and reported the published command as "not
  # installed", which is the same false-finding class it was written to fix.
  for _t in $(for _b in "$_root"/bin/*; do basename "$_b"; done); do
    if command -v "$_t" >/dev/null 2>&1; then ok "$_t present"
    elif [ -e "$_bin/$_t" ] || [ -e "/usr/local/bin/$_t" ]; then
      warn "$_t installed but not on THIS shell's PATH"
    else bad "$_t not installed ($_bin/$_t)"; fi; done
  # Every subcommand the dispatcher advertises must actually be installed,
  # a missing impl is a command that exists until someone runs it. The list is
  # READ FROM the dispatcher's own header block, the same lines its `--help`
  # renders, so this cannot check a stale vocabulary: a hand-kept copy here
  # went one command out of date the moment `apply` was added, which is the
  # failure the bin/* loop above was already written to avoid.
  _vocab='s/^#   hwdp \([a-z][a-z-]*\) .*/\1/p'
  for _c in $(sed -n "$_vocab" "$_root/bin/hwdp"); do
    [ -x "$_root/libexec/cmd/$_c" ] && ok "cmd $_c present" \
      || bad "cmd $_c missing"; done
  # Drift, not tidiness: a dangling link is a command that exists until it is
  # run, and it can shadow the real tool elsewhere on PATH. `install` prunes.
  _stale=""
  for _l in "$_bin"/*; do
    [ -L "$_l" ] || continue
    _lt=$(readlink "$_l") || continue
    case $_lt in "$_root/bin/"*) ;; *) continue ;; esac
    [ -e "$_lt" ] || _stale="$_stale $(basename "$_l")"; done
  [ -z "$_stale" ] && ok "no stale links in $_bin" \
    || bad "stale links from an older version:$_stale (re-run install)"
  # The shared probe and its providers: the tools resolve libexec from their own
  # real path, so a missing library is a broken install, while a missing PREFIX
  # symlink is only an inconvenience, hence bad vs warn.
  [ -f "$_root/lib/probe_lib" ] && ok "lib/probe_lib present" \
    || bad "lib/probe_lib missing"
  # THE PAYLOAD INVARIANTS. This used to WARN when $_lib/$PKG was not a symlink
  # into the clone, which after the conversion is the state of every CORRECT
  # box: a warning that is permanently on is how a report stops being read, so
  # it had to move with the layout rather than be left pointing at the old one.
  #
  # Copy mode is exempt: it installs into a root-owned system prefix, has no
  # payload by design, and is the tree the greeter resolves through.
  if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
    [ -d "$_lib/$PKG" ] && [ ! -L "$_lib/$PKG" ] \
      && ok "libexec copied into $PREFIX" \
      || bad "copy mode has no real libexec tree at $_lib/$PKG"
  else
    if [ -d "$_pay" ] && [ ! -L "$_pay" ]; then
      ok "payload is a real directory ($_pay)"
    else
      bad "payload missing or a symlink ($_pay); a departed package must own a
  real tree, because a link into the clone dangles on the next re-clone"
    fi
    # THE INVARIANT THE TOOLS ACTUALLY DEPEND ON. `hwdp` resolves its own real
    # path and reads a SIBLING libexec, so bin and libexec have to sit at that
    # exact relative depth inside the payload. Asserted as a RESOLUTION rather
    # than as "both directories exist", because adjacency is not the claim.
    # ASSERTED ON THE PAYLOAD, which exists in every correct state. It used
    # to be asserted on $_bin/$PKG, and that path is NOT guaranteed: a command
    # this package classifies as SHARED is published ONCE at a system prefix by
    # the integrator, which DELETES the user-prefix duplicate (the
    # one-command-on-PATH rule). So a correctly installed box went PERMANENTLY
    # RED: `hwdp` living at /usr/local/bin/hwdp -> /opt/hwdp, with
    # ~/.local/bin/hwdp absent BY DESIGN, was reported as a payload whose
    # commands are all unreachable. Measured on manifold 2026-10-02, where every
    # run ended `APPLY DID NOT FIX: install hwdp`.
    if _resolves_libexec "$_pay/bin/$PKG"; then
      ok "the payload's $PKG resolves its libexec"
    else
      bad "$_pay/bin/$PKG does not resolve to a tree with lib+libexec beside
  its bin/, so every dispatched command would be unreachable"
    fi
    # AND THE USER-PREFIX ENTRY POINT, only when there should be one. Absence is
    # correct exactly when the integrator may have published it elsewhere, and
    # SYSTEM_TOOLS is this package's own statement of which commands those are:
    # the same source of truth the `system-tools` verb publishes, so the check
    # cannot disagree with the contract it exports.
    if [ -e "$_bin/$PKG" ] || [ -L "$_bin/$PKG" ]; then
      _resolves_libexec "$_bin/$PKG" \
        && ok "$_bin/$PKG resolves its libexec" \
        || bad "$_bin/$PKG does not resolve to a tree with lib+libexec"
    elif _is_system_tool "$PKG"; then
      ok "$PKG not at $_bin (SHARED: published at a system prefix instead)"
    else
      bad "$PKG is not SHARED, so $_bin/$PKG should exist and does not"
    fi
    # AND NOTHING MAY RESOLVE BACK INTO THE SOURCE TREE, which is the rule the
    # conversion exists for and the only assertion that can see a half-done one:
    # one surviving link into the clone re-breaks on the next sweep.
    _leak=
    for _ld in "$_bin" "$_man" "$_lib"; do
      [ -d "$_ld" ] || continue
      for _lf in "$_ld"/* "$_ld"/*/*; do
        [ -L "$_lf" ] || continue
        case "$(readlink -f "$_lf" 2>/dev/null)" in
          "$_root"/*) _leak="$_leak $_lf" ;;
        esac
      done
    done
    if [ -z "$_leak" ]; then
      ok "no installed link resolves into the source tree"
    else bad "these resolve into the source tree, so they dangle when it is
  re-cloned or wiped:$_leak"; fi
  fi
  for _c in layout panels; do
    _n=0
    for _p in "$_root/libexec/providers/$_c"/*; do
      [ -x "$_p" ] && _n=$((_n + 1)); done
    [ "$_n" -ge 1 ] && ok "$_c providers ($_n)" \
      || bad "no $_c providers installed"; done
  _check_deps
  # ANY of the three will do, so report the one that would be used rather than
  # warning three times about tools the user deliberately does not have.
  _img=
  for _d in $DEPS_IMAGE; do
    command -v "$_d" >/dev/null 2>&1 && { _img=$_d; break; }; done
  [ -n "$_img" ] && ok "image tool $_img present (wallpaper-slicer)" \
    || warn "no image tool ($DEPS_IMAGE: install" \
      "$(_deps_pkgs cmd $DEPS_IMAGE)); wallpaper-slicer cannot cut slices"
  _check_override
}

# _check_deps: probe share/deps. A missing runtime dep FAILs naming its
# package, a missing test dep WARNs, optional ones are counted, not probed.
# A list that does not parse FAILs with nothing probed.
_check_deps() {
  if ! _cd_l=$(deps_lines < "$DEPS_LIST"); then
    bad "share/deps is malformed (above): nothing probed"
    return 0
  fi
  _cd_ok=0 _cd_opt=0 _cd_bad=0
  while read -r _cd_st _cd_s _cd_k _cd_a _cd_p; do
    case $_cd_st:$_cd_s in
      :*) ;;
      optional:*) _cd_opt=$((_cd_opt + 1)) ;;
      ok:*) _cd_ok=$((_cd_ok + 1)) ;;
      tool:runtime) _cd_bad=1
        bad "cannot probe $_cd_k $_cd_a: its tool is missing" \
          "(install $(deps_tool_pkg "$_cd_k"))" ;;
      tool:test) warn "cannot probe test dep $_cd_k $_cd_a: its tool is" \
        "missing (install $(deps_tool_pkg "$_cd_k"))" ;;
      missing:runtime) _cd_bad=1
        bad "missing runtime dep: $(deps_want "$_cd_k" "$_cd_a" "$_cd_p")" ;;
      missing:test)
        warn "missing test dep: $(deps_want "$_cd_k" "$_cd_a" "$_cd_p")" ;;
    esac
  done <<EOF
$(printf '%s\n' "$_cd_l" | deps_scan)
EOF
  [ "$_cd_bad" = 1 ] || ok "$_cd_ok runtime and test deps present;" \
    "$_cd_opt optional not probed"
}

# _deps_pkgs <kind> <arg>...: the packages the list names for these deps,
# each once, space-joined; an undeclared one reads as `?<arg>`.
_deps_pkgs() {
  _dp_k=$1; shift
  deps_lines 2>/dev/null < "$DEPS_LIST" | awk -v k="$_dp_k" -v want="$*" '
    BEGIN { n = split(want, w, " ") }
    $2 == k && !($3 in p) { p[$3] = $4 }
    END { for (i = 1; i <= n; i++) {
            q = (w[i] in p) ? p[w[i]] : "?" w[i]
            if (!(q in seen)) { seen[q] = 1; out = out (out ? " " : "") q } }
          print out }'
}

# Audit this rig's <id>.ui override, if it has one. Both findings are WARN and
# never FAIL: an override is a deliberate human choice, `install` cannot fix
# one, and a check that reports what apply can never clear goes permanently red.
#
# Resolved by asking `hwdp ui` TWICE: once normally, once with the profile
# dir pointed at nothing, so the comparison uses the package's own resolver
# rather than a second copy of the density rules that could disagree with it.
_check_override() {
  command -v "$_root/bin/$PKG" >/dev/null 2>&1 || return 0
  _set=$("$_root/bin/$PKG" ui 2>/dev/null) || return 0   # no displays: nothing
  _id=$("$_root/bin/$PKG" id 2>/dev/null) || return 0
  [ -n "$_id" ] || return 0
  _prof=${KANSHI_PROFILES:-${XDG_CONFIG_HOME:-$HOME/.config}/kanshi/profiles}
  _ovr=$_prof/$_id.ui
  [ -f "$_ovr" ] || { ok "no UI override for this rig ($_id)"; return 0; }

  _empty_dir=${TMPDIR:-/var/tmp}/.$PKG-noprofiles.$$
  mkdir -p "$_empty_dir" || return 0
  _bare=$(KANSHI_PROFILES="$_empty_dir" "$_root/bin/$PKG" ui 2>/dev/null) || :
  rmdir "$_empty_dir" 2>/dev/null || :
  [ -n "$_bare" ] || return 0

  _noop= _shrink=
  for _k in KITTY_FONT TITLE_FONT MAKO_FONT LOCK_RADIUS CURSOR_SIZE MAGNIFY; do
    _pin=$(sed -n "s/^$_k=//p" "$_ovr" | head -1)
    [ -n "$_pin" ] || continue          # absent, or empty (which is ignored)
    _cal=$(printf '%s\n' "$_bare" | sed -n "s/^$_k=//p" | head -1)
    # A pin EQUAL to the calibrated value changes nothing today and freezes the
    # key against a future retune, the worst kind, because nothing ever looks
    # wrong enough to catch it. TITLE_FONT was exactly this.
    [ "$_pin" = "$_cal" ] && _noop="$_noop $_k"
    # KITTY_FONT, MAKO_FONT and LOCK_RADIUS are SHRINK-ONLY: empty is their
    # hi-res answer, meaning "keep your own config value". Pinning one where
    # the set says empty therefore makes that thing SMALLER, which is almost
    # never what the author of an override intends.
    case $_k in
      KITTY_FONT|MAKO_FONT|LOCK_RADIUS)
        [ -z "$_cal" ] && _shrink="$_shrink $_k" ;;
    esac
  done

  [ -z "$_noop" ] \
    && ok "UI override has no redundant pins ($_id)" \
    || warn "UI override pins$_noop to the value the calibrated set already" \
            "gives: a no-op today that FREEZES the key against a future" \
            "retune. Drop the line to let it track the set."
  [ -z "$_shrink" ] \
    && ok "UI override pins no shrink-only key on a hi-res rig" \
    || warn "UI override pins$_shrink on a rig whose set leaves them EMPTY." \
            "Those keys are SHRINK-ONLY -- empty means 'keep your own config'" \
            "-- so pinning one makes that thing SMALLER, not bigger."
}

# EVERY ROOT THIS PACKAGE OWNS, one `key<TAB>path` per line. Part of the package
# contract: ONE declaration feeds the four things that otherwise each guess at
# it, namely the install audit, the stale-path sweep, uninstall saying what it
# kept, and plain discoverability. Printed for the CURRENT mode, since copy mode
# and user mode genuinely own different roots and the caller already chose one
# by setting (or not setting) HWDP_INSTALL_COPY.
do_paths() {
  printf 'bin\t%s\n'     "$_bin/$PKG"
  # COPY MODE HAS NO PAYLOAD: it installs the tree AT the prefix, which is the
  # whole point of a root-owned /opt/<pkg>. Printing $_shr/$PKG there named a
  # path that has never existed, which is worse than printing nothing when the
  # consumers of this verb are an audit and a stale-path sweep.
  if [ "${HWDP_INSTALL_COPY:-0}" = 1 ]; then
    printf 'payload\t%s\n' "$PREFIX"
  else
    printf 'payload\t%s\n' "$_pay"
  fi
  printf 'man\t%s\n'     "$_man/man1/$PKG.1"
  printf 'state\t%s\n'   "$(dirname "$_manifest")"
  printf 'config\t%s\n'  "${XDG_CONFIG_HOME:-$HOME/.config}/$PKG"
  printf 'runtime\t%s\n' "${XDG_RUNTIME_DIR:-/tmp}/$PKG"
  # The kanshi adapter's: `capture` WRITES a profile here and `ui` reads a
  # `<id>.ui` override beside it, so it is a root this package puts USER data
  # in. Declared so uninstall can say it is KEPT rather than silently leave it.
  printf 'profiles\t%s\n' \
    "${KANSHI_PROFILES:-${XDG_CONFIG_HOME:-$HOME/.config}/kanshi/profiles}"
}


_U="usage: setup.sh\
 [install|uninstall|check|deps|test|version|system-tools|paths]\
 (PREFIX=... env)"

# deps takes NO option, and refuses one with exit 1, never 2: a consumer
# reads 2 from `deps` as "not adopted".
if [ "${1:-}" = deps ]; then
  if [ "$#" -gt 1 ]; then
    echo "setup.sh: deps takes no argument (got '$2')" >&2; exit 1
  fi
  # A missing list is a broken package (1); a failed `<` would exit 2.
  [ -r "$DEPS_LIST" ] || { echo "setup.sh: no deps list at $DEPS_LIST" >&2
    exit 1; }
  deps_lines < "$DEPS_LIST"; exit
fi

# The prefix is an ENV var, not a flag, and an extra argument used to be
# ignored in silence: `setup.sh install --prefix /tmp/x` installed to the
# DEFAULT prefix and reported success, so a sandboxed install quietly went to
# the real ~/.local instead. Silent success on a misunderstood command line is
# the failure mode the fail-loud rule exists for.
if [ "$#" -gt 1 ]; then
  echo "setup.sh: unexpected argument '$2' (the prefix is PREFIX=..., not a" \
       "flag)" >&2
  echo "$_U" >&2; exit 2
fi

case "${1:-install}" in
  install)   do_install ;;
  uninstall) do_uninstall ;;
  check)     do_check; exit "$RC" ;;
  test)      exec sh "$_root/test/run" ;;
  version)   echo "$PKG $VERSION" ;;
  # The classification, for an integrator deciding where each command goes.
  # SYSTEM_TOOLS is the single source of truth and this is the only way to read
  # it from outside; inferring it from a published link instead makes a STALE
  # link outrank the package, which is how a reclassified command loses its
  # correct copy. Empty output is a real answer (nothing here is shared), so
  # callers must distinguish it from a non-zero exit (this verb not supported).
  system-tools) for _w in $SYSTEM_TOOLS; do printf '%s\n' "$_w"; done ;;
  paths)     do_paths ;;
  -h|--help|help) echo "$_U" ;;
  *) echo "setup.sh: unknown command '${1:-}'" >&2; echo "$_U" >&2; exit 2 ;;
esac
