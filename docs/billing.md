# Billing forecast panel

Every provider shares one budget map in the bottom right, with time running
left to right and usage increasing from the near bottom edge toward the far
edge. It uses the design guide catalog's dynamic projection defaults: 20%
overage tilt, 0% baseline bar compression, and 80% overage severity.
`compressNonOverage` and `dynamicCamera` remain off. Shared appearance and
layout are owned by the [Desktop design system](design-system.md).

The plane is rectangular when every value fits within 100%. Above that limit,
the fitted maximum drives perspective tilt and compression of the upper
overage intervals, following the guide's `budget-map-plot.js` mapping. Usage
through 100% remains linear before perspective projection, and the visible
base stays at zero. Marker clearance is 8px below 480px window width and 16px
otherwise; the compact dimensions are described under placement below.

## Reading the map

- The shared coordinate is percentage of each provider's own limit, never a sum
  of unrelated dollars, minutes, and balances.
- The scale starts at zero with a 100% maximum when all values fit. Overruns
  expand the maximum to the largest supplied percentage without rounding up,
  adding extra headroom, or clamping at 200%, keeping overruns visible past
  the 100% limit on the period-end edge.
- A solid cyan trail with sample dots is real stored daily observations, ending
  at the current marker at today's position. Missing history days break the
  trail instead of being interpolated, and a single stored day stays a point.
- The current marker is the provider's own vector mark, with no vertical line
  connecting the markers. Logos sharing exactly the same current value sit
  side by side around that point, bounded by the window; their observations
  and forecast paths retain the exact data coordinates.
  For forecasts reaching at least 50% usage by
  month-end, a dashed violet connector runs from it toward
  the month-end edge, turning red only where it passes 100%. Trajectories that
  fall under 50% usage by the end of the month omit the predicted line.
- The forecast endpoint's shape is its severity: a small solid circle (radius
  3.5px) for forecasts at or below the warning threshold (75%), a 2px-radius
  square (7×7px) for near-limit forecasts, and a sharp square for a projected
  overrun, with no hollow center.
- The dark cockpit treatment keeps a known forecast at or below 100% at 45%
  opacity unless current usage already exceeds the limit. This applies to the
  entire provider group, including its trail, dots, logo, and endpoint. Overruns
  and missing forecasts retain full opacity; stale data multiplies the resting
  opacity by 60%. This is a passive overlay, so there is no hover highlight.
- The reference area remains subdued: the 100% boundary uses the danger color
  at 40% opacity, and the overrun fill uses the 14% danger tint at 35% opacity
  (4.9% effective alpha). Actual overrun segments and their sharp endpoints keep
  full emphasis.
- Gridlines every 25 points up through the third red bar (300%, with intermediate
  25% ticks omitted above 300%), and the 100% boundary and each subsequent 100%
  overage marker repeating the 1.5px danger stroke at 40% opacity, are the map's
  only reference marks. It carries no text.
- With no providers at all, an explicit `Unavailable` callout replaces the map.

The earlier affine diamond and Cairo design sources are preserved in the
[billing design archive](billing-mockups/README.md). The design guide's own
budget map registers this repository's provider marks; `conky/provider-marks.lua`
holds the same vectors.

AWS is normalized against its live monthly COST budget. The component never
adds provider dollar values together. Current pressure is month-to-date spend
divided by that budget. The forecast uses a weighted daily pace so more recent
days pull harder, with simple calendar pace as fallback when history is short:

```text
forecast spend = current spend + weighted_daily_rate × days remaining
weighted_daily_rate = weighted average of per-day deltas (decay ≈ 6-day half-life)
fallback when not enough history: current spend × days in month ÷ current day
```

Tune with `BILLING_FORECAST_HALF_LIFE_DAYS` (default `2`) or `BILLING_FORECAST_DECAY`
(`0 < decay < 1`, half-life wins when set).

The AWS ceiling is `BudgetLimit` from the Budgets API. The Billing
console's default budget, which only excludes Credit and Refund record types,
still counts as account-wide. If more than one such budget exists, the
smallest USD limit is used. A CloudWatch `AWS/Billing` `EstimatedCharges`
alarm in `us-east-1` is the fallback when no monthly COST budget exists.
Azure's ceiling is the live credit balance at the start of the month. None of
those ceilings are configured in `.env`.

