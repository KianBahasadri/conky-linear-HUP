import json
from datetime import date, datetime, time, timezone
from decimal import Decimal

import pytest

import fetch_billing_usage as billing


def isolate_cache(monkeypatch, tmp_path):
    monkeypatch.setattr(billing, "CACHE_DIR", tmp_path)
    monkeypatch.setattr(billing, "STATUS_PATH", tmp_path / "billing-usage.json")
    monkeypatch.setattr(
        billing, "RENDER_PATH", tmp_path / "billing-usage-render.tsv"
    )
    monkeypatch.setattr(billing, "HISTORY_PATH", tmp_path / "billing-history.json")
    monkeypatch.setattr(billing, "AWS_CACHE_PATH", tmp_path / "billing-aws-cache.json")
    monkeypatch.setattr(
        billing, "AZURE_CACHE_PATH", tmp_path / "billing-azure-cache.json"
    )
    monkeypatch.setattr(billing, "log_event", lambda _message: None)
    monkeypatch.setattr(billing.common, "load_env", lambda: None)
    monkeypatch.setenv("BILLING_BLACKSMITH_ENABLED", "0")
    monkeypatch.setenv("BILLING_AWS_ENABLED", "0")
    monkeypatch.setenv("BILLING_AZURE_ENABLED", "0")
    monkeypatch.delenv("BILLING_AZURE_SUBSCRIPTION_ID", raising=False)
    monkeypatch.delenv("OPENROUTER_API_KEY", raising=False)
    monkeypatch.delenv("TINFOIL_ADMIN_KEY", raising=False)
    monkeypatch.setenv("BILLING_GITHUB_ACTIONS_ENABLED", "0")
    monkeypatch.setenv("BLACKSMITH_CONFIG_DIR", str(tmp_path))
    monkeypatch.setattr(
        billing, "fetch_azure_current", lambda *_args, **_kwargs: Decimal("24.46")
    )



def test_month_period_uses_one_inclusive_calendar_eom():
    period = billing.month_period(date(2026, 8, 19))

    assert period["periodStart"] == date(2026, 8, 1)
    assert period["periodEnd"] == date(2026, 8, 31)
    assert period["periodEndExclusive"] == date(2026, 9, 1)
    assert period["day"] == 19
    assert period["daysInMonth"] == 31
    assert period["daysRemaining"] == 12
    assert period["elapsedFraction"] == 19 / 31


def test_month_period_handles_leap_february():
    period = billing.month_period(date(2028, 2, 12))

    assert period["periodEnd"] == date(2028, 2, 29)
    assert period["daysInMonth"] == 29
    assert period["daysRemaining"] == 17


def test_metered_provider_projects_current_pace_to_eom():
    period = billing.month_period(date(2026, 8, 19))
    provider = billing.metered_provider(
        "aws",
        "AWS",
        "AWS",
        billing.AWS_COLOR,
        Decimal("25"),
        Decimal("8.41"),
        period,
        "aws",
    )

    assert provider["currentPressure"] == 0.3364
    assert provider["forecastUsd"] == 13.72
    assert provider["forecastPressure"] == 0.5489
    assert provider["forecastSource"] == "linear-month-pace"


CONSOLE_AWS_BUDGET = {
    "BudgetName": "My Monthly Cost Budget",
    "BudgetLimit": {"Amount": "15.0", "Unit": "USD"},
    "TimeUnit": "MONTHLY",
    "BudgetType": "COST",
    "CalculatedSpend": {
        "ActualSpend": {"Amount": "0.02", "Unit": "USD"},
        "ForecastedSpend": {"Amount": "0.50", "Unit": "USD"},
    },
    "LastUpdatedTime": datetime(2026, 8, 21, 12, 0, tzinfo=timezone.utc),
    "FilterExpression": {
        "Not": {
            "Dimensions": {
                "Key": "RECORD_TYPE",
                "Values": ["Credit", "Refund"],
            }
        }
    },
    "Metrics": ["UnblendedCost"],
}


def test_aws_console_cost_budget_is_account_wide():
    assert billing.aws_budget_is_account_wide(CONSOLE_AWS_BUDGET) is True
    assert billing.aws_budget_is_account_wide({"CostFilters": {}}) is True
    assert (
        billing.aws_budget_is_account_wide(
            {"CostFilters": {"Service": ["Amazon Simple Storage Service"]}}
        )
        is False
    )


def test_select_aws_monthly_cost_budget_picks_smallest_account_wide():
    amount, name = billing.select_aws_monthly_cost_budget(
        [
            CONSOLE_AWS_BUDGET,
            {
                "BudgetName": "S3 only",
                "BudgetLimit": {"Amount": "5.0", "Unit": "USD"},
                "TimeUnit": "MONTHLY",
                "BudgetType": "COST",
                "CostFilters": {"Service": ["Amazon Simple Storage Service"]},
            },
            {
                "BudgetName": "Loose",
                "BudgetLimit": {"Amount": "40.0", "Unit": "USD"},
                "TimeUnit": "MONTHLY",
                "BudgetType": "COST",
            },
            {
                "BudgetName": "Daily",
                "BudgetLimit": {"Amount": "1.0", "Unit": "USD"},
                "TimeUnit": "DAILY",
                "BudgetType": "COST",
            },
        ]
    )

    assert amount == Decimal("15.0")
    assert name == "My Monthly Cost Budget"


def test_select_aws_monthly_cost_budget_named_can_be_filtered():
    amount, name = billing.select_aws_monthly_cost_budget(
        [
            CONSOLE_AWS_BUDGET,
            {
                "BudgetName": "S3 only",
                "BudgetLimit": {"Amount": "5.0", "Unit": "USD"},
                "TimeUnit": "MONTHLY",
                "BudgetType": "COST",
                "CostFilters": {"Service": ["Amazon Simple Storage Service"]},
            },
        ],
        named="S3 only",
    )

    assert amount == Decimal("5.0")
    assert name == "S3 only"


def test_select_aws_billing_alarm_ignores_per_service_metrics():
    threshold = billing.select_aws_billing_alarm_threshold(
        [
            {
                "Namespace": "AWS/Billing",
                "MetricName": "EstimatedCharges",
                "ComparisonOperator": "GreaterThanThreshold",
                "Threshold": 8,
                "Dimensions": [
                    {"Name": "Currency", "Value": "USD"},
                    {"Name": "ServiceName", "Value": "AmazonS3"},
                ],
            },
            {
                "Namespace": "AWS/Billing",
                "MetricName": "EstimatedCharges",
                "ComparisonOperator": "GreaterThanOrEqualToThreshold",
                "Threshold": 20,
                "Dimensions": [{"Name": "Currency", "Value": "USD"}],
            },
        ]
    )

    assert threshold == Decimal("20")


def test_fetch_aws_usage_prefers_budget_then_alarm(monkeypatch):
    period = billing.month_period(date(2026, 8, 21))
    monkeypatch.setattr(
        billing,
        "fetch_aws_budget",
        lambda _period, _timeout: (Decimal("15"), "My Monthly Cost Budget", Decimal("0.02")),
    )
    cap, current, source, name = billing.fetch_aws_usage(period, 5)
    assert (cap, current, source, name) == (
        Decimal("15"),
        Decimal("0.02"),
        "aws-budgets",
        "My Monthly Cost Budget",
    )

    def no_budget(_period, _timeout):
        raise billing.ProviderError("no monthly account-wide COST budget in USD")

    monkeypatch.setattr(billing, "fetch_aws_budget", no_budget)
    monkeypatch.setattr(
        billing, "fetch_aws_billing_alarm_cap", lambda _timeout: Decimal("12")
    )
    monkeypatch.setattr(
        billing,
        "fetch_aws_cloudwatch_current",
        lambda _period, _timeout: Decimal("3.45"),
    )
    cap, current, source, name = billing.fetch_aws_usage(period, 5)
    assert (cap, current, source, name) == (
        Decimal("12"),
        Decimal("3.45"),
        "aws-billing-alarm",
        "",
    )


def test_aws_session_kwargs_prefers_access_keys(monkeypatch):
    monkeypatch.setenv("BILLING_AWS_ACCESS_KEY_ID", "AKIATEST")
    monkeypatch.setenv("BILLING_AWS_SECRET_ACCESS_KEY", "secret")
    monkeypatch.setenv("BILLING_AWS_PROFILE", "ignored")
    assert billing.aws_session_kwargs() == {
        "aws_access_key_id": "AKIATEST",
        "aws_secret_access_key": "secret",
    }


