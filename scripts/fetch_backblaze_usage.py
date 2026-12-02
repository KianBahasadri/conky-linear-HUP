#!/usr/bin/env python3
import base64
import calendar
import csv
import io
import json
import os
import re
import urllib.error
import urllib.parse
import urllib.request
from datetime import date, datetime, timezone
from pathlib import Path

import fetch_common as common


ROOT = Path(__file__).resolve().parents[1]
CACHE_DIR = ROOT / "cache"
OUTPUT_PATH = CACHE_DIR / "backblaze-usage.json"
RENDER_PATH = CACHE_DIR / "backblaze-usage-render.tsv"
LOG_PATH = CACHE_DIR / "conky-rate-limit-panel.log"
USAGE_CACHE_PATH = CACHE_DIR / "backblaze-usage-cache.json"

AUTHORIZE_URL = "https://api.backblazeb2.com/b2api/v3/b2_authorize_account"
KEY_ID_ENV = "B2_APPLICATION_KEY_ID"
APP_KEY_ENV = "B2_APPLICATION_KEY"
BUCKET_ENV = "BACKBLAZE_REPORTS_BUCKET"
LABEL_ENV = "BACKBLAZE_USAGE_LABEL"
CYCLE_DAY_ENV = "BACKBLAZE_BILLING_CYCLE_DAY"
API_URL_ENV = "BACKBLAZE_API_URL"
TIMEOUT_ENV = "BACKBLAZE_TIMEOUT_SECONDS"

# Backblaze B2 grants free egress up to 3x average monthly stored volume
# (measured in byte-hours over the billing cycle) and bills decimal GB (10^9).
FREE_EGRESS_STORAGE_MULTIPLIER = 3.0
BYTES_PER_GB = 1_000_000_000
CAUTION_PERCENT = 80.0

_DATE_RE = re.compile(r"(?:^|/)(\d{4}-\d{2}-\d{2})(?:/|_|\.|$)")
_SI_UNITS = (
    ("PB", 1_000_000_000_000_000),
    ("TB", 1_000_000_000_000),
    ("GB", 1_000_000_000),
    ("MB", 1_000_000),
    ("KB", 1_000),
    ("B", 1),
)

log_event = common.make_logger(LOG_PATH, "fetch_backblaze_usage")
flatten_bars = common.flatten_bars


def _timeout_seconds():
    raw = os.environ.get(TIMEOUT_ENV, "").strip()
    if not raw:
        return 15
    try:
        value = float(raw)
    except ValueError:
        return 15
    return max(1.0, value)


def _billing_cycle_day():
    raw = os.environ.get(CYCLE_DAY_ENV, "").strip()
    if not raw:
        return 1
    try:
        day = int(raw)
    except ValueError:
        return 1
    return max(1, min(31, day))


def _clamp_day(year, month, day):
    return min(day, calendar.monthrange(year, month)[1])


def compute_billing_period(now_utc=None, cycle_day=1):
    """Return UTC (period_start, period_end) covering `now_utc` for `cycle_day`."""
    now_utc = now_utc or datetime.now(timezone.utc)
    if now_utc.tzinfo is None:
        now_utc = now_utc.replace(tzinfo=timezone.utc)
    else:
        now_utc = now_utc.astimezone(timezone.utc)
    cycle_day = max(1, min(31, int(cycle_day or 1)))

    this_month_reset = datetime(
        now_utc.year,
        now_utc.month,
        _clamp_day(now_utc.year, now_utc.month, cycle_day),
        0,
        0,
        0,
        tzinfo=timezone.utc,
    )
    if now_utc >= this_month_reset:
        start = this_month_reset
        next_year = now_utc.year + (1 if now_utc.month == 12 else 0)
        next_month = 1 if now_utc.month == 12 else now_utc.month + 1
        end = datetime(
            next_year,
            next_month,
            _clamp_day(next_year, next_month, cycle_day),
            0,
            0,
            0,
            tzinfo=timezone.utc,
        )
    else:
        end = this_month_reset
        prev_year = now_utc.year - (1 if now_utc.month == 1 else 0)
        prev_month = 12 if now_utc.month == 1 else now_utc.month - 1
        start = datetime(
            prev_year,
            prev_month,
            _clamp_day(prev_year, prev_month, cycle_day),
            0,
            0,
            0,
            tzinfo=timezone.utc,
        )
    return start, end