## Observation history

Every successful collect stores that day's observation for every live
provider. The solid observed trail is that series growing over time: one sample
per provider per local calendar date, overwritten by later fetches on the
same day. The charts plot stored days in the current month that are before
today. It does not invent missing days, interpolate across gaps, or write a
sample when a refresh failed and the previous value is only being retained as
stale.

The trail therefore starts at the earliest stored day, not at the month
origin. A provider holding one stored day draws one short segment into its
current observation, not a full-month line to the origin.

This is independent of whether a provider exposes a daily API. AWS and
GitHub Actions therefore gain a trail only on days the fetcher actually
ran. Azure still seeds the same store from Cost Management daily rows when
those are available, Blacksmith seeds it from `blacksmith usage` daily totals,
and Tinfoil backfills completed days from its usage API, and OpenRouter
backfills daily month-to-date totals from its analytics API, so those trails
can be complete even if the overlay was not running on those days.
The observation store also keeps OpenRouter's dated `totalUsageUsd` samples
for the local delta fallback when analytics is unavailable.

Do not drop this store in favor of “current point plus forecast only.” The
intention is that history accumulates from collection and is what draws the
historical line.

## OpenRouter

OpenRouter plots calendar month-to-date spend against this month's spend limit,
starting from zero at the beginning of each month (UTC calendar month, matching
OpenRouter's monthly budget reset):

1. The credits API supplies total credits and total usage; their difference is
   today's remaining balance (kept as a diagnostic and credit-pool fallback).
2. The analytics API supplies daily usage rows from the 1st of the month
   through today. Their sum is month-to-date spend, and their cumulative totals
   populate the historical trail on the map.
3. The monthly spend limit comes from `/api/v1/key`'s
   `workspace_default_member` monthly budget (or non-`key_limit`
   `effective_budget` with `reset_interval: "monthly"`). Single-key limits
   are ignored. If no monthly budget is configured, the fetcher falls back to
   the month-start credit pool (`balance + spent`), matching Azure and Tinfoil.
4. Current pressure is month-to-date spend divided by that monthly limit, and
   the EOM forecast uses the same weighted daily pace (or linear month pace)
   helper as AWS and Azure.

If the analytics endpoint is unavailable, the fetcher derives month-to-date
spend from its own dated `totalUsageUsd` observations (using the latest sample
before the 1st as baseline, or the earliest earlier sample this month). It
does not invent history: until a prior sample exists, OpenRouter renders at
zero with no forecast line or endpoint marker. Top-ups do not distort this
fallback because it uses cumulative total usage, not changes in remaining
balance.

## Tinfoil

Tinfoil plots consumed credits against the month's available credit pool,
like Azure. The dashboard's `GET /api/billing/credits` supplies
`balance_dollars`, and the
[Admin API usage endpoint](https://docs.tinfoil.sh/admin/admin-api#get-usage-statistics)
with an explicit local-calendar month-start-to-now range supplies spend in
dollars. The 100% ceiling is remaining credit plus this month's spend; the
current point is that spend divided by the pool. Calendar month pace projects
total consumption through EOM against the same pool. Top-ups expand the pool.
For example, $1.09 spent with $3.91 remaining means about 22% consumed, even
if only 1% of the remaining balance is expected to be spent before EOM.

This credit-pool ceiling is independent of the optional usage limit in
Tinfoil's dashboard, which pauses requests per billing period. That settings
endpoint requires dashboard authentication and is not available to the admin
key; the map therefore does not claim to plot that limit. Successful fetches
store the actual consumption percentage each day.

The fetcher also backfills each completed local calendar day by querying
month-start-to-next-midnight usage. These cumulative dollar amounts are cached
in the shared observation store and normalized against the current credit pool,
so later top-ups keep the historical trail on the same scale. Only missing
days are fetched again. A failed backfill preserves completed samples and
retries the missing dates next time; it never fills a failed query with zero.
The current marker remains available when a backfill is incomplete. If either
the current credit or current usage fetch fails, the last successful provider
observation is retained as stale only within the current calendar month.

Authentication uses an unscoped personal or organization admin key for the
account to track; scoped keys cannot read billing usage. Setup is listed in
[Configuration](configuration.md#billing-forecast-panel).

## Azure

Azure is prepaid, but it is plotted as this month's consumption against the
credit pool the month started with, not as OpenRouter's remaining-balance
runway:

1. The authenticated Azure CLI reads the Microsoft Customer Agreement
   [credit balance](https://learn.microsoft.com/en-us/rest/api/consumption/credits/get) for the billing profile. `estimatedBalance` reflects
   live remaining credit after all pending eligible charges.
2. Calendar month-to-date spent `Y` is fetched directly from Cost Management
   (`timeframe: "MonthToDate"`, or Usage Details filtered to the calendar month
   if Cost Management is throttled). This avoids inflating current month spend
   with unbilled charges from the prior month when the billing profile's
   `invoiceDay` falls after the 1st (e.g. on the 9th).
3. The month's starting credit pool `X` is derived as remaining balance plus
   calendar month-to-date spend (`estimatedBalance + Y`). If Cost Management is
   unavailable, the fetcher falls back to the credit summary's pending charges.
4. The forecast uses current calendar pace of that spend through the common
   EOM, divided by the same starting pool.

The current point therefore sits at today's position at `Y / X`, and the hollow
square is the EOM landing against that same `X`. Remaining credit is kept
as a diagnostic, not as the plot's 100% ceiling.

Daily Cost Management rows (usage-detail `costInUSD` if that query is
throttled) are written into the shared observation store as cumulative
`Y_d / X` for each past day of the month, alongside today's collect. That
trail stays left of today's position; the dashed forecast is the prediction.
After a daily Cost Management throttle, the fetcher uses Usage Details for six
hours before retrying Cost Management; the cooldown is persisted per Azure
subscription, so frequent polls do not keep hammering the throttled endpoint.

When Azure data goes stale, its logo and cached forecast stay anchored to the
last recorded day and value. A red `Re-authenticate` badge appears to the right
of the logo, or to its left if the label would run past the window edge. A
successful refresh clears the badge and resumes plotting at today's position.

## GitHub Actions

GitHub Actions is an included-minutes allowance rather than a dollar cap. When
enabled, `GH` uses the plan reported for the account currently authenticated in
`gh`; GitHub Free supplies 2,000 minutes per month and GitHub Pro supplies
3,000. The current point is private-repository standard-runner minutes divided
by that allowance, and the landing projects the same live month pace through
the common EOM.

The detailed billing report does not identify whether a private-repository job
was free because it came from Dependabot or GitHub Pages. Those minutes are
therefore counted conservatively. Public-repository standard-runner minutes are
identified from live repository visibility and excluded, while larger runners
and storage are excluded from the minutes percentage because they have separate
billing rules. The JSON cache retains GitHub's reported net Actions charge as a
separate `currentPayableUsd` diagnostic.

## Blacksmith

Blacksmith tracks usage for the GitHub organization that the authenticated
`blacksmith` CLI is using. Enable it with `BILLING_BLACKSMITH_ENABLED`; do not
set a cap.

The fetcher reads Blacksmith's live spend alert limit (`email-alert-threshold`
API) using the authenticated CLI credentials. When an alert threshold is set,
Blacksmith plots dollar spend (`cost_usd` from `blacksmith usage`) as metered
usage against that threshold ceiling, with daily CLI cost totals seeding the
past observation trail. If no spend alert is configured, it falls back to
plotting x64 2vCPU minutes (`billable_minutes / 2`) against the advertised
3,000-minute free allowance.

Org login follows `BILLING_BLACKSMITH_ORG` when set, otherwise the CLI's
current installation. Auth is `blacksmith auth login`.

## Live sources

- AWS uses boto3. When an account-wide monthly COST budget exists, both
  month-to-date spend (`CalculatedSpend.ActualSpend`) and the 100% line
  (`BudgetLimit`) come from a single free AWS Budgets
  [`DescribeBudgets`](https://docs.aws.amazon.com/cost-management/latest/APIReference/API_budgets_DescribeBudgets.html)
  call — Cost Explorer (`ce:GetCostAndUsage`, `$0.01`/request) is not called.
  Without a budget, it falls back to a CloudWatch billing-alarm threshold and
  `AWS/Billing` `EstimatedCharges`. Enable it with `BILLING_AWS_ENABLED`; do
  not set a cap.
- Azure uses the authenticated Azure CLI. Starting and remaining credits
  come from the billing-profile [Consumption credits](https://learn.microsoft.com/en-us/rest/api/consumption/credits/get)
  `currentBalance` and `estimatedBalance`. Month-to-date spend is their
  difference, with [Cost Management](https://learn.microsoft.com/en-us/rest/api/cost-management/query/usage?view=rest-cost-management-2025-03-01)
  `ActualCost` / `PreTaxCost` as fallback (converted to USD when billed in
  another currency; usage-detail `costInUSD` if Cost Management is throttled).
- OpenRouter uses a management key for the [credits](https://openrouter.ai/docs/api/api-reference/credits/get-credits) and [analytics](https://openrouter.ai/docs/cookbook/administration/analytics-cost-control) endpoints.
- Tinfoil uses an admin key for its live credit balance and month-to-date usage,
  as described above.
- GitHub Actions uses the authenticated `gh` CLI to read the personal-account
  [billing usage report](https://docs.github.com/en/rest/billing/usage) and
  repository visibility. The token needs the `user` scope. Plan allowances and
  free public-repository behavior follow GitHub's
  [Actions billing rules](https://docs.github.com/en/billing/concepts/product-billing/github-actions).
- Blacksmith uses the authenticated `blacksmith` CLI `usage` command for the
  current GitHub organization. When an email alert threshold is configured,
  spend comes from that response and is normalized against that alert limit;
  otherwise the ceiling is the advertised 3,000 x64 2vCPU minutes. They are
  not configured in `.env`.

Current spend, current balance, burn rate, and forecasts are always fetched or
derived. They are never configured in `.env`. The complete setup variables are
listed in [Configuration](configuration.md#billing-forecast-panel).

## AWS credentials

The overlay polls every 15 minutes unattended, so it cannot depend on an
`aws login` / SSO session. Terraform creates IAM user
`conky-billing-reader` with no console password and an inline policy that
allows only `budgets:ViewBudget`, `cloudwatch:DescribeAlarms`, and
`cloudwatch:GetMetricStatistics`. `scripts/apply_aws_billing_iam.sh` uses your
existing AWS identity once to create that user, then writes
`BILLING_AWS_ACCESS_KEY_ID` and `BILLING_AWS_SECRET_ACCESS_KEY` into `.env`.
Those keys take precedence; `BILLING_AWS_PROFILE` or the default boto3
chain are fallbacks. boto3 comes from `uv sync`. Local Terraform state
holds the same secret; it is gitignored but is still sensitive local data.
`apply_aws_billing_iam.sh` uses a private process umask so new state and backup
files are `0600` from their first write, repairs existing state permissions
including on failed runs, and atomically replaces `.env` so an interruption
cannot truncate the rest of the configuration. Rotate by replacing
`aws_iam_access_key.billing_reader` and re-running the script. Budgets / CloudWatch SDK calls are not gated on
the Billing console's "Activate IAM Access" toggle.

AWS Budgets queries are cached daily (`cache/billing-aws-cache.json`,
TTL `BILLING_AWS_CACHE_TTL_SECONDS` default `86400`) because AWS billing data
refreshes only a few times per day.

## Placement and lifecycle

The launcher creates one billing window per monitor pinned to the bottom right
below the resource monitor. Its width matches the side margin space (316px on
standard wide displays, 260px on narrower displays), leaving a 12px gutter
alongside the centered rate limit panel. The visible map is 112px deep, inside
a 128px-tall window at these widths, so its visible top and bottom edges sit
flush with the rate limit panel's top and bottom edges while marker clearance
extends outside the grid.
This alignment follows rate limit panel position overrides unless billing
has its own explicit vertical position.
Explicit `BILLING_GAP_X`/`BILLING_GAP_Y` overrides retain their
right-edge/bottom-edge meaning. The fetch loop is independent of the GitHub
contribution calendar and does not read or write its cache or renderer state.
Cache and log ownership are documented in [Caches](caches.md).
