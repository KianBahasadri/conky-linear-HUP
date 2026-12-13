import json
import stat
from datetime import datetime, timezone
from pathlib import Path

import pytest

import fetch_gemini_usage as gemini


def credential(token, refresh_token="refresh", expiry="2026-06-12T17:07:19-04:00"):
    token_payload = {
        "access_token": token,
        "token_type": "Bearer",
        "expiry": expiry,
    }
    if refresh_token is not None:
        token_payload["refresh_token"] = refresh_token
    return json.dumps(
        {
            "token": token_payload,
            "auth_method": "consumer",
        }
    )


def test_discover_profiles_marks_rotation_current(monkeypatch, tmp_path):
    (tmp_path / "profiles").write_text("kian\nbaba\ninvalid profile\n", encoding="utf-8")
    (tmp_path / "current").write_text("baba\n", encoding="utf-8")
    monkeypatch.setenv("GEMINI_ANTIGRAVITY_STATE_DIR", str(tmp_path))

    assert gemini.discover_profiles() == [("baba", True), ("kian", False)]


def test_read_auth_uses_active_item_for_selected_profile(monkeypatch):
    calls = []

    def fake_lookup(service, username):
        calls.append((service, username))
        return credential(f"{service}-{username}")

    monkeypatch.setattr(gemini, "lookup_keyring_secret", fake_lookup)

    selected = gemini.read_auth("baba", True)
    inactive = gemini.read_auth("kian", False)

    assert calls == [
        ("gemini", "antigravity"),
        ("rotate-antigravity", "kian"),
    ]
    assert selected["access_token"] == "gemini-antigravity"
    assert inactive["access_token"] == "rotate-antigravity-kian"


def test_normalize_windows_with_retrieve_user_quota_summary_pro():
    now = datetime(2026, 6, 12, 20, 0, tzinfo=timezone.utc)
    payload = {
        "groups": [
            {
                "displayName": "Gemini Models",
                "description": "Models within this group: Gemini Flash, Gemini Pro",
                "buckets": [
                    {
                        "bucketId": "gemini-weekly",
                        "displayName": "Weekly Limit Remaining",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 0.98,
                    },
                    {
                        "bucketId": "gemini-5h",
                        "displayName": "Five Hour Limit Remaining",
                        "window": "5h",
                        "resetTime": "2026-06-13T01:00:00Z",
                        "remainingFraction": 0.93,
                    },
                ],
            },
            {
                "displayName": "Claude and GPT models",
                "description": "Models within this group: Claude Opus, Claude Sonnet, GPT-OSS",
                "buckets": [
                    {
                        "bucketId": "3p-weekly",
                        "displayName": "Weekly Limit Remaining",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 1.0,
                    },
                    {
                        "bucketId": "3p-5h",
                        "displayName": "Five Hour Limit Remaining",
                        "window": "5h",
                        "resetTime": "2026-06-13T01:00:00Z",
                        "remainingFraction": 1.0,
                    },
                ],
            },
            {
                "displayName": "Gemini 4 Argon",
                "description": "For paid Pro plans, Argon quota is separate.",
                "buckets": [
                    {
                        "bucketId": "gemini-argon-wtu-weekly",
                        "displayName": "Gemini 4 Argon Weekly Limit",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 0.863,
                    },
                ],
            },
        ]
    }

    windows = gemini.normalize_windows(payload, now, is_pro=True)

    assert [window["label"] for window in windows] == [
        "gemini-5h",
        "gemini-weekly",
        "other-5h",
        "other-weekly",
        "argon",
    ]
    assert windows[0]["usedPercent"] == 7.0
    assert windows[0]["windowSeconds"] == gemini.FIVE_HOUR_SECONDS
    assert windows[1]["usedPercent"] == 2.0
    assert windows[1]["windowSeconds"] == gemini.WEEK_SECONDS
    assert windows[2]["usedPercent"] == 0.0
    assert windows[3]["usedPercent"] == 0.0
    assert windows[4]["usedPercent"] == 13.7
    assert windows[4]["windowSeconds"] == gemini.WEEK_SECONDS


