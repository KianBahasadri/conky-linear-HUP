# Linear overlay

- Every task is a rounded card: project, issue number, and labels above its title.
  Cards run in deadline order under `Overdue`, `Today`, `Tomorrow`, weekdays within
  the next week, then `Later`. Undated work follows under `In progress` and `To do`,
  and recently completed work under `Done`. Each heading counts its tasks.
- Cards flow down the columns like newspaper text. A day that fills one column
  continues in the next under a repeated heading, so columns end level however
  unevenly the days are loaded. Columns are at most 300px wide and as short as
  holding every task allows; narrower ones, down to 180px, appear only when the tasks
  do not fit otherwise. Every card is 48px tall. Space left in a column goes above
  its later headings, so the bottom edges line up.
- Completed tasks share one card with a title per line, without metadata.
- Overdue and due-today cards and headings use danger, and urgent cards
  caution. Without anything late or due today, the nearest group carries a cyan tint.
  Work in progress always does. Completed lines are the
  faintest. `Urgent` precedes the metadata.
  Merged issues use their earliest deadline.
- The metadata line lists the deadline when the heading does not already give it,
  then the project, issue number, and labels, and truncates as a whole. The
  `KIAN-` prefix is omitted from displayed issue IDs, including merged issues;
  other team prefixes remain. Full IDs stay in the cache.
- Titles start at 16px and do not wrap: if a title overflows, the renderer retries
  at 15px, 14px, then 13px, and truncates if 13px still overflows.
- The project name is shown as an acronym: every uppercase letter is kept,
  including camelCase capitals with no preceding space, except that an all-caps
  word contributes only its first letter; digits, dashes, and other non-letters
  stay. The project's emoji is drawn to the left of that acronym from `Noto
  Color Emoji`, resolved by the fetcher from Linear's shortcode icons; projects
  using built-in icon names or no icon show the acronym alone. Metadata
  truncates at the available width. Shared styling and paging belong to the
  [Desktop design system](design-system.md).
- The compound shortcode `:male-police-officer:` resolves to `👮‍♂️`. Cairo's
  simple text API cannot join its characters, so the icon uses the matching
  [Noto PNG](https://github.com/googlefonts/noto-emoji/blob/8998f5dd683424a73e2314a8c1f1e359c19e8742/png/128/emoji_u1f46e_200d_2642.png)
  in `assets/emoji/`, aligned to the base emoji's font metrics. Its Apache 2.0
  notice and license are included in `assets/emoji/LICENSE.txt`.
- Unfinished overdue and due-today issues are included regardless of workflow
  state, including `Backlog`. A separate deadline query uses the local calendar
  date and fetches every page, so older issues outside the recent per-state
  results remain visible. It runs separately from the combined workflow query
  to stay within Linear's query complexity limit; if any page fails, the last
  successful cache is kept.
- If any unfinished card is overdue or due today, non-due unfinished cards are hidden so urgent work dominates the overlay. The cache's `dueToday` flag covers both overdue and due-today urgency; its `dueDate` text distinguishes their labels.
- Unfinished issues in the `Competitions` project due in the next 3 days are always shown, with their due date in the card header.
- Issues in the `Backlog` state with a due date in the next 3 days are also shown (including when urgent due-today filtering is active).
- Cancelled and duplicate issues are never shown.
- Recently completed cards remain visible for `LINEAR_DONE_LOOKBACK_HOURS`, fading linearly to 88% opacity as the lookback window expires, so the oldest line stays readable; the fetcher stamps each card with `completedAtEpoch` and the payload with `doneLookbackSeconds` so the renderer can compute the fade locally on every tick. Done cards are ordered most-recently-completed first, so they read newest-to-oldest top-down and left-to-right.
- When the columns cannot hold every task, the whole panel rotates through pages
  with one footer.
- Window bounds are established at startup. Cache refreshes update cards
  without rewriting configs or reloading Conky; extra cards rotate in place.
- A failed Linear fetch keeps the last successful cards instead of writing an empty cache.
- `LINEAR_TASK_LIMIT` sets the query depth for each workflow state, not a global
  card cap. `LINEAR_COMPETITION_TASK_LIMIT` and
  `LINEAR_BACKLOG_DUE_SOON_LIMIT` independently size their supplemental
  connections. Each defaults to and is capped at `25`: larger pages are valid
  in isolation, but this combined operation is rejected by Linear as too
  complex. Invalid or non-positive values also fall back to `25`.
- Set `LINEAR_OVERLAY_ENABLED=0` to disable the Linear overlay and its refresh loop.