def resolve_credentials():
    """Return (key_id, app_key), or (None, None) when Backblaze is unconfigured."""
    key_id = os.environ.get(KEY_ID_ENV, "").strip()
    app_key = os.environ.get(APP_KEY_ENV, "").strip()
    if not key_id and not app_key:
        return None, None
    if not key_id:
        raise RuntimeError(f"{KEY_ID_ENV} is unset while {APP_KEY_ENV} is set")
    if not app_key:
        raise RuntimeError(f"{APP_KEY_ENV} is unset while {KEY_ID_ENV} is set")
    return key_id, app_key


def _http_error_message(context, error):
    message = f"{context} returned HTTP {error.code}"
    try:
        payload = json.loads(error.read().decode("utf-8", errors="replace"))
    except (json.JSONDecodeError, OSError, UnicodeError):
        payload = None
    finally:
        error.close()
    if isinstance(payload, dict):
        detail = payload.get("message") or payload.get("code")
        if isinstance(detail, str) and detail.strip():
            message = f"{context}: {detail.strip()}"
    return message


def _request_json(url, headers=None, body=None, context="Backblaze B2 API", timeout=15):
    data = json.dumps(body).encode("utf-8") if body is not None else None
    req_headers = {"Accept": "application/json", **(headers or {})}
    if data is not None:
        req_headers.setdefault("Content-Type", "application/json")
    request = urllib.request.Request(url, data=data, headers=req_headers)
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        raise RuntimeError(_http_error_message(context, error)) from error
    except urllib.error.URLError as error:
        raise RuntimeError(f"{context} failed: {error.reason}") from error
    except json.JSONDecodeError as error:
        raise RuntimeError(f"{context} response was not JSON") from error


def _request_text(url, headers=None, context="Backblaze B2 download", timeout=15):
    request = urllib.request.Request(url, headers=headers or {})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return response.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as error:
        raise RuntimeError(_http_error_message(context, error)) from error
    except urllib.error.URLError as error:
        raise RuntimeError(f"{context} failed: {error.reason}") from error


def authorize_account(key_id, app_key, timeout=15):
    authorize_url = os.environ.get(API_URL_ENV, "").strip() or AUTHORIZE_URL
    basic = base64.b64encode(f"{key_id}:{app_key}".encode("utf-8")).decode("ascii")
    payload = _request_json(
        authorize_url,
        headers={"Authorization": f"Basic {basic}"},
        context="Backblaze B2 authorize",
        timeout=timeout,
    )
    if not isinstance(payload, dict):
        raise RuntimeError("Backblaze B2 authorize response was invalid")
    storage = (payload.get("apiInfo") or {}).get("storageApi")
    if not isinstance(storage, dict):
        # Compatibility fallback for B2 v2-shaped responses in tests or proxies.
        storage = payload
    api_url = str(storage.get("apiUrl") or "").rstrip("/")
    download_url = str(storage.get("downloadUrl") or "").rstrip("/")
    token = str(payload.get("authorizationToken") or "")
    account_id = str(payload.get("accountId") or "")
    if not api_url or not download_url or not token or not account_id:
        raise RuntimeError("Backblaze B2 authorize response is missing required endpoints")
    return {
        "accountId": account_id,
        "authorizationToken": token,
        "apiUrl": api_url,
        "downloadUrl": download_url,
        "bucketId": storage.get("bucketId") or None,
        "bucketName": storage.get("bucketName") or None,
        "capabilities": list(storage.get("capabilities") or []),
    }


def list_buckets(auth, timeout=15):
    payload = _request_json(
        f"{auth['apiUrl']}/b2api/v3/b2_list_buckets",
        headers={"Authorization": auth["authorizationToken"]},
        body={"accountId": auth["accountId"], "bucketTypes": ["all"]},
        context="Backblaze B2 list buckets",
        timeout=timeout,
    )
    buckets = payload.get("buckets") if isinstance(payload, dict) else None
    return buckets if isinstance(buckets, list) else []