def test_normalize_windows_with_retrieve_user_quota_summary_free():
    now = datetime(2026, 6, 12, 20, 0, tzinfo=timezone.utc)
    payload = {
        "groups": [
            {
                "displayName": "Gemini Models",
                "description": "Models within this group: Gemini Flash, Gemini Pro",
                "buckets": [
                    {
                        "bucketId": "gemini-weekly",
                        "displayName": "Weekly Limit Remaining",
                        "window": "weekly",
                        "resetTime": "2026-06-17T17:00:00Z",
                        "remainingFraction": 0.0,
                    },
                ],
            },
            {
                "displayName": "Claude and GPT models",
                "description": "Models within this group: Claude Opus, Claude Sonnet, GPT-OSS",
                "buckets": [
                    {
                        "bucketId": "3p-weekly",
                        "displayName": "Weekly Limit Remaining",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 1.0,
                    },
                ],
            },
        ]
    }

    windows = gemini.normalize_windows(payload, now, is_pro=False)

    assert [window["label"] for window in windows] == [
        "gemini-weekly",
        "other-weekly",
    ]
    assert windows[0]["usedPercent"] == 100.0
    assert windows[0]["windowSeconds"] == gemini.WEEK_SECONDS
    assert windows[1]["usedPercent"] == 0.0
    assert windows[1]["windowSeconds"] == gemini.WEEK_SECONDS


def test_normalize_windows_preserves_dedicated_opus_and_claude_groups_separately():
    now = datetime(2026, 6, 12, 20, 0, tzinfo=timezone.utc)
    payload = {
        "groups": [
            {
                "displayName": "Gemini Models",
                "description": "Gemini Flash, Gemini Pro",
                "buckets": [
                    {
                        "bucketId": "gemini-5h",
                        "window": "5h",
                        "resetTime": "2026-06-13T01:00:00Z",
                        "remainingFraction": 0.9,
                    },
                    {
                        "bucketId": "gemini-weekly",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 0.8,
                    },
                ],
            },
            {
                "displayName": "Claude and GPT models",
                "description": "Claude Sonnet, GPT-OSS",
                "buckets": [
                    {
                        "bucketId": "3p-5h",
                        "window": "5h",
                        "resetTime": "2026-06-13T01:00:00Z",
                        "remainingFraction": 0.7,
                    },
                    {
                        "bucketId": "3p-weekly",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 0.6,
                    },
                ],
            },
            {
                "displayName": "Claude Opus",
                "description": "Dedicated Claude Opus pool",
                "buckets": [
                    {
                        "bucketId": "opus-5h",
                        "window": "5h",
                        "resetTime": "2026-06-13T01:00:00Z",
                        "remainingFraction": 0.5,
                    },
                    {
                        "bucketId": "opus-weekly",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 0.4,
                    },
                ],
            },
            {
                "displayName": "Claude Models",
                "description": "Dedicated Claude pool",
                "buckets": [
                    {
                        "bucketId": "weekly",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 0.25,
                    },
                ],
            },
        ]
    }

    windows = gemini.normalize_windows(payload, now, is_pro=True)

    assert [window["label"] for window in windows] == [
        "gemini-5h",
        "gemini-weekly",
        "other-5h",
        "other-weekly",
        "opus-5h",
        "opus-weekly",
        "claude-weekly",
    ]
    by_label = {window["label"]: window["usedPercent"] for window in windows}
    assert by_label["other-5h"] == 30.0
    assert by_label["other-weekly"] == 40.0
    assert by_label["opus-5h"] == 50.0
    assert by_label["opus-weekly"] == 60.0
    assert by_label["claude-weekly"] == 75.0


def test_normalize_windows_preserves_opus_bucket_inside_third_party_group():
    now = datetime(2026, 6, 12, 20, 0, tzinfo=timezone.utc)
    payload = {
        "groups": [
            {
                "displayName": "Third-Party Models",
                "description": "Mixed third-party models",
                "buckets": [
                    {
                        "bucketId": "3p-5h",
                        "window": "5h",
                        "resetTime": "2026-06-13T01:00:00Z",
                        "remainingFraction": 0.9,
                    },
                    {
                        "bucketId": "claude-opus-weekly",
                        "window": "weekly",
                        "resetTime": "2026-06-19T20:00:00Z",
                        "remainingFraction": 0.3,
                    },
                ],
            }
        ]
    }

    windows = gemini.normalize_windows(payload, now, is_pro=True)

    assert [(w["label"], w["usedPercent"]) for w in windows] == [
        ("other-5h", 10.0),
        ("opus-weekly", 70.0),
    ]


