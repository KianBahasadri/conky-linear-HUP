#!/usr/bin/env python3
import json
import os
import re
import shutil
import stat
import subprocess
import tempfile
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

import fetch_common as common


ROOT = Path(__file__).resolve().parents[1]
CACHE_DIR = ROOT / "cache"
OUTPUT_PATH = CACHE_DIR / "gemini-usage.json"
RENDER_PATH = CACHE_DIR / "gemini-usage-render.tsv"
LOG_PATH = CACHE_DIR / "conky-rate-limit-panel.log"
DEFAULT_STATE_DIR = Path.home() / ".gemini" / "antigravity-cli" / "rotate-auth"
DEFAULT_ENDPOINT = "https://daily-cloudcode-pa.googleapis.com"
DEFAULT_USER_AGENT = "antigravity/cli/1.4.2"
DEFAULT_AUTH_REFRESH_TIMEOUT_SECONDS = 30
KEYRING_TIMEOUT_SECONDS = 10
MAX_TOKEN_FILE_BYTES = 65536
ISOLATED_REFRESH_STRIP_ENV = (
    "DISPLAY",
    "WAYLAND_DISPLAY",
    "GNOME_KEYRING_CONTROL",
)
API_VERSION = "v1internal"
DAY_SECONDS = 24 * 60 * 60
WEEK_SECONDS = 7 * DAY_SECONDS
PROFILE_PATTERN = re.compile(r"^[A-Za-z0-9._-]+$")


log_event = common.make_logger(LOG_PATH, "fetch_gemini_usage")
as_float = common.as_float
flatten_bars = common.flatten_bars


class GeminiAuthError(RuntimeError):
    pass


def state_dir():
    configured = os.environ.get("GEMINI_ANTIGRAVITY_STATE_DIR", "").strip()
    return Path(configured).expanduser() if configured else DEFAULT_STATE_DIR


def endpoint():
    return os.environ.get("GEMINI_CODE_ASSIST_ENDPOINT", DEFAULT_ENDPOINT).rstrip("/")


def auth_refresh_timeout_seconds():
    configured = os.environ.get("GEMINI_AUTH_REFRESH_TIMEOUT_SECONDS", "")
    return max(1, common.as_int(configured, DEFAULT_AUTH_REFRESH_TIMEOUT_SECONDS))


def read_profiles(path):
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except FileNotFoundError:
        return []
    return sorted({line.strip() for line in lines if PROFILE_PATTERN.fullmatch(line.strip())})


def read_current(path):
    try:
        value = path.read_text(encoding="utf-8").strip()
    except FileNotFoundError:
        return ""
    return value if PROFILE_PATTERN.fullmatch(value) else ""


def discover_profiles():
    directory = state_dir()
    profiles = read_profiles(directory / "profiles")
    current = read_current(directory / "current")
    if profiles:
        return [(profile, profile == current) for profile in profiles]
    return [(os.environ.get("GEMINI_USAGE_LABEL", "").strip() or "default", True)]


def lookup_keyring_secret(service, username):
    if not shutil.which("secret-tool"):
        raise RuntimeError("secret-tool is required for Gemini Antigravity credentials")
    result = subprocess.run(
        ["secret-tool", "lookup", "service", service, "username", username],
        check=False,
        capture_output=True,
        text=True,
        timeout=KEYRING_TIMEOUT_SECONDS,
    )
    if result.returncode != 0 or not result.stdout:
        detail = result.stderr.strip()
        suffix = f": {detail}" if detail else ""
        raise RuntimeError(f"missing keyring item service={service} username={username}{suffix}")
    return result.stdout