def test_aws_session_kwargs_uses_profile_without_keys(monkeypatch):
    monkeypatch.delenv("BILLING_AWS_ACCESS_KEY_ID", raising=False)
    monkeypatch.delenv("BILLING_AWS_SECRET_ACCESS_KEY", raising=False)
    monkeypatch.setenv("BILLING_AWS_PROFILE", "desktop")
    assert billing.aws_session_kwargs() == {"profile_name": "desktop"}


def test_aws_enabled_by_access_key(monkeypatch):
    monkeypatch.setenv("BILLING_AWS_ENABLED", "0")
    monkeypatch.delenv("BILLING_AWS_PROFILE", raising=False)
    monkeypatch.delenv("BILLING_AWS_BUDGET_NAME", raising=False)
    monkeypatch.setenv("BILLING_AWS_ACCESS_KEY_ID", "AKIATEST")
    monkeypatch.delenv("BILLING_AWS_SECRET_ACCESS_KEY", raising=False)
    assert billing.aws_enabled() is True


def test_aws_budget_actual_spend_reads_usd_and_guards_month_rollover():
    period = billing.month_period(date(2026, 8, 21))
    assert billing.aws_budget_actual_spend(CONSOLE_AWS_BUDGET, period) == Decimal("0.02")

    with pytest.raises(billing.ProviderError, match="CalculatedSpend.ActualSpend"):
        billing.aws_budget_actual_spend({"BudgetName": "Empty"}, period)

    with pytest.raises(billing.ProviderError, match="only USD caps are supported"):
        billing.aws_budget_actual_spend(
            {"CalculatedSpend": {"ActualSpend": {"Amount": "1.00", "Unit": "CAD"}}},
            period,
        )

    stale_prev_month = {
        **CONSOLE_AWS_BUDGET,
        "LastUpdatedTime": datetime(2026, 7, 31, 23, 0, tzinfo=timezone.utc),
    }
    with pytest.raises(billing.ProviderError, match="current billing month"):
        billing.aws_budget_actual_spend(stale_prev_month, period)


def test_fetch_aws_cloudwatch_current_reads_latest_estimated_charges(monkeypatch):
    captured = {}

    class Client:
        def get_metric_statistics(self, **kwargs):
            captured.update(kwargs)
            return {
                "Datapoints": [
                    {
                        "Timestamp": datetime(2026, 8, 18, 12, 0, tzinfo=timezone.utc),
                        "Maximum": 6.10,
                    },
                    {
                        "Timestamp": datetime(2026, 8, 19, 6, 0, tzinfo=timezone.utc),
                        "Maximum": 8.41,
                    },
                ]
            }

    monkeypatch.setattr(billing, "aws_client", lambda service, *_args, **_kwargs: (
        Client() if service == "cloudwatch" else (_ for _ in ()).throw(AssertionError(f"unexpected service {service}"))
    ))
    amount = billing.fetch_aws_cloudwatch_current(
        billing.month_period(date(2026, 8, 19)), 5
    )
    assert amount == Decimal("8.41")
    assert captured["Namespace"] == "AWS/Billing"
    assert captured["MetricName"] == "EstimatedCharges"
    assert captured["Dimensions"] == [{"Name": "Currency", "Value": "USD"}]
    assert captured["Statistics"] == ["Maximum"]
    assert captured["StartTime"] >= datetime(2026, 8, 1, 0, 0, tzinfo=timezone.utc)


def test_fetch_aws_budget_paginates_and_never_calls_cost_explorer(monkeypatch):
    monkeypatch.delenv("BILLING_AWS_BUDGET_NAME", raising=False)
    services_called = []

    class Paginator:
        def paginate(self, **kwargs):
            assert kwargs["AccountId"] == "123456789012"
            yield {"Budgets": [CONSOLE_AWS_BUDGET]}
            yield {
                "Budgets": [
                    {
                        "BudgetName": "Loose",
                        "BudgetLimit": {"Amount": "40.0", "Unit": "USD"},
                        "TimeUnit": "MONTHLY",
                        "BudgetType": "COST",
                        "CalculatedSpend": {
                            "ActualSpend": {"Amount": "9.99", "Unit": "USD"}
                        },
                    }
                ]
            }

    class Client:
        def can_paginate(self, operation):
            return operation == "describe_budgets"

        def get_paginator(self, name):
            assert name == "describe_budgets"
            return Paginator()

    def fake_aws_client(service, *_args, **_kwargs):
        services_called.append(service)
        assert service == "budgets"
        return Client()

    monkeypatch.setattr(billing, "aws_client", fake_aws_client)
    monkeypatch.setattr(billing, "aws_account_id", lambda _timeout: "123456789012")
    amount, name, current = billing.fetch_aws_budget(
        billing.month_period(date(2026, 8, 21)), 5
    )
    assert amount == Decimal("15.0")
    assert name == "My Monthly Cost Budget"
    assert current == Decimal("0.02")
    assert services_called == ["budgets"]


def test_aws_try_wraps_sdk_errors():
    def boom():
        raise RuntimeError("AccessDenied")

    try:
        billing.aws_try("describe_budgets", boom)
    except billing.ProviderError as error:
        assert "describe_budgets" in str(error)
        assert "AccessDenied" in str(error)
    else:
        raise AssertionError("expected ProviderError")


def test_aws_provider_uses_live_budget_as_ceiling(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setattr(
        billing,
        "fetch_aws_budget",
        lambda _period, _timeout: (
            Decimal("15"),
            "My Monthly Cost Budget",
            Decimal("0.02"),
        ),
    )

    provider = billing.aws_provider(billing.month_period(date(2026, 8, 21)), 5)

    assert provider["capUsd"] == 15.0
    assert provider["currentUsd"] == 0.02
    assert provider["currentPressure"] == 0.0013
    assert provider["capSource"] == "aws-budgets"
    assert provider["budgetName"] == "My Monthly Cost Budget"
    assert provider["forecastSource"] == "linear-month-pace"


def test_live_openrouter_uses_monthly_limit_and_mtd_usage(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("OPENROUTER_API_KEY", "management-key")
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_credits",
        lambda *_args: {
            "balance": Decimal("9.55"),
            "totalUsage": Decimal("10.45"),
            "totalCredits": Decimal("20.00"),
        },
    )
    monkeypatch.setattr(
        billing, "fetch_openrouter_monthly_limit", lambda *_args: Decimal("10")
    )
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_monthly_usage",
        lambda *_args: (
            Decimal("1.27"),
            {
                date(2026, 12, 11): Decimal("0.33"),
                date(2026, 12, 14): Decimal("0.33"),
                date(2026, 12, 15): Decimal("0.29"),
                date(2026, 12, 19): Decimal("0.05"),
                date(2026, 12, 22): Decimal("0.27"),
            },
        ),
    )

    period = billing.month_period(date(2026, 12, 22))
    provider = billing.openrouter_provider(period, 5, "2026-12-22T12:00:00Z")

    assert provider["kind"] == "prepaid"
    assert provider["currentUsd"] == 1.27
    assert provider["capUsd"] == 10.0
    assert provider["capSource"] == "openrouter-monthly-limit"
    assert provider["currentPressure"] == 0.127
    assert provider["forecastAvailable"] is True
    assert provider["forecastPressure"] >= provider["currentPressure"]
    assert provider["source"] == "openrouter-analytics-mtd"
    assert provider["balanceUsd"] == 9.55
    assert provider["history"][9] == {"day": 10, "pressure": 0.0}
    assert provider["history"][10] == {"day": 11, "pressure": 0.033}
    assert provider["history"][14] == {"day": 15, "pressure": 0.095}
    assert provider["history"][-1] == {"day": 21, "pressure": 0.1}
    assert "$1.27 / $10.00 mo" in provider["detail"]


def test_openrouter_falls_back_to_credit_pool_when_no_monthly_limit(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("OPENROUTER_API_KEY", "management-key")
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_credits",
        lambda *_args: {
            "balance": Decimal("9.55"),
            "totalUsage": Decimal("10.45"),
            "totalCredits": Decimal("20.00"),
        },
    )
    monkeypatch.setattr(
        billing, "fetch_openrouter_monthly_limit", lambda *_args: None
    )
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_monthly_usage",
        lambda *_args: (Decimal("1.27"), {date(2026, 12, 22): Decimal("1.27")}),
    )

    period = billing.month_period(date(2026, 12, 22))
    provider = billing.openrouter_provider(period, 5, "2026-12-22T12:00:00Z")

    assert provider["capUsd"] == 10.82
    assert provider["capSource"] == "openrouter-credit-pool"
    assert provider["currentUsd"] == 1.27
    assert provider["currentPressure"] == round(1.27 / 10.82, 4)
    assert "$1.27 used · $10.82 credits" in provider["detail"]


