import json
import subprocess
from pathlib import Path

import pytest

import watch_display_layout as wdl


class FakeClock:
    def __init__(self, *, mono: float = 100.0, boot_offset: float = 1000.0, wall: float = 1_700_000_000.0):
        self.mono = mono
        self.boot_offset = boot_offset
        self.wall = wall

    def monotonic(self) -> float:
        return self.mono

    def boottime(self) -> float:
        return self.mono + self.boot_offset

    def wall_time(self) -> float:
        return self.wall

    def advance(self, seconds: float) -> None:
        self.mono += seconds
        self.wall += seconds

    def suspend(self, sleep_seconds: float) -> None:
        self.boot_offset += sleep_seconds
        self.wall += sleep_seconds


class FakeX11Monitor:
    def __init__(self, windows=None, screens=None):
        self.windows = windows
        self.screens = screens

    def query_conky_windows(self, _generated_dir: Path):
        return self.windows

    def query_xinerama_screens(self):
        return self.screens


def _dual_hidpi_monitors() -> tuple[wdl.MonitorGeometry, ...]:
    return (
        wdl.MonitorGeometry(0, "eDP-1", 3840, 2400, 0, 0, True),
        wdl.MonitorGeometry(1, "DP-1", 3840, 2160, 3840, 0, False),
    )


def _single_hidpi_monitors() -> tuple[wdl.MonitorGeometry, ...]:
    return (wdl.MonitorGeometry(0, "eDP-1", 3840, 2400, 0, 0, True),)


def _make_dual_configs(gen_dir: Path) -> tuple[str, ...]:
    keys = ("weather", "thermometer", "resource-monitor", "billing", "git", "rate-limit-panel")
    configs = []
    for head in (0, 1):
        for key in keys:
            configs.append(str(gen_dir / f"{key}-overlay-{head}.conkyrc"))
    return tuple(configs)


def _make_healthy_dual_windows(gen_dir: Path) -> list[wdl.ConkyWindowInfo]:
    configs = _make_dual_configs(gen_dir)
    windows = []
    for idx, cfg in enumerate(configs):
        _, head = wdl.parse_conky_config_head(cfg, gen_dir)
        x_base = 0 if head == 0 else 3840
        windows.append(
            wdl.ConkyWindowInfo(
                window_id=0x1000 + idx,
                config_path=cfg,
                head_index=head,
                x=x_base + 100,
                y=100 + idx * 10,
                width=240,
                height=120,
            )
        )
    return windows


def _write_state(
    state_path: Path,
    *,
    launched_at: float,
    monitors: tuple[wdl.MonitorGeometry, ...],
    expected_configs: tuple[str, ...],
    display_scale: str = "2",
    fallback: bool = False,
    reload_reason: str = "manual",
    consecutive_health_reloads: int = 0,
) -> wdl.LayoutState:
    state = wdl.LayoutState(
        launched_at=launched_at,
        display_scale=display_scale,
        fallback=fallback,
        reload_reason=reload_reason,
        consecutive_health_reloads=consecutive_health_reloads,
        monitors=monitors,
        expected_configs=expected_configs,
    )
    wdl.write_layout_state(state_path, state)
    return state


def test_reproduces_and_heals_clamped_overlay_1_windows_on_head_0(tmp_path):
    """Reproduce today's exact bug: overlay-1 clamped at (136, 960) on eDP-1."""
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _dual_hidpi_monitors()
    configs = _make_dual_configs(gen_dir)
    _write_state(state_path, launched_at=clock.wall - 30.0, monitors=monitors, expected_configs=configs)

    clamped_windows = []
    for idx, cfg in enumerate(configs):
        _, head = wdl.parse_conky_config_head(cfg, gen_dir)
        # All head-1 windows clamped onto eDP-1 (head 0) e.g. weather-overlay-1 at (136, 960).
        x, y = (136, 960) if head == 1 else (272, 2160)
        clamped_windows.append(
            wdl.ConkyWindowInfo(0x2000 + idx, cfg, head, x, y, 376, 224)
        )

    screens = [(0, 0, 3840, 2400), (3840, 0, 3840, 2160)]
    issues = wdl.evaluate_window_health(configs, clamped_windows, screens, 2, gen_dir)
    misplaced = [i for i in issues if i.kind == "misplaced_window"]
    assert len(misplaced) == 6
    assert any("weather-overlay-1.conkyrc" in i.detail and "(136,960)" in i.detail for i in misplaced)

    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale="2"),
        x11_monitor=FakeX11Monitor(windows=clamped_windows, screens=screens),
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    assert watcher.step() == "health"
    assert reloads == [("health", 1)]


