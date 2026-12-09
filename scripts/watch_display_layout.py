#!/usr/bin/env python3
"""Keep Conky desktop overlays synchronized with display topology, DPI, and X11 head bounds."""

from __future__ import annotations

import argparse
import ctypes
import ctypes.util
import fcntl
import json
import math
import os
import re
import select
import signal
import subprocess
import sys
import threading
import time
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Callable, Sequence

from fetch_common import atomic_write_text, make_logger


ROOT = Path(__file__).resolve().parents[1]
CACHE_DIR = ROOT / "cache"
GENERATED_DIR = ROOT / "conky" / "generated"
STATE_PATH = CACHE_DIR / "display-layout-state.json"
LOG_PATH = CACHE_DIR / "conky-display.log"

DEFAULT_POLL_SECONDS = 5.0
DEFAULT_DEBOUNCE_SECONDS = 2.0
DEFAULT_STARTUP_GRACE_SECONDS = 5.0
DEFAULT_COOLDOWN_SECONDS = 15.0
DEFAULT_RESUME_JUMP_SECONDS = 2.0
DEFAULT_MAX_HEALTH_RELOADS = 2

_XRANDR_MONITOR_RE = re.compile(
    r"^\s*(\d+):\s+(\S+)\s+(\d+)/[0-9]+x(\d+)/[0-9]+([+-]\d+)([+-]\d+)(?:\s+(\S+))?\s*$"
)
_XRDB_DPI_RE = re.compile(r"(?m)^\s*Xft\.dpi:\s*([0-9]+(?:\.[0-9]+)?)\s*$")
_GENERATED_CONFIG_HEAD_RE = re.compile(r"^.+?-overlay-(\d+|fallback)\.conkyrc$")

_RR_SCREEN_CHANGE_NOTIFY_MASK = 1 << 0
_RR_CRTC_CHANGE_NOTIFY_MASK = 1 << 1
_RR_OUTPUT_CHANGE_NOTIFY_MASK = 1 << 2
_RR_ALL_EVENT_MASKS = (
    _RR_SCREEN_CHANGE_NOTIFY_MASK
    | _RR_CRTC_CHANGE_NOTIFY_MASK
    | _RR_OUTPUT_CHANGE_NOTIFY_MASK
)
_RR_EVENT_COUNT = 16
_IS_VIEWABLE = 2

_XERROR_HANDLER_TYPE = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p)
_IGNORE_XERROR_HANDLER = _XERROR_HANDLER_TYPE(lambda _dpy, _ev: 0)


@dataclass(frozen=True)
class MonitorGeometry:
    index: int
    name: str
    width: int
    height: int
    x: int
    y: int
    primary: bool


@dataclass(frozen=True)
class DisplaySnapshot:
    monitors: tuple[MonitorGeometry, ...]
    display_scale: str


@dataclass(frozen=True)
class ConkyWindowInfo:
    window_id: int
    config_path: str
    head_index: int | None
    x: int
    y: int
    width: int
    height: int


@dataclass(frozen=True)
class HealthIssue:
    kind: str
    detail: str


@dataclass(frozen=True)
class LayoutState:
    launched_at: float
    display_scale: str
    fallback: bool
    reload_reason: str
    consecutive_health_reloads: int
    monitors: tuple[MonitorGeometry, ...]
    expected_configs: tuple[str, ...]


def _env_float(name: str, default: float, *, minimum: float = 0.0) -> float:
    raw = os.environ.get(name, "").strip()
    if not raw:
        return default
    try:
        value = float(raw)
    except ValueError:
        return default
    if not math.isfinite(value) or value < minimum:
        return default
    return value


def _env_int(name: str, default: int, *, minimum: int = 0) -> int:
    raw = os.environ.get(name, "").strip()
    if not raw:
        return default
    try:
        value = int(raw)
    except ValueError:
        return default
    return value if value >= minimum else default


def _normalize_path(path: str | Path) -> str:
    return os.path.normpath(os.path.abspath(str(path)))


def format_scale(scale: float) -> str:
    if not math.isfinite(scale) or scale <= 0:
        return "1"
    if abs(scale - round(scale)) < 1e-6:
        return str(int(round(scale)))
    return f"{scale:.4f}".rstrip("0").rstrip(".")


def parse_xrandr_monitors(text: str) -> tuple[MonitorGeometry, ...]:
    monitors: list[MonitorGeometry] = []
    for line in text.splitlines():
        match = _XRANDR_MONITOR_RE.match(line)
        if not match:
            continue
        marker_name = match.group(2)
        width = int(match.group(3))
        height = int(match.group(4))
        x = int(match.group(5))
        y = int(match.group(6))
        trailing_name = match.group(7)
        if width <= 0 or height <= 0:
            continue
        primary = "*" in marker_name
        name = trailing_name or marker_name.lstrip("+*")
        monitors.append(
            MonitorGeometry(
                index=len(monitors),
                name=name,
                width=width,
                height=height,
                x=x,
                y=y,
                primary=primary,
            )
        )
    return tuple(monitors)


def parse_xrdb_scale(text: str, override: str | None = None) -> str:
    if override is not None and override.strip():
        try:
            scale = float(override.strip())
        except ValueError:
            return "1"
        return format_scale(scale)
    match = _XRDB_DPI_RE.search(text)
    if not match:
        return "1"
    dpi = float(match.group(1))
    return format_scale(dpi / 96.0)


