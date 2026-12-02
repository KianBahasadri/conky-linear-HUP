# Caches

## Data files

- `cache/linear-cards.json`: Linear cards consumed by the Cairo renderer. A failed fetch keeps the last successful cards and sets `stale` / `error` instead of blanking the overlay.
- `cache/codex-usage.json`: full Codex account/window usage for inspection.
- `cache/codex-usage-render.tsv`: renderer-friendly Codex usage consumed by the Cairo renderer.
- `cache/claude-usage.json`: normalized Claude Code account/window usage for inspection.
- `cache/claude-usage-render.tsv`: renderer-friendly Claude Code usage consumed by the Cairo renderer.
- `cache/claude-usage-cache-*.json`: per-account Claude API quota-check cache.
- `cache/cursor-usage.json`: normalized Cursor account/monthly usage for inspection.
- `cache/cursor-usage-render.tsv`: renderer-friendly Cursor usage consumed by the Cairo renderer.
- `cache/gemini-usage.json`: normalized Gemini Antigravity account/model usage for inspection.
- `cache/gemini-usage-render.tsv`: renderer-friendly Gemini usage consumed by the Cairo renderer.
- `cache/gemini-usage-cache-*.json`: last successful Gemini usage per Antigravity profile.
- `cache/grok-usage.json`: normalized Grok Build account/monthly usage for inspection.
- `cache/grok-usage-render.tsv`: renderer-friendly Grok usage consumed by the Cairo renderer.
- `cache/grok-usage-cache-*.json`: last successful Grok usage per account.
- `cache/opencode-usage.json`: normalized OpenCode Go account/window usage for inspection.
- `cache/opencode-usage-render.tsv`: renderer-friendly OpenCode Go usage consumed by the Cairo renderer.
- `cache/opencode-usage-cache.json`: last successful OpenCode Go usage meters for one workspace, used when the usage request fails.
- `cache/commandcode-usage.json`: normalized Command Code account/window usage for inspection.
- `cache/commandcode-usage-render.tsv`: renderer-friendly Command Code usage consumed by the Cairo renderer.
- `cache/commandcode-usage-cache-*.json`: last successful Command Code usage per account.
- `cache/backblaze-usage.json`: normalized Backblaze B2 billing-period egress usage, derived free allowance, favored bytes, and summary metadata.
- `cache/backblaze-usage-render.tsv`: renderer-friendly Backblaze B2 egress usage consumed by the Cairo renderer.
- `cache/backblaze-usage-cache.json`: per-report parsed CSV cache and last successful billing-period snapshot for stale fallback.
- `cache/rate-limit-usage-history.tsv`: latest pre-05:00 usage sample and the latest later sample for each rate-limit window. The panel uses it to mute fill from before local 05:00. See [Rate limit panel](rate-limit-panel.md).
- `cache/*-usage-render.tsv.fingerprint`: SHA-256 of the meaningful usage state from the matching render TSV, used by the adaptive rate-limit fetch loops to detect usage changes.
- `cache/*-usage-render.tsv.last_change`: Unix epoch of the last fingerprint change for that fetcher; keeps the short poll interval active for `RATE_LIMIT_RECENT_CHANGE_WINDOW` seconds after any change.
- `cache/minecraft-status.json`: Minecraft Java server status consumed by the Cairo renderer. Includes `lastPlayerSeenAt` / `lastPlayerSeenAtEpoch` and `lastSuccessfulAt` / `lastSuccessfulAtEpoch` for empty-server idle display; last-seen is only trusted across continuous successful polls.
- `cache/github-contributions.json`: GitHub contribution days consumed by the Cairo renderer. Each entry carries the `level` (0-4) that GitHub puts on the cell and the real `count` scraped from its tooltip; the skyline extrudes the count.
- `cache/sessions.json`: inbound logins joined to tmux sessions, consumed by the Cairo renderer. Device names and OS strings come from `tailscale status`; no tailnet account identity is stored.
- `cache/weather-status.json`: normalized weather, air quality, and running guidance consumed by the Cairo renderer.
- `cache/workouts-status.json`: run summaries from the TCX files in `cache/workouts/` (uploaded from the phone; see [Workout data source](workout-data-source.md)), consumed by the weather panel's training section. It holds:
  - the last run's totals, walk-excluded pace, inferred lap count, and recorded reps;
  - separate performance assessments and seven-/28-day volume, HR, and session-RPE workload;
  - prior-weight and historical weather context with quality flags;
  - static `training*` text fields, including circuit/session duration,
    workout-time weather formatting and HR-coverage flags; the last 14 runs' separate running-metre
    and push/pull/sit totals (`volume*` fields), with gap flags for the work curves;
  - absolute/percentage changes for each quantity against the immediately
    preceding run, plus its date. Missing comparisons remain null;
  - `combinedWork`: the normalized workload index, component references, observed
    change, and separately identified future projections; recent rows carry
    recorded `combinedWorkIndex` values and break flags.
    Paging and the former pace-curve/baseline fields are no longer emitted.

  Run counts exclude rides and untyped workouts without running; workload
  bookkeeping includes all sports. See [Exercise progression](run-analysis.md).
  Heart rate and cadence are per-workout optionals.