def test_normalize_windows_free_tier_combines_into_two_bars():
    now = datetime(2026, 6, 12, 20, 0, tzinfo=timezone.utc)
    payload = {
        "buckets": [
            {
                "modelId": "gemini-2.5-flash",
                "tokenType": "WTUS",
                "remainingFraction": 0.8,
                "resetTime": "2026-06-13T20:00:00Z",
            },
            {
                "modelId": "gemini-3-flash-preview",
                "tokenType": "REQUESTS",
                "remainingFraction": 0.6,
                "resetTime": "2026-06-13T20:00:00Z",
            },
            {
                "modelId": "gemini-3.1-pro-preview",
                "tokenType": "REQUESTS",
                "remainingFraction": 0.9,
                "resetTime": "2026-06-13T18:00:00Z",
            },
            {
                "modelId": "gemini-embedding-001",
                "tokenType": "REQUESTS",
                "remainingFraction": 0.1,
                "resetTime": "2026-06-13T20:00:00Z",
            },
            {
                "modelId": "claude-sonnet-4-6",
                "tokenType": "WTUS",
                "remainingFraction": 0.5,
                "resetTime": "2026-06-13T20:00:00Z",
            },
        ]
    }

    windows = gemini.normalize_windows(payload, now, is_pro=False)

    assert [window["label"] for window in windows] == ["gemini", "other"]
    assert windows[0]["usedPercent"] == 23.3
    assert windows[0]["models"] == [
        "gemini-2.5-flash",
        "gemini-3-flash-preview",
        "gemini-3.1-pro-preview",
    ]
    assert windows[1]["usedPercent"] == 70.0
    assert windows[1]["models"] == ["claude-sonnet-4-6", "gemini-embedding-001"]


def test_plan_type_detects_pro_and_free_tiers():
    assert gemini.plan_type({"paidTier": {"id": "g1-pro-tier", "name": "Google AI Pro"}, "currentTier": {"id": "free-tier"}}) == "pro"
    assert gemini.plan_type({"paidTier": {"id": "g1-plus-tier", "name": "Google AI Plus"}, "currentTier": {"id": "free-tier"}}) == "free"
    assert gemini.plan_type({"currentTier": {"id": "free-tier", "name": "Antigravity"}}) == "free"
    assert gemini.plan_type({"currentTier": {"id": "standard-tier", "name": "Pro User"}}) == "pro"


def test_normalize_windows_uses_fixed_week_for_long_reset():
    now = datetime(2026, 6, 12, 20, 0, tzinfo=timezone.utc)
    payload = {
        "buckets": [
            {
                "modelId": "gemini-2.5-flash",
                "tokenType": "WTUS",
                "remainingFraction": 0.2,
                "resetTime": "2026-06-19T17:12:01Z",
            }
        ]
    }

    windows = gemini.normalize_windows(payload, now)

    assert windows[0]["windowSeconds"] == gemini.WEEK_SECONDS


def test_fetch_account_uses_stale_cache_after_auth_failure(monkeypatch, tmp_path):
    monkeypatch.setattr(gemini, "CACHE_DIR", tmp_path)
    cached = {
        "ok": True,
        "label": "kian",
        "planType": "pro",
        "isSelected": False,
        "windows": [{"label": "gemini", "usedPercent": 25}],
    }
    gemini.write_account_cache(cached)
    monkeypatch.setattr(
        gemini,
        "read_auth",
        lambda label, selected: (_ for _ in ()).throw(RuntimeError("expired token")),
    )

    account = gemini.fetch_account("kian", True)

    assert account["ok"] is True
    assert account["isSelected"] is True
    assert account["staleCache"] is True
    assert "expired token" in account["error"]


