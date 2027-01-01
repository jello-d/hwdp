# hwdp

Hardware display-profile detection, layout, and autoscale. `hwdp` recognises
which monitors are present and lays out / autoscales the workspace for them,
keyed on the **hardware** (an EDID-derived display-profile id), never on a
hostname. It is environment-agnostic: it runs under X11 or a wlroots compositor,
and hardcodes no downstream tool. Everything session-specific is a **hook** or a
pluggable **backend** an integrator fills.

It installs `hwdp`, the display-state command, whose subcommands are
executables under `libexec/cmd/`, so adding one is adding a file.

## Commands

```
hwdp id         the display-profile id for the connected monitor set
hwdp id --panels  per-panel ids: <connector> <panel-id>, headless
hwdp shape      the desk kind: BL, EL+EP, EP+EP+EP ...
hwdp ui         per-display UI sizing, as shell-sourceable KEY=VALUE
hwdp geometry   one line per enabled output (a stable contract)
hwdp panels     one line per ATTACHED panel, headless: name w h
hwdp layout     emit the runtime kanshi config, print its path
hwdp capture    snapshot the current arrangement into a profile
hwdp arrange    write and apply a layout from placements (beside, align)
hwdp desk       the interactive desk tool: the layout (rotate, swap, move,
                preview with a revert countdown, labels on every monitor),
                the surface names, the grid and its wallpapers
hwdp gdesk      the desk tool in a window (GTK 4, libadwaita): the layout
                drawn to scale and dragged with the pointer, the names,
                and the grid with names dragged onto it
hwdp surfaces   this desk's named surfaces (panel, half, cell), resolved
hwdp map        draw this desk in text: outputs, surfaces, the grid of
                workspace cells with what each holds, problems
hwdp desks      every known desk by name (made from its hardware, or
                chosen with --name); `hwdp desk <name>` edits one,
                attached or not
hwdp identify   a bright label on every monitor saying which it is
hwdp watch      supervise the layout; fire display-change hooks
hwdp apply      fire the changed hooks now, so a config change goes live
hwdp status     is this session's display layer healthy: desk, panels,
                layout, supervisor, kanshi's last profile, failed hooks
```

`id`, `shape`, `ui` and `panels` answer **headless** (from a TTY, over ssh,
at boot, at a greeter) because they ask the kernel what is attached when no
compositor is there to ask. The rest need a session and say so when they do
not have one. `panels` vs `geometry` is that split exactly: what is ATTACHED,
versus how a compositor has ARRANGED it.

**Mixed DPI needs `HWDP_TARGET_PPI`.** `hwdp ui` emits one value per key
because each consumer has one global config: kitty a single `font_size`,
pixdecor a single compositor-wide `title_font`, mako a single font. On panels
of different physical density there is nowhere to put a per-output value, so
the only fix is to remove the difference: set `HWDP_TARGET_PPI=<n>` and
`hwdp layout` scales each output (from its EDID millimetre size) so every one
lands near that logical density. One set of numbers is then correct everywhere,
and `hwdp ui` sizes for the target rather than for any one panel.

It costs logical desktop area, not sharpness: with
`wp_fractional_scale_manager_v1` a 4K at 1.75 still draws text at 1.75x device
pixels. What shrinks is the logical desktop, 3840x2160 down to 2194x1234.

Left unset, every output stays at scale 1 and density is absorbed by the UI
numbers instead, exact for one panel or a wall of identical ones. If it then
sees panels more than 25% apart, `hwdp ui` names them with their ppi on stderr,
sizes for the **densest** (oversized on a coarse panel is clumsy but readable;
the reverse is microscopic), still emits a full set of keys and still exits 0.

`hwdp ui --explain` shows all of this for the desk in front of you: each
panel's density as built and as shown, what the bar and the cursor measure
on each in millimetres, which set was chosen and why, and what a target at
the coarsest panel's density would scale each panel to.

`layout`, `capture` and `watch` are the kanshi adapter and make no apology for
naming it; everything below them is compositor-agnostic.

Two further commands ship alongside it. They are deliberately *not*
subcommands: every subcommand above reads or manages display state and returns,
where these consume that state to do something else. Both read `hwdp geometry`
or `hwdp ui` as ordinary clients, exactly as an integrator's own tool would.

```
run-scaled        magnify one app in a nested gamescope window
wallpaper-slicer  cut one image into per-output crops that tile
```

**`run-scaled`** takes someone else's command line and *becomes* that process,
so its exit status and stdout are the child's. It exists for fixed-layout
applications that cannot scale themselves: a 640x480 program is unusable on a
2880x1800 panel and merely small on 1920x1080, so the magnification comes from
`hwdp ui`'s `MAGNIFY` key rather than from each caller guessing.