def find_reports_bucket(auth, explicit_bucket_name=None, timeout=15):
    explicit = (explicit_bucket_name or "").strip()
    if auth.get("bucketId") and auth.get("bucketName"):
        if not explicit or auth["bucketName"] == explicit:
            return auth["bucketId"], auth["bucketName"]
        return None, None

    buckets = list_buckets(auth, timeout=timeout)
    by_name = {
        str(bucket.get("bucketName") or ""): str(bucket.get("bucketId") or "")
        for bucket in buckets
        if isinstance(bucket, dict) and bucket.get("bucketId") and bucket.get("bucketName")
    }
    if explicit:
        bucket_id = by_name.get(explicit)
        return (bucket_id, explicit) if bucket_id else (None, None)

    for candidate in (f"b2-reports-{auth['accountId']}", "b2-reports"):
        if candidate in by_name:
            return by_name[candidate], candidate
    for name in sorted(by_name):
        if name.startswith("b2-reports"):
            return by_name[name], name
    return None, None


def list_report_files(auth, bucket_id, start_date, end_date, timeout=15):
    """List daily usage CSV files in `bucket_id` covering `[start_date, end_date)`."""
    matched = []
    start_file_name = f"{start_date.isoformat()}/"
    next_file_name = start_file_name
    seen_cursors = set()

    while True:
        body = {
            "bucketId": bucket_id,
            "maxFileCount": 1000,
        }
        if next_file_name:
            body["startFileName"] = next_file_name
        payload = _request_json(
            f"{auth['apiUrl']}/b2api/v3/b2_list_file_names",
            headers={"Authorization": auth["authorizationToken"]},
            body=body,
            context="Backblaze B2 list report files",
            timeout=timeout,
        )
        files = payload.get("files") if isinstance(payload, dict) else None
        if not isinstance(files, list):
            break
        for item in files:
            if not isinstance(item, dict):
                continue
            if item.get("action") and item.get("action") != "upload":
                continue
            name = str(item.get("fileName") or "")
            if not is_usage_report_file(name):
                continue
            file_date = report_file_date(name)
            if file_date is None:
                continue
            if start_date <= file_date < end_date:
                matched.append(
                    {
                        "fileName": name,
                        "fileId": str(item.get("fileId") or ""),
                        "contentSha1": str(item.get("contentSha1") or ""),
                        "uploadTimestamp": common.as_int(item.get("uploadTimestamp")),
                        "date": file_date.isoformat(),
                    }
                )
        cursor = payload.get("nextFileName") if isinstance(payload, dict) else None
        if not cursor or cursor in seen_cursors:
            break
        cursor_date = report_file_date(str(cursor))
        if cursor_date is not None and cursor_date >= end_date:
            break
        seen_cursors.add(cursor)
        next_file_name = str(cursor)

    # If files don't use YYYY-MM-DD/ prefixes (e.g. nested under another prefix),
    # retry once from the bucket root when the date-prefixed scan returned nothing.
    if not matched and start_file_name:
        return _list_report_files_from_root(auth, bucket_id, start_date, end_date, timeout=timeout)
    return matched


def _list_report_files_from_root(auth, bucket_id, start_date, end_date, timeout=15):
    matched = []
    next_file_name = None
    seen_cursors = set()
    while True:
        body = {"bucketId": bucket_id, "maxFileCount": 1000}
        if next_file_name:
            body["startFileName"] = next_file_name
        payload = _request_json(
            f"{auth['apiUrl']}/b2api/v3/b2_list_file_names",
            headers={"Authorization": auth["authorizationToken"]},
            body=body,
            context="Backblaze B2 list report files",
            timeout=timeout,
        )
        files = payload.get("files") if isinstance(payload, dict) else None
        if not isinstance(files, list):
            break
        for item in files:
            if not isinstance(item, dict):
                continue
            if item.get("action") and item.get("action") != "upload":
                continue
            name = str(item.get("fileName") or "")
            if not is_usage_report_file(name):
                continue
            file_date = report_file_date(name)
            if file_date is not None and start_date <= file_date < end_date:
                matched.append(
                    {
                        "fileName": name,
                        "fileId": str(item.get("fileId") or ""),
                        "contentSha1": str(item.get("contentSha1") or ""),
                        "uploadTimestamp": common.as_int(item.get("uploadTimestamp")),
                        "date": file_date.isoformat(),
                    }
                )
        cursor = payload.get("nextFileName") if isinstance(payload, dict) else None
        if not cursor or cursor in seen_cursors:
            break
        seen_cursors.add(cursor)
        next_file_name = str(cursor)
    return matched


