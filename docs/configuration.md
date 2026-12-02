# Configuration

Copy `.env.example` to `.env` and fill in the overlays you use.

Values already present in the process environment take precedence over `.env`,
so one-off overrides such as
`GIT_REFRESH_SECONDS=10 ./scripts/start_conky_overlays.sh` do not require
editing the file.

## Launcher lifecycle

| Variable | Purpose |
| --- | --- |
| `CONKY_LOG_MAX_BYTES` | Rotate a `cache/conky-*.log` at live startup once it reaches this size (default `5242880`, or 5 MiB) |
| `CONKY_LOG_ROTATIONS` | Number of older generations retained per rotated log (default `2`) |
| `CONKY_SKIP_GIT_HOOK_RELOAD` | Set to `1` to skip automatic live overlay reloads from `.githooks/` |

Empty position overrides use the coordinated [desktop layout](design-system.md).
The optional `*_GAP_X`/`*_GAP_Y` values below can deliberately move a panel
outside its assigned region.

## Linear overlay

| Variable | Purpose |
| --- | --- |
| `LINEAR_API_KEY` | Linear API key |
| `LINEAR_OVERLAY_ENABLED` | Set to `0` to disable |
| `LINEAR_TASK_STATES` | Issue states to include |
| `LINEAR_TASK_LIMIT` | Per-workflow-state query depth (default/effective max `25`) |
| `LINEAR_COMPETITION_TASK_LIMIT` | Competition-project query depth (default/effective max `25`) |
| `LINEAR_BACKLOG_DUE_SOON_LIMIT` | Backlog-due-soon query depth (default/effective max `25`) |
| `LINEAR_DONE_LOOKBACK_HOURS` | How long completed cards stay visible |
| `LINEAR_PRIMARY_MONITOR_INDEX` | Monitor index for primary placement |
| `PRIMARY_WAIT_SECONDS` | Startup wait before placing on the primary monitor |

## Rate limit panel

| Variable | Purpose |
| --- | --- |
| `RATE_LIMIT_PANEL_ENABLED` | Set to `0` to disable |
| `RATE_LIMIT_PANEL_GAP_Y` | Vertical gap from the bottom screen edge (empty uses coordinated layout) |
| `RATE_LIMIT_CHANGED_INTERVAL` | Short repoll delay while usage is active (default `60`) |
| `RATE_LIMIT_UNCHANGED_INTERVAL` | Long repoll delay after idle past the recent-change window (default `300`) |
| `RATE_LIMIT_RECENT_CHANGE_WINDOW` | Seconds after any usage change to keep using the short interval (default `600`) |
| `CLAUDE_PLAN_TYPE` | Default Claude plan label when not inferred |
| `CLAUDE_USAGE_LABEL` | Claude account label override |
| `CLAUDE_CREDENTIALS_PATH` | Force a single Claude credentials file |
| `CLAUDE_AUTH_PATH` | Alias for `CLAUDE_CREDENTIALS_PATH` |
| `CLAUDE_HOME` | Override the Claude config directory |
| `CLAUDE_USAGE_TTL` | Seconds to reuse a fresh Claude API cache entry |
| `CODEX_AUTH_PATH` | Force a single Codex auth file |
| `CODEX_HOME` | Override the Codex config directory |
| `CODEX_SQLITE_HOME` | Override Codex local state sqlite directory |
| `CODEX_AUTH_STORE_DIR` | Override the shared Codex auth store directory |
| `CODEX_USAGE_DEGENERATE_RETRIES` | Retries when Codex returns degenerate usage windows |
| `CODEX_LOCAL_RATE_LIMIT_MAX_AGE_SECONDS` | Max age for local Codex session rate-limit diagnostics |
| `CURSOR_AUTH_PATH` | Force a single Cursor auth file |
| `CURSOR_HOME` | Override the Cursor config directory |
| `CURSOR_AUTH_STORE_DIR` | Override the shared Cursor auth store directory |
| `GEMINI_ANTIGRAVITY_STATE_DIR` | Override Antigravity rotation state directory |
| `GEMINI_CODE_ASSIST_ENDPOINT` | Override the Antigravity API endpoint |
| `GEMINI_ANTIGRAVITY_CLI` | Override the `agy` executable |
| `GEMINI_AUTH_REFRESH_TIMEOUT_SECONDS` | Timeout for `agy` credential refresh |
| `GROK_AUTH_PATH` | Force a single Grok auth file |
| `GROK_HOME` | Override the Grok config directory |
| `GROK_CLI_CHAT_PROXY_BASE_URL` | Override the Grok billing API base URL |
| `OPENCODE_API_KEY` | Go API key; when unset, the active key in the OpenCode credential store is used |
| `OPENCODE_WORKSPACE_ID` | Workspace id sent as `x-opencode-org-id`; when unset, the signed-in workspace is used |
| `OPENCODE_USAGE_LABEL` | Label shown for the OpenCode workspace |
| `COMMAND_CODE_API_KEY` | Optional API key; when set, it overrides `~/.commandcode/auth.json` (same as the CLI) |
| `COMMAND_CODE_USAGE_LABEL` | Row label when using `COMMAND_CODE_API_KEY` |
| `COMMAND_CODE_HOME` | Override the Command Code config directory (`~/.commandcode`) |
| `COMMANDCODE_HOME` | Alias for `COMMAND_CODE_HOME` |
| `COMMAND_CODE_AUTH_PATH` | Force a single Command Code auth file |
| `COMMANDCODE_AUTH_PATH` | Alias for `COMMAND_CODE_AUTH_PATH` |
| `COMMANDCODE_API_URL` | Override the Command Code API base URL |
| `B2_APPLICATION_KEY_ID` | Backblaze B2 application key ID (unset with `B2_APPLICATION_KEY` to omit Backblaze) |
| `B2_APPLICATION_KEY` | Backblaze B2 application key (read-only access to the reports bucket) |
| `BACKBLAZE_USAGE_LABEL` | Row label shown for Backblaze B2 egress (default `egress`) |
| `BACKBLAZE_REPORTS_BUCKET` | Optional reports bucket name override; otherwise auto-discovers `b2-reports-*` / `b2-reports` |
| `BACKBLAZE_BILLING_CYCLE_DAY` | UTC day of month (`1`–`31`) when the B2 billing cycle resets (default `1`) |
| `BACKBLAZE_API_URL` | Optional override for the B2 `b2_authorize_account` endpoint |
| `BACKBLAZE_TIMEOUT_SECONDS` | Request timeout for B2 API and report CSV downloads (default `15`) |

