import io
import json
from datetime import datetime, timezone

import pytest

import fetch_backblaze_usage as backblaze


NOW = datetime(2026, 12, 16, 12, 0, 0, tzinfo=timezone.utc)


class FakeResponse(io.BytesIO):
    def __enter__(self):
        return self

    def __exit__(self, *_args):
        self.close()


def test_compute_billing_period_calendar_month_and_anniversary_clamping():
    start, end = backblaze.compute_billing_period(NOW, cycle_day=1)
    assert start == datetime(2026, 12, 1, 0, 0, 0, tzinfo=timezone.utc)
    assert end == datetime(2027, 1, 1, 0, 0, 0, tzinfo=timezone.utc)

    # Before anniversary day in the current month -> starts in previous month.
    start, end = backblaze.compute_billing_period(
        datetime(2026, 3, 10, 8, 0, 0, tzinfo=timezone.utc), cycle_day=31
    )
    assert start == datetime(2026, 2, 28, 0, 0, 0, tzinfo=timezone.utc)
    assert end == datetime(2026, 3, 31, 0, 0, 0, tzinfo=timezone.utc)

    # On/after anniversary day -> starts this month, ends next month clamped.
    start, end = backblaze.compute_billing_period(
        datetime(2026, 1, 31, 12, 0, 0, tzinfo=timezone.utc), cycle_day=31
    )
    assert start == datetime(2026, 1, 31, 0, 0, 0, tzinfo=timezone.utc)
    assert end == datetime(2026, 2, 28, 0, 0, 0, tzinfo=timezone.utc)


def test_parse_usage_report_csv_avoids_double_counting_summary_row():
    csv_text = "\n".join(
        [
            "date,account_id,bucket_id,bucket_name,stored_gb,storage_byte_hours,downloaded_gb,downloaded_bytes,downloaded_favored_bytes",
            # Account-level summary row (empty bucket_id) plus per-bucket rows:
            "2026-12-01,acct1,,,500,12000000000000,120,120000000000,5000000000",
            "2026-12-01,acct1,b1,kianhome,400,9600000000000,100,100000000000,5000000000",
            "2026-12-01,acct1,b2,kianbackup,100,2400000000000,20,20000000000,0",
        ]
    )
    daily = backblaze.parse_usage_report_csv(csv_text)
    assert daily == {
        "2026-12-01": {
            "storageByteHours": 12_000_000_000_000.0,
            "downloadedBytes": 120_000_000_000.0,
            "favoredDownloadedBytes": 5_000_000_000.0,
        }
    }


def test_parse_usage_report_csv_uses_account_row_and_gb_fallback_when_needed():
    csv_text = "\n".join(
        [
            "date,account_id,bucket_id,stored_gb,downloaded_gb",
            "2026-12-02,acct1,,250,15.5",
        ]
    )
    daily = backblaze.parse_usage_report_csv(csv_text)
    assert daily == {
        "2026-12-02": {
            "storageByteHours": 250 * 1_000_000_000 * 24.0,
            "downloadedBytes": 15.5 * 1_000_000_000,
            "favoredDownloadedBytes": 0.0,
        }
    }


def test_summarize_billing_period_derives_dynamic_3x_allowance_and_statuses():
    start, end = backblaze.compute_billing_period(NOW, cycle_day=1)
    # Day 1 stored 400 GB, Day 2 stored 600 GB -> avg 500 GB -> 3x allowance = 1.5 TB.
    # Day outside period (Nov 30) is excluded.
    daily = {
        "2026-11-30": {"storageByteHours": 99_999_000_000_000.0, "downloadedBytes": 999_000_000_000.0, "favoredDownloadedBytes": 0.0},
        "2026-12-01": {"storageByteHours": 400 * 1e9 * 24, "downloadedBytes": 100 * 1e9, "favoredDownloadedBytes": 20 * 1e9},
        "2026-12-02": {"storageByteHours": 600 * 1e9 * 24, "downloadedBytes": 200 * 1e9, "favoredDownloadedBytes": 0.0},
    }
    window, summary = backblaze.summarize_billing_period(daily, start, end, now_utc=NOW)
    assert summary["reportedDays"] == 2
    assert summary["averageStoredBytes"] == 500_000_000_000
    assert summary["freeEgressAllowanceBytes"] == 1_500_000_000_000
    assert summary["egressUsedBytes"] == 300_000_000_000
    assert summary["favoredEgressBytes"] == 20_000_000_000
    assert summary["overageBytes"] == 0
    assert summary["status"] == "ok"
    assert window["label"] == "monthly"
    assert window["usedPercent"] == 20.0
    assert window["remainingPercent"] == 80.0
    assert window["displayLabel"] == "300 GB / 1.5 TB"

    # Near limit (85%): marks status=near and includes percentage in displayLabel.
    daily["2026-12-02"]["downloadedBytes"] = 1_175 * 1e9
    near_win, near_sum = backblaze.summarize_billing_period(daily, start, end, now_utc=NOW)
    assert near_sum["status"] == "near"
    assert near_win["usedPercent"] == 85.0
    assert near_win["displayLabel"] == "1.27 / 1.5 TB (85%)"

    # Over limit (110%): keeps unclamped usedPercent and displays exact overage.
    daily["2026-12-02"]["downloadedBytes"] = 1_550 * 1e9
    over_win, over_sum = backblaze.summarize_billing_period(daily, start, end, now_utc=NOW)
    assert over_sum["status"] == "over"
    assert over_sum["overageBytes"] == 150_000_000_000
    assert over_win["usedPercent"] == 110.0
    assert over_win["remainingPercent"] == 0.0
    assert over_win["displayLabel"] == "1.65 / 1.5 TB (+150 GB)"


