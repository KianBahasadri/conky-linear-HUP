import itertools

import pytest

import overlay_layout


@pytest.mark.parametrize("size", [(1280, 720), (1366, 768), (1920, 1080), (2560, 1440)])
@pytest.mark.parametrize("minecraft", [False, True])
@pytest.mark.parametrize("github", [False, True])
@pytest.mark.parametrize("count", [0, 1, 30, 150])
@pytest.mark.parametrize("git,sessions", [(True, True), (True, False), (False, True)])
def test_planned_windows_fit_without_overlap_under_changing_record_counts(size, minecraft, github, count, git, sessions):
    width, height = size
    counts = dict.fromkeys(("cards", "accounts", "repos", "sessions", "providers"), count)
    windows = overlay_layout.plan(width, height, 40, counts, {
        "MINECRAFT_OVERLAY_ENABLED": str(int(minecraft)),
        "GITHUB_OVERLAY_ENABLED": str(int(github)),
        "GIT_OVERLAY_ENABLED": str(int(git)),
        "SESSIONS_OVERLAY_ENABLED": str(int(sessions)),
    })
    if git or not sessions:
        windows.pop("sessions")
    if not git:
        windows.pop("git")
    if not minecraft:
        windows.pop("minecraft")
    if not github:
        windows.pop("github")
    for name, (x, y, w, h) in windows.items():
        assert w >= (120 if name in {"thermometer", "weather"} else 240) and h >= 100, name
        assert 0 <= x <= width - w, name
        assert 0 <= y <= height - h, name
    for (name_a, a), (name_b, b) in itertools.combinations(windows.items(), 2):
        assert (a[0] + a[2] <= b[0] or b[0] + b[2] <= a[0]
                or a[1] + a[3] <= b[1] or b[1] + b[3] <= a[1]), (name_a, name_b)


@pytest.mark.parametrize("size", [(1920, 1080), (1920, 1200), (2560, 1440)])
@pytest.mark.parametrize("accounts", [0, 1, 4, 8, 9, 12, 13, 15, 30, 150])
def test_wide_rate_limit_band_stays_aligned_when_profiles_change(size, accounts):
    width, height = size
    env = {"MINECRAFT_OVERLAY_ENABLED": "0"}
    base = overlay_layout.plan(width, height, 40, {"accounts": 13}, env)
    changed = overlay_layout.plan(width, height, 40, {"accounts": accounts, "gemini_pro": 3}, env)
    assert changed == base
    quota = changed["rate-limit-panel"]
    assert quota[3] == 112
    assert quota[1] + quota[3] == height - 8
    assert changed["billing"][1] + 8 == quota[1]
    # Match the compact row itself, not just a bottom-aligned larger window.
    assert changed["weather"][1] == quota[1]
    assert changed["weather"][3] == quota[3]


def test_rate_limit_panel_is_centered_in_center_column_and_is_narrower():
    windows = overlay_layout.plan(1600, 1080, 40, {"accounts": 8}, {})
    linear = windows["linear"]
    quota = windows["rate-limit-panel"]
    assert quota[0] == linear[0] + (linear[2] - quota[2]) // 2
    assert quota[2] == linear[2] - 240


def test_narrow_rate_limit_panel_uses_center_width_without_moving_other_panels():
    windows = overlay_layout.plan(1280, 1024, 8, {"accounts": 15}, {
        "GITHUB_OVERLAY_ENABLED": "0",
        "MINECRAFT_OVERLAY_ENABLED": "0",
    })
    quota = windows.pop("rate-limit-panel")
    assert quota == [280, 484, 608, 532]
    assert quota[1] + quota[3] == 1016
    assert windows == {
        "linear": [280, 8, 608, 464],
        "github": [280, 344, 608, 128],
        "git": [8, 8, 260, 860],
        "sessions": [8, 768, 260, 100],
        "minecraft": [8, 916, 260, 100],
        "resource-monitor": [912, 8, 360, 176],
        "billing": [1012, 896, 260, 128],
        "weather": [136, 904, 132, 112],
        "thermometer": [8, 892, 120, 124],
    }