Pioneer env vars (`PIONEER_API_KEY`, `PIONEER_USAGE_LABEL`, `PIONEER_MONTHLY_CREDIT_LIMIT`) were removed with the Pioneer rate-limit panel integration.

## Minecraft overlay

| Variable | Purpose |
| --- | --- |
| `MINECRAFT_SERVER` | Host and port as `host:port` |
| `MINECRAFT_SERVER_HOST` | Host when not using `MINECRAFT_SERVER` |
| `MINECRAFT_SERVER_PORT` | Port when not using `MINECRAFT_SERVER` |
| `MINECRAFT_SERVER_LABEL` | Panel label |
| `MINECRAFT_OVERLAY_ENABLED` | Set to `0` to disable |
| `MINECRAFT_GAP_X` | Horizontal gap from the left screen edge; empty follows the left rail |
| `MINECRAFT_GAP_Y` | Vertical gap from screen edge (empty uses coordinated layout) |
| `MINECRAFT_REFRESH_SECONDS` | Fetch interval |
| `MINECRAFT_STATUS_TIMEOUT_SECONDS` | TCP status probe timeout |
| `MINECRAFT_PROTOCOL_VERSION` | Protocol version for status negotiation |
| `MINECRAFT_LAST_SEEN_MAX_GAP_SECONDS` | Max gap between successful polls to keep last-player idle time (default `300`) |

## PebbleHost Minecraft stats

| Variable | Purpose |
| --- | --- |
| `PEBBLEHOST_API_KEY` | PebbleHost API key for resource stats and player names |
| `PEBBLEHOST_SERVER_ID` | Force a specific server when auto-matching fails |
| `PEBBLEHOST_API_TIMEOUT_SECONDS` | PebbleHost API timeout |

## GitHub overlay

| Variable | Purpose |
| --- | --- |
| `GITHUB_USERNAME` | GitHub account to render |
| `GH_USERNAME` | Alias for `GITHUB_USERNAME` |
| `GITHUB_TOKEN` | Optional auth for GraphQL `401`-day calendar; falls back to `gh` auth token |
| `GITHUB_HISTORY_DAYS` | Calendar window in days when authenticated (default `401`, max `730`) |
| `GITHUB_OVERLAY_ENABLED` | Set to `0` to disable |
| `GITHUB_GAP_X` | Left offset in px; empty follows the center column |
| `GITHUB_GAP_Y` | Bottom offset in px; empty sits above the AI usage region |
| `GITHUB_REFRESH_SECONDS` | Fetch interval |
| `GITHUB_TIMEOUT_SECONDS` | Request timeout |