def parse_conky_config_head(config_path: str, generated_dir: Path) -> tuple[bool, int | None]:
    norm_config = Path(_normalize_path(config_path))
    norm_gen_dir = Path(_normalize_path(generated_dir))
    if norm_config.parent != norm_gen_dir:
        try:
            if norm_config.parent.resolve() != norm_gen_dir.resolve():
                return False, None
        except OSError:
            return False, None
    if norm_config.suffix != ".conkyrc":
        return False, None
    match = _GENERATED_CONFIG_HEAD_RE.match(norm_config.name)
    if not match:
        return True, None
    suffix = match.group(1)
    if suffix == "fallback":
        return True, 0
    return True, int(suffix)


def read_display_snapshot(
    xrandr_cmd: str = "xrandr",
    xrdb_cmd: str = "xrdb",
    scale_override: str | None = None,
    timeout: float = 3.0,
) -> DisplaySnapshot | None:
    try:
        xrandr_res = subprocess.run(
            [xrandr_cmd, "--listmonitors"],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    if xrandr_res.returncode != 0 or not xrandr_res.stdout.strip():
        return None
    monitors = parse_xrandr_monitors(xrandr_res.stdout)

    override = scale_override if scale_override is not None else os.environ.get("CONKY_UI_SCALE")
    if override is not None and override.strip():
        scale = parse_xrdb_scale("", override=override)
    else:
        xrdb_text = ""
        try:
            xrdb_res = subprocess.run(
                [xrdb_cmd, "-query"],
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
            if xrdb_res.returncode == 0:
                xrdb_text = xrdb_res.stdout
        except (OSError, subprocess.SubprocessError):
            xrdb_text = ""
        scale = parse_xrdb_scale(xrdb_text)
    return DisplaySnapshot(monitors=monitors, display_scale=scale)


def write_layout_state(state_path: Path, state: LayoutState) -> None:
    payload = {
        "version": 1,
        "launched_at": state.launched_at,
        "display_scale": state.display_scale,
        "fallback": state.fallback,
        "reload_reason": state.reload_reason,
        "consecutive_health_reloads": state.consecutive_health_reloads,
        "monitors": [asdict(monitor) for monitor in state.monitors],
        "expected_configs": list(state.expected_configs),
    }
    state_path.parent.mkdir(parents=True, exist_ok=True)
    atomic_write_text(state_path, json.dumps(payload, indent=2) + "\n")


def read_layout_state(state_path: Path) -> LayoutState | None:
    try:
        raw = state_path.read_text(encoding="utf-8")
        data = json.loads(raw)
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict):
        return None
    try:
        monitors_raw = data.get("monitors", [])
        if not isinstance(monitors_raw, list):
            return None
        monitors = tuple(
            MonitorGeometry(
                index=int(item["index"]),
                name=str(item["name"]),
                width=int(item["width"]),
                height=int(item["height"]),
                x=int(item["x"]),
                y=int(item["y"]),
                primary=bool(item["primary"]),
            )
            for item in monitors_raw
        )
        configs_raw = data.get("expected_configs", [])
        if not isinstance(configs_raw, list):
            return None
        expected_configs = tuple(str(cfg) for cfg in configs_raw)
        return LayoutState(
            launched_at=float(data["launched_at"]),
            display_scale=str(data["display_scale"]),
            fallback=bool(data.get("fallback", False)),
            reload_reason=str(data.get("reload_reason", "manual")),
            consecutive_health_reloads=int(data.get("consecutive_health_reloads", 0)),
            monitors=monitors,
            expected_configs=expected_configs,
        )
    except (KeyError, TypeError, ValueError):
        return None


def _point_in_rect(px: int, py: int, rect: tuple[int, int, int, int]) -> bool:
    rx, ry, rw, rh = rect
    return rx <= px < rx + rw and ry <= py < ry + rh


def evaluate_window_health(
    expected_configs: Sequence[str],
    live_windows: Sequence[ConkyWindowInfo],
    xinerama_screens: Sequence[tuple[int, int, int, int]] | None,
    expected_monitor_count: int,
    generated_dir: Path,
) -> list[HealthIssue]:
    issues: list[HealthIssue] = []
    expected_by_norm: dict[str, str] = {}
    for cfg in expected_configs:
        expected_by_norm[_normalize_path(cfg)] = cfg

    grouped: dict[str, list[ConkyWindowInfo]] = {}
    for win in live_windows:
        is_gen, _ = parse_conky_config_head(win.config_path, generated_dir)
        if not is_gen:
            continue
        norm_cfg = _normalize_path(win.config_path)
        grouped.setdefault(norm_cfg, []).append(win)

    for norm_cfg, wins in sorted(grouped.items()):
        if len(wins) > 1:
            issues.append(
                HealthIssue(
                    kind="duplicate_window",
                    detail=f"{Path(norm_cfg).name} has {len(wins)} mapped windows",
                )
            )
        if norm_cfg not in expected_by_norm:
            issues.append(
                HealthIssue(
                    kind="unexpected_window",
                    detail=f"unexpected live window for {Path(norm_cfg).name}",
                )
            )

    for norm_cfg, original_cfg in sorted(expected_by_norm.items()):
        if norm_cfg not in grouped:
            issues.append(
                HealthIssue(
                    kind="missing_window",
                    detail=f"missing live window for {Path(original_cfg).name}",
                )
            )

    check_bounds = (
        xinerama_screens is not None
        and expected_monitor_count > 1
        and len(xinerama_screens) == expected_monitor_count
    )
    if check_bounds and xinerama_screens is not None:
        for norm_cfg, wins in sorted(grouped.items()):
            for win in wins:
                _, head_index = parse_conky_config_head(win.config_path, generated_dir)
                if head_index is None:
                    head_index = win.head_index
                if head_index is None or not (0 <= head_index < len(xinerama_screens)):
                    continue
                screen_rect = xinerama_screens[head_index]
                center_x = win.x + win.width // 2
                center_y = win.y + win.height // 2
                if not (
                    _point_in_rect(win.x, win.y, screen_rect)
                    and _point_in_rect(center_x, center_y, screen_rect)
                ):
                    sx, sy, sw, sh = screen_rect
                    issues.append(
                        HealthIssue(
                            kind="misplaced_window",
                            detail=(
                                f"{Path(norm_cfg).name} (head {head_index} -> "
                                f"{sw}x{sh}+{sx}+{sy}) mapped at "
                                f"({win.x},{win.y}) {win.width}x{win.height}"
                            ),
                        )
                    )

    return issues


class _XWindowAttributes(ctypes.Structure):
    _fields_ = [
        ("x", ctypes.c_int),
        ("y", ctypes.c_int),
        ("width", ctypes.c_int),
        ("height", ctypes.c_int),
        ("border_width", ctypes.c_int),
        ("depth", ctypes.c_int),
        ("visual", ctypes.c_void_p),
        ("root", ctypes.c_ulong),
        ("c_class", ctypes.c_int),
        ("bit_gravity", ctypes.c_int),
        ("win_gravity", ctypes.c_int),
        ("backing_store", ctypes.c_int),
        ("backing_planes", ctypes.c_ulong),
        ("backing_pixel", ctypes.c_ulong),
        ("save_under", ctypes.c_int),
        ("colormap", ctypes.c_ulong),
        ("map_installed", ctypes.c_int),
        ("map_state", ctypes.c_int),
        ("all_event_masks", ctypes.c_long),
        ("your_event_mask", ctypes.c_long),
        ("do_not_propagate_mask", ctypes.c_long),
        ("override_redirect", ctypes.c_int),
        ("screen", ctypes.c_void_p),
    ]


class _XineramaScreenInfo(ctypes.Structure):
    _fields_ = [
        ("screen_number", ctypes.c_int),
        ("x_org", ctypes.c_short),
        ("y_org", ctypes.c_short),
        ("width", ctypes.c_short),
        ("height", ctypes.c_short),
    ]


def _extract_conky_config_arg(argv: Sequence[str]) -> str | None:
    if not argv or Path(argv[0]).name != "conky":
        return None
    for index, token in enumerate(argv[1:], start=1):
        if token == "-c" and index + 1 < len(argv):
            return argv[index + 1]
        if token.startswith("-c") and len(token) > 2:
            return token[2:]
        if token.startswith("--config="):
            return token.split("=", 1)[1]
        if token == "--config" and index + 1 < len(argv):
            return argv[index + 1]
    return None


class X11DisplayMonitor:
    """Thin ctypes wrapper around libX11, libXrandr, and libXinerama."""

    def __init__(self) -> None:
        self._x11 = None
        self._xrr = None
        self._xin = None
        self._dpy = None
        self._root = 0
        self._wm_command_atom = 0
        self._randr_event_base: int | None = None
        self._fd: int | None = None

    def _load_libraries(self) -> bool:
        if self._x11 is not None:
            return True
        x11_name = ctypes.util.find_library("X11")
        if not x11_name:
            return False
        try:
            x11 = ctypes.CDLL(x11_name)
        except OSError:
            return False

        x11.XOpenDisplay.argtypes = [ctypes.c_char_p]
        x11.XOpenDisplay.restype = ctypes.c_void_p
        x11.XCloseDisplay.argtypes = [ctypes.c_void_p]
        x11.XCloseDisplay.restype = ctypes.c_int
        x11.XDefaultRootWindow.argtypes = [ctypes.c_void_p]
        x11.XDefaultRootWindow.restype = ctypes.c_ulong
        x11.XConnectionNumber.argtypes = [ctypes.c_void_p]
        x11.XConnectionNumber.restype = ctypes.c_int
        x11.XInternAtom.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_int]
        x11.XInternAtom.restype = ctypes.c_ulong
        x11.XFlush.argtypes = [ctypes.c_void_p]
        x11.XPending.argtypes = [ctypes.c_void_p]
        x11.XPending.restype = ctypes.c_int
        x11.XNextEvent.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
        x11.XNextEvent.restype = ctypes.c_int
        x11.XFree.argtypes = [ctypes.c_void_p]
        x11.XSetErrorHandler.argtypes = [_XERROR_HANDLER_TYPE]
        x11.XSetErrorHandler.restype = ctypes.c_void_p
        x11.XQueryTree.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.POINTER(ctypes.c_ulong)),
            ctypes.POINTER(ctypes.c_uint),
        ]
        x11.XQueryTree.restype = ctypes.c_int
        x11.XGetWindowAttributes.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.POINTER(_XWindowAttributes),
        ]
        x11.XGetWindowAttributes.restype = ctypes.c_int
        x11.XTranslateCoordinates.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.c_ulong,
            ctypes.c_int,
            ctypes.c_int,
            ctypes.POINTER(ctypes.c_int),
            ctypes.POINTER(ctypes.c_int),
            ctypes.POINTER(ctypes.c_ulong),
        ]
        x11.XTranslateCoordinates.restype = ctypes.c_int
        x11.XGetWindowProperty.argtypes = [
            ctypes.c_void_p,
            ctypes.c_ulong,
            ctypes.c_ulong,
            ctypes.c_long,
            ctypes.c_long,
            ctypes.c_int,
            ctypes.c_ulong,
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.c_int),
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.c_ulong),
            ctypes.POINTER(ctypes.c_void_p),
        ]
        x11.XGetWindowProperty.restype = ctypes.c_int

        xrr_name = ctypes.util.find_library("Xrandr")
        xrr = None
        if xrr_name:
            try:
                xrr = ctypes.CDLL(xrr_name)
                xrr.XRRQueryExtension.argtypes = [
                    ctypes.c_void_p,
                    ctypes.POINTER(ctypes.c_int),
                    ctypes.POINTER(ctypes.c_int),
                ]
                xrr.XRRQueryExtension.restype = ctypes.c_int
                xrr.XRRSelectInput.argtypes = [ctypes.c_void_p, ctypes.c_ulong, ctypes.c_int]
                xrr.XRRUpdateConfiguration.argtypes = [ctypes.c_void_p]
                xrr.XRRUpdateConfiguration.restype = ctypes.c_int
            except (OSError, AttributeError):
                xrr = None

        xin_name = ctypes.util.find_library("Xinerama")
        xin = None
        if xin_name:
            try:
                xin = ctypes.CDLL(xin_name)
                xin.XineramaIsActive.argtypes = [ctypes.c_void_p]
                xin.XineramaIsActive.restype = ctypes.c_int
                xin.XineramaQueryScreens.argtypes = [
                    ctypes.c_void_p,
                    ctypes.POINTER(ctypes.c_int),
                ]
                xin.XineramaQueryScreens.restype = ctypes.POINTER(_XineramaScreenInfo)
            except (OSError, AttributeError):
                xin = None

        x11.XSetErrorHandler(_IGNORE_XERROR_HANDLER)
        self._x11 = x11
        self._xrr = xrr
        self._xin = xin
        return True

    def connect(self) -> bool:
        if self._dpy is not None:
            return True
        if not os.environ.get("DISPLAY"):
            return False
        if not self._load_libraries() or self._x11 is None:
            return False

        dpy = self._x11.XOpenDisplay(None)
        if not dpy:
            return False
        self._dpy = dpy
        self._root = int(self._x11.XDefaultRootWindow(dpy))
        self._fd = int(self._x11.XConnectionNumber(dpy))
        self._wm_command_atom = int(self._x11.XInternAtom(dpy, b"WM_COMMAND", 1))
        self._randr_event_base = None

        if self._xrr is not None:
            ev_base = ctypes.c_int()
            err_base = ctypes.c_int()
            if self._xrr.XRRQueryExtension(dpy, ctypes.byref(ev_base), ctypes.byref(err_base)):
                self._randr_event_base = int(ev_base.value)
                self._xrr.XRRSelectInput(dpy, self._root, _RR_ALL_EVENT_MASKS)
                self._x11.XFlush(dpy)
        return True

    def close(self) -> None:
        if self._dpy is not None and self._x11 is not None:
            try:
                self._x11.XCloseDisplay(self._dpy)
            except Exception:
                pass
        self._dpy = None
        self._root = 0
        self._fd = None
        self._randr_event_base = None

    def fileno(self) -> int | None:
        return self._fd

    def drain_randr_events(self) -> bool:
        if self._dpy is None or self._x11 is None:
            return False
        saw_randr = False
        event_buf = (ctypes.c_long * 24)()
        while self._x11.XPending(self._dpy) > 0:
            self._x11.XNextEvent(self._dpy, ctypes.byref(event_buf))
            ev_type = ctypes.c_int.from_buffer(event_buf).value
            if (
                self._randr_event_base is not None
                and self._randr_event_base <= ev_type < self._randr_event_base + _RR_EVENT_COUNT
            ):
                if self._xrr is not None:
                    self._xrr.XRRUpdateConfiguration(ctypes.byref(event_buf))
                saw_randr = True
        return saw_randr

    def query_xinerama_screens(self) -> list[tuple[int, int, int, int]] | None:
        if self._dpy is None or self._x11 is None or self._xin is None:
            return None
        if not self._xin.XineramaIsActive(self._dpy):
            return None
        count = ctypes.c_int()
        screens_ptr = self._xin.XineramaQueryScreens(self._dpy, ctypes.byref(count))
        if not screens_ptr or count.value <= 0:
            return None
        try:
            screens: list[tuple[int, int, int, int]] = []
            for idx in range(count.value):
                scr = screens_ptr[idx]
                screens.append((int(scr.x_org), int(scr.y_org), int(scr.width), int(scr.height)))
            return screens
        finally:
            self._x11.XFree(screens_ptr)

    def query_conky_windows(self, generated_dir: Path) -> list[ConkyWindowInfo] | None:
        if self._dpy is None or self._x11 is None or not self._wm_command_atom:
            return None
        root_ret = ctypes.c_ulong()
        parent_ret = ctypes.c_ulong()
        children = ctypes.POINTER(ctypes.c_ulong)()
        nchildren = ctypes.c_uint()
        if not self._x11.XQueryTree(
            self._dpy,
            self._root,
            ctypes.byref(root_ret),
            ctypes.byref(parent_ret),
            ctypes.byref(children),
            ctypes.byref(nchildren),
        ):
            return None
        windows: list[ConkyWindowInfo] = []
        try:
            for idx in range(nchildren.value):
                win_id = int(children[idx])
                attr = _XWindowAttributes()
                if not self._x11.XGetWindowAttributes(self._dpy, win_id, ctypes.byref(attr)):
                    continue
                if attr.map_state != _IS_VIEWABLE:
                    continue

                actual_type = ctypes.c_ulong()
                actual_fmt = ctypes.c_int()
                nitems = ctypes.c_ulong()
                bytes_after = ctypes.c_ulong()
                prop = ctypes.c_void_p()
                rc = self._x11.XGetWindowProperty(
                    self._dpy,
                    win_id,
                    self._wm_command_atom,
                    0,
                    1024,
                    0,
                    0,
                    ctypes.byref(actual_type),
                    ctypes.byref(actual_fmt),
                    ctypes.byref(nitems),
                    ctypes.byref(bytes_after),
                    ctypes.byref(prop),
                )
                if rc != 0 or not prop.value:
                    continue
                try:
                    raw = ctypes.string_at(prop.value, int(nitems.value))
                finally:
                    self._x11.XFree(prop)

                argv = [part.decode("utf-8", "replace") for part in raw.split(b"\x00") if part]
                config_path = _extract_conky_config_arg(argv)
                if not config_path:
                    continue
                is_gen, head_index = parse_conky_config_head(config_path, generated_dir)
                if not is_gen:
                    continue

                rx = ctypes.c_int()
                ry = ctypes.c_int()
                child = ctypes.c_ulong()
                if not self._x11.XTranslateCoordinates(
                    self._dpy,
                    win_id,
                    self._root,
                    0,
                    0,
                    ctypes.byref(rx),
                    ctypes.byref(ry),
                    ctypes.byref(child),
                ):
                    continue
                windows.append(
                    ConkyWindowInfo(
                        window_id=win_id,
                        config_path=config_path,
                        head_index=head_index,
                        x=int(rx.value),
                        y=int(ry.value),
                        width=int(attr.width),
                        height=int(attr.height),
                    )
                )
        finally:
            if children:
                self._x11.XFree(children)
        return windows