def test_transient_blink_2_to_1_to_2_still_heals_clamped_windows(tmp_path):
    """If DP-1 drops and returns faster than poll, xrandr matches state but X11 catches clamp."""
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _dual_hidpi_monitors()
    configs = _make_dual_configs(gen_dir)
    _write_state(state_path, launched_at=clock.wall - 20.0, monitors=monitors, expected_configs=configs)

    screens = [(0, 0, 3840, 2400), (3840, 0, 3840, 2160)]
    windows = _make_healthy_dual_windows(gen_dir)
    x11 = FakeX11Monitor(windows=windows, screens=screens)
    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        debounce_seconds=2.0,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale="2"),
        x11_monitor=x11,
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )

    assert watcher.step() is None
    assert reloads == []

    # Simulate blink 2->1->2 completing before debounce expires, leaving head-1 clamped on head-0.
    x11.windows = [
        wdl.ConkyWindowInfo(w.window_id, w.config_path, w.head_index, 16, 948, w.width, w.height)
        if w.head_index == 1
        else w
        for w in windows
    ]
    clock.advance(0.5)
    assert watcher.step(randr_triggered=True) is None
    clock.advance(2.0)
    assert watcher.step() == "health"
    assert reloads == [("health", 1)]


def test_suspend_resume_jump_and_delayed_post_wake_drop(tmp_path):
    """Detect S3 suspend via CLOCK_BOOTTIME jump and catch a delayed drop 21s later."""
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _dual_hidpi_monitors()
    configs = _make_dual_configs(gen_dir)
    _write_state(state_path, launched_at=clock.wall - 60.0, monitors=monitors, expected_configs=configs)

    screens = [(0, 0, 3840, 2400), (3840, 0, 3840, 2160)]
    x11 = FakeX11Monitor(windows=_make_healthy_dual_windows(gen_dir), screens=screens)
    reloads = []

    def fake_reload(reason, retries):
        reloads.append((reason, retries))
        _write_state(
            state_path,
            launched_at=clock.wall,
            monitors=monitors,
            expected_configs=configs,
            reload_reason=reason,
            consecutive_health_reloads=retries,
        )

    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        poll_seconds=5.0,
        debounce_seconds=2.0,
        startup_grace_seconds=5.0,
        reload_cooldown_seconds=15.0,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale="2"),
        x11_monitor=x11,
        reload_fn=fake_reload,
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )

    assert watcher.step() is None

    # Laptop sleeps for 2h40m and wakes up.
    clock.suspend(9600.0)
    assert watcher.step() is None
    clock.advance(2.0)
    assert watcher.step() == "resume"
    assert reloads == [("resume", 0)]

    # 21s after resume (just like 19:31:05 -> 19:31:26), DP-1 drops and clamps overlay-1 onto head 0.
    clock.advance(21.0)
    x11.windows = [
        wdl.ConkyWindowInfo(w.window_id, w.config_path, w.head_index, 8, 948, w.width, w.height)
        if w.head_index == 1
        else w
        for w in x11.windows
    ]
    assert watcher.step() == "health"
    assert reloads == [("resume", 0), ("health", 1)]