def test_billing_is_pinned_to_bottom_right_and_leaves_gutter_for_rate_limit_panel():
    windows = overlay_layout.plan(1920, 1080, 40, {"accounts": 15}, {})
    billing = windows["billing"]
    quota = windows["rate-limit-panel"]
    assert billing[0] + billing[2] == 1920 - 8
    assert billing[1] + billing[3] - 8 == quota[1] + quota[3]
    assert billing[2] == 316
    assert billing[0] - (quota[0] + quota[2]) == 12
    assert billing[3] == 128


@pytest.mark.parametrize("size", [(1280, 720), (1366, 768), (1920, 1080), (2560, 1440)])
@pytest.mark.parametrize("minecraft", [False, True])
def test_thermometer_and_personal_metrics_sit_between_left_edge_and_rate_limit_panel(size, minecraft):
    width, height = size
    windows = overlay_layout.plan(width, height, 40, {"accounts": 150}, {
        "MINECRAFT_OVERLAY_ENABLED": str(int(minecraft)),
    })
    thermometer = windows["thermometer"]
    weather = windows["weather"]
    quota = windows["rate-limit-panel"]
    assert thermometer[0] == 8
    assert thermometer[2:] == [120, 124]
    assert thermometer[1] + thermometer[3] == height - 8 - (124 if minecraft else 0)
    assert weather[0] == thermometer[0] + thermometer[2] + 8
    assert weather[1] + weather[3] == thermometer[1] + thermometer[3]
    assert weather[3] == 112
    assert weather[0] + weather[2] + 12 <= quota[0]


def test_explicit_position_overrides_keep_their_original_edge_semantics():
    windows = overlay_layout.plan(1920, 1080, 40, {}, {
        "WEATHER_GAP_X": "20", "WEATHER_GAP_Y": "24", "GIT_GAP_Y": "48",
        "GITHUB_GAP_X": "320", "GITHUB_GAP_Y": "100", "SESSIONS_GAP_X": "-4",
        "BILLING_GAP_X": "14", "BILLING_GAP_Y": "18",
    })
    assert windows["weather"][0] + windows["weather"][2] == 1900
    assert windows["weather"][1] + windows["weather"][3] == 1056
    assert windows["git"][1] == 48
    assert windows["github"][0] == 320
    assert windows["github"][1] + windows["github"][3] == 980
    assert windows["sessions"][0] == -4
    assert windows["billing"][0] + windows["billing"][2] == 1920 - 14
    assert windows["billing"][1] + windows["billing"][3] == 1080 - 18


def test_cache_counts_follow_linear_urgency_filter_and_keep_empty_account_rows(tmp_path):
    (tmp_path / "linear-cards.json").write_text('''{"cards":[
        {"title":"today","dueToday":true}, {"title":"hidden"},
        {"title":"competition","competitionUpcoming":true},
        {"title":"completed","done":true}]}''')
    (tmp_path / "codex-usage-render.tsv").write_text(
        "meta\tok\t0\naccount\tbroken\tplus\t0\t0\tUnauthorized\t0\n")
    counts = overlay_layout.cache_counts(tmp_path)
    assert counts["cards"] == 3
    assert counts["accounts"] == 1
    assert counts["sessions"] == 0