- `cache/workouts-analysis.json`: per-file parse and gait analysis keyed by file size, modification time, format version, and HR calibration settings. Failed replacement uploads retain a flagged last good summary. Deleting it costs a full re-analysis.
- `cache/workout-context.json`: selected weight history and validated monthly historical-weather tiles, with provider/retry metadata; this is independent of per-file gait analysis. It is serialized as compact JSON only when cache data changes, including repairs and retry metadata. Derived ages and due retries still run on every workout poll.
- `cache/workout-context.validated.json`: validation version and file identity for the last validated context cache. Unchanged files skip repeated validation of every hourly tile; replacement, size, nanosecond modification/change times, or schema changes force validation again. Removing the marker safely causes revalidation.
- `cache/weight-history.json` and `cache/weight-history.lock`: successful openScale readings shared by the weight and workout fetchers under an advisory lock. The key includes selected backup path, device/inode, size, nanosecond modification/change times, user selection, and parser version. Failed replacements do not overwrite the last good readings. Display dates and ages are rebuilt from the cached readings.
- `cache/workouts-fetch.lock`: advisory lock preventing concurrent workout refreshes from overwriting one another.
- `cache/weight-status.json`: the selected openScale user's latest weight, measurement dates, and change from the preceding reading, consumed by the weather panel. See [Weight backups](workout-data-source.md#weight-backups-from-openscale) for parsing.
- `cache/git-status.json`: local git fleet status consumed by the Cairo renderer. Each repo may include `actions` (`run` / `fail` / `ok` / empty) for the name-line pip.
- `cache/git-repo-discovery.json`: auto-discovered home repos with recent commits (TTL `GIT_SCAN_TTL_SECONDS`).
- `cache/git-actions-cache.json`: per-path GitHub Actions pip state from `gh run list`; running TTL `GIT_ACTIONS_RUNNING_TTL_SECONDS`, completed TTL `GIT_ACTIONS_TTL_SECONDS`.
- `cache/resource-net-peaks.tsv`: hourly max IN/OUT byte rates from the resource monitor; retained for 7 days and used as the NET sparkline scale.
- `cache/gpu-usage.tsv`: a single shared GPU snapshot for every monitor, atomically published by the launcher's persistent `sample_gpu_usage.py --watch` process. It carries monotonic sample time, per-device readings and DRM engine counters, wall-clock observation time, and a producer identity. Readers reuse duplicate snapshots, establish a new counter baseline after producer changes, and mark samples older than ten seconds unavailable while keeping known device labels. Probe errors are explicit unavailable snapshots. The launcher owns and stops the producer through `cache/gpu-fetch-loop.pid`.
- `cache/billing-usage.json`: full billing observations, normalized pressures, forecast details, data sources, and per-provider errors.
- `cache/billing-usage-render.tsv`: compact affine-map input consumed by the Lua renderer; it contains no credentials.
- `cache/billing-history.json`: dated observations for every billing provider. Each successful collect upserts that day's pressure (the affine map's past trail). OpenRouter samples also keep total-usage / balance for the burn-rate fallback. Retained from the earlier of month-start and 30 days ago.
- `cache/billing-aws-cache.json`: last successful AWS Budgets (or CloudWatch billing fallback) response; daily cache (TTL `BILLING_AWS_CACHE_TTL_SECONDS`, default `86400s`).
- `cache/billing-azure-cache.json`: subscription-scoped retry timestamp for the Azure daily Cost Management throttle cooldown; Usage Details remains live while the cooldown is active.