def test_monitor_unplug_and_replug_trigger_topology_reloads(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    dual = _dual_hidpi_monitors()
    single = _single_hidpi_monitors()
    dual_cfgs = _make_dual_configs(gen_dir)
    single_cfgs = tuple(c for c in dual_cfgs if "-0.conkyrc" in c)
    _write_state(state_path, launched_at=clock.wall - 20.0, monitors=dual, expected_configs=dual_cfgs)

    current = {"monitors": dual}
    reloads = []

    def fake_reload(reason, retries):
        reloads.append((reason, retries))
        cfgs = dual_cfgs if len(current["monitors"]) == 2 else single_cfgs
        _write_state(
            state_path,
            launched_at=clock.wall,
            monitors=current["monitors"],
            expected_configs=cfgs,
            reload_reason=reason,
            consecutive_health_reloads=retries,
        )

    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        debounce_seconds=2.0,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=current["monitors"], display_scale="2"),
        x11_monitor=FakeX11Monitor(windows=_make_healthy_dual_windows(gen_dir), screens=[(0, 0, 3840, 2400), (3840, 0, 3840, 2160)]),
        reload_fn=fake_reload,
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    assert watcher.step() is None

    # Unplug DP-1.
    current["monitors"] = single
    clock.advance(1.0)
    assert watcher.step(randr_triggered=True) is None
    clock.advance(2.0)
    assert watcher.step() == "topology"

    # Replug DP-1.
    current["monitors"] = dual
    clock.advance(1.0)
    assert watcher.step(randr_triggered=True) is None
    clock.advance(2.0)
    assert watcher.step() == "topology"
    assert reloads == [("topology", 0), ("topology", 0)]


def test_scale_change_triggers_scale_reload_both_directions(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _dual_hidpi_monitors()
    configs = _make_dual_configs(gen_dir)
    _write_state(
        state_path,
        launched_at=clock.wall - 20.0,
        monitors=monitors,
        expected_configs=configs,
        display_scale="1",
    )

    scale = {"val": "2"}
    reloads = []

    def fake_reload(reason, retries):
        reloads.append((reason, retries))
        _write_state(
            state_path,
            launched_at=clock.wall,
            monitors=monitors,
            expected_configs=configs,
            display_scale=scale["val"],
            reload_reason=reason,
            consecutive_health_reloads=retries,
        )

    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        poll_seconds=5.0,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale=scale["val"]),
        x11_monitor=FakeX11Monitor(windows=_make_healthy_dual_windows(gen_dir), screens=[(0, 0, 3840, 2400), (3840, 0, 3840, 2160)]),
        reload_fn=fake_reload,
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    assert watcher.step() == "scale"
    scale["val"] = "1"
    clock.advance(5.0)
    assert watcher.step() == "scale"
    assert reloads == [("scale", 0), ("scale", 0)]


def test_duplicate_conky_windows_detected_and_reloaded(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _single_hidpi_monitors()
    configs = tuple(c for c in _make_dual_configs(gen_dir) if "-0.conkyrc" in c)
    _write_state(state_path, launched_at=clock.wall - 20.0, monitors=monitors, expected_configs=configs)

    windows = [w for w in _make_healthy_dual_windows(gen_dir) if w.head_index == 0]
    windows.append(wdl.ConkyWindowInfo(0x9999, configs[0], 0, 100, 120, 240, 120))
    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale="2"),
        x11_monitor=FakeX11Monitor(windows=windows, screens=[(0, 0, 3840, 2400)]),
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    assert watcher.step() == "health"
    assert reloads == [("health", 1)]


def test_missing_window_respects_startup_grace_and_unexpected_window_detected(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _single_hidpi_monitors()
    configs = tuple(c for c in _make_dual_configs(gen_dir) if "-0.conkyrc" in c)
    _write_state(state_path, launched_at=clock.wall, monitors=monitors, expected_configs=configs)

    partial_windows = [w for w in _make_healthy_dual_windows(gen_dir) if w.head_index == 0][:-1]
    x11 = FakeX11Monitor(windows=partial_windows, screens=[(0, 0, 3840, 2400)])
    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        poll_seconds=2.0,
        startup_grace_seconds=5.0,
        reload_cooldown_seconds=0.0,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale="2"),
        x11_monitor=x11,
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )

    # During startup grace, a missing window does not trigger reload.
    clock.advance(2.0)
    assert watcher.step() is None
    assert reloads == []

    # After startup grace expires, missing window triggers health reload.
    clock.advance(4.0)
    assert watcher.step() == "health"
    assert reloads == [("health", 1)]

    # Unexpected stale generated window is also caught by evaluate_window_health.
    stale_cfg = str(gen_dir / "linear-overlay-0.conkyrc")
    issues = wdl.evaluate_window_health(
        configs,
        partial_windows + [wdl.ConkyWindowInfo(0x8888, stale_cfg, 0, 10, 10, 100, 100)],
        [(0, 0, 3840, 2400)],
        1,
        gen_dir,
    )
    kinds = {i.kind for i in issues}
    assert "missing_window" in kinds
    assert "unexpected_window" in kinds