def trigger_detached_reload(
    root: Path,
    log_path: Path,
    reason: str,
    health_retries: int,
) -> subprocess.Popen:
    env = os.environ.copy()
    env["CONKY_LIFECYCLE_LOCKED"] = "0"
    env["CONKY_DISPLAY_RELOAD_REASON"] = reason
    env["CONKY_DISPLAY_HEALTH_RETRIES"] = str(health_retries)
    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_file = open(log_path, "a", encoding="utf-8")
    try:
        return subprocess.Popen(
            [str(root / "scripts" / "start_conky_overlays.sh")],
            cwd=str(root),
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=log_file,
            stderr=log_file,
            start_new_session=True,
            close_fds=True,
        )
    finally:
        log_file.close()


class DisplayLayoutWatcher:
    """State machine detecting monitor hotplug, DPI drift, suspend/resume, and window misplacement."""

    def __init__(
        self,
        *,
        root: Path = ROOT,
        state_path: Path | None = None,
        generated_dir: Path | None = None,
        log_path: Path | None = None,
        poll_seconds: float | None = None,
        debounce_seconds: float | None = None,
        startup_grace_seconds: float | None = None,
        reload_cooldown_seconds: float | None = None,
        resume_jump_seconds: float | None = None,
        max_health_reloads: int | None = None,
        scale_override: str | None = None,
        snapshot_reader: Callable[[], DisplaySnapshot | None] | None = None,
        x11_monitor: X11DisplayMonitor | None = None,
        reload_fn: Callable[[str, int], object] | None = None,
        monotonic_fn: Callable[[], float] = time.monotonic,
        boottime_fn: Callable[[], float] | None = None,
        wall_fn: Callable[[], float] = time.time,
        log_fn: Callable[[str], None] | None = None,
    ) -> None:
        self.root = root
        self.state_path = state_path or (root / "cache" / "display-layout-state.json")
        self.generated_dir = generated_dir or (root / "conky" / "generated")
        self.log_path = log_path or (root / "cache" / "conky-display.log")
        self.poll_seconds = (
            poll_seconds
            if poll_seconds is not None
            else _env_float("CONKY_DISPLAY_POLL_SECONDS", DEFAULT_POLL_SECONDS, minimum=0.05)
        )
        self.debounce_seconds = (
            debounce_seconds
            if debounce_seconds is not None
            else _env_float("CONKY_DISPLAY_DEBOUNCE_SECONDS", DEFAULT_DEBOUNCE_SECONDS, minimum=0.0)
        )
        self.startup_grace_seconds = (
            startup_grace_seconds
            if startup_grace_seconds is not None
            else _env_float(
                "CONKY_DISPLAY_STARTUP_GRACE_SECONDS", DEFAULT_STARTUP_GRACE_SECONDS, minimum=0.0
            )
        )
        self.reload_cooldown_seconds = (
            reload_cooldown_seconds
            if reload_cooldown_seconds is not None
            else _env_float("CONKY_DISPLAY_COOLDOWN_SECONDS", DEFAULT_COOLDOWN_SECONDS, minimum=0.0)
        )
        self.resume_jump_seconds = (
            resume_jump_seconds
            if resume_jump_seconds is not None
            else _env_float(
                "CONKY_DISPLAY_RESUME_JUMP_SECONDS", DEFAULT_RESUME_JUMP_SECONDS, minimum=0.5
            )
        )
        self.max_health_reloads = (
            max_health_reloads
            if max_health_reloads is not None
            else _env_int("CONKY_DISPLAY_MAX_HEALTH_RELOADS", DEFAULT_MAX_HEALTH_RELOADS, minimum=0)
        )
        self.scale_override = scale_override
        self.snapshot_reader = snapshot_reader or (
            lambda: read_display_snapshot(scale_override=self.scale_override)
        )
        self.x11_monitor = x11_monitor
        self._check_lifecycle_lock = reload_fn is None
        self.reload_fn = reload_fn or (
            lambda reason, retries: trigger_detached_reload(
                self.root, self.log_path, reason, retries
            )
        )
        self.monotonic_fn = monotonic_fn
        if boottime_fn is not None:
            self.boottime_fn = boottime_fn
        elif hasattr(time, "CLOCK_BOOTTIME"):
            self.boottime_fn = lambda: time.clock_gettime(time.CLOCK_BOOTTIME)
        else:
            self.boottime_fn = monotonic_fn
        self.wall_fn = wall_fn
        self.log_fn = log_fn or make_logger(self.log_path, "watch_display_layout")

        self.last_clock_offset = self.boottime_fn() - self.monotonic_fn()
        self.pending_reason: str | None = None
        self.debounce_deadline: float | None = None
        self.last_poll_at: float | None = None
        self.last_reload_at: float | None = None
        self._last_reloaded_launched_at: float | None = None
        self._active_reload_proc: object | None = None
        self._health_cap_logged_for: float | None = None
        self._missing_state_logged = False

    def next_timeout(self, now: float | None = None) -> float:
        now = self.monotonic_fn() if now is None else now
        candidates = [self.poll_seconds]
        if self.last_poll_at is not None:
            candidates = [max(0.0, self.last_poll_at + self.poll_seconds - now)]
        if self.debounce_deadline is not None:
            candidates.append(max(0.0, self.debounce_deadline - now))
        return max(0.0, min(candidates))

    def _schedule_debounced(self, reason: str, now: float) -> None:
        if self.pending_reason != "resume":
            self.pending_reason = reason
        self.debounce_deadline = now + self.debounce_seconds

    def _inspect_x11(
        self,
        state: LayoutState,
        *,
        include_missing: bool,
    ) -> tuple[bool, list[HealthIssue]]:
        if self.x11_monitor is None:
            return False, []
        try:
            windows = self.x11_monitor.query_conky_windows(self.generated_dir)
            if windows is None:
                return False, []
            xinerama_screens = self.x11_monitor.query_xinerama_screens()
        except Exception:
            return False, []
        issues = evaluate_window_health(
            expected_configs=state.expected_configs,
            live_windows=windows,
            xinerama_screens=xinerama_screens,
            expected_monitor_count=len(state.monitors),
            generated_dir=self.generated_dir,
        )
        if not include_missing:
            issues = [issue for issue in issues if issue.kind != "missing_window"]
        return True, issues

    def _reload_in_flight(self) -> bool:
        if self._active_reload_proc is not None:
            poll_fn = getattr(self._active_reload_proc, "poll", None)
            if callable(poll_fn) and poll_fn() is None:
                return True
            self._active_reload_proc = None
        if self._check_lifecycle_lock:
            lock_path = self.root / "cache" / "conky-lifecycle.lock"
            if lock_path.exists():
                try:
                    fd = os.open(lock_path, os.O_RDONLY)
                except OSError:
                    return False
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return True
                except OSError:
                    return False
                else:
                    fcntl.flock(fd, fcntl.LOCK_UN)
                    return False
                finally:
                    os.close(fd)
        return False

    def _evaluate_and_maybe_reload(
        self,
        now: float,
        trigger_source: str,
    ) -> str | None:
        self.last_poll_at = now
        if self._reload_in_flight():
            return None
        state = read_layout_state(self.state_path)
        if state is None:
            if not self._missing_state_logged:
                self.log_fn(f"state file unavailable ({self.state_path}); waiting for launcher")
                self._missing_state_logged = True
            return None
        self._missing_state_logged = False

        # Avoid firing a duplicate reload while an earlier detached reload has not
        # written the updated state file yet.
        if (
            self._last_reloaded_launched_at is not None
            and state.launched_at == self._last_reloaded_launched_at
            and self.last_reload_at is not None
            and (now - self.last_reload_at) < self.reload_cooldown_seconds
        ):
            return None

        snapshot = self.snapshot_reader()
        if snapshot is None or len(snapshot.monitors) == 0:
            self.log_fn("xrandr reported 0 monitors or failed; skipping reload")
            return None

        reason: str | None = None
        health_retries = 0
        detail = ""

        if state.fallback:
            reason = "fallback"
            detail = f"recovered {len(snapshot.monitors)} monitor(s) from fallback state"
        elif snapshot.monitors != state.monitors:
            reason = "topology"
            detail = (
                f"monitors changed from {len(state.monitors)} to {len(snapshot.monitors)}"
            )
        elif snapshot.display_scale != state.display_scale:
            reason = "scale"
            detail = (
                f"display_scale changed from {state.display_scale} to {snapshot.display_scale}"
            )
        else:
            wall_age = max(0.0, self.wall_fn() - state.launched_at)
            past_grace = wall_age >= self.startup_grace_seconds
            x11_ok, issues = self._inspect_x11(state, include_missing=past_grace)

            if trigger_source == "resume":
                if issues or not x11_ok or len(snapshot.monitors) > 1:
                    reason = "resume"
                    if issues:
                        detail = "; ".join(issue.detail for issue in issues[:3])
                    elif not x11_ok:
                        detail = "system resumed and X11 window verification unavailable"
                    else:
                        detail = f"system resumed with {len(snapshot.monitors)} monitors"
            elif issues:
                if (
                    self.last_reload_at is not None
                    and (now - self.last_reload_at) < self.reload_cooldown_seconds
                ):
                    return None
                if state.consecutive_health_reloads >= self.max_health_reloads:
                    if self._health_cap_logged_for != state.launched_at:
                        self.log_fn(
                            f"health retry cap ({self.max_health_reloads}) reached; "
                            f"suppressing reload ({issues[0].detail})"
                        )
                        self._health_cap_logged_for = state.launched_at
                    return None
                reason = "health"
                health_retries = state.consecutive_health_reloads + 1
                detail = "; ".join(issue.detail for issue in issues[:3])

        if reason is None:
            return None

        self.log_fn(f"reloading overlays reason={reason} retries={health_retries}: {detail}")
        self.last_reload_at = now
        self._last_reloaded_launched_at = state.launched_at
        self._active_reload_proc = self.reload_fn(reason, health_retries)
        return reason

    def step(self, *, now: float | None = None, randr_triggered: bool = False) -> str | None:
        now = self.monotonic_fn() if now is None else now
        boot_now = self.boottime_fn()
        clock_offset = boot_now - now
        jump = clock_offset - self.last_clock_offset
        self.last_clock_offset = clock_offset

        if jump >= self.resume_jump_seconds:
            self.log_fn(f"detected suspend/resume clock jump={jump:.2f}s")
            self._schedule_debounced("resume", now)
        elif randr_triggered:
            self._schedule_debounced("randr", now)

        if self.debounce_deadline is not None and now >= self.debounce_deadline:
            trigger_source = self.pending_reason or "randr"
            self.pending_reason = None
            self.debounce_deadline = None
            return self._evaluate_and_maybe_reload(now, trigger_source)

        if self.debounce_deadline is None and (
            self.last_poll_at is None or (now - self.last_poll_at) >= self.poll_seconds
        ):
            return self._evaluate_and_maybe_reload(now, "poll")

        return None