def test_cache_counts_includes_gemini_companion_opus_rows_without_altering_wide_band(tmp_path):
    (tmp_path / "gemini-usage-render.tsv").write_text(
        "\n".join([
            "meta\tok\t1\taccountColumns\tlabel,planType,isSelected,ok,error,staleCache\tbarColumns\taccount,planType,isSelected,window,usedPercent,remainingPercent,resetsAt,resetAtEpoch,resetAfterSeconds,windowSeconds",
            "account\tkian\tpro\t1\t1\t\t0",
            "account\tbaba\tfree\t0\t1\t\t0",
            "account\tsolo\tfree\t0\t1\t\t0",
            "bar\tkian\tpro\t1\tgemini-5h\t10\t90\t\t0\t0\t18000",
            "bar\tkian\tpro\t1\topus-5h\t20\t80\t\t0\t0\t18000",
            "bar\tkian\tpro\t1\tother-weekly\t30\t70\t\t0\t0\t604800",
            "bar\tbaba\tfree\t0\tgemini-weekly\t40\t60\t\t0\t0\t604800",
            "bar\tbaba\tfree\t0\tother-weekly\t50\t50\t\t0\t0\t604800",
            "bar\tsolo\tfree\t0\tgemini-weekly\t10\t90\t\t0\t0\t604800",
            "bar\tsolo\tfree\t0\tother-5h\t5\t95\t\t0\t0\t18000",
        ]) + "\n",
        encoding="utf-8",
    )
    counts = overlay_layout.cache_counts(tmp_path)
    # 3 primary Gemini rows + 2 companion rows (kian Pro + baba Free; solo Free has no weekly Claude/Opus bar).
    assert counts["accounts"] == 5

    narrow = overlay_layout.plan(1280, 1024, 40, counts, {"GITHUB_OVERLAY_ENABLED": "0", "MINECRAFT_OVERLAY_ENABLED": "0"})
    narrow_no_companion = overlay_layout.plan(1280, 1024, 40, {"accounts": 3}, {"GITHUB_OVERLAY_ENABLED": "0", "MINECRAFT_OVERLAY_ENABLED": "0"})
    assert narrow["rate-limit-panel"][3] > narrow_no_companion["rate-limit-panel"][3]

    wide = overlay_layout.plan(1920, 1080, 40, counts, {"MINECRAFT_OVERLAY_ENABLED": "0"})
    assert wide["rate-limit-panel"][3] == 112


@pytest.mark.parametrize("size", [(1280, 720), (1366, 768), (1920, 1200), (2560, 1440)])
@pytest.mark.parametrize("minecraft", [False, True])
@pytest.mark.parametrize("git_top", ["", "48"])
def test_repository_panel_reserves_the_full_rail_before_repositories_arrive(size, minecraft, git_top):
    width, height = size
    env = {"MINECRAFT_OVERLAY_ENABLED": str(int(minecraft)), "GIT_GAP_Y": git_top}
    empty = overlay_layout.plan(width, height, 40, {}, env)
    crowded = overlay_layout.plan(width, height, 40, {"repos": 150, "sessions": 150}, env)
    assert empty["git"] == crowded["git"]
    _, y, _, h = empty["git"]
    assert y == int(git_top or 40)
    assert y + h + 24 == empty["thermometer"][1]
    assert empty["thermometer"] == crowded["thermometer"]
    assert empty["weather"] == crowded["weather"]


def test_scale_plans_in_logical_pixels_for_hidpi_xwayland_monitors():
    scaled = overlay_layout.plan(3840, 2400, 40, {"accounts": 12}, {"MINECRAFT_OVERLAY_ENABLED": "0"}, scale=2.0)
    logical = overlay_layout.plan(1920, 1200, 40, {"accounts": 12}, {"MINECRAFT_OVERLAY_ENABLED": "0"})
    assert scaled == logical

    scaled_secondary = overlay_layout.plan(3840, 2160, 8, {"accounts": 12}, {"MINECRAFT_OVERLAY_ENABLED": "0"}, scale=2.0)
    logical_secondary = overlay_layout.plan(1920, 1080, 8, {"accounts": 12}, {"MINECRAFT_OVERLAY_ENABLED": "0"})
    assert scaled_secondary == logical_secondary


@pytest.mark.parametrize("bad_scale", [0, -1, float("nan"), float("inf")])
def test_plan_rejects_nonpositive_or_nonfinite_scale(bad_scale):
    with pytest.raises(ValueError, match="scale"):
        overlay_layout.plan(1920, 1080, 40, {}, {}, scale=bad_scale)