def report_file_date(file_name):
    match = _DATE_RE.search(str(file_name or ""))
    if not match:
        return None
    try:
        return date.fromisoformat(match.group(1))
    except ValueError:
        return None


def is_usage_report_file(file_name):
    base = Path(str(file_name or "")).name.lower()
    if not base.endswith(".csv"):
        return False
    if "reportinglocations" in base or base.startswith("usage.audit") or base.startswith("usage.groups"):
        return False
    return base.startswith("usage.") or base == "usage.csv"


def download_report_csv(auth, bucket_name, file_name, timeout=15):
    encoded_bucket = urllib.parse.quote(bucket_name, safe="")
    encoded_file = urllib.parse.quote(file_name, safe="/")
    url = f"{auth['downloadUrl']}/file/{encoded_bucket}/{encoded_file}"
    return _request_text(
        url,
        headers={"Authorization": auth["authorizationToken"]},
        context=f"Backblaze B2 download {file_name}",
        timeout=timeout,
    )


def _row_number(row, *keys):
    for key in keys:
        raw = row.get(key)
        if raw is not None and str(raw).strip() != "":
            return common.as_float(raw, 0.0), True
    return 0.0, False


def parse_usage_report_csv(csv_text, default_date=None):
    """Parse one Backblaze Daily Usage Report CSV into per-date totals.

    Backblaze recommends reading columns by header name rather than position.
    A report may contain both per-bucket rows (non-empty `bucket_id`) and
    account-level rows (empty `bucket_id`). Per-bucket rows are summed for
    storage and downloads when present so account summary rows are never
    double-counted; account-level rows are used when no per-bucket rows carry
    storage/download figures.
    """
    reader = csv.DictReader(io.StringIO(csv_text.lstrip("\ufeff")))
    if not reader.fieldnames:
        return {}

    grouped = {}
    for raw_row in reader:
        if not isinstance(raw_row, dict):
            continue
        row = {
            (k.strip().lower() if isinstance(k, str) else ""): (
                v.strip() if isinstance(v, str) else ""
            )
            for k, v in raw_row.items()
            if k is not None
        }
        day = row.get("date") or default_date or ""
        if not day:
            continue
        try:
            date.fromisoformat(day)
        except ValueError:
            continue

        bucket_id = row.get("bucket_id") or row.get("bucket_name") or ""
        is_bucket = bool(bucket_id)

        storage_bh, has_storage_bh = _row_number(row, "storage_byte_hours")
        stored_gb, has_stored_gb = _row_number(row, "stored_gb")
        if not has_storage_bh and has_stored_gb:
            storage_bh = stored_gb * BYTES_PER_GB * 24.0

        dl_bytes, has_dl_bytes = _row_number(row, "downloaded_bytes")
        dl_gb, has_dl_gb = _row_number(row, "downloaded_gb")
        if not has_dl_bytes and has_dl_gb:
            dl_bytes = dl_gb * BYTES_PER_GB

        favored_bytes, _ = _row_number(row, "downloaded_favored_bytes")

        entry = grouped.setdefault(
            day,
            {
                "bucket_count": 0,
                "bucket_storage_bh": 0.0,
                "bucket_dl_bytes": 0.0,
                "bucket_favored_bytes": 0.0,
                "account_storage_bh": 0.0,
                "account_dl_bytes": 0.0,
                "account_favored_bytes": 0.0,
            },
        )
        if is_bucket:
            entry["bucket_count"] += 1
            entry["bucket_storage_bh"] += max(0.0, storage_bh)
            entry["bucket_dl_bytes"] += max(0.0, dl_bytes)
            entry["bucket_favored_bytes"] += max(0.0, favored_bytes)
        else:
            entry["account_storage_bh"] += max(0.0, storage_bh)
            entry["account_dl_bytes"] += max(0.0, dl_bytes)
            entry["account_favored_bytes"] += max(0.0, favored_bytes)

    daily = {}
    for day, entry in grouped.items():
        use_bucket_storage = entry["bucket_count"] > 0 and (
            entry["bucket_storage_bh"] > 0 or entry["account_storage_bh"] <= 0
        )
        use_bucket_dl = entry["bucket_count"] > 0 and (
            entry["bucket_dl_bytes"] > 0 or entry["account_dl_bytes"] <= 0
        )
        use_bucket_favored = entry["bucket_count"] > 0 and (
            entry["bucket_favored_bytes"] > 0 or entry["account_favored_bytes"] <= 0
        )
        daily[day] = {
            "storageByteHours": (
                entry["bucket_storage_bh"] if use_bucket_storage else entry["account_storage_bh"]
            ),
            "downloadedBytes": (
                entry["bucket_dl_bytes"] if use_bucket_dl else entry["account_dl_bytes"]
            ),
            "favoredDownloadedBytes": (
                entry["bucket_favored_bytes"]
                if use_bucket_favored
                else entry["account_favored_bytes"]
            ),
        }
    return daily