def watch_loop(
    *,
    root: Path = ROOT,
    stop_event: threading.Event | None = None,
    watcher: DisplayLayoutWatcher | None = None,
    x11_monitor: X11DisplayMonitor | None = None,
) -> int:
    owns_x11 = x11_monitor is None
    if x11_monitor is None:
        x11_monitor = X11DisplayMonitor()
    if watcher is None:
        watcher = DisplayLayoutWatcher(root=root, x11_monitor=x11_monitor)
    elif watcher.x11_monitor is None:
        watcher.x11_monitor = x11_monitor

    if stop_event is None:
        stop_event = threading.Event()

    watcher.log_fn(
        f"started display layout watcher poll={watcher.poll_seconds}s "
        f"debounce={watcher.debounce_seconds}s"
    )
    try:
        while not stop_event.is_set():
            if x11_monitor.fileno() is None:
                x11_monitor.connect()

            fd = x11_monitor.fileno()
            timeout = watcher.next_timeout()
            randr_triggered = False
            if fd is not None:
                poller = select.poll()
                poller.register(fd, select.POLLIN)
                try:
                    events = poller.poll(int(math.ceil(timeout * 1000)))
                except InterruptedError:
                    events = []
                for _ev_fd, mask in events:
                    if mask & (select.POLLERR | select.POLLHUP | select.POLLNVAL):
                        x11_monitor.close()
                        break
                    if mask & select.POLLIN:
                        if x11_monitor.drain_randr_events():
                            randr_triggered = True
            else:
                stop_event.wait(timeout)

            if stop_event.is_set():
                break
            watcher.step(randr_triggered=randr_triggered)
    finally:
        if owns_x11:
            x11_monitor.close()
    return 0


