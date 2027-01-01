import itertools

import pytest

import overlay_layout


@pytest.mark.parametrize("size", [(1280, 720), (1366, 768), (1920, 1080), (2560, 1440)])
@pytest.mark.parametrize("minecraft", [False, True])
@pytest.mark.parametrize("github", ["off", "vertical", "horizontal"])
@pytest.mark.parametrize("count", [0, 1, 30, 150])
@pytest.mark.parametrize("git,sessions", [(True, True), (True, False), (False, True)])
def test_planned_windows_fit_without_overlap_under_changing_record_counts(size, minecraft, github, count, git, sessions):
    width, height = size
    counts = dict.fromkeys(("cards", "accounts", "repos", "sessions", "providers"), count)
    windows = overlay_layout.plan(width, height, 40, counts, {
        "MINECRAFT_OVERLAY_ENABLED": str(int(minecraft)),
        "GITHUB_OVERLAY_ENABLED": str(int(github != "off")), "GITHUB_CALENDAR": github,
        "GIT_OVERLAY_ENABLED": str(int(git)),
        "SESSIONS_OVERLAY_ENABLED": str(int(sessions)),
    })
    if git or not sessions:
        windows.pop("sessions")
    if not git:
        windows.pop("git")
    if not minecraft:
        windows.pop("minecraft")
    if github == "off":
        windows.pop("github")
    for name, (x, y, w, h) in windows.items():
        assert w >= (82 if name == "github" else 240) and h >= 20, name
        assert 0 <= x <= width - w, name
        assert 0 <= y <= height - h, name
    for (name_a, a), (name_b, b) in itertools.combinations(windows.items(), 2):
        assert (a[0] + a[2] <= b[0] or b[0] + b[2] <= a[0]
                or a[1] + a[3] <= b[1] or b[1] + b[3] <= a[1]), (name_a, name_b)


@pytest.mark.parametrize("size", [(1440, 900), (1920, 1080), (1920, 1200), (2560, 1440)])
@pytest.mark.parametrize("accounts", [0, 1, 13, 150])
@pytest.mark.parametrize("minecraft", [False, True])
def test_bottom_row_shares_its_edges_when_profiles_change(size, accounts, minecraft):
    width, height = size
    env = {"MINECRAFT_OVERLAY_ENABLED": str(int(minecraft))}
    windows = overlay_layout.plan(width, height, 40, {"accounts": accounts}, env)
    assert windows == overlay_layout.plan(width, height, 40, {"accounts": 13}, env)
    margin = 32 if width >= 1600 else 8
    quota, billing, linear = windows["rate-limit-panel"], windows["billing"], windows["linear"]
    assert quota[3] == billing[3] == overlay_layout.BAND_HEIGHT
    assert quota[1] == billing[1] == height - margin - overlay_layout.BAND_HEIGHT
    assert (quota[0], quota[2]) == (linear[0], linear[2])
    assert quota[0] == width - quota[0] - quota[2], "the quota band is centered"
    assert billing[0] + billing[2] == width - margin
    last = windows["minecraft" if minecraft else "weather"]
    assert last[1] + last[3] == height - margin
    assert windows["thermometer"][1] == quota[1], "the left stack fills the band"
    strip = windows["github"]
    assert strip[0] + strip[2] == width - margin and strip[1] + strip[3] <= billing[1] - 16


@pytest.mark.parametrize("size", [(1280, 720), (1366, 768), (1920, 1080), (2560, 1440)])
@pytest.mark.parametrize("minecraft", ["0", "1"])
@pytest.mark.parametrize("rows", [[4, 3, 2, 1], [18, 7]])
def test_calendar_direction_also_picks_the_left_stack(size, minecraft, rows):
    def plan(calendar):
        return overlay_layout.plan(*size, 40, {"quota_rows": rows},
                                   {"GITHUB_CALENDAR": calendar, "MINECRAFT_OVERLAY_ENABLED": minecraft})
    vertical, horizontal = plan(""), plan("horizontal")
    assert vertical == plan("vertical"), "vertical is the default"
    assert vertical["github"][3] > vertical["github"][2] and horizontal["github"][2] > horizontal["github"][3]
    assert vertical["thermometer"][1] == vertical["billing"][1], "a vertical calendar leaves the left stack in the band"
    assert horizontal["thermometer"][1] == horizontal["github"][1], "a horizontal one lifts it to the same top"
    assert horizontal["weather"][3] == vertical["weather"][3] + 100, "stacked charts get the extra height"
    assert horizontal["weather"][3] >= 178


def test_narrow_quota_list_grows_with_its_accounts_without_moving_the_rails():
    env = {"GITHUB_OVERLAY_ENABLED": "0", "MINECRAFT_OVERLAY_ENABLED": "0"}
    few = overlay_layout.plan(1280, 1024, 8, {"accounts": 5}, env)
    many = overlay_layout.plan(1280, 1024, 8, {"accounts": 15}, env)
    assert few["rate-limit-panel"][3] == 5 * 24
    assert many["rate-limit-panel"] == [292, 1016 - 15 * 24, 696, 15 * 24]
    for name in set(few) - {"rate-limit-panel", "linear", "github"}:
        assert few[name] == many[name], name


@pytest.mark.parametrize("size", [(1280, 720), (1366, 768), (1920, 1080), (2560, 1440)])
@pytest.mark.parametrize("minecraft", [False, True])
def test_weather_and_personal_metrics_stack_in_the_left_rail(size, minecraft):
    width, height = size
    windows = overlay_layout.plan(width, height, 40, {"accounts": 150}, {
        "MINECRAFT_OVERLAY_ENABLED": str(int(minecraft)),
    })
    thermometer, weather = windows["thermometer"], windows["weather"]
    assert thermometer[0] == weather[0] and thermometer[2] == weather[2]
    assert thermometer[1] + thermometer[3] + 8 == weather[1]
    assert weather[0] + weather[2] + 24 <= windows["rate-limit-panel"][0]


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


def test_cache_counts_includes_gemini_companion_opus_rows_and_widen_the_band(tmp_path):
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
    assert wide["rate-limit-panel"][3] == overlay_layout.BAND_HEIGHT, "five rows fit the shared band"
    for rows, height in (([8, 2], 176), ([6, 4, 2, 1], 206), ([18, 7], 240)):
        crowded = overlay_layout.plan(1920, 1080, 40, {"quota_rows": rows}, {"MINECRAFT_OVERLAY_ENABLED": "0"})
        quota, billing = crowded["rate-limit-panel"], crowded["billing"]
        assert quota[3] == billing[3] == height, "the whole band rises by what the quota rows need"
        assert quota[1] == billing[1] == 1080 - 32 - height
        assert crowded["thermometer"][1] == quota[1], "the left stack rises with it"
    env = {"MINECRAFT_OVERLAY_ENABLED": "0", "RATE_LIMIT_PANEL_LAYOUT": "columns"}
    for rows, height in (([4, 3, 2, 1], 166), ([6, 4, 2, 1], 196), ([4, 4, 4, 4, 1], 240), ([18, 7], 240)):
        crowded = overlay_layout.plan(1920, 1080, 40, {"quota_rows": rows}, env)
        assert crowded["rate-limit-panel"][3] == crowded["billing"][3] == height, "columns raise the band too"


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