def _pick_unit(num_bytes):
    value = abs(float(num_bytes))
    for unit, scale in _SI_UNITS:
        if value >= scale or unit == "B":
            return unit, scale
    return "B", 1


def _format_scalar(value):
    if value == 0:
        return "0"
    if value >= 100:
        return f"{value:.0f}"
    if value >= 10:
        text = f"{value:.1f}"
    else:
        text = f"{value:.2f}"
    return text.rstrip("0").rstrip(".")


def format_bytes(num_bytes):
    value = max(0.0, float(num_bytes))
    unit, scale = _pick_unit(value)
    if unit == "B":
        return f"{int(round(value))} B"
    return f"{_format_scalar(value / scale)} {unit}"


def format_egress_label(used_bytes, allowance_bytes, used_percent):
    """Compact readout showing egress used vs free allowance and near/over status."""
    used = max(0.0, float(used_bytes))
    allowance = max(0.0, float(allowance_bytes))

    if allowance <= 0:
        if used <= 0:
            return "0 / 0 B"
        return f"{format_bytes(used)} / 0 B (over)"

    used_unit, used_scale = _pick_unit(used)
    allow_unit, allow_scale = _pick_unit(allowance)
    if used == 0:
        pair = f"0 / {format_bytes(allowance)}"
    elif used_unit == allow_unit and allow_unit != "B":
        pair = f"{_format_scalar(used / allow_scale)} / {_format_scalar(allowance / allow_scale)} {allow_unit}"
    else:
        pair = f"{format_bytes(used)} / {format_bytes(allowance)}"

    if used > allowance:
        return f"{pair} (+{format_bytes(used - allowance)})"
    if used_percent >= 100.0:
        return f"{pair} (100%)"
    if used_percent >= CAUTION_PERCENT:
        return f"{pair} ({used_percent:.0f}%)"
    return pair


def summarize_billing_period(daily_totals, period_start, period_end, now_utc=None):
    """Aggregate daily usage records for `[period_start, period_end)` into a window."""
    now_utc = now_utc or datetime.now(timezone.utc)
    if now_utc.tzinfo is None:
        now_utc = now_utc.replace(tzinfo=timezone.utc)
    else:
        now_utc = now_utc.astimezone(timezone.utc)

    start_day = period_start.date()
    end_day = period_end.date()
    in_period = []
    for day_str, metrics in sorted(daily_totals.items()):
        try:
            day = date.fromisoformat(day_str)
        except ValueError:
            continue
        if start_day <= day < end_day:
            in_period.append((day_str, metrics))

    if not in_period:
        return None

    total_storage_bh = sum(max(0.0, float(m.get("storageByteHours", 0.0))) for _, m in in_period)
    total_egress_bytes = sum(max(0.0, float(m.get("downloadedBytes", 0.0))) for _, m in in_period)
    total_favored_bytes = sum(
        max(0.0, float(m.get("favoredDownloadedBytes", 0.0))) for _, m in in_period
    )
    reported_days = len(in_period)
    average_stored_bytes = total_storage_bh / (reported_days * 24.0)
    free_allowance_bytes = average_stored_bytes * FREE_EGRESS_STORAGE_MULTIPLIER

    if free_allowance_bytes > 0:
        used_percent = (total_egress_bytes / free_allowance_bytes) * 100.0
    elif total_egress_bytes > 0:
        used_percent = 100.0
    else:
        used_percent = 0.0

    used_percent_rounded = round(used_percent, 1)
    remaining_percent = round(max(0.0, 100.0 - used_percent), 1)
    window_seconds = int((period_end - period_start).total_seconds())
    reset_epoch = int(period_end.timestamp())
    remaining_seconds = max(0, reset_epoch - int(now_utc.timestamp()))

    if total_egress_bytes > free_allowance_bytes and (free_allowance_bytes > 0 or total_egress_bytes > 0):
        status = "over"
    elif used_percent >= 100.0 and total_egress_bytes > 0:
        status = "limit"
    elif used_percent >= CAUTION_PERCENT:
        status = "near"
    else:
        status = "ok"

    window = {
        "label": "monthly",
        "displayLabel": format_egress_label(
            total_egress_bytes, free_allowance_bytes, used_percent
        ),
        "usedPercent": used_percent_rounded,
        "remainingPercent": remaining_percent,
        "resetsAt": period_end.isoformat(),
        "resetAtEpoch": reset_epoch,
        "resetAfterSeconds": remaining_seconds,
        "windowSeconds": window_seconds,
    }
    summary = {
        "periodStart": period_start.date().isoformat(),
        "periodEnd": period_end.date().isoformat(),
        "reportedDays": reported_days,
        "latestReportDate": in_period[-1][0],
        "averageStoredBytes": round(average_stored_bytes),
        "freeEgressAllowanceBytes": round(free_allowance_bytes),
        "egressUsedBytes": round(total_egress_bytes),
        "favoredEgressBytes": round(total_favored_bytes),
        "overageBytes": max(0, round(total_egress_bytes - free_allowance_bytes)),
        "usedPercent": used_percent_rounded,
        "status": status,
    }
    return window, summary