def test_transient_zero_monitors_does_not_reload_and_reloads_when_monitor_returns(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    single = _single_hidpi_monitors()
    configs = tuple(c for c in _make_dual_configs(gen_dir) if "-0.conkyrc" in c)
    _write_state(state_path, launched_at=clock.wall - 20.0, monitors=single, expected_configs=configs)

    current = {"snapshot": wdl.DisplaySnapshot(monitors=(), display_scale="2")}
    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        poll_seconds=5.0,
        snapshot_reader=lambda: current["snapshot"],
        x11_monitor=FakeX11Monitor(windows=[], screens=None),
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    assert watcher.step() is None
    current["snapshot"] = None
    clock.advance(5.0)
    assert watcher.step() is None
    assert reloads == []

    # When monitor returns with a different geometry, topology reload fires.
    current["snapshot"] = wdl.DisplaySnapshot(monitors=_dual_hidpi_monitors(), display_scale="2")
    clock.advance(5.0)
    assert watcher.step() == "topology"
    assert reloads == [("topology", 0)]


def test_fallback_state_recovers_immediately_when_monitors_appear(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    fallback_mon = (wdl.MonitorGeometry(0, "fallback", 1920, 1080, 0, 0, True),)
    _write_state(
        state_path,
        launched_at=clock.wall - 20.0,
        monitors=fallback_mon,
        expected_configs=(str(gen_dir / "weather-overlay-fallback.conkyrc"),),
        display_scale="1",
        fallback=True,
    )
    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=_single_hidpi_monitors(), display_scale="2"),
        x11_monitor=FakeX11Monitor(windows=[], screens=None),
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    assert watcher.step() == "fallback"
    assert reloads == [("fallback", 0)]


def test_sliding_debounce_coalesces_randr_burst(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    single = _single_hidpi_monitors()
    dual = _dual_hidpi_monitors()
    configs = tuple(c for c in _make_dual_configs(gen_dir) if "-0.conkyrc" in c)
    _write_state(state_path, launched_at=clock.wall - 20.0, monitors=single, expected_configs=configs)

    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        poll_seconds=5.0,
        debounce_seconds=2.0,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=dual, display_scale="2"),
        x11_monitor=FakeX11Monitor(windows=[], screens=None),
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    # Burst of 4 RandR events spaced 1s apart should slide the 2s deadline and fire once.
    for _ in range(4):
        assert watcher.step(randr_triggered=True) is None
        clock.advance(1.0)
        assert reloads == []
    clock.advance(1.0)
    assert watcher.step() == "topology"
    assert reloads == [("topology", 0)]


def test_health_retry_cap_and_cooldown_prevent_reload_storm_and_reset_on_topology(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _dual_hidpi_monitors()
    configs = _make_dual_configs(gen_dir)
    _write_state(state_path, launched_at=clock.wall - 30.0, monitors=monitors, expected_configs=configs)

    # Persistent missing window.
    broken_windows = _make_healthy_dual_windows(gen_dir)[:-1]
    screens = [(0, 0, 3840, 2400), (3840, 0, 3840, 2160)]
    current = {"monitors": monitors}
    reloads = []

    def fake_reload(reason, retries):
        reloads.append((reason, retries))
        _write_state(
            state_path,
            launched_at=clock.wall,
            monitors=current["monitors"],
            expected_configs=configs,
            reload_reason=reason,
            consecutive_health_reloads=retries,
        )

    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        poll_seconds=5.0,
        startup_grace_seconds=5.0,
        reload_cooldown_seconds=15.0,
        max_health_reloads=2,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=current["monitors"], display_scale="2"),
        x11_monitor=FakeX11Monitor(windows=broken_windows, screens=screens),
        reload_fn=fake_reload,
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )

    assert watcher.step() == "health"
    assert reloads == [("health", 1)]

    # Within 15s cooldown -> suppressed even past startup grace.
    clock.advance(10.0)
    assert watcher.step() is None
    assert reloads == [("health", 1)]

    # Past 15s cooldown -> second retry fires.
    clock.advance(6.0)
    assert watcher.step() == "health"
    assert reloads == [("health", 1), ("health", 2)]

    # Cap of 2 reached -> further polls do NOT reload.
    clock.advance(20.0)
    assert watcher.step() is None
    clock.advance(20.0)
    assert watcher.step() is None
    assert reloads == [("health", 1), ("health", 2)]

    # Genuine topology change resets retry counter to 0.
    current["monitors"] = _single_hidpi_monitors()
    clock.advance(5.0)
    assert watcher.step() == "topology"
    assert reloads[-1] == ("topology", 0)