**`wallpaper-slicer`** works around the fact that Wayland clients which draw a
wallpaper (swaylock, swaybg, a greeter background) paint the *same* image on
every output and have no spanned mode. It pre-cuts the source into one crop per
output, each crop that output's sub-rectangle of the image cover-scaled over
the whole layout union, so the slices tile and a feature crossing a bezel stays
continuous. The union is measured in **millimetres** when every panel reports
its EDID size, because logical pixels are not a physical measure: laid out by
pixel, the same content renders ~1.8x larger on a 92ppi panel than a 165ppi one
and the image visibly jumps size at the seam. Slices are still written at each
output's logical pixel size. On panels of matched density the two layouts are
proportional and produce identical slices; if any panel reports no size the
whole run falls back to pixels.

Cutting a wallpaper per output is a function of the panel layout,
which is this package's subject, so it lives here rather than in whichever
integrator happens to call it. Needs one of `magick`, `convert` or `vips`.

## Integration seams (the extension points)

hwdp ships mechanisms, not policy. An integrator wires the specifics:

- **Display-change hooks.** `hwdp watch` checks the connected panel set (the
  same probe `hwdp id` hashes, so anything that changes the id counts) on
  every kernel DRM uevent (`udevadm monitor`; `HWDP_UDEVADM` names it, empty
  turns it off) and every `HWDP_HOTPLUG_POLL` seconds (default 4; `0`
  disables both), and on a change regenerates the kanshi config, fires the
  hooks and reloads kanshi. It also watches the compositor config file. The
  same poll restarts a kanshi that dies, and the supervisor only ever adopts,
  reloads or stops a kanshi in its OWN session (same `XDG_RUNTIME_DIR` and
  `WAYLAND_DISPLAY`), never another compositor's. It runs every
  executable in
  `$HWDP_HOOK_ROOT/<edge>.d/*` (default `~/.config/hwdp/hooks`) and a machine
  root `$HWDP_MACHINE_HOOKS/<edge>.d/*` (default `/etc/hwdp/hooks`), machine
  first then user, one after another, fail-soft. A hook named
  `*_alongside` instead starts as the edge begins, beside the others (told
  `HWDP_ALONGSIDE=1`), and the edge ends when every hook has: for a reaction
  that needs the new display set but not what the earlier hooks do to it.
  Edges: `pre` (before kanshi starts, backgrounded)
  and `changed` (after kanshi is up and on every config-change burst);
  `unmapped` (a desk that needs a layout profile and has none, once the set
  has held still `HWDP_UNMAPPED_SETTLE` seconds, at login and after a
  hotplug) and `mapped` (`arrange` or `capture` recorded one), so an
  integrator can remind on the one and clear the reminder on the other.

  `hwdp apply` fires `changed` **on demand**, because every other path into the
  hooks needs a display event and not everything hwdp reports is a function of
  the displays: editing a per-rig `<id>.ui` override, or retuning the sizing,
  changes the answer with no event anywhere. Consumers that re-read at the
  point of use are self-correcting; one that caches to a file is not, and hwdp
  cannot tell which is which. Run it after changing anything the resolver reads.

  The package ships **no** hooks; drop in a `changed.d/10-...` to re-assert
  compositor runtime state, move notifications, check a greeter stamp, etc.
- **Display probes are providers.** Every tool asks one shared probe layer what
  displays exist, and each platform is a drop-in executable rather than a
  branch in the code. Two classes, because they answer different questions:
  `panels` (what is attached: DRM sysfs, resolves *headless*, at a TTY or a
  greeter) and `layout` (how it is arranged: enabled, position, transform,
  scale, which only a compositor knows). Providers are tried in filename order
  from `$HWDP_PROVIDER_ROOT/<class>/*` (default `~/.config/hwdp/providers`),
  then `$HWDP_MACHINE_PROVIDERS/<class>/*` (default `/etc/hwdp/providers`),
  then the shipped ones; the first to exit 0 with output wins, and one that
  cannot answer here exits non-zero and is skipped. Add hyprland, a KDE
  backend, or a `wlr-output-management` probe that settles on its `done` event
  by dropping in **one file**, the same shape as the hooks above.
- **Geometry backend.** `HWDP_GEOM_BACKEND`, if set and executable, is simply
  the layout provider tried before all the others.

This makes hwdp dual-use: it installs and runs standalone, and it slots under a
provisioning layer (e.g. tackup) that fills the seams.

## Dependencies

`share/deps` is the one list of system packages, each tagged runtime, test
or optional, with the Debian/Ubuntu package that provides it.
`./setup.sh deps` prints it for a provisioner; `./setup.sh check` fails on a
missing runtime dep and warns on a missing test dep.
`./setup.sh deps install [runtime|test|optional...]` installs the missing
ones (default runtime) with `sudo apt-get`, and `./setup.sh install` offers
that first when run at a terminal; off one it names the command and stops.

## License

Apache-2.0.