def load_cache():
    try:
        raw = json.loads(USAGE_CACHE_PATH.read_text(encoding="utf-8"))
        return raw if isinstance(raw, dict) else {}
    except (FileNotFoundError, json.JSONDecodeError, OSError, UnicodeError):
        return {}


def save_cache(cache_data):
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        common.atomic_write_json(USAGE_CACHE_PATH, cache_data)
    except OSError:
        pass


def fetch_usage(key_id, app_key, now_utc=None, cycle_day=1, explicit_bucket_name=None, timeout=15):
    """Fetch current-billing-period Backblaze B2 egress usage and allowance."""
    now_utc = now_utc or datetime.now(timezone.utc)
    if now_utc.tzinfo is None:
        now_utc = now_utc.replace(tzinfo=timezone.utc)
    else:
        now_utc = now_utc.astimezone(timezone.utc)

    period_start, period_end = compute_billing_period(now_utc, cycle_day=cycle_day)
    auth = authorize_account(key_id, app_key, timeout=timeout)
    bucket_id, bucket_name = find_reports_bucket(
        auth, explicit_bucket_name=explicit_bucket_name, timeout=timeout
    )
    if not bucket_id or not bucket_name:
        raise RuntimeError(
            "Waiting for Backblaze b2-reports bucket (no daily usage reports yet)"
        )

    files = list_report_files(
        auth, bucket_id, period_start.date(), period_end.date(), timeout=timeout
    )
    if not files:
        raise RuntimeError(
            f"Waiting for Backblaze daily usage report in {bucket_name} for {period_start.date().isoformat()}"
        )

    cache = load_cache()
    cached_files = cache.get("files") if isinstance(cache.get("files"), dict) else {}
    updated_files = {}
    daily_totals = {}

    for item in files:
        file_name = item["fileName"]
        cache_key = f"{auth['accountId']}:{bucket_id}:{file_name}"
        fingerprint = f"{item['fileId']}:{item['contentSha1']}:{item['uploadTimestamp']}"
        cached = cached_files.get(cache_key)
        if (
            isinstance(cached, dict)
            and cached.get("fingerprint") == fingerprint
            and isinstance(cached.get("daily"), dict)
        ):
            parsed = cached["daily"]
        else:
            csv_text = download_report_csv(auth, bucket_name, file_name, timeout=timeout)
            parsed = parse_usage_report_csv(csv_text, default_date=item["date"])
        updated_files[cache_key] = {"fingerprint": fingerprint, "daily": parsed}
        for day_str, metrics in parsed.items():
            # Keep the latest file's numbers for a given day if multiple files exist.
            daily_totals[day_str] = metrics

    result = summarize_billing_period(daily_totals, period_start, period_end, now_utc=now_utc)
    if result is None:
        raise RuntimeError(
            f"No usable daily rows found in {bucket_name} for {period_start.date().isoformat()}"
        )

    window, summary = result
    summary["reportsBucket"] = bucket_name
    save_cache(
        {
            "fetched_at": int(now_utc.timestamp()),
            "account_id": auth["accountId"],
            "period_start": period_start.date().isoformat(),
            "files": updated_files,
            "last_window": window,
            "last_summary": summary,
        }
    )
    return auth["accountId"], [window], summary