def _parse_monitor_spec_lines(lines: Sequence[str]) -> tuple[MonitorGeometry, ...]:
    monitors: list[MonitorGeometry] = []
    for raw in lines:
        line = raw.strip()
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) != 7:
            raise ValueError(f"invalid monitor spec line (expected 7 tab fields): {raw!r}")
        monitors.append(
            MonitorGeometry(
                index=int(parts[0]),
                name=parts[1],
                width=int(parts[2]),
                height=int(parts[3]),
                x=int(parts[4]),
                y=int(parts[5]),
                primary=parts[6] in ("1", "true", "True", "yes"),
            )
        )
    return tuple(monitors)


def run_check(
    *,
    root: Path = ROOT,
    state_path: Path | None = None,
    generated_dir: Path | None = None,
    as_json: bool = False,
) -> int:
    state_file = state_path or (root / "cache" / "display-layout-state.json")
    gen_dir = generated_dir or (root / "conky" / "generated")
    state = read_layout_state(state_file)
    snapshot = read_display_snapshot()

    issues: list[dict[str, str]] = []
    if state is None:
        issues.append({"kind": "missing_state", "detail": f"missing or invalid {state_file}"})
    if snapshot is None:
        issues.append({"kind": "xrandr_unavailable", "detail": "xrandr --listmonitors failed"})
    elif state is not None:
        if state.fallback:
            issues.append({"kind": "fallback_state", "detail": "launcher is in fallback mode"})
        if snapshot.monitors != state.monitors:
            issues.append(
                {
                    "kind": "topology_drift",
                    "detail": (
                        f"expected {len(state.monitors)} monitor(s), "
                        f"live xrandr reports {len(snapshot.monitors)}"
                    ),
                }
            )
        if snapshot.display_scale != state.display_scale:
            issues.append(
                {
                    "kind": "scale_drift",
                    "detail": (
                        f"expected display_scale={state.display_scale}, "
                        f"live reports {snapshot.display_scale}"
                    ),
                }
            )

    x11 = X11DisplayMonitor()
    window_count = 0
    try:
        if x11.connect():
            windows = x11.query_conky_windows(gen_dir)
            screens = x11.query_xinerama_screens()
            if windows is None:
                issues.append({"kind": "x11_unavailable", "detail": "failed to query X11 windows"})
            else:
                window_count = len(windows)
                if state is not None:
                    for issue in evaluate_window_health(
                        expected_configs=state.expected_configs,
                        live_windows=windows,
                        xinerama_screens=screens,
                        expected_monitor_count=len(state.monitors),
                        generated_dir=gen_dir,
                    ):
                        issues.append({"kind": issue.kind, "detail": issue.detail})
        elif state is not None and state.expected_configs:
            issues.append({"kind": "x11_unavailable", "detail": "unable to open X11 display"})
    finally:
        x11.close()

    healthy = len(issues) == 0
    if as_json:
        print(
            json.dumps(
                {
                    "healthy": healthy,
                    "window_count": window_count,
                    "expected_count": len(state.expected_configs) if state else 0,
                    "monitors": len(snapshot.monitors) if snapshot else 0,
                    "display_scale": snapshot.display_scale if snapshot else None,
                    "issues": issues,
                },
                indent=2,
            )
        )
    else:
        if healthy:
            assert state is not None and snapshot is not None
            print(
                f"OK: {window_count} Conky window(s) healthy across "
                f"{len(snapshot.monitors)} monitor(s) (scale={snapshot.display_scale})"
            )
        else:
            for item in issues:
                print(f"ISSUE [{item['kind']}]: {item['detail']}", file=sys.stderr)
    return 0 if healthy else 1


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--write-state", type=Path, help="write display-layout-state.json and exit")
    parser.add_argument("--display-scale", default="1")
    parser.add_argument("--fallback", action="store_true")
    parser.add_argument("--reload-reason", default="manual")
    parser.add_argument("--health-retries", type=int, default=0)
    parser.add_argument("--config", action="append", default=[])
    parser.add_argument("--monitor", action="append", default=[])
    parser.add_argument("--check", action="store_true", help="check live display/window health")
    parser.add_argument("--json", action="store_true", help="emit JSON output with --check")
    parser.add_argument("--once", action="store_true", help="run one watcher evaluation and exit")
    args = parser.parse_args(argv)

    if args.write_state is not None:
        monitor_lines = list(args.monitor)
        if not monitor_lines and not sys.stdin.isatty():
            monitor_lines = sys.stdin.read().splitlines()
        monitors = _parse_monitor_spec_lines(monitor_lines)
        state = LayoutState(
            launched_at=time.time(),
            display_scale=str(args.display_scale),
            fallback=bool(args.fallback),
            reload_reason=str(args.reload_reason),
            consecutive_health_reloads=max(0, int(args.health_retries)),
            monitors=monitors,
            expected_configs=tuple(args.config),
        )
        write_layout_state(args.write_state, state)
        return 0

    if args.check:
        return run_check(as_json=args.json)

    if args.once:
        x11 = X11DisplayMonitor()
        try:
            x11.connect()
            watcher = DisplayLayoutWatcher(x11_monitor=x11)
            watcher.step()
        finally:
            x11.close()
        return 0

    stop_event = threading.Event()

    def _handle_sigterm(_signum, _frame):
        stop_event.set()
        raise SystemExit(0)

    signal.signal(signal.SIGTERM, _handle_sigterm)
    return watch_loop(root=ROOT, stop_event=stop_event)


if __name__ == "__main__":
    raise SystemExit(main())