## Logs

- `cache/conky-linear.log`: Linear fetch, launcher, and Linear Conky output.
- `cache/conky-rate-limit-panel.log`: rate limit panel fetch loops and Conky output.
- `cache/conky-minecraft.log`: Minecraft fetch, launcher, and Minecraft Conky output.
- `cache/conky-github.log`: GitHub fetch, launcher, and GitHub Conky output.
- `cache/conky-weather.log`: weather fetch, launcher, and weather Conky output.
- `cache/conky-weight.log`: openScale backup-reader diagnostics.
- `cache/conky-workouts.log`: workout summary fetch output.
- `cache/conky-billing.log`: billing provider fetches, launcher placement, fallback notices, and billing Conky output.
- `cache/conky-git.log`: git status fetch, launcher, and git Conky output.
- `cache/conky-sessions.log`: session scans, launcher placement, and sessions Conky output.
- `cache/conky-resource-monitor.log`: resource Conky output and shared GPU sampler diagnostics.

On a live launcher start, any `cache/conky-*.log` at or above the configured
size threshold is rotated before new writers start. An oversized log retains
only a bounded, line-aligned tail, installed through a same-directory temporary
file. Older numbered generations are shifted and only the configured count is
retained. A `--generate-only` run appends launcher diagnostics but does not
rotate logs or disturb their numbered generations. The threshold and retention
settings are in [Configuration](configuration.md#launcher-lifecycle).

## Fetch intervals

- Resource monitor: redraws and samples local CPU, memory, network, and disk counters every `1s`. The shared GPU producer also samples every `1s`, once for the suite regardless of monitor count. The launcher retries an exited producer after `5s`.
- Linear: `60s`
- Codex, Claude, Cursor, Gemini, Grok, OpenCode, Command Code, Backblaze: adaptive — `RATE_LIMIT_CHANGED_INTERVAL` (default `60s`) while any usage change has been seen in the last `RATE_LIMIT_RECENT_CHANGE_WINDOW` (default `600s`), otherwise `RATE_LIMIT_UNCHANGED_INTERVAL` (default `300s`). Claude also keeps a per-account API cache.
- OpenCode: the last usage response is retained as a stale fallback when the latest request fails
- Backblaze: parsed daily CSVs are cached by file identity; the last billing-period snapshot is retained as a stale fallback when a poll fails
- Command Code: last successful usage is retained as a stale fallback when the latest request fails
- Minecraft: `60s`
- GitHub: `1800s`
- Weather and air quality: `600s`
- Workouts: `20s` (override with `WORKOUTS_REFRESH_SECONDS`); local parse of new or changed TCX files, with historical weather context
  fetched through the bounded cache described in [Exercise progression](run-analysis.md)
- Weight: `20s` (override with `WEIGHT_REFRESH_SECONDS`); local openScale ZIP parse, no network
- Billing: `900s` (override with `BILLING_REFRESH_SECONDS`); AWS Budgets is cached daily (`86400s` / `BILLING_AWS_CACHE_TTL_SECONDS`) to match AWS's billing refresh cadence without Cost Explorer fees
- Sessions: `20s` (override with `SESSIONS_REFRESH_SECONDS`)
- Git status: `30s` (override with `GIT_REFRESH_SECONDS`)
- Git Actions pips: on the git fetch; cache `20s` while running, `180s` when completed, `300s` when empty
