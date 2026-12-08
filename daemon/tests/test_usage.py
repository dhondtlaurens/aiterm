import pytest
from aitermd.models import Usage, UsageWindow
from aitermd.agents.codex import parse_codex_rate_limits
from aitermd.usage import UsageStore


def _reading(snapshot: dict, vendor: str) -> dict | None:
    return next((entry["usage"] for entry in snapshot["readings"] if entry["vendor"] == vendor), None)


def test_store_reports_change_and_snapshot():
    store = UsageStore()
    u = Usage(UsageWindow(23, 1), None, None, 10)
    assert store.set("claude", u) is True
    assert store.set("claude", Usage(UsageWindow(23, 1), None, None, 11)) is False  # only updatedAt differs
    assert store.snapshot() == {"readings": [{"vendor": "claude", "usage": u.to_json() | {"updatedAt": 11}}]}


def test_store_reports_an_unchanged_usage_once_its_age_moves_a_minute():
    # The footer greys a number by its age, so the client's copy of `updatedAt` must keep up
    # with the daemon's -- once a minute, not once a status-line tick.
    store = UsageStore()
    store.set("codex", Usage(None, UsageWindow(52, 1), None, 1000))
    assert store.set("codex", Usage(None, UsageWindow(52, 1), None, 1059)) is False
    assert store.set("codex", Usage(None, UsageWindow(52, 1), None, 1060)) is True


# The shape below is the `rate_limits` block of a `token_count` event in Codex's own rollout
# file (`~/.codex/sessions/**/rollout-*.jsonl`): snake_case, `used_percent` as a float,
# `window_minutes` as the window's length, `resets_at` in epoch seconds.

def test_parse_codex_windows_by_duration():
    rl = {"primary": {"used_percent": 26.0, "window_minutes": 300, "resets_at": 1789473619},
          "secondary": {"used_percent": 4.0, "window_minutes": 10080, "resets_at": 1789982382}, "plan_type": "team"}
    u = parse_codex_rate_limits(rl, updated_at=5)
    assert u.five_hour == UsageWindow(26, 1789473619) and u.seven_day == UsageWindow(4, 1789982382)
    assert u.updated_at == 5


def test_parse_codex_weekly_only_plan():
    rl = {"primary": {"used_percent": 52.0, "window_minutes": 10080, "resets_at": 1790582049}, "secondary": None,
          "plan_type": "self_serve_business_prolite"}
    u = parse_codex_rate_limits(rl, updated_at=5)
    assert u.five_hour is None and u.seven_day == UsageWindow(52, 1790582049)


def test_parse_codex_unknown_duration_fills_five_hour_first():
    u = parse_codex_rate_limits({"primary": {"used_percent": 3, "window_minutes": 60, "resets_at": None}}, updated_at=1)
    assert u.five_hour == UsageWindow(3, None) and u.seven_day is None
    u = parse_codex_rate_limits({"primary": {"used_percent": 3, "window_minutes": 60},
                                 "secondary": {"used_percent": 7, "window_minutes": 61}}, updated_at=1)
    assert u.five_hour == UsageWindow(3, None) and u.seven_day == UsageWindow(7, None)


def test_parse_codex_rounds_the_percentage():
    u = parse_codex_rate_limits({"primary": {"used_percent": 42.6, "window_minutes": 300}}, updated_at=1)
    assert u.five_hour == UsageWindow(43, None)


def test_parse_codex_tolerates_malformed_fields():
    # The record is another process's output: a window it cannot read is a window it does not have.
    u = parse_codex_rate_limits({"primary": {"used_percent": "84", "window_minutes": 300}}, updated_at=1)
    assert u.five_hour is None and u.seven_day is None
    u = parse_codex_rate_limits({"primary": {"used_percent": 50, "window_minutes": 300, "resets_at": True}}, updated_at=2)
    assert u.five_hour == UsageWindow(50, None)
    u = parse_codex_rate_limits({"primary": {"used_percent": 30, "window_minutes": "300"}}, updated_at=3)
    assert u.five_hour == UsageWindow(30, None) and u.seven_day is None
    u = parse_codex_rate_limits({"primary": ["not", "a", "window"]}, updated_at=4)
    assert u.five_hour is None and u.seven_day is None
    assert parse_codex_rate_limits({}, updated_at=5) == Usage(None, None, None, 5)