def test_openrouter_local_history_fallback_uses_usage_delta(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    (tmp_path / "billing-history.json").write_text(
        json.dumps(
            {
                "version": 1,
                "openrouter": [
                    {
                        "date": "2026-07-31",
                        "observedAt": "2026-07-31T23:00:00Z",
                        "totalUsageUsd": 21.0,
                        "balanceUsd": 16.0,
                    },
                    {
                        "date": "2026-08-09",
                        "observedAt": "2026-08-09T12:00:00Z",
                        "totalUsageUsd": 23.0,
                        "balanceUsd": 14.0,
                    },
                ],
            }
        ),
        encoding="utf-8",
    )
    monkeypatch.setenv("OPENROUTER_API_KEY", "management-key")
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_credits",
        lambda *_args: {
            "balance": Decimal("12"),
            "totalUsage": Decimal("25"),
            "totalCredits": Decimal("37"),
        },
    )
    monkeypatch.setattr(
        billing, "fetch_openrouter_monthly_limit", lambda *_args: Decimal("10")
    )
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_monthly_usage",
        lambda *_args: (_ for _ in ()).throw(billing.ProviderError("unavailable")),
    )

    period = billing.month_period(date(2026, 8, 19))
    provider = billing.openrouter_provider(period, 5, "2026-08-19T12:00:00Z")

    assert provider["currentUsd"] == 4.0
    assert provider["capUsd"] == 10.0
    assert provider["currentPressure"] == 0.4
    assert provider["source"] == "local-observation-history"
    assert provider["forecastAvailable"] is True


def test_openrouter_without_enough_history_keeps_bead_but_no_forecast(
    monkeypatch, tmp_path
):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("OPENROUTER_API_KEY", "management-key")
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_credits",
        lambda *_args: {
            "balance": Decimal("12"),
            "totalUsage": Decimal("25"),
            "totalCredits": Decimal("37"),
        },
    )
    monkeypatch.setattr(
        billing, "fetch_openrouter_monthly_limit", lambda *_args: None
    )
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_monthly_usage",
        lambda *_args: (_ for _ in ()).throw(billing.ProviderError("unavailable")),
    )

    period = billing.month_period(date(2026, 8, 19))
    provider = billing.openrouter_provider(period, 5, "2026-08-19T12:00:00Z")

    assert provider["forecastAvailable"] is False
    assert provider["forecastPressure"] == 0
    assert provider["currentPressure"] == 0
    assert "collecting monthly history" in provider["detail"]


def test_openrouter_monthly_limit_prefers_workspace_default_member_over_key_limit(monkeypatch):
    monkeypatch.setattr(
        billing,
        "request_json",
        lambda *_args, **_kwargs: {
            "data": {
                "limit": 5,
                "limit_reset": "monthly",
                "budgets": [
                    {
                        "scope": "key_limit",
                        "limit_usd": 5,
                        "reset_interval": "monthly",
                    },
                    {
                        "scope": "workspace_default_member",
                        "limit_usd": 10,
                        "reset_interval": "monthly",
                    },
                ],
                "effective_budget": {
                    "scope": "key_limit",
                    "limit_usd": 5,
                    "reset_interval": "monthly",
                },
            }
        },
    )
    assert billing.fetch_openrouter_monthly_limit("secret", 5) == Decimal("10")

    monkeypatch.setattr(
        billing,
        "request_json",
        lambda *_args, **_kwargs: {
            "data": {
                "limit": 5,
                "limit_reset": "monthly",
                "budgets": [],
                "effective_budget": {
                    "scope": "key_limit",
                    "limit_usd": 5,
                    "reset_interval": "monthly",
                },
            }
        },
    )
    assert billing.fetch_openrouter_monthly_limit("secret", 5) is None


def test_openrouter_monthly_usage_parses_date_day_and_filters_month(monkeypatch):
    captured = {}

    def fake_request(url, **kwargs):
        captured.update(kwargs["payload"])
        return {
            "data": {
                "data": [
                    {"date__day": "2026-11-30", "total_usage": 9},
                    {"date__day": "2026-12-11", "total_usage": "0.33"},
                    {"created_at__day": "2026-12-22", "total_usage": 0.94},
                ],
                "metadata": {"truncated": False},
            }
        }

    monkeypatch.setattr(billing, "request_json", fake_request)
    period = billing.month_period(date(2026, 12, 22))
    total, daily = billing.fetch_openrouter_monthly_usage("secret", period, 5)

    assert total == Decimal("1.27")
    assert daily == {
        date(2026, 12, 11): Decimal("0.33"),
        date(2026, 12, 22): Decimal("0.94"),
    }
    assert captured["granularity"] == "day"
    assert captured["time_range"]["start"] == "2026-12-01T00:00:00Z"


def test_openrouter_analytics_averages_the_full_trailing_window(monkeypatch):
    captured = {}

    def fake_request(url, **kwargs):
        captured.update(kwargs["payload"])
        return {
            "data": {
                "data": [
                    {"created_at__day": "2026-08-17", "total_usage": 3},
                    {"created_at__day": "2026-08-18", "total_usage": "6"},
                ],
                "metadata": {"truncated": False},
            }
        }

    monkeypatch.setattr(billing, "request_json", fake_request)
    now = datetime(2026, 8, 19, 12, tzinfo=timezone.utc)

    burn = billing.fetch_openrouter_daily_burn("secret", now, 5)

    assert burn == Decimal("0.3")
    assert captured["granularity"] == "day"
    assert captured["time_range"]["end"] == "2026-08-19T12:00:00Z"


def test_tinfoil_reads_balance_and_calendar_month_usage_in_dollars(monkeypatch):
    calls = []

    def request(url, **kwargs):
        calls.append((url, kwargs))
        if url.endswith("/credits"):
            return {"balance_dollars": "12.44"}
        if "/usage?" in url:
            return {"cost": "12.90", "tokens": 123456789}
        raise AssertionError(f"Unexpected URL: {url}")

    monkeypatch.setattr(billing, "request_json", request)

    assert billing.fetch_tinfoil_balance("admin_secret", 5) == Decimal("12.44")
    period = billing.month_period(datetime(2026, 8, 19, 12, tzinfo=timezone.utc))
    assert billing.fetch_tinfoil_current(period, "admin_secret", 5) == Decimal("12.90")
    assert len(calls) == 2
    query = billing.urllib.parse.parse_qs(billing.urllib.parse.urlparse(calls[1][0]).query)
    assert set(query) == {"start", "end"}
    start = datetime.fromisoformat(query["start"][0]).astimezone()
    assert start.date() == date(2026, 8, 1) and start.time() == time.min
    assert query["end"] == ["2026-08-19T12:00:00Z"]
    for _, kwargs in calls:
        assert kwargs == {
            "headers": {"Authorization": "Bearer admin_secret"}, "timeout": 5
        }


@pytest.mark.parametrize("payload", [{}, {"balance_dollars": "NaN"}, []])
def test_tinfoil_does_not_treat_invalid_balance_as_zero(monkeypatch, payload):
    monkeypatch.setattr(billing, "request_json", lambda *_args, **_kwargs: payload)

    with pytest.raises(billing.ProviderError):
        billing.fetch_tinfoil_balance("admin_secret", 5)


@pytest.mark.parametrize("payload", [{}, {"cost": "Infinity"}, {"cost": -1}, []])
def test_tinfoil_does_not_invent_consumption_from_invalid_usage(monkeypatch, payload):
    monkeypatch.setattr(billing, "request_json", lambda *_args, **_kwargs: payload)

    with pytest.raises(billing.ProviderError):
        billing.fetch_tinfoil_current(
            billing.month_period(date(2026, 8, 19)), "admin_secret", 5
        )


def stub_tinfoil(monkeypatch, tmp_path, *, balance="3.91", spent="1.09"):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("TINFOIL_ADMIN_KEY", "admin_secret")
    monkeypatch.setattr(
        billing, "fetch_tinfoil_balance", lambda *_args: Decimal(balance)
    )
    monkeypatch.setattr(
        billing, "fetch_tinfoil_current", lambda *_args: Decimal(spent)
    )
    monkeypatch.setattr(billing, "fetch_tinfoil_history", lambda *_args: [])