def test_selected_account_refreshes_through_agy_after_401(monkeypatch):
    auth_reads = []
    refreshes = []

    def fake_read_auth(label, selected):
        auth_reads.append((label, selected))
        return {"label": label, "access_token": f"token-{len(auth_reads)}"}

    def fake_load_code_assist(auth):
        if auth["access_token"] == "token-1":
            raise gemini.GeminiAuthError("HTTP 401")
        return "project", {"currentTier": {"id": "free-tier"}}

    monkeypatch.setattr(gemini, "read_auth", fake_read_auth)
    monkeypatch.setattr(gemini, "load_code_assist", fake_load_code_assist)
    monkeypatch.setattr(gemini, "fetch_quota", lambda auth, project: {})
    monkeypatch.setattr(
        gemini,
        "normalize_windows",
        lambda payload, *args, **kwargs: [{"label": "gemini", "usedPercent": 10}],
    )
    monkeypatch.setattr(gemini, "write_account_cache", lambda account: None)
    monkeypatch.setattr(gemini, "refresh_selected_auth", refreshes.append)
    monkeypatch.setattr(
        gemini,
        "refresh_inactive_auth",
        lambda label: (_ for _ in ()).throw(AssertionError("selected profile must not run inactive refresh")),
    )
    monkeypatch.setattr(
        gemini,
        "store_keyring_secret",
        lambda *args, **kwargs: (_ for _ in ()).throw(AssertionError("selected refresh must not write keyring")),
    )

    account = gemini.fetch_account("kian", True)

    assert account["ok"] is True
    assert not account.get("staleCache")
    assert auth_reads == [("kian", True), ("kian", True)]
    assert refreshes == ["kian"]


def test_inactive_account_refreshes_through_isolated_agy_after_401(monkeypatch, tmp_path):
    monkeypatch.setattr(gemini, "CACHE_DIR", tmp_path)
    auth_reads = []
    refreshes = []

    def fake_read_auth(label, selected):
        auth_reads.append((label, selected))
        return {"label": label, "access_token": f"token-{len(auth_reads)}"}

    def fake_load_code_assist(auth):
        if auth["access_token"] == "token-1":
            raise gemini.GeminiAuthError("HTTP 401")
        return "project", {"currentTier": {"id": "free-tier"}}

    monkeypatch.setattr(gemini, "read_auth", fake_read_auth)
    monkeypatch.setattr(gemini, "load_code_assist", fake_load_code_assist)
    monkeypatch.setattr(gemini, "fetch_quota", lambda auth, project: {})
    monkeypatch.setattr(
        gemini,
        "normalize_windows",
        lambda payload, *args, **kwargs: [{"label": "gemini-weekly", "usedPercent": 12.0}],
    )
    monkeypatch.setattr(
        gemini,
        "refresh_selected_auth",
        lambda label: (_ for _ in ()).throw(AssertionError("inactive profile must not run selected refresh")),
    )
    monkeypatch.setattr(gemini, "refresh_inactive_auth", refreshes.append)

    account = gemini.fetch_account("kaindamain", False)

    assert account["ok"] is True
    assert account["isSelected"] is False
    assert not account.get("staleCache")
    assert auth_reads == [("kaindamain", False), ("kaindamain", False)]
    assert refreshes == ["kaindamain"]
    assert gemini.read_account_cache("kaindamain")["windows"] == [
        {"label": "gemini-weekly", "usedPercent": 12.0}
    ]


def test_inactive_account_refresh_failure_preserves_stale_cache(monkeypatch, tmp_path):
    monkeypatch.setattr(gemini, "CACHE_DIR", tmp_path)
    cached = {
        "ok": True,
        "label": "kaindamain",
        "planType": "free",
        "isSelected": False,
        "windows": [{"label": "gemini-weekly", "usedPercent": 35.0}],
    }
    gemini.write_account_cache(cached)
    monkeypatch.setattr(gemini, "read_auth", lambda label, selected: {"access_token": "expired"})
    monkeypatch.setattr(
        gemini,
        "load_code_assist",
        lambda auth: (_ for _ in ()).throw(gemini.GeminiAuthError("HTTP 401")),
    )
    monkeypatch.setattr(
        gemini,
        "refresh_inactive_auth",
        lambda label: (_ for _ in ()).throw(RuntimeError("isolated agy credential refresh timed out after 30s")),
    )

    account = gemini.fetch_account("kaindamain", False)

    assert account["ok"] is True
    assert account["isSelected"] is False
    assert account["staleCache"] is True
    assert "timed out" in account["error"]
    assert account["windows"] == cached["windows"]


