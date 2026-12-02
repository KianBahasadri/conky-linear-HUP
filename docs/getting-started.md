# Getting started

Python fetchers, tests, and helper scripts run through
[uv](https://docs.astral.sh/uv/). Install `uv`, then from the repo root:

```bash
uv sync
./scripts/start_conky_overlays.sh
./scripts/stop_conky_overlays.sh
```

`start_conky_overlays.sh` stages the enabled overlay configs for every detected
monitor, using the [session composition](sessions.md#placement) for the left rail.
It installs the complete set only after every config succeeds,
then replaces the owned overlay windows and fetch loops; a generation failure
therefore leaves the running desktop and last complete config set intact.

`./scripts/start_conky_overlays.sh --generate-only` only replaces the complete
generated config set. It does not stop or launch windows, stop or launch fetch
loops, or rotate logs, so it is safe to use while the live desktop is running.

The launcher installs the bundled IBM Plex fonts and computes a bounded layout
for each monitor; see [Desktop design system](design-system.md).

Each overlay can be disabled with its `*_OVERLAY_ENABLED=0` variable in `.env`. See [Configuration](configuration.md) for setup.

The launcher uses uv once to validate the project environment and resolve its
Python interpreter. Fetch loops and the theme watcher then invoke that
interpreter directly. Restart the suite after changing project dependencies.

For GNOME login startup, run `./scripts/install_autostart.sh`. It installs a
desktop entry for the whole overlay suite with a five-second GNOME startup
delay. Rerun it if the repository moves so the absolute executable path stays
current.

To automatically reload live overlays after `git pull`, `git merge`,
`git rebase`, or branch switches, run `./scripts/install_git_hooks.sh`. It
points `core.hooksPath` at `.githooks/`, whose `post-merge`, `post-rewrite`,
and `post-checkout` hooks call `scripts/reload_overlays_if_running.sh`. The
helper reloads only when runtime paths (`conky/`, `scripts/`, `assets/`,
`pyproject.toml`, or `uv.lock`) changed and this checkout already has live
overlays running; it skips mid-rebase checkouts and `commit --amend`, imports
`DISPLAY` from a live owned Conky process when run from an SSH/tmux shell, and
never fails the calling git command.

## Iterating on overlays

After editing anything under `conky/` (Lua renderers, entrypoints, or `*.conkyrc`), re-run `./scripts/start_conky_overlays.sh` so `conky/generated/*.conkyrc` is regenerated from the templates and the live Conky windows reload. This is how the user sees the change on the desktop — always do it after a conky change, then verify with `uv run python scripts/render_desktop.py` per [Desktop render](desktop-render.md) (or `--generate-only` for a headless check).
