# Conky windows and input

Conky is a passive desktop overlay: it draws and refreshes. There are no click
handlers, tabs, focus models, or show/hide APIs in the Lua renderers.

Each overlay is a separate Conky process and X window. The launcher gives them
non-overlapping regions per the [Desktop design system](design-system.md).
Every overlay uses window type `desktop`, with
`undecorated,below,sticky,skip_taskbar,skip_pager` hints.

Every template explicitly selects `output_backend = 'x11'`, so GNOME Wayland
sessions use Xwayland. Conky 1.25 otherwise selects native Wayland automatically;
the 1.25.2 build crashes here in `display_output_wayland::set_font`, and GNOME
lacks the layer-shell protocol needed for native desktop overlay placement.
Keep the backend explicit when adding templates. See Conky's
[output backend settings](https://conky.cc/config_settings#output_backend).

Under Xwayland on HiDPI or mixed-DPI GNOME sessions, `xrandr --listmonitors`
reports monitor geometries scaled by `Xft.dpi / 96` (for example `2×` at
`Xft.dpi: 192`). With `use_xft = true`, Conky 1.25 multiplies each config's
`gap_x`, `gap_y`, `minimum_width`, `maximum_width`, and `minimum_height` by
`Xft.dpi / 96` while keeping Cairo's device scale at `1`. To avoid double-scaled
placement and half-size drawing, `scripts/start_conky_overlays.sh` detects the
`Xft.dpi / 96` scale (overridable via `CONKY_UI_SCALE`), plans each monitor in
logical pixels via `scripts/overlay_layout.py --scale`, and exports
`CONKY_UI_SCALE` to launched Conky processes. `conky/design-system.lua`'s
`ui.draw()` applies `cairo_scale` and passes logical dimensions to renderers,
and `scripts/render_desktop.py` scales modelled X11 window rectangles and
headless surfaces to match.

The git overlay previously used `normal` plus `below` to work around a
GNOME/Xwayland compositing issue at the leftmost monitor edge. That made the
sticky repository list stay fixed above the workspace-switch animation.
It now uses `desktop` like the other overlays so it travels with the desktop
during workspace transitions.

Clicking opaque drawn pixels may affect window-manager stacking; transparent
pixels may pass clicks through to another window. This is not a UI interaction.
The earlier overlapping Linear/quota windows could appear to toggle when
clicked. The coordinated layout removes that accidental overlap.

Intentional interaction would require a runtime that owns input, such as
GTK/Qt/EWW, or an external input handler and explicit state. Do not implement
fake controls or tabs by overlapping passive Conky windows.