def test_in_flight_reload_process_prevents_pileup(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    single = _single_hidpi_monitors()
    dual = _dual_hidpi_monitors()
    configs = tuple(c for c in _make_dual_configs(gen_dir) if "-0.conkyrc" in c)
    _write_state(state_path, launched_at=clock.wall - 20.0, monitors=single, expected_configs=configs)

    class InFlightProc:
        def __init__(self):
            self.running = True

        def poll(self):
            return None if self.running else 0

    proc = InFlightProc()
    reloads = []

    def fake_reload(reason, retries):
        reloads.append((reason, retries))
        return proc

    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        poll_seconds=0.15,
        reload_cooldown_seconds=0.05,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=dual, display_scale="2"),
        x11_monitor=FakeX11Monitor(windows=[], screens=None),
        reload_fn=fake_reload,
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )

    assert watcher.step() == "topology"
    assert len(reloads) == 1

    # Even past cooldown, another poll does not spawn a second reload while proc is in flight.
    for _ in range(5):
        clock.advance(0.2)
        assert watcher.step() is None
    assert len(reloads) == 1

    # Once proc finishes and state is still stale, next poll can fire again.
    proc.running = False
    clock.advance(0.2)
    assert watcher.step() == "topology"
    assert len(reloads) == 2


def test_benign_randr_event_with_healthy_windows_does_not_reload(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    state_path = tmp_path / "cache" / "display-layout-state.json"
    clock = FakeClock()
    monitors = _dual_hidpi_monitors()
    configs = _make_dual_configs(gen_dir)
    _write_state(state_path, launched_at=clock.wall - 20.0, monitors=monitors, expected_configs=configs)

    reloads = []
    watcher = wdl.DisplayLayoutWatcher(
        root=tmp_path,
        state_path=state_path,
        generated_dir=gen_dir,
        log_path=tmp_path / "cache" / "conky-display.log",
        debounce_seconds=1.0,
        snapshot_reader=lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale="2"),
        x11_monitor=FakeX11Monitor(
            windows=_make_healthy_dual_windows(gen_dir),
            screens=[(0, 0, 3840, 2400), (3840, 0, 3840, 2160)],
        ),
        reload_fn=lambda reason, retries: reloads.append((reason, retries)),
        monotonic_fn=clock.monotonic,
        boottime_fn=clock.boottime,
        wall_fn=clock.wall_time,
    )
    assert watcher.step(randr_triggered=True) is None
    clock.advance(1.0)
    assert watcher.step() is None
    assert reloads == []


def test_non_xinerama_xvfb_skips_head_bounds_but_catches_duplicates(tmp_path):
    gen_dir = tmp_path / "conky" / "generated"
    configs = _make_dual_configs(gen_dir)
    # Place head-1 windows at (100, 100), which would fail bounds if Xinerama were active.
    windows = [
        wdl.ConkyWindowInfo(0x1000 + i, cfg, wdl.parse_conky_config_head(cfg, gen_dir)[1], 100, 100, 240, 120)
        for i, cfg in enumerate(configs)
    ]
    assert wdl.evaluate_window_health(configs, windows, None, 2, gen_dir) == []
    assert wdl.evaluate_window_health(configs, windows, [(0, 0, 3840, 1080)], 2, gen_dir) == []

    # Duplicates are still caught without Xinerama.
    issues = wdl.evaluate_window_health(
        configs,
        windows + [wdl.ConkyWindowInfo(0x9999, configs[0], 0, 100, 100, 240, 120)],
        None,
        2,
        gen_dir,
    )
    assert [i.kind for i in issues] == ["duplicate_window"]


