# AGENTS.md

This project provides multi-monitor Conky desktop overlays backed by Python data fetchers and Lua/Cairo renderers.

## Rules

- **Keep this repo KISS as fuck: stupid easy to use and boring to maintain. Complexity alone is enough to veto an idea.**
  - **Push back before coding:** If a requested feature introduces disproportionate architectural complexity or state, flag it and propose the simplest viable alternative before writing code.
  - **No legacy support:** Replace old behavior cleanly—never keep fallback paths, shims, or backwards-compatibility layers. If compatibility is actually needed, ask me first.
  - **Prefer stdlib and existing dependencies:** Do not introduce a new package for something solvable in under 50 lines of straightforward code.
  - **Flat and explicit over clever:** Use plain functions, direct control flow, and concrete types. Do not create wrappers, factories, or interfaces that only have one implementation.
  - **No speculative extensibility:** Do not add config flags, plugin hooks, or abstraction layers for hypothetical future use cases.
- **Fail fast—never ship time-wasting hangs, silent stalls, or unbounded waits.**
  - **Bound every external call and test:** Always set explicit timeouts on subprocesses, HTTP/network calls, locks, and test runners so broken code fails in seconds instead of hanging silently.
  - **Clean up background timers and loops:** In tests, stubs, and app code, stop or mock polling loops, intervals, child processes, and servers so nothing keeps a process alive past completion.
  - **Surface stalls early:** Never wait indefinitely on a background command or job without a timeout or progress check; if something takes far longer than expected, inspect and kill it rather than letting it burn time.
- **Trusted supply chain only—never download or execute unvetted third-party code on this machine or in our trusted environments.**
  - **Allowed sources:** Only pull Docker images, GitHub repositories, binaries, scripts, plugins, and packages (npm, Python/PyPI, etc.) published by a reputable, accountable company (e.g., Google, Cloudflare, Microsoft, Anthropic) or an established governance foundation/cooperative (e.g., CNCF, Linux Foundation, Apache, Python Software Foundation, Mozilla).
  - **No indie or unbacked third-party code:** Do not install, clone to execute, or pull containers, repos, or packages from individual or indie developers—even open-source projects—unless backed by an accountable company or major foundation, or explicitly approved by the user.
  - **Ask before making exceptions:** If a task requires code, a package, a binary, or a container outside these trusted sources, stop and ask the user rather than downloading or executing it.
- Bottom-row widgets share the same visible top and bottom edges. Preserve existing widget and section heights and alignment, and fit content changes inside those bounds. Verify the rendered row together, including padding and drawing clearance.
- Do not ask for a screenshot to check how a change looks. Run `uv run python scripts/render_desktop.py` and read the PNG it writes.
- After editing anything under `conky/`, run `./scripts/start_conky_overlays.sh` so the live windows reload, then verify with `render_desktop.py`.
- Commit and push after feature changes.

## Documentation (read/write)

- **Read first:** For how this repo works, start at `docs/README.md`, then
  open only the topic files you need. Do not re-derive behavior from
  filenames alone when a doc covers it.
- **Before non-trivial changes:** Check the relevant doc so you match
  existing patterns.
- **After behavior changes:** Update the **one** topic file under `docs/`
  that owns that fact. Do not copy the same detail into AGENTS.md,
  README.md, or multiple docs.
- **Regenerate vs patch:** `docs/README.md` records the commit it was
  generated from; `git diff <sha>..HEAD --stat` shows what changed since.
  Prefer the `generate_docs` skill when docs are broadly stale or many
  topics shifted; for small, targeted edits, patch the single topic file
  (and `docs/README.md` if you add/remove a topic).
- `CLAUDE.md` is a symlink to this file.

Do not put implementation detail in this file — it lives under `docs/`.