def test_refresh_selected_auth_runs_agy_models(monkeypatch, tmp_path):
    (tmp_path / "current").write_text("kian\n", encoding="utf-8")
    monkeypatch.setenv("GEMINI_ANTIGRAVITY_STATE_DIR", str(tmp_path))
    monkeypatch.setattr(gemini.shutil, "which", lambda command: "/usr/bin/agy")
    calls = []

    def fake_run(command, **kwargs):
        calls.append((command, kwargs))
        return gemini.subprocess.CompletedProcess(command, 0, stdout="models", stderr="")

    monkeypatch.setattr(gemini.subprocess, "run", fake_run)

    gemini.refresh_selected_auth("kian")

    assert calls[0][0] == ["/usr/bin/agy", "models"]
    assert calls[0][1]["timeout"] == gemini.DEFAULT_AUTH_REFRESH_TIMEOUT_SECONDS


def test_refresh_inactive_auth_isolates_credentials_and_persists_profile(monkeypatch, tmp_path):
    (tmp_path / "profiles").write_text("kian\nkaindamain\n", encoding="utf-8")
    (tmp_path / "current").write_text("kian\n", encoding="utf-8")
    monkeypatch.setenv("GEMINI_ANTIGRAVITY_STATE_DIR", str(tmp_path))
    monkeypatch.setenv("GEMINI_AUTH_REFRESH_TIMEOUT_SECONDS", "17")
    monkeypatch.setenv("DISPLAY", ":0")
    monkeypatch.setenv("WAYLAND_DISPLAY", "wayland-0")
    monkeypatch.setenv("GNOME_KEYRING_CONTROL", "/run/user/1000/keyring")
    monkeypatch.setenv("DBUS_SESSION_BUS_ADDRESS", "unix:path=/run/user/1000/bus")
    monkeypatch.setattr(gemini.shutil, "which", lambda command: "/usr/bin/agy")

    before_raw = credential("old-access", refresh_token="refresh-1", expiry="2026-06-12T17:07:19-04:00")
    after_raw = credential("new-access", refresh_token="refresh-1", expiry="2026-06-12T18:07:19-04:00")
    lookups = []
    stores = []
    observed = {}

    def fake_lookup(service, username):
        lookups.append((service, username))
        assert service == "rotate-antigravity"
        assert username == "kaindamain"
        return before_raw

    def fake_store(label, service, username, secret):
        stores.append((label, service, username, secret))

    def fake_run(command, **kwargs):
        env = kwargs["env"]
        temp_home = Path(env["HOME"])
        token_path = temp_home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
        observed["command"] = command
        observed["timeout"] = kwargs["timeout"]
        observed["stdin"] = kwargs["stdin"]
        observed["temp_home"] = temp_home
        observed["dbus"] = env["DBUS_SESSION_BUS_ADDRESS"]
        observed["stripped"] = {
            key: key in env for key in ("DISPLAY", "WAYLAND_DISPLAY", "GNOME_KEYRING_CONTROL")
        }
        observed["home_mode"] = stat.S_IMODE(temp_home.stat().st_mode)
        observed["cli_mode"] = stat.S_IMODE(token_path.parent.stat().st_mode)
        observed["token_mode"] = stat.S_IMODE(token_path.stat().st_mode)
        observed["before_written"] = token_path.read_text(encoding="utf-8")
        token_path.write_text(after_raw, encoding="utf-8")
        return gemini.subprocess.CompletedProcess(command, 0, stdout="models", stderr="")

    monkeypatch.setattr(gemini, "lookup_keyring_secret", fake_lookup)
    monkeypatch.setattr(gemini, "store_keyring_secret", fake_store)
    monkeypatch.setattr(gemini.subprocess, "run", fake_run)

    gemini.refresh_inactive_auth("kaindamain")

    assert observed["command"] == ["/usr/bin/agy", "models"]
    assert observed["timeout"] == 17
    assert observed["stdin"] is gemini.subprocess.DEVNULL
    assert observed["dbus"] == f"unix:path={observed['temp_home']}/.no-dbus"
    assert observed["stripped"] == {
        "DISPLAY": False,
        "WAYLAND_DISPLAY": False,
        "GNOME_KEYRING_CONTROL": False,
    }
    assert observed["home_mode"] == 0o700
    assert observed["cli_mode"] == 0o700
    assert observed["token_mode"] == 0o600
    assert observed["before_written"] == before_raw
    assert not observed["temp_home"].exists()
    assert lookups == [
        ("rotate-antigravity", "kaindamain"),
        ("rotate-antigravity", "kaindamain"),
    ]
    assert stores == [
        ("antigravity on gemini (kaindamain)", "rotate-antigravity", "kaindamain", after_raw)
    ]
    assert (tmp_path / "current").read_text(encoding="utf-8").strip() == "kian"


