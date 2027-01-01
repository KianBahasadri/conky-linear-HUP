# GitHub contributions

The calendar shows daily contributions as 10px squares on a 12px grid, so every gap is
equal. Brightness encodes GitHub's 0–4 activity levels. `GITHUB_CALENDAR` picks its
direction, and the left stack changes with it:

- `vertical` (default): a strip down the right screen edge, as many recent weeks as fit
  between the resource dials and the spend map, up to a year. Weeks run top to bottom,
  the latest last. Weather, training, and weight stay inside the quota band, with the
  two charts side by side.
- `horizontal`: above the spend map, 25 weeks on wide monitors and 21 on smaller ones,
  running left to right. The left stack rises to the calendar's top, with the two
  charts stacked at full width.

The calendar has no title. On a stale cache, `Stale` takes the place of the oldest
weeks. Shared styling and placement are
described in the [Desktop design system](design-system.md).

## Data

- `scripts/fetch_github_contributions.py` writes `cache/github-contributions.json`.
- `GITHUB_USERNAME` selects the account (`GH_USERNAME` is also accepted).
  Without either, the fetcher tries `git config github.user` and the remote owner.
- With `GITHUB_TOKEN` or a logged-in `gh`, GraphQL supplies the requested
  history (default 401 days, capped at 730 via `GITHUB_HISTORY_DAYS`). Without
  authentication, the public HTML fallback is capped at 371 days / 53 weeks.
- The HTML scraper joins each cell with its matching tooltip to recover exact
  counts; the cell's level alone is not a count.
- A failed refresh retains the last successful calendar for the same username
  and marks it stale. Switching usernames never reuses another account's data.
- `GITHUB_OVERLAY_ENABLED=0` disables the overlay and its fetch loop. Auth and
  position overrides are listed in [Configuration](configuration.md#github-overlay).

## Earlier studies

The prior 3D projection is preserved in the [contribution skyline study](github-mockups/NOTES.md)
and [contribution city study](github-city-mockups/NOTES.md). The
[rail experiments](github-rail-blob-experiments.md) preserve the older poured-shape exploration.
These are historical studies rather than the current renderer.

## Troubleshooting

GitHub may already show the next UTC date while local time is on the previous
day, and contributions may take up to 24 hours to refresh. For missing commits,
check the repository's default branch and the commit email linked to the account.