@pytest.mark.parametrize("bad", [float("inf"), float("-inf"), float("nan"), 10 ** 400], ids=["inf", "-inf", "nan", "huge"])
def test_parse_codex_rejects_non_finite_numbers(bad):
    # json.loads accepts Infinity and NaN; int(round()) raises on both, which used to end the tick.
    u = parse_codex_rate_limits({"primary": {"used_percent": bad, "window_minutes": 300}}, updated_at=1)
    assert u.five_hour is None
    u = parse_codex_rate_limits({"primary": {"used_percent": 5, "window_minutes": 300, "resets_at": bad}}, updated_at=1)
    assert u.five_hour == UsageWindow(5, None)


def test_an_empty_provider_update_preserves_last_known_usage_and_its_age():
    store = UsageStore()
    known = Usage(UsageWindow(31, 900), UsageWindow(58, 1200), None, 100)
    store.set("codex", known)
    assert store.set("codex", Usage(None, None, None, 200)) is False
    assert _reading(store.snapshot(), "codex") == known.to_json()


def test_an_older_rollout_cannot_replace_newer_account_usage():
    store = UsageStore()
    known = Usage(UsageWindow(31, 900), None, None, 200)
    store.set("codex", known)
    assert store.set("codex", Usage(UsageWindow(12, 900), None, None, 100)) is False
    assert _reading(store.snapshot(), "codex") == known.to_json()


def test_failed_retrieval_keeps_last_known_measurement_and_clears_on_success():
    store = UsageStore()
    usage = Usage(None, UsageWindow(92, 999), None, 10)
    store.set("codex", usage)
    assert store.failed("codex", "Cannot read rollout", 20)
    reading = _reading(store.snapshot(), "codex")
    assert reading is not None
    assert reading["sevenDay"]["usedPercent"] == 92
    assert reading["updatedAt"] == 10
    assert reading["retrievalFailure"] == {"message": "Cannot read rollout", "at": 20}
    assert store.set("codex", usage)
    cleared = _reading(store.snapshot(), "codex")
    assert cleared is not None and cleared["retrievalFailure"] is None


# -- a `rate_limit_event` of Claude Code's `--output-format stream-json`, which the psg review script reports ------
from aitermd.agents.claude import parse_claude_rate_limit_event  # noqa: E402

# The shape claude 2.1.337 printed in `-p` mode, ids made up: `utilization` is the used fraction.
RATE_LIMIT_EVENT = {
    "type": "rate_limit_event",
    "rate_limit_info": {
        "status": "allowed", "resetsAt": 1796666400, "rateLimitType": "five_hour", "overageStatus": "rejected",
        "overageDisabledReason": "out_of_credits", "isUsingOverage": False,
        "unifiedWindows": {"five_hour": {"utilization": 0.19, "resetsAt": 1796666400, "status": "allowed"},
                           "seven_day": {"utilization": 0.225, "resetsAt": 1797177600, "status": "allowed"}}},
    "uuid": "00000000-0000-4000-8000-000000000001", "session_id": "00000000-0000-4000-8000-000000000002",
}


def test_a_rate_limit_event_fills_both_windows():
    assert parse_claude_rate_limit_event(RATE_LIMIT_EVENT, 5) == Usage(
        UsageWindow(19, 1796666400), UsageWindow(22, 1797177600), None, 5)


def test_a_rate_limit_event_names_only_the_windows_it_has():
    info = RATE_LIMIT_EVENT["rate_limit_info"]
    event = {**RATE_LIMIT_EVENT, "rate_limit_info": {**info, "unifiedWindows": {
        "seven_day": {"utilization": 1.4, "resetsAt": "soon"}, "five_hour": {"utilization": float("nan")}}}}
    assert parse_claude_rate_limit_event(event, 5) == Usage(None, UsageWindow(100, None), None, 5)


@pytest.mark.parametrize("event", [
    None, [], {}, {"type": "assistant"}, {"type": "rate_limit_event"},
    {"type": "rate_limit_event", "rate_limit_info": {"status": "allowed", "resetsAt": 1796666400}},
    {"type": "rate_limit_event", "rate_limit_info": {"unifiedWindows": {"five_hour": {"utilization": "19%"}}}},
    {**RATE_LIMIT_EVENT, "type": "result"},
])
def test_an_event_without_a_window_is_no_reading(event):
    assert parse_claude_rate_limit_event(event, 5) is None