def test_parsers_detached_reload_and_check_cli(tmp_path, monkeypatch, capsys):
    xrandr_text = (
        "Monitors: 2\n"
        " 0: +*eDP-1 3840/340x2400/210+0+0  eDP-1\n"
        " 1: +DP-1 3840/950x2160/540+3840+0  DP-1\n"
    )
    monitors = wdl.parse_xrandr_monitors(xrandr_text)
    assert monitors == _dual_hidpi_monitors()

    assert wdl.parse_xrdb_scale("Xft.dpi:\t192\n") == "2"
    assert wdl.parse_xrdb_scale("Xft.dpi:\t144\n") == "1.5"
    assert wdl.parse_xrdb_scale("") == "1"
    assert wdl.parse_xrdb_scale("Xft.dpi:\t192\n", override="1") == "1"

    gen_dir = tmp_path / "conky" / "generated"
    assert wdl.parse_conky_config_head(str(gen_dir / "weather-overlay-1.conkyrc"), gen_dir) == (True, 1)
    assert wdl.parse_conky_config_head(str(gen_dir / "weather-overlay-fallback.conkyrc"), gen_dir) == (True, 0)
    assert wdl.parse_conky_config_head(str(tmp_path / "other.conkyrc"), gen_dir) == (False, None)

    # Detached reload uses start_new_session=True and CONKY_LIFECYCLE_LOCKED=0.
    captured = {}

    class DummyProc:
        pass

    def fake_popen(cmd, **kwargs):
        captured["cmd"] = cmd
        captured["kwargs"] = kwargs
        return DummyProc()

    monkeypatch.setattr(wdl.subprocess, "Popen", fake_popen)
    wdl.trigger_detached_reload(tmp_path, tmp_path / "cache" / "conky-display.log", "resume", 0)
    assert captured["cmd"] == [str(tmp_path / "scripts" / "start_conky_overlays.sh")]
    assert captured["kwargs"]["start_new_session"] is True
    assert captured["kwargs"]["stdin"] == subprocess.DEVNULL
    assert captured["kwargs"]["env"]["CONKY_LIFECYCLE_LOCKED"] == "0"
    assert captured["kwargs"]["env"]["CONKY_DISPLAY_RELOAD_REASON"] == "resume"
    assert captured["kwargs"]["env"]["CONKY_DISPLAY_HEALTH_RETRIES"] == "0"

    # run_check returns 0 when healthy and 1 when misplaced.
    state_path = tmp_path / "cache" / "display-layout-state.json"
    configs = _make_dual_configs(gen_dir)
    _write_state(state_path, launched_at=100.0, monitors=monitors, expected_configs=configs)
    monkeypatch.setattr(
        wdl,
        "read_display_snapshot",
        lambda: wdl.DisplaySnapshot(monitors=monitors, display_scale="2"),
    )

    healthy_windows = _make_healthy_dual_windows(gen_dir)
    screens = [(0, 0, 3840, 2400), (3840, 0, 3840, 2160)]

    class MockX11:
        def __init__(self, windows):
            self._windows = windows

        def connect(self):
            return True

        def close(self):
            pass

        def query_conky_windows(self, _gen):
            return self._windows

        def query_xinerama_screens(self):
            return screens

    monkeypatch.setattr(wdl, "X11DisplayMonitor", lambda: MockX11(healthy_windows))
    assert wdl.run_check(root=tmp_path, state_path=state_path, generated_dir=gen_dir, as_json=True) == 0
    payload = json.loads(capsys.readouterr().out)
    assert payload["healthy"] is True
    assert payload["window_count"] == 12

    clamped = [
        wdl.ConkyWindowInfo(w.window_id, w.config_path, w.head_index, 136, 960, w.width, w.height)
        if w.head_index == 1
        else w
        for w in healthy_windows
    ]
    monkeypatch.setattr(wdl, "X11DisplayMonitor", lambda: MockX11(clamped))
    assert wdl.run_check(root=tmp_path, state_path=state_path, generated_dir=gen_dir, as_json=True) == 1
    payload = json.loads(capsys.readouterr().out)
    assert payload["healthy"] is False
    assert any(i["kind"] == "misplaced_window" for i in payload["issues"])
