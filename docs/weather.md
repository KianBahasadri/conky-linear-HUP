# Weather and running overlay

The weather summary and the personal-metrics (running and weight) window sit
stacked at the bottom left of each monitor. The temperature is the largest number.
Below it a row of tiles, each a number over its unit, describes the latest session,
then the work index and the weight each have a chart; accent marks only the latest
weigh-in and the work index. With a vertical [contribution calendar](github.md) the two
charts sit side by side; with a horizontal one they stack at full width under larger
numbers.

- **Training:** the first row holds the latest distance, duration, running pace, heart
  rate, where a tilde marks partial coverage, and push-up/pull-up/sit-up
  repetitions, which lead when there was no distance. Below, bars show the distance of the last 12 sessions from zero. The accent
  line over them is the combined work index on its own scale of at least 40 points,
  its dashed end the forecast, and the number beside it the latest value over its change.
  Without an index the latest bar takes the accent instead.
  `Stale`, or an age of 10 days or more, appears in caution in place of the first unit.
  Laps and workout-time weather stay in the cache;
  [Exercise progression](run-analysis.md) owns the meaning of these values.
- **Weight:** the latest weigh-in beside its signed 30-day trend, in danger when
  moving away from the goal, and the openScale goal weight. The line follows the
  last 12 weigh-ins over a range of at least one unit. The age appears after
  3 days in caution and after 5 in danger. The
  [phone data source](workout-data-source.md#weight-backups-from-openscale)
  describes how openScale backups are read. An unreadable or incomplete upload
  keeps the last successful weight and marks it `Stale`; without a successful
  reading, the section shows an explanatory placeholder.

Weather forecasts come from Open-Meteo. Air-quality data from the Copernicus
Atmosphere Monitoring Service (CAMS) through Open-Meteo remains in the cache
for run guidance. The fetcher keeps the last successful result when a refresh
fails; the thermometer is dimmed and marked `Stale`. Partial responses missing
valid current weather or air-quality fields are treated as failed refreshes.

## Weather summary

`conky/thermometer-renderer.lua` draws the current temperature in Celsius at 60px
beside a comparison with the past week, a condition glyph, and up to two lines of
readings: UV index, rain chance, air quality, wind speed, and the next sunrise or
sunset. Sun times use 12-hour time with AM/PM and give way first when the readings
do not fit. Readings omit negligible values:
0% rain, UV under 1.0, AQI 50 or below (good air), and wind under 12 km/h (8 mph)
are hidden so only notable conditions take up space. Readings use semantic colors:
- **UV Index:** muted for low readings (1.0–2.9), caution (yellow) for moderate
  levels (≥3.0), and danger (red) for dangerous exposure (≥8.0).
- **Rain Chance:** muted for slight chances (1–49%), and caution (yellow) when
  rain is likely (≥50%).
- **Air Quality (AQI):** omitted when good (≤50), caution (yellow) for moderate
  air (51–100), and danger (red) for unhealthy air (>100).
- **Wind Speed:** omitted when calm or light (<12 km/h / <8 mph), caution (yellow)
  when strong (≥30 km/h / ≥20 mph), and danger (red) for severe wind (≥50 km/h /
  ≥30 mph).

The comparison sets the unrounded current Celsius reading with the
mean of the previous seven complete local days' daily mean temperatures,
excluding today. The [Open-Meteo forecast request](https://open-meteo.com/en/docs)
includes `past_days=7` and `temperature_2m_mean` for the same coordinates. The
comparison data stays in Celsius; unit conversion applies only to the other
cached weather and run-guidance fields.

| Difference from the seven-day mean | Text |
| --- | --- |
| At or below −6°C | Far below average |
| Above −6°C and below −2°C | Below average |
| −2°C through +2°C | Around average |
| Above +2°C and below +6°C | Above average |
| At or above +6°C | Far above average |

When `thermometer.danger` is true, the temperature uses danger and a red
`triangle-alert` glyph replaces the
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

The weather summary is 52px tall, with the personal-metrics window 8px below it and the
20px Minecraft panel 8px below that when it is enabled. All three span the left rail.
Together they fill the quota band beside a vertical calendar, or rise to the top of a
horizontal one; the charts take the height that is left.
Repository and standalone session lists reserve room above them.

All three components stay visible at the supported monitor sizes, including
1280×720. A window too short for the charts keeps both large numbers. No metrics
are paginated. Both windows use
`WEATHER_OVERLAY_ENABLED`; `WEATHER_GAP_X` and `WEATHER_GAP_Y` continue to move
only the personal-metrics window. Shared styling belongs to the
[Desktop design system](design-system.md).