def store_keyring_secret(label, service, username, secret):
    if not shutil.which("secret-tool"):
        raise RuntimeError("secret-tool is required for Gemini Antigravity credentials")
    try:
        result = subprocess.run(
            [
                "secret-tool",
                "store",
                f"--label={label}",
                "service",
                service,
                "username",
                username,
            ],
            input=secret,
            check=False,
            capture_output=True,
            text=True,
            timeout=KEYRING_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(
            f"secret-tool store timed out after {KEYRING_TIMEOUT_SECONDS}s "
            f"for service={service} username={username}"
        ) from error
    except OSError as error:
        raise RuntimeError(
            f"secret-tool store failed for service={service} username={username}: {error}"
        ) from error
    if result.returncode != 0:
        detail = _redact_secrets(result.stderr.strip(), secret)
        suffix = f": {detail}" if detail else ""
        raise RuntimeError(f"failed to store keyring item service={service} username={username}{suffix}")


def _parse_keyring_credentials(raw_text, label):
    try:
        raw = json.loads(raw_text)
    except json.JSONDecodeError as error:
        raise RuntimeError(f"invalid Antigravity keyring JSON for {label}: {error}") from error
    if not isinstance(raw, dict):
        raise RuntimeError(f"Antigravity keyring item for {label} is not a JSON object")
    token = raw.get("token")
    if not isinstance(token, dict) or not isinstance(token.get("access_token"), str) or not token["access_token"].strip():
        raise RuntimeError(f"Antigravity keyring item for {label} has no token.access_token")
    return raw


def read_auth(label, is_selected):
    service = "gemini" if is_selected else "rotate-antigravity"
    username = "antigravity" if is_selected else label
    raw = _parse_keyring_credentials(lookup_keyring_secret(service, username), label)
    token = raw["token"]
    return {
        "label": label,
        "access_token": token["access_token"],
        "expiry": token.get("expiry", ""),
        "auth_method": raw.get("auth_method", ""),
    }


def agy_executable():
    configured = os.environ.get("GEMINI_ANTIGRAVITY_CLI", "").strip()
    executable = str(Path(configured).expanduser()) if configured else shutil.which("agy")
    if not executable:
        raise RuntimeError("agy is required to refresh Gemini credentials")
    return executable


def _redact_secrets(text, *secrets):
    redacted = text
    for secret in secrets:
        if isinstance(secret, str) and secret:
            redacted = redacted.replace(secret, "[redacted]")
    return redacted


def _write_private_text(path, content):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as stream:
            fd = -1
            stream.write(content)
    finally:
        if fd >= 0:
            os.close(fd)


def _read_isolated_token_file(path, label):
    if path.is_symlink() or not path.exists():
        raise RuntimeError(f"isolated agy refresh for {label} did not leave a credential file")
    try:
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            raise RuntimeError(f"isolated agy credential path for {label} is not a regular file")
        if info.st_size > MAX_TOKEN_FILE_BYTES:
            raise RuntimeError(f"isolated agy credential file for {label} exceeded size limit")
        raw_text = path.read_text(encoding="utf-8")
    except OSError as error:
        raise RuntimeError(f"failed to read isolated agy credentials for {label}: {error}") from error
    return raw_text, _parse_keyring_credentials(raw_text, label)


def _isolated_agy_env(temp_home):
    env = {
        key: value
        for key, value in os.environ.items()
        if key not in ISOLATED_REFRESH_STRIP_ENV
    }
    env["HOME"] = str(temp_home)
    env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={temp_home}/.no-dbus"
    return env


def _ensure_inactive_profile(label):
    directory = state_dir()
    profiles = read_profiles(directory / "profiles")
    if label not in profiles:
        raise RuntimeError(f"inactive Gemini profile {label} is no longer registered")
    current = read_current(directory / "current")
    if current == label:
        raise RuntimeError(f"inactive Gemini profile {label} became the selected profile")


def refresh_selected_auth(label):
    current = read_current(state_dir() / "current")
    if current and current != label:
        raise RuntimeError(f"selected Gemini profile changed from {label} to {current}")

    executable = agy_executable()
    timeout = auth_refresh_timeout_seconds()
    log_event(f"account={label} refreshing Gemini credentials through agy")
    try:
        result = subprocess.run(
            [executable, "models"],
            check=False,
            capture_output=True,
            text=True,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"agy credential refresh timed out after {timeout}s") from error
    except OSError as error:
        raise RuntimeError(f"agy credential refresh failed: {error}") from error

    if result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        suffix = f": {detail[-500:]}" if detail else ""
        raise RuntimeError(f"agy credential refresh failed with exit code {result.returncode}{suffix}")
    log_event(f"account={label} refreshed Gemini credentials through agy")


def refresh_inactive_auth(label):
    _ensure_inactive_profile(label)
    before_raw = lookup_keyring_secret("rotate-antigravity", label)
    before_data = _parse_keyring_credentials(before_raw, label)
    before_token = before_data["token"]
    before_access = before_token["access_token"].strip()
    before_refresh = before_token.get("refresh_token")

    executable = agy_executable()
    timeout = auth_refresh_timeout_seconds()
    log_event(f"account={label} refreshing inactive Gemini credentials through isolated agy")

    with tempfile.TemporaryDirectory(prefix="gemini-refresh-") as temp_dir:
        temp_home = Path(temp_dir)
        os.chmod(temp_home, 0o700)
        gemini_dir = temp_home / ".gemini"
        cli_dir = gemini_dir / "antigravity-cli"
        gemini_dir.mkdir(mode=0o700, exist_ok=True)
        os.chmod(gemini_dir, 0o700)
        cli_dir.mkdir(mode=0o700, exist_ok=True)
        os.chmod(cli_dir, 0o700)
        token_path = cli_dir / "antigravity-oauth-token"
        _write_private_text(token_path, before_raw)

        try:
            result = subprocess.run(
                [executable, "models"],
                check=False,
                capture_output=True,
                text=True,
                stdin=subprocess.DEVNULL,
                env=_isolated_agy_env(temp_home),
                timeout=timeout,
            )
        except subprocess.TimeoutExpired as error:
            raise RuntimeError(f"isolated agy credential refresh timed out after {timeout}s") from error
        except OSError as error:
            raise RuntimeError(f"isolated agy credential refresh failed: {error}") from error

        if result.returncode != 0:
            detail = _redact_secrets(
                result.stderr.strip() or result.stdout.strip(),
                before_access,
                before_refresh,
            )
            suffix = f": {detail[-500:]}" if detail else ""
            raise RuntimeError(
                f"isolated agy credential refresh failed with exit code {result.returncode}{suffix}"
            )

        after_raw, after_data = _read_isolated_token_file(token_path, label)

    after_token = after_data["token"]
    after_access = after_token["access_token"].strip()
    if after_access == before_access:
        raise RuntimeError(f"isolated agy refresh for {label} left access_token unchanged")
    if isinstance(before_refresh, str) and before_refresh.strip():
        after_refresh = after_token.get("refresh_token")
        if not isinstance(after_refresh, str) or not after_refresh.strip():
            raise RuntimeError(f"isolated agy refresh for {label} dropped refresh_token")

    _ensure_inactive_profile(label)
    current_raw = lookup_keyring_secret("rotate-antigravity", label)
    if current_raw != before_raw:
        raise RuntimeError(f"saved Gemini keyring credentials for {label} changed during refresh")

    store_keyring_secret(
        f"antigravity on gemini ({label})",
        "rotate-antigravity",
        label,
        after_raw,
    )
    log_event(f"account={label} refreshed inactive Gemini credentials through isolated agy")


def request_json(access_token, method, body):
    request = urllib.request.Request(
        f"{endpoint()}/{API_VERSION}:{method}",
        data=json.dumps(body).encode("utf-8"),
        method="POST",
    )
    request.add_header("Authorization", f"Bearer {access_token}")
    request.add_header("Content-Type", "application/json")
    request.add_header("User-Agent", DEFAULT_USER_AGENT)

    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return response.status, json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        body_text = error.read().decode("utf-8", errors="replace")
        try:
            payload = json.loads(body_text)
        except json.JSONDecodeError:
            payload = {"error": body_text[:500]}
        return error.code, payload
    except urllib.error.URLError as error:
        raise RuntimeError(f"Gemini {method} request failed: {error.reason}") from error
    except json.JSONDecodeError as error:
        raise RuntimeError(f"Gemini {method} response was not JSON: {error}") from error


def load_code_assist(auth):
    status, payload = request_json(
        auth["access_token"],
        "loadCodeAssist",
        {
            "metadata": {
                "ideType": "IDE_UNSPECIFIED",
                "platform": "LINUX_AMD64",
                "pluginType": "GEMINI",
            }
        },
    )
    if status in (401, 403):
        raise GeminiAuthError(f"Gemini loadCodeAssist API error: HTTP {status}")
    if status != 200:
        raise RuntimeError(f"Gemini loadCodeAssist API error: HTTP {status}")
    project = payload.get("cloudaicompanionProject", "")
    if not project:
        raise RuntimeError("Gemini loadCodeAssist returned no cloudaicompanionProject")
    return project, payload


FIVE_HOUR_SECONDS = 5 * 60 * 60


def fetch_quota(auth, project):
    status, payload = request_json(auth["access_token"], "retrieveUserQuotaSummary", {"project": project})
    if status in (401, 403):
        raise GeminiAuthError(f"Gemini retrieveUserQuotaSummary API error: HTTP {status}")
    if status == 200 and isinstance(payload, dict) and payload.get("groups"):
        return payload
    status, payload = request_json(auth["access_token"], "retrieveUserQuota", {"project": project})
    if status in (401, 403):
        raise GeminiAuthError(f"Gemini retrieveUserQuota API error: HTTP {status}")
    if status != 200:
        raise RuntimeError(f"Gemini retrieveUserQuota API error: HTTP {status}")
    return payload


def classify_model(model_id, is_pro=True):
    model_id = str(model_id or "").lower()
    if "pro" in model_id or "flash" in model_id:
        return "gemini"
    return "other"


def quota_window_seconds(reset_after_seconds):
    if reset_after_seconds <= FIVE_HOUR_SECONDS:
        return FIVE_HOUR_SECONDS
    return WEEK_SECONDS


def normalize_windows(payload, fetched_at=None, is_pro=True):
    fetched_at = fetched_at or datetime.now(timezone.utc)
    now = int(fetched_at.timestamp())

    # 1. Structured groups format from retrieveUserQuotaSummary
    if isinstance(payload, dict) and payload.get("groups"):
        windows = []
        for group in payload.get("groups", []):
            if not isinstance(group, dict):
                continue
            group_name = str(group.get("displayName", "")).lower()
            is_argon_group = "argon" in group_name
            is_gemini_group = "gemini" in group_name and not is_argon_group
            is_opus_group = "opus" in group_name
            is_combined_3p = any(
                token in group_name for token in ("gpt", "openai", "3p", "other")
            )
            is_claude_group = (
                "claude" in group_name and not is_opus_group and not is_combined_3p
            )
            if is_argon_group:
                prefix = "argon"
            elif is_gemini_group:
                prefix = "gemini"
            elif is_opus_group:
                prefix = "opus"
            elif is_claude_group:
                prefix = "claude"
            else:
                prefix = "other"

            def bucket_sort_key(b):
                w = str(b.get("window", "")).lower()
                bid = str(b.get("bucketId", "")).lower()
                if "5h" in w or "5h" in bid:
                    return 0
                if "week" in w or "week" in bid:
                    return 1
                return 2

            raw_buckets = [b for b in group.get("buckets", []) if isinstance(b, dict)]
            sorted_buckets = sorted(raw_buckets, key=bucket_sort_key)

            for bucket in sorted_buckets:
                reset_at = common.parse_iso_epoch(bucket.get("resetTime"))
                if reset_at <= now:
                    continue
                remaining_fraction = max(0.0, min(1.0, as_float(bucket.get("remainingFraction"))))
                window_type = str(bucket.get("window", "")).lower()
                bucket_id = str(bucket.get("bucketId", "")).lower()
                bucket_name = str(bucket.get("displayName", "")).lower()
                is_5h = "5h" in window_type or "5h" in bucket_id
                window_sec = FIVE_HOUR_SECONDS if is_5h else WEEK_SECONDS
                reset_after_seconds = max(0, reset_at - now)
                used_percent = round((1 - remaining_fraction) * 100, 1)
                is_3p_bucket = any(
                    token in bucket_id for token in ("gpt", "openai", "3p", "other")
                )

                if prefix == "argon" or "argon" in bucket_id:
                    label = "argon-5h" if is_5h else "argon"
                elif prefix == "opus" or "opus" in bucket_id or "opus" in bucket_name:
                    label = "opus-5h" if is_5h else "opus-weekly"
                elif (
                    prefix == "claude"
                    or ("claude" in bucket_id and not is_3p_bucket)
                    or ("claude" in bucket_name and not is_combined_3p and not is_3p_bucket)
                ):
                    label = "claude-5h" if is_5h else "claude-weekly"
                else:
                    label = f"{prefix}-5h" if is_5h else f"{prefix}-weekly"

                windows.append(
                    {
                        "label": label,
                        "usedPercent": used_percent,
                        "remainingPercent": max(0, round(100 - used_percent, 1)),
                        "resetsAt": datetime.fromtimestamp(reset_at, tz=timezone.utc).isoformat(),
                        "resetAtEpoch": reset_at,
                        "resetAfterSeconds": reset_after_seconds,
                        "windowSeconds": window_sec,
                        "models": [str(group.get("description", "")).strip()],
                    }
                )
        return windows

    # 2. Raw model buckets format fallback from retrieveUserQuota
    groups = {}
    for bucket in payload.get("buckets", []) if isinstance(payload, dict) else []:
        if not isinstance(bucket, dict):
            continue
        token_type = str(bucket.get("tokenType", "")).upper()
        if token_type and token_type not in {"REQUESTS", "WTUS"}:
            continue
        model_id = str(bucket.get("modelId", "")).strip()
        if not model_id:
            continue
        reset_at = common.parse_iso_epoch(bucket.get("resetTime"))
        remaining_fraction = max(0.0, min(1.0, as_float(bucket.get("remainingFraction"))))
        if reset_at <= now:
            continue

        label = classify_model(model_id, is_pro=is_pro)
        group = groups.setdefault(
            label,
            {
                "remaining": [],
                "resets": [],
                "models": [],
            },
        )
        group["remaining"].append(remaining_fraction)
        group["resets"].append(reset_at)
        group["models"].append(model_id)

    order = {"gemini": 0, "other": 1}
    windows = []
    for label, group in sorted(groups.items(), key=lambda item: (order.get(item[0], 5), item[0])):
        remaining_fraction = sum(group["remaining"]) / len(group["remaining"])
        reset_at = min(group["resets"])
        reset_after_seconds = max(0, reset_at - now)
        used_percent = round((1 - remaining_fraction) * 100, 1)
        windows.append(
            {
                "label": label,
                "usedPercent": used_percent,
                "remainingPercent": max(0, round(100 - used_percent, 1)),
                "resetsAt": datetime.fromtimestamp(reset_at, tz=timezone.utc).isoformat(),
                "resetAtEpoch": reset_at,
                "resetAfterSeconds": reset_after_seconds,
                "windowSeconds": quota_window_seconds(reset_after_seconds),
                "models": sorted(set(group["models"])),
            }
        )
    return windows


def plan_type(load_payload):
    if not isinstance(load_payload, dict):
        return "free"
    paid_tier = load_payload.get("paidTier") or {}
    paid_id = str(paid_tier.get("id", "")).lower()
    paid_name = str(paid_tier.get("name", "")).lower()
    if "pro" in paid_id or "pro" in paid_name or "ultra" in paid_id or "ultra" in paid_name:
        return "pro"

    current_tier = load_payload.get("currentTier") or {}
    curr_id = str(current_tier.get("id", "")).lower()
    curr_name = str(current_tier.get("name", "")).lower()
    if "pro" in curr_id or "pro" in curr_name:
        return "pro"
    if "free" in curr_id or "free" in curr_name or "plus" in paid_id or "plus" in paid_name:
        return "free"
    return paid_name or paid_id or curr_name or curr_id or "free"


def safe_cache_label(label):
    safe = re.sub(r"[^A-Za-z0-9_.-]+", "_", label).strip("._")
    return safe or "default"


def account_cache_path(label):
    return CACHE_DIR / f"gemini-usage-cache-{safe_cache_label(label)}.json"


def read_account_cache(label):
    try:
        return json.loads(account_cache_path(label).read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError):
        return None


def write_account_cache(account):
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    common.atomic_write_json(account_cache_path(account["label"]), account)


def normalize_error(label, message, is_selected=False):
    return {
        "ok": False,
        "label": label,
        "error": message,
        "isSelected": is_selected,
        "windows": [],
    }


def fetch_fresh_account(label, is_selected):
    auth = read_auth(label, is_selected)
    project, load_payload = load_code_assist(auth)
    quota_payload = fetch_quota(auth, project)
    plan = plan_type(load_payload)
    windows = normalize_windows(quota_payload, is_pro=(plan == "pro"))
    if not windows:
        raise RuntimeError("Gemini quota API returned no active request buckets")
    account = {
        "ok": True,
        "label": label,
        "planType": plan,
        "isSelected": is_selected,
        "windows": windows,
    }
    write_account_cache(account)
    log_event(
        f"account={label} completed plan={account['planType'] or 'unknown'} "
        f"windows={len(windows)} selected={is_selected}"
    )
    return account


def fetch_account(label, is_selected):
    try:
        try:
            return fetch_fresh_account(label, is_selected)
        except GeminiAuthError:
            if is_selected:
                refresh_selected_auth(label)
            else:
                refresh_inactive_auth(label)
            return fetch_fresh_account(label, is_selected)
    except Exception as error:
        cached = read_account_cache(label)
        if isinstance(cached, dict) and cached.get("windows"):
            cached["isSelected"] = is_selected
            cached["staleCache"] = True
            cached["error"] = f"using stale cache after {error}"
            log_event(f"account={label} using stale Gemini cache after error: {error}")
            return cached
        return normalize_error(label, str(error), is_selected)


def write_error(message):
    output = {
        "updatedAt": datetime.now(timezone.utc).isoformat(),
        "provider": "Gemini",
        "ok": False,
        "error": message,
        "accounts": [],
        "bars": [],
    }
    common.write_usage_outputs(OUTPUT_PATH, RENDER_PATH, output)
    log_event(f"error: {message}")


def main():
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    common.load_env()
    profiles = discover_profiles()
    labels = ",".join(label for label, _ in profiles)
    log_event(f"starting Gemini usage fetch accounts={labels or 'none'}")

    try:
        accounts = [fetch_account(label, is_selected) for label, is_selected in profiles]
        ok_count = sum(1 for account in accounts if account.get("ok"))
        errors = [account.get("error", "") for account in accounts if not account.get("ok")]
        output = {
            "updatedAt": datetime.now(timezone.utc).isoformat(),
            "provider": "Gemini",
            "ok": ok_count > 0,
            "error": "; ".join(error for error in errors if error),
            "accounts": accounts,
            "bars": flatten_bars(accounts),
        }
        common.write_usage_outputs(OUTPUT_PATH, RENDER_PATH, output)
        log_event(f"completed fetch accounts={len(accounts)} ok={ok_count} wrote={OUTPUT_PATH.name}")
        print(json.dumps(output, indent=2))
        return 0 if ok_count > 0 else 1
    except Exception as error:
        write_error(f"Gemini usage fetch failed: {error}")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