@pytest.mark.parametrize(
    ("after_payload", "expected_error"),
    [
        (credential("same-access", refresh_token="refresh-1"), "unchanged"),
        (credential("new-access", refresh_token=None), "dropped refresh_token"),
        ("{not-json", "invalid Antigravity keyring JSON"),
    ],
)
def test_refresh_inactive_auth_rejects_unchanged_or_invalid_result(
    monkeypatch, tmp_path, after_payload, expected_error
):
    (tmp_path / "profiles").write_text("kian\nkaindamain\n", encoding="utf-8")
    (tmp_path / "current").write_text("kian\n", encoding="utf-8")
    monkeypatch.setenv("GEMINI_ANTIGRAVITY_STATE_DIR", str(tmp_path))
    monkeypatch.setattr(gemini.shutil, "which", lambda command: "/usr/bin/agy")

    before_raw = credential("same-access", refresh_token="refresh-1")
    created_home = []
    stores = []

    def fake_run(command, **kwargs):
        temp_home = Path(kwargs["env"]["HOME"])
        created_home.append(temp_home)
        token_path = temp_home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
        token_path.write_text(after_payload, encoding="utf-8")
        return gemini.subprocess.CompletedProcess(command, 0, stdout="", stderr="")

    monkeypatch.setattr(gemini, "lookup_keyring_secret", lambda s, u: before_raw)
    monkeypatch.setattr(gemini, "store_keyring_secret", lambda *args: stores.append(args))
    monkeypatch.setattr(gemini.subprocess, "run", fake_run)

    with pytest.raises(RuntimeError, match=expected_error):
        gemini.refresh_inactive_auth("kaindamain")

    assert not stores
    assert created_home and not created_home[0].exists()