def test_tinfoil_backfills_actual_cumulative_daily_usage_and_reuses_cached_dollars(
    monkeypatch, tmp_path
):
    isolate_cache(monkeypatch, tmp_path)
    calls = []
    amounts = {2: "2", 3: "2", 4: "5", 5: "9"}

    def usage(period, admin_key, timeout, *, end):
        calls.append(end)
        assert end.time() == time.min
        assert period["periodStart"] == date(2026, 8, 1)
        return Decimal(amounts[end.day])

    monkeypatch.setattr(billing, "fetch_tinfoil_current", usage)
    period = billing.month_period(date(2026, 8, 5))
    history = billing.fetch_tinfoil_history(period, "admin_secret", 5, Decimal("100"))
    assert history == [
        {"day": 1, "pressure": 0.02}, {"day": 2, "pressure": 0.02},
        {"day": 3, "pressure": 0.05}, {"day": 4, "pressure": 0.09},
    ]
    assert [d.date() for d in calls] == [date(2026, 8, d) for d in range(2, 6)]
    stored = json.loads(billing.HISTORY_PATH.read_text())["providers"]["tinfoil"]
    assert [s["monthUsageUsd"] for s in stored] == ["2", "2", "5", "9"]

    # A top-up changes the denominator, while the observed dollar amounts stay real.
    topped_up = billing.fetch_tinfoil_history(period, "admin_secret", 5, Decimal("200"))
    assert [s["pressure"] for s in topped_up] == [0.01, 0.01, 0.025, 0.045]
    assert len(calls) == 4