def load_stale_snapshot(now_utc=None, cycle_day=1):
    now_utc = now_utc or datetime.now(timezone.utc)
    period_start, _period_end = compute_billing_period(now_utc, cycle_day=cycle_day)
    cache = load_cache()
    if cache.get("period_start") != period_start.date().isoformat():
        return None
    window = cache.get("last_window")
    summary = cache.get("last_summary")
    if isinstance(window, dict):
        return (
            str(cache.get("account_id") or ""),
            [window],
            summary if isinstance(summary, dict) else None,
        )
    return None


def account_payload(label, windows, stale=False, error="", ok=True, account_id=""):
    account = {
        "ok": ok,
        "label": label,
        "email": "",
        "accountId": account_id,
        "planType": "b2",
        "isSelected": True,
        "windows": windows,
        "staleCache": stale,
    }
    if error:
        account["error"] = error
    return account


def write_unconfigured():
    output = {
        "updatedAt": datetime.now(timezone.utc).isoformat(),
        "provider": "Backblaze",
        "ok": True,
        "accounts": [],
        "bars": [],
    }
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    common.write_usage_outputs(OUTPUT_PATH, RENDER_PATH, output)
    log_event("skipped: B2_APPLICATION_KEY_ID and B2_APPLICATION_KEY are unset")


def write_error(message, label="egress"):
    account = account_payload(label, [], stale=True, error=message, ok=False)
    output = {
        "updatedAt": datetime.now(timezone.utc).isoformat(),
        "provider": "Backblaze",
        "ok": False,
        "error": message,
        "accounts": [account],
        "bars": flatten_bars([account]),
    }
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    common.write_usage_outputs(OUTPUT_PATH, RENDER_PATH, output)
    log_event(f"error: {message}")


def main():
    CACHE_DIR.mkdir(parents=True, exist_ok=True)
    common.load_env()
    label = os.environ.get(LABEL_ENV, "egress").strip() or "egress"
    explicit_bucket = os.environ.get(BUCKET_ENV, "").strip() or None
    cycle_day = _billing_cycle_day()
    timeout = _timeout_seconds()

    try:
        key_id, app_key = resolve_credentials()
    except Exception as error:
        write_error(str(error), label=label)
        return 1

    if not key_id and not app_key:
        write_unconfigured()
        return 0

    try:
        account_id, windows, summary = fetch_usage(
            key_id,
            app_key,
            cycle_day=cycle_day,
            explicit_bucket_name=explicit_bucket,
            timeout=timeout,
        )
        account = account_payload(label, windows, account_id=account_id)
        output = {
            "updatedAt": datetime.now(timezone.utc).isoformat(),
            "provider": "Backblaze",
            "ok": True,
            "summary": summary,
            "accounts": [account],
            "bars": flatten_bars([account]),
        }
        common.write_usage_outputs(OUTPUT_PATH, RENDER_PATH, output)
        log_event(
            f"completed usage fetch account={label} bucket={summary['reportsBucket']} "
            f"used={summary['usedPercent']}% wrote={OUTPUT_PATH.name}"
        )
        print(json.dumps(output, indent=2))
        return 0
    except Exception as error:
        log_event(f"usage fetch failed ({error})")
        stale = load_stale_snapshot(cycle_day=cycle_day)
        if stale:
            account_id, cached_windows, cached_summary = stale
            message = f"using stale usage cache after {error}"
            account = account_payload(
                label, cached_windows, stale=True, error=message, account_id=account_id
            )
            output = {
                "updatedAt": datetime.now(timezone.utc).isoformat(),
                "provider": "Backblaze",
                "ok": True,
                "accounts": [account],
                "bars": flatten_bars([account]),
            }
            if cached_summary:
                output["summary"] = cached_summary
            common.write_usage_outputs(OUTPUT_PATH, RENDER_PATH, output)
            log_event(f"using stale usage cache for account={label}")
            print(json.dumps(output, indent=2))
            return 0

        write_error(str(error), label=label)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
