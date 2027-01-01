#!/usr/bin/env python3
"""Plan bounded Conky regions in monitor-local pixels, without fetching data."""
import argparse
import json
import math
import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
KEYS = ("linear", "rate-limit-panel", "minecraft", "github", "weather", "thermometer",
        "resource-monitor", "billing", "git", "sessions")
BAND_HEIGHT = 166
RESOURCE_HEIGHT = 194


def cache_object(name, cache_dir):
    try:
        value = json.loads((cache_dir / name).read_text())
        return value if isinstance(value, dict) else {}
    except (OSError, ValueError):
        return {}


def enabled(env, key):
    return env.get(key, "1").lower() not in {"0", "false", "no", "off", "disabled"}


GEMINI_PRO_COMPANION_WINDOWS = frozenset({
    "opus-5h", "claude-5h", "other-5h", "3p-5h",
    "opus-weekly", "claude-weekly", "other-weekly", "3p-weekly",
})
GEMINI_FREE_COMPANION_WINDOWS = frozenset({
    "opus-weekly", "claude-weekly", "other-weekly", "3p-weekly",
    "opus", "claude", "other",
})
_DEFAULT_ACCOUNT_COLS = {"label": 1, "planType": 2, "accountId": 7}
_DEFAULT_BAR_COLS = {"account": 1, "planType": 2, "window": 4, "accountId": 11}


def _parse_tsv_columns(spec):
    return {name: idx for idx, name in enumerate(spec.split(","), start=1) if name}


def _tsv_field(fields, columns, name):
    index = columns.get(name)
    return fields[index] if index is not None and index < len(fields) else ""


def _gemini_companion_count(lines):
    account_cols, bar_cols = _DEFAULT_ACCOUNT_COLS, _DEFAULT_BAR_COLS
    plans, companions = {}, set()
    for line in lines:
        fields = line.split("\t")
        row_type = fields[0] if fields else ""
        if row_type == "meta":
            for i in range(1, len(fields), 2):
                key = fields[i]
                val = fields[i + 1] if i + 1 < len(fields) else ""
                if key == "accountColumns" and val:
                    account_cols = _parse_tsv_columns(val)
                elif key == "barColumns" and val:
                    bar_cols = _parse_tsv_columns(val)
        elif row_type == "account":
            label = _tsv_field(fields, account_cols, "label")
            key = _tsv_field(fields, account_cols, "accountId") or label
            if key:
                plans[key] = _tsv_field(fields, account_cols, "planType").lower()
        elif row_type == "bar":
            label = _tsv_field(fields, bar_cols, "account")
            key = _tsv_field(fields, bar_cols, "accountId") or label
            if not key:
                continue
            plan = (plans.get(key) or _tsv_field(fields, bar_cols, "planType")).lower()
            window = _tsv_field(fields, bar_cols, "window").lower()
            allowed = (GEMINI_FREE_COMPANION_WINDOWS if plan == "free"
                       else GEMINI_PRO_COMPANION_WINDOWS)
            if window in allowed:
                companions.add(key)
    return len(companions)


def cache_counts(cache_dir):
    cards = cache_object("linear-cards.json", cache_dir).get("cards", [])
    cards = [c for c in cards if isinstance(c, dict) and c.get("title")]
    if any(c.get("dueToday") and not c.get("done") for c in cards):
        cards = [c for c in cards if any(c.get(k) for k in
                 ("done", "dueToday", "competitionUpcoming", "backlogDueSoon"))]
    accounts, quota_rows = 0, []
    for provider in ("codex", "cursor", "gemini", "opencode", "backblaze"):
        try:
            lines = (cache_dir / f"{provider}-usage-render.tsv").read_text().splitlines()
        except OSError:
            continue
        rows = sum(line.startswith("account\t") for line in lines)
        if provider == "gemini":
            rows += _gemini_companion_count(lines)
        accounts += rows
        if rows:
            quota_rows.append(rows)
    sessions = cache_object("sessions.json", cache_dir)
    return {"cards": len(cards), "accounts": accounts, "quota_rows": quota_rows,
            "sessions": len(sessions.get("devices") or []) + len(sessions.get("sessions") or []),
            "providers": len(cache_object("billing-usage.json", cache_dir).get("providers") or [])}