def test_tinfoil_backfill_preserves_progress_and_retries_failed_days(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    calls = []
    fail = True

    def usage(_period, _key, _timeout, *, end):
        calls.append(end.day)
        if fail and end.day == 3:
            raise billing.ProviderError("HTTP 429")
        return Decimal(end.day - 1)

    monkeypatch.setattr(billing, "fetch_tinfoil_current", usage)
    period = billing.month_period(date(2026, 8, 5))
    first = billing.fetch_tinfoil_history(period, "admin_secret", 5, Decimal("10"))
    assert first == [{"day": 1, "pressure": 0.1}]

    fail = False
    second = billing.fetch_tinfoil_history(period, "admin_secret", 5, Decimal("10"))
    assert second == [{"day": d, "pressure": d / 10} for d in range(1, 5)]
    assert calls == [2, 3, 3, 4, 5]


def test_tinfoil_plots_consumed_share_of_credit_pool_and_common_eom(monkeypatch, tmp_path):
    stub_tinfoil(monkeypatch, tmp_path)
    provider = billing.tinfoil_provider(billing.month_period(date(2026, 10, 30)), 5)

    assert provider["kind"] == "prepaid"
    assert provider["balanceUsd"] == 3.91
    assert provider["capUsd"] == 5
    assert provider["currentUsd"] == 1.09
    assert provider["currentPressure"] == 0.218
    assert provider["dailyBurnUsd"] == 0.0363
    assert provider["forecastUsd"] == 1.13
    assert provider["forecastPressure"] == 0.2253
    assert provider["projectedBalanceUsd"] == 3.87
    assert provider["forecastSource"] == "linear-month-pace"
    assert "admin_secret" not in json.dumps(provider)


@pytest.mark.parametrize(
    "day,balance,spent,current,pressure,projected",
    [(19, "1", "19", 0.95, 1.55, 0), (19, "0", "19", 1, 1.6316, 0),
     (19, "12", "0", 0, 0, 12), (31, "12", "19", 0.6129, 0.6129, 12)],
)
def test_tinfoil_handles_overruns_empty_credits_and_eom(
    monkeypatch, tmp_path, day, balance, spent, current, pressure, projected
):
    stub_tinfoil(monkeypatch, tmp_path, balance=balance, spent=spent)
    provider = billing.tinfoil_provider(billing.month_period(date(2026, 8, day)), 5)

    assert provider["forecastAvailable"] is True
    assert provider["currentPressure"] == current
    assert provider["forecastPressure"] == pressure
    assert provider["projectedBalanceUsd"] == projected


def test_tinfoil_cannot_plot_without_credits_or_usage(monkeypatch, tmp_path):
    stub_tinfoil(monkeypatch, tmp_path, balance="0", spent="0")

    with pytest.raises(billing.ProviderError, match="no credits"):
        billing.tinfoil_provider(billing.month_period(date(2026, 8, 19)), 5)


def test_tinfoil_does_not_fabricate_zero_consumption_when_usage_fails(monkeypatch, tmp_path):
    stub_tinfoil(monkeypatch, tmp_path)

    def fail(*_args):
        raise billing.ProviderError("HTTP 403")

    monkeypatch.setattr(billing, "fetch_tinfoil_current", fail)
    with pytest.raises(billing.ProviderError, match="HTTP 403"):
        billing.tinfoil_provider(billing.month_period(date(2026, 8, 19)), 5)


def test_tinfoil_collect_records_history_and_retains_stale_on_failure(
    monkeypatch, tmp_path
):
    stub_tinfoil(monkeypatch, tmp_path)
    first = billing.collect(date(2026, 8, 18))
    billing.write_output(first)
    second = billing.collect(date(2026, 8, 19))
    billing.write_output(second)
    assert [p["id"] for p in second["providers"]] == ["tinfoil"]
    assert second["providers"][0]["history"] == [{"day": 18, "pressure": 0.218}]
    assert "provider\ttinfoil\tTF\t" in billing.render_tsv(second)
    assert "admin_secret" not in billing.render_tsv(second)

    def fail(*_args):
        raise billing.ProviderError("HTTP 401")

    monkeypatch.setattr(billing, "fetch_tinfoil_balance", fail)
    stale = billing.collect(date(2026, 8, 20))
    assert stale["providers"][0]["stale"] is True
    assert stale["providers"][0]["balanceUsd"] == 3.91
    assert stale["providers"][0]["currentPressure"] == 0.218
    assert stale["errors"] == [{"provider": "tinfoil", "error": "HTTP 401"}]
    stored = json.loads(billing.HISTORY_PATH.read_text())
    assert [s["date"] for s in stored["providers"]["tinfoil"]] == [
        "2026-08-18", "2026-08-19"
    ]
    assert billing.collect(date(2026, 9, 1))["providers"] == []


def test_tinfoil_is_not_fetched_without_an_admin_key(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    calls = []

    def unexpected(*_args):
        calls.append(True)
        raise AssertionError("Tinfoil must be opt-in through its admin key")

    monkeypatch.setattr(billing, "tinfoil_provider", unexpected)
    assert billing.collect(date(2026, 8, 19))["providers"] == []
    assert calls == []


def test_anthropic_cost_report_converts_fractional_cents(monkeypatch):
    responses = [
        {
            "data": [
                {"results": [{"amount": "123.45", "currency": "USD"}]}
            ],
            "has_more": True,
            "next_page": "page-2",
        },
        {
            "data": [
                {"results": [{"amount": "76.55", "currency": "USD"}]}
            ],
            "has_more": False,
        },
    ]
    monkeypatch.setattr(
        billing, "request_json", lambda *_args, **_kwargs: responses.pop(0)
    )

    current = billing.fetch_anthropic_current(
        billing.month_period(date(2026, 8, 19)), "admin-key", 5
    )

    assert current == Decimal("2.00")


def test_github_actions_uses_private_standard_runner_minutes(monkeypatch):
    usage = {
        "usageItems": [
            {
                "product": "actions",
                "sku": "Actions Linux",
                "unitType": "Minutes",
                "quantity": 69,
                "repositoryName": "private-app",
                "netAmount": 0,
            },
            {
                "product": "actions",
                "sku": "Actions Windows",
                "unitType": "Minutes",
                "quantity": 816,
                "repositoryName": "private-app",
                "netAmount": 0,
            },
            {
                "product": "actions",
                "sku": "Actions Linux",
                "unitType": "Minutes",
                "quantity": 352,
                "repositoryName": "private-tool",
                "netAmount": 0,
            },
            {
                "product": "actions",
                "sku": "Actions Linux",
                "unitType": "Minutes",
                "quantity": 264,
                "repositoryName": "public-tool",
                "netAmount": 0,
            },
            {
                "product": "actions",
                "sku": "Actions storage",
                "unitType": "GigabyteHours",
                "quantity": 1200,
                "repositoryName": "private-app",
                "netAmount": 0.25,
            },
            {
                "product": "actions",
                "sku": "Actions Linux 4-core",
                "unitType": "Minutes",
                "quantity": 10,
                "repositoryName": "private-app",
                "netAmount": 0.10,
            },
        ]
    }

    def fake_github_api(path, _timeout):
        if path == "/user":
            return {"login": "octocat", "plan": {"name": "pro"}}
        if path.startswith("/users/octocat/settings/billing/usage?"):
            return usage
        if path == "/repos/octocat/public-tool":
            return {"visibility": "public"}
        if path in {
            "/repos/octocat/private-app",
            "/repos/octocat/private-tool",
        }:
            return {"visibility": "private"}
        raise AssertionError(f"unexpected GitHub API path: {path}")

    monkeypatch.setattr(billing, "github_api", fake_github_api)

    provider = billing.github_actions_provider(
        billing.month_period(date(2026, 8, 19)), 5
    )

    assert provider["currentMinutes"] == 1237
    assert provider["includedMinutes"] == 3000
    assert provider["forecastMinutes"] == 2018.26
    assert provider["publicMinutesExcluded"] == 264
    assert provider["currentPayableUsd"] == 0.35
    assert provider["currentPressure"] == 0.4123
    assert provider["forecastPressure"] == 0.6728
    assert provider["forecastSource"] == "linear-month-pace"


def test_blacksmith_usage_queries_local_calendar_month(monkeypatch):
    captured = {}

    def fake_run_json(command, timeout):
        captured["command"] = command
        captured["timeout"] = timeout
        return {
            "installation": {"installation_name": "klever-lab"},
            "summary": {"billable_minutes": 0},
        }

    monkeypatch.setattr(billing, "run_json", fake_run_json)
    monkeypatch.setenv("BILLING_BLACKSMITH_ORG", "klever-lab")
    period = billing.month_period(date(2026, 8, 19))

    billing.blacksmith_usage(period, 5)

    start = datetime.combine(
        period["periodStart"], time.min, tzinfo=period["localNow"].tzinfo
    )
    end = datetime.combine(
        period["periodEndExclusive"], time.min, tzinfo=period["localNow"].tzinfo
    )
    assert captured["timeout"] == 5
    assert captured["command"] == [
        "blacksmith",
        "usage",
        "--format",
        "json",
        "--start-time",
        start.isoformat(timespec="seconds"),
        "--end-time",
        end.isoformat(timespec="seconds"),
        "--org",
        "klever-lab",
    ]


def test_blacksmith_plots_2vcpu_minutes_against_free_allowance(monkeypatch):
    def fake_blacksmith_usage(_period, _timeout):
        return {
            "installation": {"installation_name": "klever-lab"},
            "summary": {"billable_minutes": 1050, "runtime_minutes": 525},
            "daily": [
                {"date": "2026-08-06", "billable_minutes": 8},
                {"date": "2026-08-08", "billable_minutes": 100},
            ],
        }

    monkeypatch.setattr(billing, "blacksmith_usage", fake_blacksmith_usage)
    monkeypatch.setattr(
        billing, "fetch_blacksmith_email_alert_threshold", lambda *_args, **_kwargs: None
    )

    provider = billing.blacksmith_provider(
        billing.month_period(date(2026, 8, 19)), 5
    )

    assert provider["id"] == "blacksmith"
    assert provider["kind"] == "allowance"
    assert provider["org"] == "klever-lab"
    assert provider["currentMinutes"] == 525
    assert provider["includedMinutes"] == 3000
    assert provider["forecastSource"] in {"linear-month-pace", "weighted-daily-pace"}
    assert provider["currentPressure"] == 0.175
    if provider["forecastSource"] == "linear-month-pace":
        assert provider["forecastPressure"] == 0.2855
        assert provider["forecastMinutes"] == 856.58
    else:
        assert provider["forecastMinutes"] in {1240.91, 2186.77}
        assert provider["forecastPressure"] == round(provider["forecastMinutes"] / 3000, 4)
    assert provider["source"] == "blacksmith-usage"
    assert provider["history"][0] == {"day": 1, "pressure": 0.0}
    assert provider["history"][5] == {"day": 6, "pressure": round((8 / 2) / 3000, 4)}
    assert provider["history"][7] == {"day": 8, "pressure": round((108 / 2) / 3000, 4)}
    assert provider["history"][-1]["day"] == 18


def test_fetch_blacksmith_email_alert_threshold(monkeypatch, tmp_path):
    creds_dir = tmp_path / ".blacksmith"
    creds_dir.mkdir()
    creds_file = creds_dir / "credentials"
    creds_file.write_text(
        json.dumps({
            "current_org": "test-org",
            "orgs": {
                "test-org": {
                    "token": "tok_123",
                    "api_url": "https://backend.blacksmith.sh",
                }
            }
        }),
        encoding="utf-8",
    )
    monkeypatch.setenv("BLACKSMITH_CONFIG_DIR", str(creds_dir))

    captured = {}

    class FakeResponse:
        def __init__(self, data):
            self._data = data

        def read(self):
            return self._data.encode("utf-8")

        def __enter__(self):
            return self

        def __exit__(self, *args):
            pass

    def fake_urlopen(request, timeout):
        captured["url"] = request.full_url
        captured["auth"] = request.headers.get("Authorization")
        captured["timeout"] = timeout
        return FakeResponse(json.dumps({"threshold": 20}))

    monkeypatch.setattr(billing.urllib.request, "urlopen", fake_urlopen)

    threshold = billing.fetch_blacksmith_email_alert_threshold("test-org", 8)
    assert threshold == Decimal("20")
    assert captured["url"] == "https://backend.blacksmith.sh/api/user/github/orgs/test-org/email-alert-threshold"
    assert captured["auth"] == "Bearer tok_123"
    assert captured["timeout"] == 8


def test_blacksmith_plots_spend_against_email_alert_threshold(monkeypatch):
    def fake_blacksmith_usage(_period, _timeout):
        return {
            "installation": {"installation_name": "klever-lab"},
            "summary": {"cost_usd": 7.684, "billable_minutes": 3842},
            "daily": [
                {"date": "2026-08-01", "cost_usd": 0.048},
                {"date": "2026-08-02", "cost_usd": 0.312},
                {"date": "2026-08-05", "cost_usd": 2.500},
            ],
        }

    monkeypatch.setattr(billing, "blacksmith_usage", fake_blacksmith_usage)
    monkeypatch.setattr(
        billing, "fetch_blacksmith_email_alert_threshold", lambda *_args, **_kwargs: Decimal("20")
    )

    provider = billing.blacksmith_provider(
        billing.month_period(date(2026, 8, 19)), 5
    )

    assert provider["id"] == "blacksmith"
    assert provider["kind"] == "metered"
    assert provider["org"] == "klever-lab"
    assert provider["currentUsd"] == 7.68
    assert provider["capUsd"] == 20.0
    assert provider["currentPressure"] == round(7.684 / 20.0, 4)
    assert provider["source"] == "blacksmith-usage"
    assert provider["capSource"] == "blacksmith-email-alert-threshold"
    assert provider["history"][0] == {"day": 1, "pressure": round(0.048 / 20.0, 4)}
    assert provider["history"][1] == {"day": 2, "pressure": round((0.048 + 0.312) / 20.0, 4)}
    assert "$7.68 now" in provider["detail"]
    assert "$20.00 alert" in provider["detail"]



def test_collect_live_providers_share_one_period_end(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("BILLING_AWS_ENABLED", "1")
    monkeypatch.setenv("BILLING_AZURE_ENABLED", "1")
    monkeypatch.setenv("OPENROUTER_API_KEY", "management-key")
    monkeypatch.setenv("BILLING_GITHUB_ACTIONS_ENABLED", "0")
    monkeypatch.setattr(
        billing,
        "fetch_aws_usage",
        lambda *_args: (Decimal("25"), Decimal("8.41"), "aws-budgets", "Test"),
    )
    monkeypatch.setattr(
        billing,
        "fetch_azure_credit_balance",
        lambda *_args: {
            "remaining": Decimal("74.26"),
            "starting": Decimal("98.72"),
            "spent": Decimal("24.46"),
        },
    )
    monkeypatch.setattr(billing, "fetch_azure_daily_usd", lambda *_args: {})
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_credits",
        lambda *_args: {
            "balance": Decimal("12.44"),
            "totalUsage": Decimal("25.75"),
            "totalCredits": Decimal("38.19"),
        },
    )
    monkeypatch.setattr(
        billing, "fetch_openrouter_monthly_limit", lambda *_args: Decimal("10")
    )
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_monthly_usage",
        lambda *_args: (Decimal("2.50"), {date(2026, 8, 19): Decimal("2.50")}),
    )

    output = billing.collect(date(2026, 8, 19))

    assert output["ok"] is True
    assert output["periodEnd"] == "2026-08-31"
    assert output["daysRemaining"] == 12
    assert [item["id"] for item in output["providers"]] == [
        "aws",
        "openrouter",
        "azure",
    ]
    openrouter = output["providers"][1]
    assert openrouter["currentUsd"] == 2.5
    assert openrouter["capUsd"] == 10.0
    assert openrouter["currentPressure"] == 0.25
    assert openrouter["forecastPressure"] >= 0.25
    azure = output["providers"][2]
    assert azure["kind"] == "prepaid"
    assert azure["currentUsd"] == 24.46
    assert azure["capUsd"] == 98.72
    assert azure["currentPressure"] == round(24.46 / 98.72, 4)


def _stub_collect_providers(monkeypatch, tmp_path, *, azure_daily=None):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("BILLING_AWS_ENABLED", "1")
    monkeypatch.setenv("BILLING_AZURE_ENABLED", "1")
    monkeypatch.setenv("OPENROUTER_API_KEY", "management-key")
    monkeypatch.setenv("BILLING_GITHUB_ACTIONS_ENABLED", "0")
    monkeypatch.setattr(
        billing,
        "fetch_aws_usage",
        lambda *_args: (Decimal("25"), Decimal("8.41"), "aws-budgets", "Test"),
    )
    monkeypatch.setattr(
        billing,
        "fetch_azure_credit_balance",
        lambda *_args: {
            "remaining": Decimal("74.26"),
            "starting": Decimal("98.72"),
            "spent": Decimal("24.46"),
        },
    )
    monkeypatch.setattr(
        billing, "fetch_azure_daily_usd", lambda *_args: azure_daily or {}
    )
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_credits",
        lambda *_args: {
            "balance": Decimal("12.44"),
            "totalUsage": Decimal("25.75"),
            "totalCredits": Decimal("38.19"),
        },
    )
    monkeypatch.setattr(
        billing, "fetch_openrouter_monthly_limit", lambda *_args: Decimal("10")
    )
    monkeypatch.setattr(
        billing,
        "fetch_openrouter_monthly_usage",
        lambda *_args: (_ for _ in ()).throw(billing.ProviderError("unavailable")),
    )