def test_is_usage_report_file_filters_auxiliary_csvs():
    assert backblaze.is_usage_report_file("2026-12-01/usage.account-abc.csv")
    assert backblaze.is_usage_report_file("2026-12-01/usage.csv")
    assert not backblaze.is_usage_report_file("2026-12-01/usage.account-abc.reportingLocations.csv")
    assert not backblaze.is_usage_report_file("2026-12-01/usage.audit-abc.csv")
    assert not backblaze.is_usage_report_file("2026-12-01/usage.groups.csv")
    assert not backblaze.is_usage_report_file("2026-12-01/notes.txt")


def test_fetch_usage_end_to_end_and_daily_file_cache(monkeypatch, tmp_path):
    monkeypatch.setattr(backblaze, "CACHE_DIR", tmp_path)
    monkeypatch.setattr(backblaze, "USAGE_CACHE_PATH", tmp_path / "backblaze-usage-cache.json")

    downloads = []
    csv_day1 = (
        "date,account_id,bucket_id,bucket_name,stored_gb,storage_byte_hours,downloaded_bytes,downloaded_favored_bytes\n"
        "2026-12-01,acct42,b1,kianhome,500,12000000000000,150000000000,0\n"
    )

    def fake_urlopen(request, timeout=15):
        url = request.full_url
        if url.endswith("/b2_authorize_account"):
            return FakeResponse(
                json.dumps(
                    {
                        "accountId": "acct42",
                        "authorizationToken": "tok-live",
                        "apiInfo": {
                            "storageApi": {
                                "apiUrl": "https://api005.backblazeb2.com",
                                "downloadUrl": "https://f005.backblazeb2.com",
                                "bucketId": None,
                                "bucketName": None,
                                "capabilities": ["listBuckets", "listFiles", "readFiles"],
                            }
                        },
                    }
                ).encode()
            )
        if url.endswith("/b2_list_buckets"):
            return FakeResponse(
                json.dumps(
                    {
                        "buckets": [
                            {"bucketId": "b-home", "bucketName": "kianhome"},
                            {"bucketId": "b-rep", "bucketName": "b2-reports"},
                        ]
                    }
                ).encode()
            )
        if url.endswith("/b2_list_file_names"):
            return FakeResponse(
                json.dumps(
                    {
                        "files": [
                            {
                                "fileName": "2026-12-01/usage.account-acct42.csv",
                                "fileId": "fid-1",
                                "contentSha1": "sha-1",
                                "uploadTimestamp": 1796169600000,
                                "action": "upload",
                            }
                        ],
                        "nextFileName": None,
                    }
                ).encode()
            )
        if "/file/b2-reports/" in url:
            downloads.append(url)
            return FakeResponse(csv_day1.encode())
        raise AssertionError(f"unexpected url: {url}")

    monkeypatch.setattr(backblaze.urllib.request, "urlopen", fake_urlopen)

    acct_id, windows, summary = backblaze.fetch_usage("kid", "secret", now_utc=NOW)
    assert acct_id == "acct42"
    assert summary["reportsBucket"] == "b2-reports"
    assert windows[0]["usedPercent"] == 10.0
    assert windows[0]["displayLabel"] == "150 GB / 1.5 TB"
    assert len(downloads) == 1

    # Second fetch reuses the cached parsed CSV for unchanged fileId/sha1.
    backblaze.fetch_usage("kid", "secret", now_utc=NOW)
    assert len(downloads) == 1


def test_find_reports_bucket_supports_single_bucket_restricted_key(monkeypatch):
    def unexpected_list(*_args, **_kwargs):
        raise AssertionError("bucket-scoped key should not call b2_list_buckets")

    monkeypatch.setattr(backblaze, "list_buckets", unexpected_list)
    auth = {
        "accountId": "acct42",
        "bucketId": "b-rep",
        "bucketName": "b2-reports-acct42",
    }
    assert backblaze.find_reports_bucket(auth) == ("b-rep", "b2-reports-acct42")