def plan(width, height, top=40, counts=None, env=None, scale=1.0):
    """Size each region to its records, then spend the remainder on its rail."""
    if not math.isfinite(scale) or scale <= 0:
        raise ValueError(f"scale must be finite and positive: {scale}")
    if scale != 1.0:
        width = max(1, round(width / scale))
        height = max(1, round(height / scale))
    counts, env = counts or {}, os.environ if env is None else env
    wide = width >= 1600
    margin, gutter, rail = (32, 40, 300) if wide else (8, 24, 260)
    available = height - top - margin
    center = width - 2 * (margin + rail + gutter)
    center_x, right_x = margin + rail + gutter, width - margin - rail

    # Center: quota rows sit at the bottom and the task cards take what is left.
    # From 840px the quota panel has two columns of stacked providers, or up to four
    # with their headings on top, where a lone account takes a row per window.
    # Columns too tall for the shared band at the tightest pitch raise it, spend map
    # included, and the renderer pages what is left. Narrower panels are a list whose
    # height follows the cached accounts.
    row = 24 if center >= 560 else 76
    quota_rows = counts.get("quota_rows") or []
    if env.get("RATE_LIMIT_PANEL_LAYOUT", "").strip().lower() == "columns":
        columns, gap, heading, pitch = [-14] * max(1, min(4, (center + 36) // 286)), 14, 52, 24
        quota_rows = [3 if rows == 1 else rows for rows in quota_rows]
    else:
        columns, gap, heading, pitch = [-10, -10], 10, 16, 20
    for rows in sorted(quota_rows, reverse=True):
        columns[columns.index(min(columns))] += gap + max(60, heading + pitch * rows)
    band_h = quota_h = min(240, max(BAND_HEIGHT, *columns))
    if center < 840:
        band_h = BAND_HEIGHT
        limit = int(available * (0.55 if available >= 900 else 0.44))
        quota_h = max(100, max(1, min(counts.get("accounts", 0) or 1, limit // row)) * row)
    quota_y = height - margin - quota_h
    task_h = max(124, quota_y - 24 - top)

    # The right rail ends in the spend map. A vertical contribution calendar runs up to a
    # year down the screen edge from the resource dials, and the left stack fills the
    # band. A horizontal one sits on the spend map, and the left stack rises to its top.
    # Days are 12px apart.
    billing_y = height - margin - band_h
    if env.get("GITHUB_CALENDAR", "").strip().lower() == "horizontal":
        github_w, github_h = rail, 7 * 12
        github_y = left_top = billing_y - 16 - github_h
    else:
        github_w, github_y, left_top = 7 * 12 - 2, top + RESOURCE_HEIGHT + 24, billing_y
        github_h = 12 * max(1, min(53, (billing_y - 16 - github_y) // 12))

    # Left rail: sessions join repositories at the top; the standalone sessions
    # rectangle is used only when Git is disabled. Weather, personal metrics, and
    # Minecraft stack up from the bottom to `left_top`.
    # A disabled Minecraft panel keeps a valid rectangle; only its reservation
    # in the rail collapses, so the launcher can enable it without replanning.
    minecraft = env.get("MINECRAFT_OVERLAY_ENABLED", "1") != "0"
    thermometer_h, minecraft_h = 52, 20
    minecraft_foot = minecraft_h + 8 if minecraft else 0
    weather_h = height - margin - minecraft_foot - left_top - thermometer_h - 8
    weather_y = height - margin - minecraft_foot - weather_h
    thermometer_y = weather_y - 8 - thermometer_h
    weather_foot = thermometer_h + 8 + weather_h if enabled(env, "WEATHER_OVERLAY_ENABLED") else 0
    left_foot = minecraft_foot + weather_foot + 24
    # Keep the transparent rail available for future cache updates. Cairo
    # measures and fits the live list, independently of its size at launch.
    git_top = int((env.get("GIT_GAP_Y") or "").strip() or top)
    git_h = max(100, height - git_top - margin - left_foot)
    max_sessions_available = available - left_foot
    sessions_limit = min(456, max(100, max_sessions_available))
    session_rows = max(1, min(counts.get("sessions", 0) or 1, int((sessions_limit - 16) // 44)))
    sessions_h = max(100, 16 + session_rows * 44)
    sessions_bottom = height - margin - left_foot
    sessions_y = sessions_bottom - sessions_h
    windows = {
        "linear": [center_x, top, center, task_h],
        "rate-limit-panel": [center_x, quota_y, center, quota_h],
        "github": [right_x + rail - github_w, github_y, github_w, github_h],
        "git": [margin, top, rail, git_h],
        "sessions": [margin, sessions_y, rail, sessions_h],
        "minecraft": [margin, height - margin - minecraft_h, rail, minecraft_h],
        "resource-monitor": [right_x, top, rail, RESOURCE_HEIGHT],
        "billing": [right_x, billing_y, rail, band_h],
        "weather": [margin, weather_y, rail, weather_h],
        "thermometer": [margin, thermometer_y, rail, thermometer_h],
    }
    # Existing positional overrides retain their edge semantics even though
    # every generated window now uses explicit top-left coordinates.
    for key, prefix, right_edge, bottom_edge in (
        ("git", "GIT", False, False), ("sessions", "SESSIONS", False, True),
        ("minecraft", "MINECRAFT", False, True), ("github", "GITHUB", False, True),
        ("weather", "WEATHER", True, True), ("billing", "BILLING", True, True),
        ("resource-monitor", "RESOURCE_MONITOR", True, False),
        ("rate-limit-panel", "RATE_LIMIT_PANEL", False, True),
    ):
        rect = windows[key]
        for axis, edge, dimension in ((0, right_edge, width), (1, bottom_edge, height)):
            raw = env.get(f"{prefix}_GAP_{'X' if axis == 0 else 'Y'}", "")
            if raw.strip():
                offset = int(raw)
                rect[axis] = dimension - offset - rect[axis + 2] if edge else offset
    # The spend map keeps the quota panel's bottom edge when only that one moves.
    if not env.get("BILLING_GAP_Y", "").strip():
        quota = windows["rate-limit-panel"]
        windows["billing"][1] = quota[1] + quota[3] - band_h
    return windows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--width", type=int, required=True)
    parser.add_argument("--height", type=int, required=True)
    parser.add_argument("--top", type=int, default=40)
    parser.add_argument("--scale", type=float, default=1.0)
    args = parser.parse_args()
    windows = plan(args.width, args.height, args.top, cache_counts(ROOT / "cache"), scale=args.scale)
    for key in KEYS:
        rect = windows[key]
        if any(v <= 0 for v in rect[2:]):
            raise ValueError(f"monitor too small for {key}: {rect}")
        print(key, *(int(v) for v in rect), sep="\t")


if __name__ == "__main__":
    main()