def test_collect_stores_each_observation_and_plots_it_the_next_day(
    monkeypatch, tmp_path
):
    _stub_collect_providers(monkeypatch, tmp_path)

    first = billing.collect(date(2026, 8, 18))
    stored = json.loads((tmp_path / "billing-history.json").read_text(encoding="utf-8"))

    assert stored["version"] == 2
    by_id = {item["id"]: item for item in first["providers"]}
    for provider_id, provider in by_id.items():
        samples = stored["providers"][provider_id]
        assert samples[-1]["date"] == "2026-08-18"
        assert samples[-1]["pressure"] == provider["currentPressure"]
        assert provider["history"] == []

    second = billing.collect(date(2026, 8, 19))
    for provider in second["providers"]:
        assert provider["history"] == [
            {"day": 18, "pressure": by_id[provider["id"]]["currentPressure"]}
        ]


def test_collect_does_not_store_stale_observations(monkeypatch, tmp_path):
    _stub_collect_providers(monkeypatch, tmp_path)
    billing.write_output(billing.collect(date(2026, 8, 18)))

    def fail_aws(*_args):
        raise billing.ProviderError("aws unavailable")

    monkeypatch.setattr(billing, "fetch_aws_usage", fail_aws)
    second = billing.collect(date(2026, 8, 19))
    aws = next(item for item in second["providers"] if item["id"] == "aws")
    stored = json.loads((tmp_path / "billing-history.json").read_text(encoding="utf-8"))

    assert aws["stale"] is True
    assert [sample["date"] for sample in stored["providers"]["aws"]] == ["2026-08-18"]
    assert aws["history"] == [
        {"day": 18, "pressure": 0.3364}
    ]


def test_collect_seeds_azure_store_from_daily_api(monkeypatch, tmp_path):
    _stub_collect_providers(
        monkeypatch,
        tmp_path,
        azure_daily={
            date(2026, 8, 1): Decimal("4.00"),
            date(2026, 8, 3): Decimal("6.00"),
        },
    )

    output = billing.collect(date(2026, 8, 19))
    azure = next(item for item in output["providers"] if item["id"] == "azure")
    stored = json.loads((tmp_path / "billing-history.json").read_text(encoding="utf-8"))
    azure_dates = [sample["date"] for sample in stored["providers"]["azure"]]

    assert azure["history"][0] == {"day": 1, "pressure": round(4.00 / 98.72, 4)}
    assert azure["history"][2] == {"day": 3, "pressure": round(10.00 / 98.72, 4)}
    assert azure["history"][-1]["day"] == 18
    assert "2026-08-01" in azure_dates
    assert "2026-08-03" in azure_dates
    assert "2026-08-19" in azure_dates


def test_stale_azure_keeps_last_observation_even_after_same_day_failure(monkeypatch, tmp_path):
    _stub_collect_providers(monkeypatch, tmp_path)
    measured_day = date(2026, 8, 19)
    first = billing.collect(measured_day)
    billing.write_output(first)
    fresh_azure = next(item for item in first["providers"] if item["id"] == "azure")
    assert fresh_azure["history"] == []

    def expired_login(*_args):
        raise billing.ProviderError("AADSTS70043")

    monkeypatch.setattr(billing, "fetch_azure_credit_balance", expired_login)
    for poll_day in (measured_day, date(2026, 8, 23)):
        output = billing.collect(poll_day)
        billing.write_output(output)
        azure = next(item for item in output["providers"] if item["id"] == "azure")
        assert azure["stale"]
        assert azure["history"] == [{"day": 19, "pressure": fresh_azure["currentPressure"]}]
        assert f"history\tazure\t19\t{fresh_azure['currentPressure']}\n" in billing.render_tsv(output)


