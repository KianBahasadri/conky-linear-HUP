# Weather and running overlay

The thermometer and compact personal-metrics (running and weight) windows sit
side-by-side at the bottom left of each monitor, between the left monitor edge
and the rate-limit panel. The former top-right temperature, apparent-temperature,
AQI, UV, condition, and location readouts are removed. Both personal-metrics
bands communicate progress implicitly through semantic color and micro-charts
rather than explicit section headers or status chips:

- **Training (top 62px band):** Three compact static rows retain total distance,
  running pace, a loop icon with lap count, run age, push/pull/sit totals, a
  heart icon with HR, and elapsed circuit time (or session duration when no
  circuit was detected). A tilde marks partial HR coverage. Narrow widths
  shorten units and omit the redundant `reps` word before hiding a value;
  unknown-multiplier `/lap` qualifiers stay intact.

  The third row holds the combined work index/change in blue and workout-time
  model temperature/humidity in purple. Estimated weather carries a tilde.
  Compact weather retains temperature/humidity while dropping the redundant
  unit letter, with a rounded temperature-only fallback for unusually long
  values. This replaces repeated prose/color-key labels with the data itself.

  The plot gets 20px of height inside the original training band. One combined
  curve uses thick solid blue strokes and filled markers for recorded inputs, and
  dashed purple strokes with hollow markers for its optional two-workout
  extrapolation. A canvas-colored outline separates strokes and markers from
  the distance bars. Blue is `#72aaff` in dark mode and `#2563b8` in light;
  estimates use the derived purple token. Higher-contrast, spaced bars show
  total-distance history with the running share filled. Unknown running shares
  stay neutral, and projected positions never acquire observed distance bars.
  Bars retain a linear scale from zero. The line uses a padded range containing
  the neutral 100-point guide, with a minimum span of 40 index points so tiny
  changes are not magnified. This changes the drawing scale, not the index.
  Missing recorded values remain gaps and estimates never replace the recorded
  endpoint. [Exercise progression](run-analysis.md) owns normalization,
  component selection, missing-data rules, and projection meaning.
- **Weight (bottom 49px band):** The first line shows the latest weigh-in, the
  signed 30-day trend delta (colored green when moving toward the openScale goal
  weight, red when moving away), and measurement age (caution yellow when >3
  days ago, danger red when >5 days ago, or `Stale`). The second
  line shows the step change and previous weigh-in date on the left and the
  target weight (`→ 183 lb`) on the right. Underneath, a 12-weigh-in trajectory
  sparkline plots shaded segment areas and curve segments colored by direction
  (green when weight decreased, red when it increased) above a grounded
  baseline against the dashed 30-day average baseline, ending with a matching
  endpoint marker flush with the adjacent panels' bottom rail. The [phone data source](workout-data-source.md#weight-backups-from-openscale)
  describes how openScale backups are read. An unreadable or incomplete upload
  keeps the last successful weight summary and marks it `Stale`; without a
  successful reading, the section shows an explanatory placeholder.

Weather forecasts come from Open-Meteo. Air-quality data from the Copernicus
Atmosphere Monitoring Service (CAMS) through Open-Meteo remains in the cache
for run guidance. The fetcher keeps the last successful result when a refresh
fails; the thermometer is dimmed and marked `Stale`. Partial responses missing
valid current weather or air-quality fields are treated as failed refreshes.

## Thermometer

`conky/thermometer-component.lua` implements the design-guide weather summary in
a transparent 120px-wide, 124px-high window. A 92px thermometer sits beside a
16px Lucide weather glyph above detail rows: sunrise and sunset, plus dynamic
notable conditions for UV index, rain chance, air quality, and wind speed.
Detail rows use 12px glyphs and 11px IBM Plex Mono text. Sun times use 12-hour
time with AM/PM, such as `6:30 AM` and `7:00 PM`. There are no persistent
temperature numbers, ticks, average markers, or enclosing panel. The shipped
overlay uses half-size graphics and spacing, with minimum text and detail-glyph
sizes for readability.

The component measures the visible detail rows and fits their row pitch and the
gaps between rows and the weather glyph into the window's bounded bottom-row
band. Sparse lists stay centered in that band; crowded lists tighten the pitch
and glyph gap without shrinking the 11px detail text or 12px detail glyphs, so
all six readings and the `Stale` label remain inside the window. The weather
glyph centers over the full detail group. Its default placement is
`right-icon-above`; alternatives are `left-icon-above`, `right-icon-below`,
`left-icon-below`, `stack-above`, and `stack-below`. Side placements center the
whole information stack against the thermometer; vertical placements share a
center axis. Glyph sizes accept 16–64px before scaling. The independent boolean
options `show_sun_times`, `show_uv_index`, `show_rain_chance`, `show_air_quality`,
and `show_wind_speed` default to `true`; hiding rows removes their space and
recenters the remaining content. Detail rows omit negligible readings:
0% rain, UV under 1.0, AQI 50 or below (good air), and wind under 12 km/h (8 mph)
are hidden so only notable conditions take up space. Displayed detail text and
glyphs use semantic colors:
- **UV Index:** muted for low readings (1.0–2.9), caution (yellow) for moderate
  levels (≥3.0), and danger (red) for dangerous exposure (≥8.0).
