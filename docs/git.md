# Git status overlay

Top-left fleet panel for local repository health. Each configured repo shows branch, dirty/clean state, staged/modified/untracked/conflict counts, ahead/behind vs upstream, stash count, and a GitHub Actions status when the remote is on GitHub.

## Data

- `scripts/fetch_git_status.py` builds a fleet list, then runs `git status --porcelain=v2 --branch` per path. When stash counts are enabled, `--show-stash` reads them from that same status response; there is no separate stash-list subprocess. Working-tree status is still refreshed on every poll.
- **Fleet list** = `GIT_REPO_PATHS` (pinned, always kept) ∪ home scan (repos with a commit in the last `GIT_SCAN_DAYS` days) − `GIT_REPO_BLACKLIST`.
- Scan root defaults to `$HOME` (`GIT_SCAN_ROOT`); discovery is cached in `cache/git-repo-discovery.json` for `GIT_SCAN_TTL_SECONDS` (default `300`).
- Blacklist matches directory basenames (`dev-box`) or paths (`~/old-project`); path rules also drop repos nested under that directory.
- Status results land in `cache/git-status.json` for the Cairo renderer.
- After the local inspect, each GitHub-remote row is enriched with an `actions` status (`run` / `fail` / `ok` / empty) via `gh run list` (uses your existing `gh auth` login, including private remotes). If the current branch has no runs, the fetcher falls back to the repo's latest run. Results are cached in `cache/git-actions-cache.json` so the 30s git poll stays local. Running repos refresh every `GIT_ACTIONS_RUNNING_TTL_SECONDS` (default `20`); completed states every `GIT_ACTIONS_TTL_SECONDS` (default `180`); no-run remotes every `GIT_ACTIONS_EMPTY_TTL_SECONDS` (default `300`). Set `GIT_ACTIONS_ENABLED=0` to skip.
- Repository selection is independent of GitHub Actions status. Clean repos on
  default branches remain eligible without workflow runs; `GIT_HIDE_CLEAN=1`
  can explicitly hide fully clean repos.
- Repos are sorted by severity: conflict → error → behind → dirty → stash → ahead → clean. Within a tier, higher counts rank first (capped), then last modified (HEAD commit or newest dirty/untracked file), then A–Z by name.
- After sorting and applying `GIT_HIDE_CLEAN`, rows are kept up to
  `GIT_MAX_REPOS` (default `0`, meaning unlimited / no cap). Actions statuses
  are resolved only for those rows.
- Missing pinned paths appear as error rows instead of being skipped.

## Configuration

```bash
GIT_OVERLAY_ENABLED=1
# Always show these, even without a recent commit:
# GIT_REPO_PATHS=~/legacy-tool
# Hide noisy repos from pin + scan:
# GIT_REPO_BLACKLIST=dev-box:~/experiments
# GIT_SCAN_DAYS=14
```

| Variable | Purpose |
| --- | --- |
| `GIT_OVERLAY_ENABLED` | Set to `0` to disable the panel and its fetch loop |
| `GIT_REPO_PATHS` | Optional pin list always included (merged with scan) |
| `GIT_REPO_BLACKLIST` | Basename or path excludes applied after merge |
| `GIT_SCAN_ROOT` | Root directory to scan (default `$HOME`) |
| `GIT_SCAN_DAYS` | Include scanned repos with a commit within this many days (default `14`) |
| `GIT_SCAN_MAX_DEPTH` | Max directory depth under the scan root (default `3`) |
| `GIT_SCAN_TTL_SECONDS` | How long to reuse discovery results (default `300`) |
| `GIT_GAP_X` | Horizontal gap from the left edge (empty uses coordinated layout) |
| `GIT_GAP_Y` | Vertical gap from the top (empty aligns with Tasks) |
| `GIT_REFRESH_SECONDS` | Fetch interval (default `30`) |
| `GIT_TIMEOUT_SECONDS` | Per-repo git command timeout (default `2`) |
| `GIT_MAX_REPOS` | Cap on rows shown after sort and optional clean-row filtering (default `0` for unlimited) |
| `GIT_HIDE_CLEAN` | `1` hides fully clean repos |
| `GIT_INCLUDE_STASH` | `0` skips stash counting |
| `GIT_DEFAULT_BRANCHES` | Branches whose names are suppressed on a settled row (`main`, `master`) |
| `GIT_ACTIONS_ENABLED` | `0` disables the per-row Actions status |
| `GIT_ACTIONS_TTL_SECONDS` | Cache TTL for `ok` / `fail` states (default `180`) |
| `GIT_ACTIONS_RUNNING_TTL_SECONDS` | Cache TTL while a run is `in_progress` / queued (default `20`) |
| `GIT_ACTIONS_EMPTY_TTL_SECONDS` | Cache TTL when a GitHub repo has no recent runs (default `300`) |
| `GIT_ACTIONS_TIMEOUT_SECONDS` | `gh run list` timeout (falls back to `GITHUB_TIMEOUT_SECONDS`, then `6`) |

See [Configuration](configuration.md) for the full variable table.

## Reading the panel

The heading counts the repositories that are not settled out of all shown, or says
that all are settled. They come first, each starting with two lines: a dot, its name,
and one status, then the branch and the remaining nonzero counts (staged, modified,
new, conflicted, ahead, behind, stashed). Modified and new counts are bright, others
muted. Failed scans show their error text in place of the counts.

A settled repository is clean, with no failed or running workflow. It keeps a muted
line of its own while it shows a non-default branch (`GIT_DEFAULT_BRANCHES`) or
session and CodeView presence, described in
[Sessions in the repository panel](sessions.md). The rest run on as one closing
paragraph of names.

The status names the worst thing true of the repository, in the fetcher's own
severity order with the Actions result folded in — `Error`, `Conflicts`,
`CI failed`, `Detached`, `Behind n`, `Dirty`, `Stashed`, `Ahead n`, then
`CI running`. A passing run draws no status at all: it is the baseline, and
spending a word on it buries the rows that need attention. A stale cache
is named in the panel's footer line. `Dirty` gives way to the staged, modified, and
new counts when they fit beside the name. Ordinary unfinished work (`Dirty`, `Stashed`,
`Ahead n`, `CI running`) has neutral text and an accent dot; the rest are caution or
danger.

The list uses the [Desktop design system](design-system.md). The renderer keeps
the fetcher's severity order within each group and shows every selected repository at
once. The
transparent window reserves the available left rail above the bottom widgets,
independently of the cache contents at launch. On every draw, rows use their
normal text size while they fit; if the list fills the rail, the renderer scales
the entire list uniformly to fit, keeping the right-hand metadata aligned to
the panel edge. Repositories and their session presence stay visible as the
data changes, without restarting the overlay. The stale-cache
footer retains its normal size and reserved clearance.