def test_refresh_inactive_auth_cleans_up_and_redacts_on_failure_and_timeout(monkeypatch, tmp_path):
    (tmp_path / "profiles").write_text("kian\nkaindamain\n", encoding="utf-8")
    (tmp_path / "current").write_text("kian\n", encoding="utf-8")
    monkeypatch.setenv("GEMINI_ANTIGRAVITY_STATE_DIR", str(tmp_path))
    monkeypatch.setattr(gemini.shutil, "which", lambda command: "/usr/bin/agy")

    before_raw = credential("secret-access-token", refresh_token="secret-refresh-token")
    stores = []
    monkeypatch.setattr(gemini, "lookup_keyring_secret", lambda s, u: before_raw)
    monkeypatch.setattr(gemini, "store_keyring_secret", lambda *args: stores.append(args))

    homes = []

    def fake_nonzero(command, **kwargs):
        homes.append(Path(kwargs["env"]["HOME"]))
        return gemini.subprocess.CompletedProcess(
            command,
            1,
            stdout="",
            stderr="auth failed for secret-access-token / secret-refresh-token",
        )

    monkeypatch.setattr(gemini.subprocess, "run", fake_nonzero)
    with pytest.raises(RuntimeError) as error_info:
        gemini.refresh_inactive_auth("kaindamain")
    assert "exit code 1" in str(error_info.value)
    assert "secret-access-token" not in str(error_info.value)
    assert "secret-refresh-token" not in str(error_info.value)
    assert not homes[-1].exists()
    assert not stores

    def fake_timeout(command, **kwargs):
        homes.append(Path(kwargs["env"]["HOME"]))
        raise gemini.subprocess.TimeoutExpired(command, kwargs["timeout"])

    monkeypatch.setattr(gemini.subprocess, "run", fake_timeout)
    with pytest.raises(RuntimeError, match="timed out"):
        gemini.refresh_inactive_auth("kaindamain")
    assert not homes[-1].exists()
    assert not stores

    def fake_delete_token(command, **kwargs):
        temp_home = Path(kwargs["env"]["HOME"])
        homes.append(temp_home)
        (temp_home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token").unlink()
        return gemini.subprocess.CompletedProcess(command, 0, stdout="", stderr="")

    monkeypatch.setattr(gemini.subprocess, "run", fake_delete_token)
    with pytest.raises(RuntimeError, match="did not leave a credential file"):
        gemini.refresh_inactive_auth("kaindamain")
    assert not homes[-1].exists()
    assert not stores


@pytest.mark.parametrize("mutation", ["became_current", "removed_profile", "keyring_changed"])
def test_refresh_inactive_auth_aborts_on_concurrent_change(monkeypatch, tmp_path, mutation):
    (tmp_path / "profiles").write_text("kian\nkaindamain\n", encoding="utf-8")
    (tmp_path / "current").write_text("kian\n", encoding="utf-8")
    monkeypatch.setenv("GEMINI_ANTIGRAVITY_STATE_DIR", str(tmp_path))
    monkeypatch.setattr(gemini.shutil, "which", lambda command: "/usr/bin/agy")

    before_raw = credential("old-access", refresh_token="refresh-1")
    newer_raw = credential("newer-concurrent-access", refresh_token="refresh-2")
    after_raw = credential("isolated-new-access", refresh_token="refresh-1")
    keyring_value = [before_raw]
    stores = []

    def fake_run(command, **kwargs):
        temp_home = Path(kwargs["env"]["HOME"])
        token_path = temp_home / ".gemini" / "antigravity-cli" / "antigravity-oauth-token"
        token_path.write_text(after_raw, encoding="utf-8")
        if mutation == "became_current":
            (tmp_path / "current").write_text("kaindamain\n", encoding="utf-8")
        elif mutation == "removed_profile":
            (tmp_path / "profiles").write_text("kian\n", encoding="utf-8")
        elif mutation == "keyring_changed":
            keyring_value[0] = newer_raw
        return gemini.subprocess.CompletedProcess(command, 0, stdout="", stderr="")

    monkeypatch.setattr(gemini, "lookup_keyring_secret", lambda s, u: keyring_value[0])
    monkeypatch.setattr(gemini, "store_keyring_secret", lambda *args: stores.append(args))
    monkeypatch.setattr(gemini.subprocess, "run", fake_run)

    with pytest.raises(RuntimeError):
        gemini.refresh_inactive_auth("kaindamain")

    assert not stores


def test_store_keyring_secret_uses_stdin_and_redacts_errors(monkeypatch):
    monkeypatch.setattr(gemini.shutil, "which", lambda command: "/usr/bin/secret-tool")
    secret = credential("super-secret-token")
    calls = []

    def fake_run(command, **kwargs):
        calls.append((command, kwargs))
        return gemini.subprocess.CompletedProcess(command, 0, stdout="", stderr="")

    monkeypatch.setattr(gemini.subprocess, "run", fake_run)

    gemini.store_keyring_secret(
        "antigravity on gemini (kaindamain)",
        "rotate-antigravity",
        "kaindamain",
        secret,
    )

    command, kwargs = calls[0]
    assert command == [
        "secret-tool",
        "store",
        "--label=antigravity on gemini (kaindamain)",
        "service",
        "rotate-antigravity",
        "username",
        "kaindamain",
    ]
    assert all(secret not in part for part in command)
    assert kwargs["input"] == secret
    assert kwargs["timeout"] == gemini.KEYRING_TIMEOUT_SECONDS

    monkeypatch.setattr(
        gemini.subprocess,
        "run",
        lambda cmd, **kw: gemini.subprocess.CompletedProcess(cmd, 1, stdout="", stderr=f"bad: {secret}"),
    )
    with pytest.raises(RuntimeError) as error_info:
        gemini.store_keyring_secret(
            "antigravity on gemini (kaindamain)",
            "rotate-antigravity",
            "kaindamain",
            secret,
        )
    assert "super-secret-token" not in str(error_info.value)