The former `GITHUB_SKYLINE_HEIGHT`, `GITHUB_SKYLINE_MIN_HEIGHT`,
`GITHUB_LINEAR_CLEARANCE`, and `GITHUB_ROOF_CLEARANCE` settings belong to the
archived 3D city and are no longer used.

## Weather and running overlay

| Variable | Purpose |
| --- | --- |
| `WEATHER_OVERLAY_ENABLED` | Set to `0` to disable |
| `WEATHER_LATITUDE` | Exact latitude; must be paired with longitude |
| `WEATHER_LONGITUDE` | Exact longitude; must be paired with latitude |
| `WEATHER_LOCATION` | City or postal code to geocode when coordinates are unset |
| `WEATHER_LOCATION_LABEL` | Override the displayed location name |
| `WEATHER_UNITS` | `imperial`, `metric`, or `auto` (IP country only); defaults to `imperial` |
| `WEATHER_GAP_X` | Horizontal gap from the right screen edge (empty uses coordinated layout) |
| `WEATHER_GAP_Y` | Vertical gap from the bottom screen edge (empty uses coordinated layout) |
| `WEATHER_REFRESH_SECONDS` | Weather and air-quality refresh interval |
| `WEATHER_TIMEOUT_SECONDS` | Timeout for each provider request |
| `WORKOUTS_UNITS` | `metric` (default) or `imperial`; formats the training section's distances and paces |
| `WORKOUTS_DIR` | Phone-uploaded TCX directory; defaults to `cache/workouts/` |
| `WORKOUTS_REFRESH_SECONDS` | TCX refresh interval (default `20`); cached workout-time weather is backfilled with bounded requests |
| `WORKOUTS_WEATHER_ENABLED` | `1` (default) fetches historical weather context; `0` keeps workout calculations offline |
| `WORKOUTS_RESTING_HR` | Resting HR for the separate HR workload estimate; default `50` |
| `WORKOUTS_MAX_HR` | Maximal HR for the separate HR workload estimate; default `195`, must exceed resting HR |
| `WEIGHT_DIR` | openScale ZIP backup directory; defaults to `weight/` under `WORKOUTS_DIR` (or `cache/workouts/`) |
| `WEIGHT_USER_ID` | openScale user ID; optional when exactly one user has weight readings, required otherwise |
| `WEIGHT_REFRESH_SECONDS` | Local openScale backup re-scan interval; see [Caches](caches.md#fetch-intervals) for the default |

Location resolution prefers exact coordinates, then `WEATHER_LOCATION`, then an approximate public-IP location. Exact coordinates are recommended for local conditions.

Phone uploads are described in [Workout data source](workout-data-source.md).
Displayed training and weight metrics belong to the [weather and running overlay](weather.md).

## System resource monitor

| Variable | Purpose |
| --- | --- |
| `RESOURCE_MONITOR_OVERLAY_ENABLED` | Set to `0` to disable |
| `RESOURCE_MONITOR_GAP_X` | Horizontal gap from the right screen edge |
| `RESOURCE_MONITOR_GAP_Y` | Optional vertical gap override; when unset, follows Linear’s per-monitor `gap_y` so panels align |
| `RESOURCE_HISTORY_SAMPLES` | Samples retained per history trace; defaults to `90` |
| `RESOURCE_NETWORK_MAX_MBPS` | Optional fallback or ceiling override for network plots in MB/s; defaults to `12.5` when no weekly history exists |
| `RESOURCE_DISK_MAX_MBPS` | Fixed ceiling for both disk read/write gauges in MB/s; defaults to `500` |
| `RESOURCE_PEAK_DECAY_RATE` | Optional peak hold decay rate as a fraction (or percent) of channel maximum per second; defaults to `0.0005` (0.05%/s, slowed 100× from the design guide's 5%/s baseline) |

CPU, memory, network in, and network out share the first row. Each GPU gets its
own labeled gauge, followed by disk read and disk write. On the Intel UHD / RTX
4060 machine, the second row is Intel, NVIDIA, disk read, and disk write,
aligned to the same four-column grid. GPU order follows PCI addresses; readings,
history, and peaks remain separate for each device.
Dials are at most 68px across in a compact right-aligned 4×2 grid inside a
176px-tall region at the top right. Each is
a compact 270° arc gauge with its symbol in the upper dome, centered numeral and
unit at the midline, and a 2px square-capped peak hold tick indicator decaying back down slowly when readings fall. CPU, memory, and GPU are fixed at 0–100%.
The network dials use the highest recorded usage on the active network in the last week
(`cache/resource-net-peaks.tsv`) as the scale ceiling. A reading above its plot maximum
keeps its real number and is clipped only in the gauge fill. Utilization at or above 80% turns the
active fill and number caution, and 95% turns them danger. When readings rise, the peak tick indicator is immediately pushed up; when readings fall, it decays back down slowly at 0.05% of channel maximum per second (slowed 100× from the design guide's 5%/s baseline; configurable via `RESOURCE_PEAK_DECAY_RATE`), with the active fill arc path terminating under the tick line so its rounded cap hides beneath it.

`scripts/sample_gpu_usage.py` discovers GPUs through DRM and publishes one
shared snapshot for all monitors at the [resource monitor's update interval](caches.md#fetch-intervals).
NVIDIA utilization comes from
`nvidia-smi`, matched by PCI address, with a one-second query timeout. Intel
uses the busiest engine's elapsed busy time across readable DRM client handles
in `/proc/*/fdinfo`. Shared handles are deduplicated by device and client ID;
new clients need two samples, engine groups are normalized by capacity, and
temporarily regressing counters retain their previous high value until they
catch up. See the [kernel's DRM usage counter specification](https://docs.kernel.org/gpu/drm-usage-stats.html).
Intel readings cover accessible desktop processes; protected processes owned
by other users are not included. No privileged service or permission change
is required. Missing or unsupported readings show an em dash; NVIDIA query
failures leave Intel sampling available.

Disk rates sum read/write byte deltas from whole disks in
`/proc/diskstats` that have a backing device in `/sys/block`; partitions and
virtual devices such as encrypted mappings are excluded to avoid double counting.
New or reset devices wait for a fresh pair of samples. Reads use an arrow out
of the drive; writes use an arrow into it. Both share the configured fixed
ceiling and 80%/95% bands, which represent throughput relative to that scale,
not the drive's busy-time percentage. Rates use B/s, KB/s, MB/s, or GB/s with
1024-based units and compact precision to fit the smaller dials.

Positions come from elapsed time rather than sample index, so a delivery gap
longer than 1.5 update intervals breaks the trace instead of being bridged.
Until two samples exist, CPU, Intel GPU, network, and disk rates show an em dash with no unit rather
than an invented zero. GPU and disk availability are independent of the network.
Each monitor retains its own samples for the active
Conky session.

Load average, the interface name, and uptime are no longer drawn. The design
guide keeps that source identity out of the component and allows no text under
the plots, and a passive window has no accessible name to hold it.

## Billing forecast panel

| Variable | Purpose |
| --- | --- |
| `BILLING_OVERLAY_ENABLED` | Set to `0` to disable |
| `BILLING_GAP_X` | Optional right-edge gap; empty follows the right rail |
| `BILLING_GAP_Y` | Optional top offset; empty sits below system resources |
| `BILLING_REFRESH_SECONDS` | Provider refresh interval (default `900`) |
| `BILLING_TIMEOUT_SECONDS` | Per-provider command/request timeout (default `30`) |
| `BILLING_AWS_ENABLED` | Set to `1` to plot month-to-date AWS spend against the live monthly COST budget |
| `BILLING_AWS_ACCESS_KEY_ID` | Access key for the Terraform-provisioned billing-read IAM user |
| `BILLING_AWS_SECRET_ACCESS_KEY` | Secret for that access key; takes precedence over a profile |
| `BILLING_AWS_PROFILE` | Optional AWS profile when no access key is set; otherwise the default boto3 chain applies |
| `BILLING_AWS_BUDGET_NAME` | Optional budget name when more than one monthly COST budget exists |
| `BILLING_AWS_CACHE_TTL_SECONDS` | Optional AWS Budgets query cache TTL in seconds (default `86400`, daily refresh) |
| `BILLING_AZURE_ENABLED` | Set to `1` to plot this month's Azure credit spend against the live starting balance |
| `BILLING_AZURE_SUBSCRIPTION_ID` | Optional subscription for month-to-date spend; otherwise the Azure CLI active subscription is used |
| `BILLING_AZURE_API_VERSION` | Cost Management API version override (default `2025-03-01`) |
| `OPENROUTER_API_KEY` | OpenRouter management key for live credits and trailing usage |
| `TINFOIL_ADMIN_KEY` | Tinfoil unscoped admin key for live credits and month-to-date usage; create it under Dashboard → Admin Keys for the personal account or organization to track |
| `BILLING_GITHUB_ACTIONS_ENABLED` | Set to `1` to plot the authenticated `gh` user's private-repository standard-runner minutes against the plan allowance; the token needs `user` scope |
| `BILLING_BLACKSMITH_ENABLED` | Set to `1` to plot Blacksmith x64 2vCPU minutes against the advertised 3,000-minute free allowance |
| `BILLING_BLACKSMITH_ORG` | Optional GitHub org login passed to `blacksmith usage --org`; otherwise the CLI's current org is used |
| `BILLING_FORECAST_HALF_LIFE_DAYS` | Weighted forecast half-life in days (default `2`); larger = slower, more like simple pace |
| `BILLING_FORECAST_DECAY` | Optional direct per-day decay `0 < x < 1`; when set, overrides `BILLING_FORECAST_HALF_LIFE_DAYS` |

Only configured providers are fetched. AWS uses boto3 with the IAM user from
`scripts/apply_aws_billing_iam.sh`; Azure uses the authenticated Azure CLI;
OpenRouter and Tinfoil use their billing APIs; GitHub Actions uses the official API
through `gh`; Blacksmith uses the authenticated `blacksmith` CLI. Live usage,
balances, and ceilings do not have environment-variable overrides. See
[Billing forecast panel](billing.md) for the normalization and forecast semantics.

## Git status overlay

| Variable | Purpose |
| --- | --- |
| `GIT_OVERLAY_ENABLED` | Set to `0` to disable |
| `GIT_REPO_PATHS` | Optional pin list always merged into the fleet (before blacklist) |
| `GIT_REPO_BLACKLIST` | Basename or path excludes (applied to pin + scan) |
| `GIT_SCAN_ROOT` | Directory to scan for git repos (default `$HOME`) |
| `GIT_SCAN_DAYS` | Keep scanned repos with a commit in the last N days (default `14`) |
| `GIT_SCAN_MAX_DEPTH` | Max walk depth under the scan root (default `3`) |
| `GIT_SCAN_TTL_SECONDS` | Discovery cache TTL (default `300`) |
| `GIT_GAP_X` | Horizontal gap from the left screen edge; empty uses coordinated placement |
| `GIT_GAP_Y` | Vertical gap from the top screen edge; empty aligns with Tasks |
| `GIT_REFRESH_SECONDS` | Fetch interval (default `30`) |
| `GIT_TIMEOUT_SECONDS` | Per-repo git command timeout (default `2`) |
| `GIT_MAX_REPOS` | Max rows after severity / last-modified sort (empty uses coordinated layout) |
| `GIT_HIDE_CLEAN` | `1` hides clean repos |
| `GIT_INCLUDE_STASH` | `0` skips stash list |
| `GIT_DEFAULT_BRANCHES` | Default branch names for [settled-row labels](git.md#reading-the-panel) |
| `GIT_ACTIONS_ENABLED` | `0` disables the per-row GitHub Actions status |
| `GIT_ACTIONS_TTL_SECONDS` | Cache TTL for completed Actions states (default `180`) |
| `GIT_ACTIONS_RUNNING_TTL_SECONDS` | Cache TTL while a workflow is running (default `20`) |
| `GIT_ACTIONS_EMPTY_TTL_SECONDS` | Cache TTL when a GitHub repo has no recent runs (default `300`) |
| `GIT_ACTIONS_TIMEOUT_SECONDS` | `gh run list` timeout (falls back to `GITHUB_TIMEOUT_SECONDS`) |

See [Git status overlay](git.md) for layout, severity rules, and overflow.

## Sessions overlay

| Variable | Purpose |
| --- | --- |
| `SESSIONS_OVERLAY_ENABLED` | Set to `0` to disable session presence and its fetch loop |
| `SESSIONS_GAP_X` | Standalone sessions left offset when Git is disabled; empty follows the left rail |
| `SESSIONS_GAP_Y` | Standalone sessions bottom offset when Git is disabled; empty pins above Minecraft |
| `SESSIONS_REFRESH_SECONDS` | Fetch interval (default `20`) |
| `SESSIONS_CODEVIEW_REPO_PATHS` | Optional colon/comma/newline-separated codeview repo roots pinned ahead of fleet discovery |
| `SESSIONS_CODEVIEW_SCAN_ROOT` | Root for the shallow fallback codeview scan (default `$HOME`) |

See [Sessions overlay](sessions.md) for the login-to-session join and what each element means.