def test_main_unconfigured_writes_empty_ok_output(monkeypatch, tmp_path):
    monkeypatch.setattr(backblaze, "CACHE_DIR", tmp_path)
    monkeypatch.setattr(backblaze, "OUTPUT_PATH", tmp_path / "backblaze-usage.json")
    monkeypatch.setattr(backblaze, "RENDER_PATH", tmp_path / "backblaze-usage-render.tsv")
    monkeypatch.setattr(backblaze, "USAGE_CACHE_PATH", tmp_path / "backblaze-usage-cache.json")
    monkeypatch.setattr(backblaze, "log_event", lambda _msg: None)
    monkeypatch.setattr(backblaze.common, "load_env", lambda: None)
    monkeypatch.delenv("B2_APPLICATION_KEY_ID", raising=False)
    monkeypatch.delenv("B2_APPLICATION_KEY", raising=False)

    assert backblaze.main() == 0
    output = json.loads((tmp_path / "backblaze-usage.json").read_text(encoding="utf-8"))
    assert output["ok"] is True
    assert output["accounts"] == []


def test_main_writes_live_output_stale_fallback_and_waiting_error(monkeypatch, tmp_path):
    monkeypatch.setattr(backblaze, "CACHE_DIR", tmp_path)
    monkeypatch.setattr(backblaze, "OUTPUT_PATH", tmp_path / "backblaze-usage.json")
    monkeypatch.setattr(backblaze, "RENDER_PATH", tmp_path / "backblaze-usage-render.tsv")
    monkeypatch.setattr(backblaze, "USAGE_CACHE_PATH", tmp_path / "backblaze-usage-cache.json")
    monkeypatch.setattr(backblaze, "log_event", lambda _msg: None)
    monkeypatch.setattr(backblaze.common, "load_env", lambda: None)
    monkeypatch.setenv("B2_APPLICATION_KEY_ID", "005secretid")
    monkeypatch.setenv("B2_APPLICATION_KEY", "K005supersecretvalue")
    monkeypatch.setenv("BACKBLAZE_USAGE_LABEL", "b2")

    # 1. No cache yet and b2-reports missing -> writes visible error row, never leaks secrets.
    def fail_missing(*_args, **_kwargs):
        raise RuntimeError("Waiting for Backblaze b2-reports bucket (no daily usage reports yet)")

    monkeypatch.setattr(backblaze, "fetch_usage", fail_missing)
    assert backblaze.main() == 1
    raw_json = (tmp_path / "backblaze-usage.json").read_text(encoding="utf-8")
    raw_tsv = (tmp_path / "backblaze-usage-render.tsv").read_text(encoding="utf-8")
    assert "K005supersecretvalue" not in raw_json
    assert "K005supersecretvalue" not in raw_tsv
    err_out = json.loads(raw_json)
    assert err_out["ok"] is False
    assert err_out["accounts"][0]["label"] == "b2"
    assert err_out["accounts"][0]["windows"] == []

    # 2. Successful fetch writes live displayLabel into TSV and JSON.
    start, end = backblaze.compute_billing_period(datetime.now(timezone.utc), cycle_day=1)
    live_win = {
        "label": "monthly",
        "displayLabel": "250 GB / 1.5 TB",
        "usedPercent": 16.7,
        "remainingPercent": 83.3,
        "resetsAt": end.isoformat(),
        "resetAtEpoch": int(end.timestamp()),
        "resetAfterSeconds": 86400,
        "windowSeconds": int((end - start).total_seconds()),
    }
    live_summary = {"reportsBucket": "b2-reports", "usedPercent": 16.7}

    def ok_fetch(*_args, **_kwargs):
        backblaze.save_cache(
            {
                "fetched_at": 1,
                "account_id": "acct42",
                "period_start": start.date().isoformat(),
                "files": {},
                "last_window": live_win,
                "last_summary": live_summary,
            }
        )
        return "acct42", [live_win], live_summary

    monkeypatch.setattr(backblaze, "fetch_usage", ok_fetch)
    assert backblaze.main() == 0
    tsv = (tmp_path / "backblaze-usage-render.tsv").read_text(encoding="utf-8")
    assert "250 GB / 1.5 TB" in tsv

    # 3. Subsequent transient error serves cached snapshot as stale instead of blanking row.
    monkeypatch.setattr(backblaze, "fetch_usage", fail_missing)
    assert backblaze.main() == 0
    stale_out = json.loads((tmp_path / "backblaze-usage.json").read_text(encoding="utf-8"))
    assert stale_out["ok"] is True
    assert stale_out["accounts"][0]["staleCache"] is True
    assert stale_out["accounts"][0]["windows"][0]["displayLabel"] == "250 GB / 1.5 TB"
