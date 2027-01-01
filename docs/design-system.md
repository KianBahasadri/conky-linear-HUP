# Desktop design system

The overlays apply the design-guide's system-selected theme to passive Cairo readouts.
`conky/design-system.lua`, loaded by `renderer-shared.lua`, owns typography,
colors, status text, bars, callouts, resource readings, vector paths,
and bounded list paging.

## Visual contract

- Barlow is the UI face; Barlow Condensed carries numbers, countdowns, and
  column headings. Body text is 15px, metadata 13–14px, and nothing is
  smaller except the pools of a stacked Gemini row at 11px. One 34px number leads each
  provider, the spend map, and the repository list; the temperature is 60px.
- Text measurement reserves the greater of the glyphs' ink width and cursor
  advance, so glyph overhangs do not cause fitting labels to truncate and
  trailing spaces retain their width.
- The desktop is a dark cockpit: one cyan accent marks live data, the
  spend limit, and the nearest work; everything else is neutral, and only caution
  and danger are warm. Brightness carries priority, so current work is bright and
  everything else is muted. Plain ink marks time pace and estimates.
- Text keeps at least 4.5:1 contrast with its backing in both palettes, including
  faded completed tasks and metadata on tinted cards.
- Quotas use one bar (`ui.bar`) with a 2px ink tick at the expected pace: 10px with
  round ends in the wide panel, a flat 4px in the narrow list. Monthly spend is a chart instead, so the two never read as one panel.
- Every panel begins directly with its content. Task cards are headed by their
  deadline and quota columns by their provider; there are no other titles,
  because each window is a separate object on a transparent desktop rather than
  a section of a page.
  Records identify themselves through their own labels, values, and states.
- Nothing is bordered, and only task cards and callouts are filled. Callouts
  carry a 14% semantic tint in dark mode and 12% in light mode. States are plain
  colored words.
- The desktop remains transparent between objects. Each palette assumes a
  desktop background of matching brightness.
- Bare text cannot survive a bright or busy wallpaper, and switching palettes by
  brightness does not fix mixed ones. If that is ever needed, back each region with a
  `canvas` panel (85% opaque in dark, 90% in light, 14px padding, 22px radius), joining
  the windows stacked in a rail into one panel. On near-black it all but disappears.

## Automatic theme

All overlays follow GNOME's `org.gnome.desktop.interface color-scheme` setting
without restarting their windows or fetchers. `prefer-dark` and `prefer-light`
select the corresponding palette. With `default`, a GTK theme whose name contains
`dark` selects dark; other GTK themes select light. If the settings are unavailable,
the fallback is dark.

The launcher takes an initial snapshot before opening windows, then supervises
one `scripts/watch_desktop_theme.py` listener for the whole desktop. It monitors
both `color-scheme` and `gtk-theme` through `gsettings monitor`, atomically writes
`cache/desktop-theme`, and retries a disconnected listener after five seconds.
Each window refreshes its shared palette before drawing, so changes appear on
the next frame (within five seconds at the current update intervals). A missing
or invalid cache retains the last palette, or dark before the first snapshot.
The stop script also stops the listener; diagnostics use `cache/conky-theme.log`.
`--generate-only` does not start the listener or update its cache.

| Token | Dark | Light |
| --- | --- | --- |
| Canvas | `#0a0e10` | `#ecefec` |
| Raised surface | `#121a1e` | `#ffffff` |
| Ink, derived data | `#dbe3e6` | `#172027` |
| Accent, observed data | `#62c8d8` | `#006f7c` |
| Muted, healthy, completed | `#8d999d` | `#536168` |
| Faint | `#737f84` | `#606c71` |
| Track | `#263137` | `#c8d1d0` |
| Strong track | `#3a4a51` | `#9dacab` |
| Caution | `#d6ad63` | `#805600` |
| Danger | `#df7e78` | `#9a332f` |

`CONKY_OVERLAY_THEME=dark` or `light` pins a palette when launching or rendering;
unset it or use `auto` to follow the shared theme cache. Provider brand colors
and project emoji retain their original colors. To preview both palettes without
changing the desktop preference:

```bash
CONKY_OVERLAY_THEME=light uv run python scripts/render_desktop.py --background ecefec -o cache/desktop-light.png
CONKY_OVERLAY_THEME=dark uv run python scripts/render_desktop.py --background 0a0e10 -o cache/desktop-dark.png
```

## Components

- **Task cards** have a 16px radius and flow through balanced columns by deadline. See [Linear overlay](linear.md).
- **The spend map** plots every provider's month against its own limit. See
  [Billing forecast panel](billing.md).
- **Resource readings** are round-capped dials with a peak dot. See
  [Configuration](configuration.md#system-resource-monitor).
- **Record lists** (repositories, sessions, quota accounts) are aligned text rows
  on a fixed pitch, with status text at the right edge.

## Icons and provider marks

Lucide path data is vendored in `conky/lucide-icons.lua` under the
[ISC license](../assets/LUCIDE-LICENSE.txt); every icon keeps the 24×24 grid,
2px stroke, and round caps and joins. `conky/provider-marks.lua` holds the
billing providers' own vector marks. Both are drawn by the shared SVG path
reader, which accepts absolute and relative move, line, cubic, quadratic, arc,
and close commands. Brand colors identify a provider and never encode state.

## Composition and overflow

`scripts/overlay_layout.py` plans each monitor in local pixels. It reads only
current cache counts; startup does not fetch data to measure the windows.
Monitors at least 1600px wide use 32px outer insets, 300px side rails, and 40px
gutters; smaller ones use 8px, 260px, and 24px. The top clearance is 40px on the
primary monitor and 8px on the others.

The left rail holds the repository list described in [Sessions](sessions.md),
then weather, personal metrics, and Minecraft stacked up from the bottom. The
center holds task cards and AI quota. The right rail holds resource readings, the
contribution strip along the screen edge, and the spend map at the bottom. Quota and spend share
one 166px band, and therefore both edges, whenever the center is at least 840px
wide. The left stack fills the same band, or rises
above it beside a [horizontal calendar](github.md). When the quota rows
need more, the whole band rises with them up to 240px. In a narrower center, quota becomes a list whose height
follows the cached accounts. Space between the top and bottom groups stays empty
for the wallpaper. 1280×720 and 1366×768 are covered by geometry tests.

Windows have explicit sizes and zero Conky border margins. They stay inside
separate allocated regions when new records arrive. Lists using paging draw a
fitting list whole; an overflowing list gives up a single 16px line to a footer
naming the visible range, then rotates in 30-second pages so every record appears once per
complete cycle. Where records differ in height, whole records are packed into
each page rather than counted against a fixed pitch. The weather panel's
section paging is described in [Weather and running overlay](weather.md).
Narrow quota layout is described in [Rate limit panel](rate-limit-panel.md).
Rerunning the launcher reallocates space using the latest cache counts.

`*_GAP_X` and `*_GAP_Y` overrides still use their documented original edges;
explicit positions can override the automatic clearance. Leave them empty for
coordinated placement. See [Configuration](configuration.md).

## Native runtime and fonts

These are passive Conky windows, so web-only navigation, search launchers,
hover explorers, copy buttons, focus states, and theme controls are not drawn.
No fake clickable controls are added. Where the design guide puts a fact in an
accessible name, a hover readout, or a details dialog, a passive surface has
nowhere to put it, so the fact is either drawn as visible text or dropped. See
[Conky windows and input](conky-windows-and-input.md).

Barlow font files and their SIL Open Font License are vendored under
`assets/fonts/`. The launcher runs `scripts/install_overlay_fonts.sh`, which
copies changed files to `${XDG_DATA_HOME:-$HOME/.local/share}/fonts/conky-linear-HUP`
and refreshes that font cache only when needed. Live Conky and headless Cairo
therefore use the same fonts without a network request at startup.
Cairo's toy API distinguishes only normal and bold, so `ui.font` selects the medium
and semibold faces by their own family names (`Barlow Medium`, `Barlow SemiBold`).

Rendering and live-window verification are documented in [Desktop render](desktop-render.md).