- **Rain Chance:** muted for slight chances (1–49%), and caution (yellow) when
  rain is likely (≥50%).
- **Air Quality (AQI):** omitted when good (≤50), caution (yellow) for moderate
  air (51–100), and danger (red) for unhealthy air (>100).
- **Wind Speed:** omitted when calm or light (<12 km/h / <8 mph), caution (yellow)
  when strong (≥30 km/h / ≥20 mph), and danger (red) for severe wind (≥50 km/h /
  ≥30 mph).

The tube fill height compares the unrounded current Celsius reading with the
mean of the previous seven complete local days' daily mean temperatures,
excluding today. The [Open-Meteo forecast request](https://open-meteo.com/en/docs)
includes `past_days=7` and `temperature_2m_mean` for the same coordinates. The
comparison data stays in Celsius; unit conversion applies only to the other
cached weather and run-guidance fields.

| Difference from the seven-day mean | Fill |
| --- | --- |
| At or below −6°C | Bulb only |
| Above −6°C and below −2°C | Quarter tube |
| −2°C through +2°C | Half tube |
| Above +2°C and below +6°C | Three-quarter tube |
| At or above +6°C | Full tube |

Fill color is muted for bulb through half tube, and caution (yellow) for
three-quarter and full tube. When `thermometer.danger` is true, the tube and
bulb use danger (red) instead, and a red `triangle-alert` glyph replaces the
usual weather icon. Danger is derived from current conditions because Open-Meteo
does not provide an official alert feed: WMO thunderstorm codes `95`/`96`/`97`/`99`,
current temperature at or above `35°C`, or at or below `−15°C`.

The cache's `thermometer` object contains the current reading, seven dated
daily readings, condition, danger flag, local date, UTC offset, and today's
sunrise/sunset in local minutes. Missing, nonfinite, incomplete, or incorrectly
dated inputs show `Weather unavailable`; a partial week never becomes a
comparison against zero. After local midnight, yesterday's summary is
unavailable until refreshed. Sun events are selected by today's date because
the daily response includes historical events too. The renderer uses location
time on every draw, switching clear/cloudy Sun glyphs to Moon glyphs at sunset
and back at sunrise. Rain and snow use `CloudRain` and `Snowflake`. The passive
overlay has no hover controls.

Detail readings use the cache's top-level `uvIndex`,
`precipitationProbability`, `aqi`, `windSpeed`, and `windUnit` fields. UV uses
at most one decimal place, such as `UV 4.2`; rain chance rounds to a whole
percentage; air quality uses `AQI <value>`; and wind speed shows `<speed> <unit>`.
Non-notable, missing, or nonfinite readings are omitted to keep the detail group
clean and compact.

## Location

Location resolution uses the first configured option:

1. `WEATHER_LATITUDE` and `WEATHER_LONGITUDE` for the most accurate local result.
2. `WEATHER_LOCATION` for Open-Meteo city/postal-code geocoding.
3. Public-IP geolocation for a no-configuration, city-level approximation.

Public-IP location is inherently approximate. Set coordinates in `.env` if the detected city is wrong or conditions vary significantly across your area.

## Run score

The backend guidance weighs apparent temperature, AQI, rain probability, weather hazards, wind gusts, UV, and hot-weather humidity into a planning score and best-window forecast in the cache.

Set `WEATHER_OVERLAY_ENABLED=0` to disable both windows and their fetch loops.
Units, request timeout, refresh cadence, and the personal-metrics window's
position overrides are documented in [Configuration](configuration.md).

## Display

The 120×124px thermometer window is pinned 8px from the left and bottom monitor
edges. Its drawing clearance surrounds the visible bottom-row band. The
personal-metrics window (`188px` wide on standard displays, `132px` on narrow
displays) sits 8px to its right and uses the shared 112px bottom-row height,
matching the wide rate-limit panel and visible billing map. Its top moves down
12px from the thermometer window's top, keeping their visible content flush at
both edges. When Minecraft is enabled, both sit 24px above it. Repository and
standalone session lists reserve room above them and page their records when
needed.

All three components stay visible at the supported monitor sizes, including
1280×720. Training and weight retain their 62px and 49px heights, with 1px
between them to fit the shared row. Manually shortened windows
retain both static summaries, omitting the third training row and charts as
necessary. No metrics are paginated. Both windows use
`WEATHER_OVERLAY_ENABLED`; `WEATHER_GAP_X` and `WEATHER_GAP_Y` continue to move
only the personal-metrics window. Shared styling belongs to the
[Desktop design system](design-system.md).