def test_collect_seeds_blacksmith_store_from_daily_cli(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("BILLING_BLACKSMITH_ENABLED", "1")
    monkeypatch.setattr(
        billing,
        "blacksmith_usage",
        lambda *_args: {
            "installation": {"installation_name": "klever-lab"},
            "summary": {"billable_minutes": 108},
            "daily": [
                {"date": "2026-08-01", "billable_minutes": 8},
                {"date": "2026-08-03", "billable_minutes": 100},
            ],
        },
    )

    output = billing.collect(date(2026, 8, 19))
    provider = next(item for item in output["providers"] if item["id"] == "blacksmith")
    stored = json.loads((tmp_path / "billing-history.json").read_text(encoding="utf-8"))
    dates = [sample["date"] for sample in stored["providers"]["blacksmith"]]

    assert provider["history"][0] == {"day": 1, "pressure": round((8 / 2) / 3000, 4)}
    assert provider["history"][2] == {"day": 3, "pressure": round((108 / 2) / 3000, 4)}
    assert provider["history"][-1]["day"] == 18
    assert "2026-08-01" in dates
    assert "2026-08-03" in dates
    assert "2026-08-19" in dates


def test_collect_keeps_openrouter_v1_samples_when_migrating_the_store(
    monkeypatch, tmp_path
):
    isolate_cache(monkeypatch, tmp_path)
    (tmp_path / "billing-history.json").write_text(
        json.dumps(
            {
                "version": 1,
                "openrouter": [
                    {
                        "date": "2026-08-09",
                        "observedAt": "2026-08-09T12:00:00Z",
                        "totalUsageUsd": 21.0,
                        "balanceUsd": 16.0,
                    }
                ],
            }
        ),
        encoding="utf-8",
    )
    monkeypatch.setenv("BILLING_AWS_ENABLED", "1")
    monkeypatch.setenv("BILLING_AZURE_ENABLED", "0")
    monkeypatch.setenv("BILLING_AZURE_SUBSCRIPTION_ID", "")
    monkeypatch.setenv("BILLING_GITHUB_ACTIONS_ENABLED", "0")
    monkeypatch.setenv("OPENROUTER_API_KEY", "")
    monkeypatch.setattr(
        billing,
        "fetch_aws_usage",
        lambda *_args: (Decimal("25"), Decimal("8.41"), "aws-budgets", "Test"),
    )

    billing.collect(date(2026, 8, 19))
    stored = json.loads((tmp_path / "billing-history.json").read_text(encoding="utf-8"))

    assert stored["version"] == 2
    assert stored["providers"]["openrouter"][0]["date"] == "2026-08-09"
    assert stored["providers"]["openrouter"][0]["totalUsageUsd"] == 21.0
    assert stored["providers"]["aws"][-1]["date"] == "2026-08-19"


def _azure_url(command):
    return command[command.index("--url") + 1]


def test_azure_converts_cad_cost_to_usd(monkeypatch):
    monkeypatch.setenv("BILLING_AZURE_SUBSCRIPTION_ID", "sub-1")

    def fake_run_json(command, _timeout):
        url = _azure_url(command)
        if "CostManagement/query" in url:
            return {
                "properties": {
                    "columns": [
                        {"name": "PreTaxCost"},
                        {"name": "Currency"},
                    ],
                    "rows": [[34.2355702355251, "CAD"]],
                }
            }
        if "usageDetails" in url:
            return {
                "value": [
                    {
                        "properties": {
                            "costInUSD": 0.05,
                            "exchangeRatePricingToBilling": 1.40905,
                        }
                    }
                ]
            }
        raise AssertionError(url)

    monkeypatch.setattr(billing, "run_json", fake_run_json)

    amount = billing.fetch_azure_current(5)

    assert round(float(amount), 2) == round(34.2355702355251 / 1.40905, 2)


def test_azure_usage_details_fallback_on_cost_management_throttle(monkeypatch):
    monkeypatch.setenv("BILLING_AZURE_SUBSCRIPTION_ID", "sub-1")
    versions = []

    def fake_run_json(command, _timeout):
        url = _azure_url(command)
        if "CostManagement/query" in url:
            versions.append(url)
            raise billing.ProviderError("az failed: Too Many Requests (429)")
        if "usageDetails" in url:
            next_link = None if "page=2" in url else url + "&page=2"
            rows = (
                [{"properties": {"costInUSD": "2.00"}}]
                if next_link is None
                else [{"properties": {"costInUSD": "10.25"}}]
            )
            payload = {"value": rows}
            if next_link:
                payload["nextLink"] = next_link
            return payload
        raise AssertionError(url)

    monkeypatch.setattr(billing, "run_json", fake_run_json)

    amount = billing.fetch_azure_current(5)

    assert amount == Decimal("12.25")
    assert any("2025-03-01" in url for url in versions)
    assert any("2023-11-01" in url for url in versions)


def test_azure_daily_throttle_uses_persistent_cooldown(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setenv("BILLING_AZURE_SUBSCRIPTION_ID", "sub-1")
    urls = []

    def fake_run_json(command, _timeout):
        url = _azure_url(command)
        urls.append(url)
        if "CostManagement/query" in url:
            raise billing.ProviderError("az failed: Too Many Requests (429)")
        if "usageDetails" in url:
            return {
                "value": [
                    {
                        "properties": {
                            "date": "2026-08-03",
                            "costInUSD": "2.50",
                        }
                    }
                ]
            }
        raise AssertionError(url)

    monkeypatch.setattr(billing, "run_json", fake_run_json)
    period = billing.month_period(date(2026, 8, 19))

    assert billing.fetch_azure_daily_usd(period, 5) == {
        date(2026, 8, 3): Decimal("2.50")
    }
    first_cost_queries = sum("CostManagement/query" in url for url in urls)
    assert first_cost_queries == 2
    assert billing.azure_daily_cost_management_in_cooldown("sub-1") is True
    assert billing.azure_daily_cost_management_in_cooldown("sub-2") is False

    assert billing.fetch_azure_daily_usd(period, 5) == {
        date(2026, 8, 3): Decimal("2.50")
    }
    assert sum("CostManagement/query" in url for url in urls) == first_cost_queries


def test_azure_cooldown_cache_failure_is_best_effort(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setattr(
        billing.common,
        "atomic_write_json",
        lambda *_args, **_kwargs: (_ for _ in ()).throw(OSError("disk full")),
    )

    retry_after = billing.start_azure_daily_cost_cooldown("sub-1", now_epoch=100)

    assert retry_after == 100 + billing.AZURE_DAILY_COST_COOLDOWN_SECONDS


def test_azure_credit_balance_uses_estimated_usd(monkeypatch):
    monkeypatch.setenv("BILLING_AZURE_SUBSCRIPTION_ID", "sub-1")
    urls = []

    def fake_run_json(command, _timeout):
        url = _azure_url(command)
        urls.append(url)
        if url.endswith("billingAccounts?api-version=2024-04-01"):
            return {
                "value": [
                    {
                        "name": (
                            "b6cda2e3-d773-4a54-9a82-854549866a6b:"
                            "963985be-33e3-4f26-91bc-01a4ababbf51_2019-05-31"
                        )
                    }
                ]
            }
        if "billingProfiles?api-version=2024-04-01" in url:
            assert "%3A" in url
            return {
                "value": [
                    {
                        "name": "KX5Y-D2GQ-BG7-PGB",
                        "properties": {"spendingLimit": "On"},
                    }
                ]
            }
        if "credits/balanceSummary" in url:
            return {
                "properties": {
                    "balanceSummary": {
                        "currentBalance": {"currency": "USD", "value": 98.72},
                        "estimatedBalance": {"currency": "USD", "value": 74.26},
                    },
                    "pendingEligibleCharges": {"currency": "USD", "value": -24.46},
                }
            }
        raise AssertionError(url)

    monkeypatch.setattr(billing, "run_json", fake_run_json)

    credits = billing.fetch_azure_credit_balance(5)

    assert credits["remaining"] == Decimal("74.26")
    assert credits["starting"] == Decimal("98.72")
    assert credits["spent"] == Decimal("24.46")


def test_azure_history_pressures_fill_past_days_only():
    period = billing.month_period(date(2026, 8, 19))
    points = billing.azure_history_pressures(
        {
            date(2026, 8, 1): Decimal("4"),
            date(2026, 8, 3): Decimal("6"),
        },
        period,
        Decimal("100"),
    )

    assert points[0] == {"day": 1, "pressure": 0.04}
    assert points[1] == {"day": 2, "pressure": 0.04}
    assert points[2] == {"day": 3, "pressure": 0.1}
    assert points[-1]["day"] == 18
    assert len(points) == 18


def test_parse_azure_daily_cost_query_groups_cad_days():
    daily, currency = billing.parse_azure_daily_cost_query(
        {
            "properties": {
                "columns": [
                    {"name": "PreTaxCost"},
                    {"name": "UsageDate"},
                    {"name": "Currency"},
                ],
                "rows": [
                    [4.0, 20260801, "CAD"],
                    [6.0, 20260803, "CAD"],
                ],
            }
        }
    )

    assert currency == "CAD"
    assert daily[date(2026, 8, 1)] == Decimal("4.0")
    assert daily[date(2026, 8, 3)] == Decimal("6.0")


def test_azure_plots_month_spend_against_starting_credits(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    monkeypatch.setattr(
        billing,
        "fetch_azure_credit_balance",
        lambda *_args: {
            "remaining": Decimal("74.26"),
            "starting": Decimal("98.72"),
            "spent": Decimal("24.46"),
        },
    )
    monkeypatch.setattr(
        billing,
        "fetch_azure_daily_usd",
        lambda *_args: {
            date(2026, 8, 1): Decimal("4.00"),
            date(2026, 8, 3): Decimal("6.00"),
        },
    )

    period = billing.month_period(date(2026, 8, 19))
    provider = billing.azure_provider(period, 5)

    spent = Decimal("24.46")
    starting = Decimal("98.72")
    forecast = spent * Decimal(31) / Decimal(19)
    assert provider["kind"] == "prepaid"
    assert provider["currentUsd"] == 24.46
    assert provider["capUsd"] == 98.72
    assert provider["balanceUsd"] == 74.26
    assert provider["currentPressure"] == round(float(spent / starting), 4)
    if provider["forecastSource"] == "weighted-daily-pace":
        assert provider["forecastUsd"] in {47.89, 75.46}
        assert provider["forecastPressure"] == round(provider["forecastUsd"] / 98.72, 4)
    else:
        assert provider["forecastUsd"] == round(float(forecast), 2)
        assert provider["forecastPressure"] == round(float(forecast / starting), 4)
    assert provider["source"] == "azure-credits"
    assert provider["history"][0] == {"day": 1, "pressure": round(4.00 / 98.72, 4)}
    assert provider["history"][1]["day"] == 2
    assert provider["history"][1]["pressure"] == round(4.00 / 98.72, 4)
    assert provider["history"][2] == {"day": 3, "pressure": round(10.00 / 98.72, 4)}
    assert provider["history"][-1]["day"] == 18


def test_azure_month_to_date_spend_excludes_previous_month_unbilled_charges(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    # Credit balance reports $29.08 pending, but $27.78 was from August (unbilled until invoiceDay=9)
    monkeypatch.setattr(
        billing,
        "fetch_azure_credit_balance",
        lambda *_args: {
            "remaining": Decimal("69.64"),
            "starting": Decimal("98.72"),
            "spent": Decimal("29.08"),
        },
    )
    # Cost Management returns true September month-to-date spend of $1.30
    monkeypatch.setattr(
        billing,
        "fetch_azure_current",
        lambda *_args, **_kwargs: Decimal("1.30"),
    )
    monkeypatch.setattr(
        billing,
        "fetch_azure_daily_usd",
        lambda *_args: {
            date(2026, 9, 1): Decimal("0.22"),
            date(2026, 9, 2): Decimal("0.22"),
            date(2026, 9, 3): Decimal("0.22"),
            date(2026, 9, 4): Decimal("0.23"),
            date(2026, 9, 5): Decimal("0.22"),
        },
    )

    period = billing.month_period(date(2026, 9, 6))
    provider = billing.azure_provider(period, 5)

    assert provider["kind"] == "prepaid"
    assert provider["currentUsd"] == 1.30
    assert provider["capUsd"] == 70.94  # 69.64 remaining + 1.30 spent this month
    assert provider["balanceUsd"] == 69.64
    assert provider["currentPressure"] == round(1.30 / 70.94, 4)
    assert "$1.30 now" in provider["detail"]
    assert "$70.94 at month start" in provider["detail"]
    assert provider["history"][0] == {"day": 1, "pressure": round(0.22 / 70.94, 4)}
    assert provider["history"][4] == {"day": 5, "pressure": round(1.11 / 70.94, 4)}


def test_render_tsv_contains_only_renderer_fields():
    output = {
        "ok": True,
        "updatedAt": "2026-08-19T12:00:00Z",
        "periodStart": "2026-08-01",
        "periodEnd": "2026-08-31",
        "day": 19,
        "daysInMonth": 31,
        "daysRemaining": 12,
        "elapsedFraction": 0.612903,
        "error": "",
        "providers": [
            {
                "id": "openrouter",
                "code": "OR",
                "color": billing.OPENROUTER_COLOR,
                "kind": "prepaid",
                "ok": True,
                "stale": False,
                "currentPressure": 0,
                "forecastPressure": 0.4148,
                "forecastAvailable": True,
                "source": "openrouter-credits",
                "detail": "$12.44 left",
            },
            {
                "id": "azure",
                "code": "AZR",
                "color": billing.AZURE_COLOR,
                "kind": "prepaid",
                "ok": True,
                "stale": False,
                "currentPressure": 0.2478,
                "forecastPressure": 0.4042,
                "forecastAvailable": True,
                "source": "azure-credits",
                "detail": "$24.46 now",
                "history": [
                    {"day": 1, "pressure": 0.0405},
                    {"day": 3, "pressure": 0.1013},
                ],
            },
        ],
    }

    rendered = billing.render_tsv(output)

    assert "periodEnd\t2026-08-31" in rendered
    assert (
        f"provider\topenrouter\tOR\t{billing.OPENROUTER_COLOR}\tprepaid\t1\t0\t0\t0.4148\t1"
        in rendered
    )
    assert "history\tazure\t1\t0.0405" in rendered
    assert "history\tazure\t3\t0.1013" in rendered
    assert "OPENROUTER_API_KEY" not in rendered


def test_is_rate_limited():
    assert billing.is_rate_limited("HTTP 429: Too Many Requests") is True
    assert billing.is_rate_limited("Rate limit exceeded") is True
    assert billing.is_rate_limited("ThrottlingException: Rate exceeded") is True
    assert billing.is_rate_limited("Client.RequestLimitExceeded") is True
    assert billing.is_rate_limited("ProvisionedThroughputExceededException") is True
    assert billing.is_rate_limited("Network timeout") is False
    assert billing.is_rate_limited("Invalid JSON returned") is False


def test_aws_provider_uses_cache_when_valid(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    now = datetime(2026, 8, 19, 12, 0, tzinfo=timezone.utc)
    period = billing.month_period(date(2026, 8, 19))

    cache_file = tmp_path / "billing-aws-cache.json"
    cache_file.write_text(
        json.dumps(
            {
                "fetchedAt": "2026-08-19T06:00:00Z",
                "fetchedEpoch": int(now.timestamp()) - 3600,  # 1 hour old
                "date": "2026-08-19",
                "periodStart": "2026-08-01",
                "capUsd": 50.0,
                "capSource": "aws-budgets",
                "budgetName": "My Budget",
                "currentUsd": 15.0,
            }
        ),
        encoding="utf-8",
    )

    # If it tries to make live API calls, fail the test
    monkeypatch.setattr(
        billing,
        "fetch_aws_usage",
        lambda _period, _timeout: (_ for _ in ()).throw(AssertionError("should not call fetch_aws_usage")),
    )

    provider = billing.aws_provider(period, 30)

    assert provider["ok"] is True
    assert provider["source"] == "aws-cached"
    assert provider["currentUsd"] == 15.0
    assert provider["capUsd"] == 50.0
    assert provider["budgetName"] == "My Budget"


def test_aws_provider_fetches_fresh_when_cache_expired(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    now = datetime(2026, 8, 19, 12, 0, tzinfo=timezone.utc)
    period = billing.month_period(date(2026, 8, 19))

    cache_file = tmp_path / "billing-aws-cache.json"
    cache_file.write_text(
        json.dumps(
            {
                "fetchedAt": "2026-08-17T06:00:00Z",
                "fetchedEpoch": int(now.timestamp()) - 90000,  # >24h old
                "date": "2026-08-17",
                "periodStart": "2026-08-01",
                "capUsd": 50.0,
                "capSource": "aws-budgets",
                "budgetName": "My Budget",
                "currentUsd": 10.0,
            }
        ),
        encoding="utf-8",
    )

    monkeypatch.setattr(
        billing,
        "fetch_aws_usage",
        lambda _period, _timeout: (Decimal("50.0"), Decimal("22.50"), "aws-budgets", "My Budget"),
    )

    provider = billing.aws_provider(period, 30)

    assert provider["ok"] is True
    assert provider["source"] == "aws"
    assert provider["currentUsd"] == 22.50
    assert provider["capUsd"] == 50.0

    # Verify cache was updated
    updated_cache = json.loads(cache_file.read_text(encoding="utf-8"))
    assert updated_cache["currentUsd"] == 22.50


def test_aws_provider_fetches_fresh_when_month_changes(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    now = datetime(2026, 9, 1, 1, 0, tzinfo=timezone.utc)
    period = billing.month_period(date(2026, 9, 1))

    cache_file = tmp_path / "billing-aws-cache.json"
    cache_file.write_text(
        json.dumps(
            {
                "fetchedAt": "2026-08-31T23:00:00Z",
                "fetchedEpoch": int(now.timestamp()) - 7200,  # 2 hours old, but previous month!
                "date": "2026-08-31",
                "periodStart": "2026-08-01",
                "capUsd": 50.0,
                "capSource": "aws-budgets",
                "budgetName": "My Budget",
                "currentUsd": 45.0,
            }
        ),
        encoding="utf-8",
    )

    monkeypatch.setattr(
        billing,
        "fetch_aws_usage",
        lambda _period, _timeout: (Decimal("50.0"), Decimal("0.50"), "aws-budgets", "My Budget"),
    )

    provider = billing.aws_provider(period, 30)

    assert provider["ok"] is True
    assert provider["source"] == "aws"
    assert provider["currentUsd"] == 0.50


def test_collect_logs_throttling_and_errors(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    events = []
    monkeypatch.setattr(billing, "log_event", lambda msg: events.append(msg))
    monkeypatch.setenv("BILLING_BLACKSMITH_ENABLED", "1")
    monkeypatch.setattr(
        billing,
        "blacksmith_usage",
        lambda _period, _timeout: (_ for _ in ()).throw(billing.ProviderError("HTTP 429 Too Many Requests")),
    )
    # Isolated test expects only the throttled provider — AWS is reachable in
    # the local env via credentials, but isolate_cache sets BILLING_AWS_ENABLED=0
    # which only disables the flag. If the real key is still in the env,
    # aws_enabled() still returns True via the key fallback, so clear it.
    monkeypatch.delenv("BILLING_AWS_ACCESS_KEY_ID", raising=False)
    monkeypatch.delenv("BILLING_AWS_SECRET_ACCESS_KEY", raising=False)
    monkeypatch.delenv("BILLING_AWS_PROFILE", raising=False)

    output = billing.collect(date(2026, 8, 19))
    assert output["ok"] is False
    assert any("RATE LIMIT / THROTTLED" in msg and "Blacksmith" in msg for msg in events)


def test_previous_providers_do_not_cross_billing_periods(monkeypatch, tmp_path):
    isolate_cache(monkeypatch, tmp_path)
    billing.STATUS_PATH.write_text(
        json.dumps(
            {
                "periodStart": "2026-08-01",
                "providers": [{"id": "aws", "currentUsd": 12.34}],
            }
        ),
        encoding="utf-8",
    )

    assert "aws" in billing.previous_providers(date(2026, 8, 1))
    assert billing.previous_providers(date(2026, 9, 1)) == {}
