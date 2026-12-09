import json
import os
import shutil
import signal
import stat
import subprocess
import textwrap
import time
from pathlib import Path

import pytest

import install_webdav_service as webdav


ROOT = Path(__file__).resolve().parents[1]
LIFECYCLE_HELPER = ROOT / "scripts" / "conky_lifecycle.sh"
OVERLAY_KEYS = (
    "linear",
    "rate-limit-panel",
    "minecraft",
    "github",
    "weather",
    "thermometer",
    "resource-monitor",
    "billing",
    "git",
    "sessions",
)


def write_executable(path: Path, content: str) -> None:
    path.write_text(textwrap.dedent(content).lstrip(), encoding="utf-8")
    path.chmod(0o755)


def lifecycle_status(pid_file: Path, script: Path, project_root: Path) -> str:
    result = subprocess.run(
        [
            "bash",
            "-c",
            'source "$1"; classify_fetch_loop_pid "$2" "$3" "$4"; '
            'printf "%s\\n" "$FETCH_LOOP_PID_STATUS"',
            "bash",
            str(LIFECYCLE_HELPER),
            str(pid_file),
            str(script),
            str(project_root),
        ],
        check=True,
        capture_output=True,
        text=True,
    )
    return result.stdout.strip()


def make_launcher_repo(tmp_path: Path, xrandr_output: str = "") -> tuple[Path, Path]:
    repo = tmp_path / "repo"
    scripts = repo / "scripts"
    conky = repo / "conky"
    bin_dir = tmp_path / "bin"
    cache = repo / "cache"
    scripts.mkdir(parents=True)
    conky.mkdir()
    bin_dir.mkdir()
    cache.mkdir()

    shutil.copy2(ROOT / "scripts" / "start_conky_overlays.sh", scripts)
    shutil.copy2(LIFECYCLE_HELPER, scripts)
    shutil.copy2(ROOT / "scripts" / "overlay_layout.py", scripts)
    write_executable(scripts / "install_overlay_fonts.sh", "#!/usr/bin/env bash\nexit 0\n")
    template = textwrap.dedent(
        """
        conky.config = {
          alignment = 'bottom_left',
          gap_x = 1,
          gap_y = 1,
          minimum_height = 100,
          minimum_width = 400,
          maximum_width = 400,
          lua_load = './conky/overlay-entrypoint.lua',
        }
        conky.text = [[demo]]
        """
    ).lstrip()
    for key in OVERLAY_KEYS:
        (conky / f"{key}-overlay.conkyrc").write_text(template, encoding="utf-8")

    xrandr_path = tmp_path / "xrandr-output"
    xrandr_path.write_text(xrandr_output, encoding="utf-8")
    xrdb_path = tmp_path / "xrdb-output"
    xrdb_path.write_text("", encoding="utf-8")
    write_executable(
        bin_dir / "xrandr",
        """
        #!/usr/bin/env bash
        cat "$XRANDR_TEST_OUTPUT"
        """,
    )
    write_executable(
        bin_dir / "xrdb",
        """
        #!/usr/bin/env bash
        cat "$XRDB_TEST_OUTPUT"
        """,
    )
    write_executable(
        bin_dir / "uv",
        """
        #!/usr/bin/env bash
        case "$*" in
          *" -c "*) command -v python ;;
          *overlay_layout.py*)
            while [[ "$1" != "python" ]]; do shift; done
            shift
            exec python "$@"
            ;;
          *--print-rate-limit-panel-frame-width*) printf '1000\\n' ;;
          *--print-rate-limit-panel-frame-height*) printf '296\\n' ;;
          *--print-rate-limit-panel-height*) printf '320\\n' ;;
          *--print-overlay-height*)
            if [[ "$*" == *fetch_sessions.py* ]]; then printf '790\\n'; else printf '292\\n'; fi
            ;;
          *" - "*) exec python "${@: -2}" ;;
          *) printf '292\\n' ;;
        esac
        """,
    )
    write_executable(
        bin_dir / "pgrep",
        """
        #!/usr/bin/env bash
        printf 'pgrep %s\\n' "$*" >> "$PROCESS_CALLS"
        exit 1
        """,
    )
    write_executable(
        bin_dir / "pkill",
        """
        #!/usr/bin/env bash
        printf 'pkill %s\\n' "$*" >> "$PROCESS_CALLS"
        exit 0
        """,
    )
    write_executable(
        bin_dir / "conky",
        """
        #!/usr/bin/env bash
        printf 'conky %s\\n' "$*" >> "$PROCESS_CALLS"
        """,
    )
    return repo, bin_dir


def launcher_env(repo: Path, bin_dir: Path, tmp_path: Path) -> dict[str, str]:
    env = {
        **os.environ,
        "PATH": f"{bin_dir}:{os.environ['PATH']}",
        "XRANDR_TEST_OUTPUT": str(tmp_path / "xrandr-output"),
        "XRDB_TEST_OUTPUT": str(tmp_path / "xrdb-output"),
        "PROCESS_CALLS": str(tmp_path / "process-calls"),
        "CONKY_LIFECYCLE_LOCKED": "0",
    }
    env.pop("CONKY_UI_SCALE", None)
    return env


def test_fetch_pid_classifier_requires_the_exact_sets_id_loop_shape(tmp_path):
    script = tmp_path / "fetch_demo.py"
    project_root = tmp_path / "repo"
    pid_file = tmp_path / "loop.pid"
    body = 'project_root="$8"; while true; do sleep 10; done'
    process = subprocess.Popen(
        [
            "bash",
            "-c",
            body,
            "bash",
            str(script),
            str(tmp_path / "demo.log"),
            "60",
            "",
            "60",
            "300",
            "600",
            str(project_root),
        ],
        start_new_session=True,
    )
    try:
        pid_file.write_text(f"{process.pid}\n", encoding="utf-8")
        assert lifecycle_status(pid_file, script, project_root) == "owned"
        assert lifecycle_status(pid_file, tmp_path / "other.py", project_root) == "foreign"
    finally:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=5)


def test_stop_launcher_finds_and_stops_owned_fetch_loop_without_pid_file(tmp_path):
    repo = tmp_path / "repo"
    (repo / "scripts").mkdir(parents=True)
    (repo / "cache").mkdir()
    (repo / "conky" / "generated").mkdir(parents=True)
    shutil.copy2(ROOT / "scripts" / "stop_conky_overlays.sh", repo / "scripts")
    shutil.copy2(LIFECYCLE_HELPER, repo / "scripts")
    script = repo / "scripts" / "fetch_linear_tasks.py"
    body = 'project_root="$8"; while true; do sleep 10; done'
    process = subprocess.Popen(
        [
            "bash",
            "-c",
            body,
            "bash",
            str(script),
            str(repo / "cache" / "conky-linear.log"),
            "60",
            "",
            "60",
            "300",
            "600",
            str(repo),
        ],
        start_new_session=True,
    )
    try:
        subprocess.run(
            [str(repo / "scripts" / "stop_conky_overlays.sh")],
            check=True,
            env={**os.environ, "CONKY_LIFECYCLE_LOCKED": "0"},
            timeout=20,
        )
        process.wait(timeout=5)
        log = (repo / "cache" / "conky-linear.log").read_text(encoding="utf-8")
        assert f"stopped Linear fetch loop pid={process.pid}" in log
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
            process.wait(timeout=5)


def test_stop_launcher_removes_foreign_pid_file_without_signaling(tmp_path):
    repo = tmp_path / "repo"
    (repo / "scripts").mkdir(parents=True)
    (repo / "cache").mkdir()
    (repo / "conky" / "generated").mkdir(parents=True)
    shutil.copy2(ROOT / "scripts" / "stop_conky_overlays.sh", repo / "scripts")
    shutil.copy2(LIFECYCLE_HELPER, repo / "scripts")
    foreign_config = repo / "conky" / "generated" / "linear-overlay-0.conkyrc"
    sleeper = subprocess.Popen(
        ["bash", "-c", "sleep 60 & wait", "bash", str(foreign_config)],
        start_new_session=True,
    )
    try:
        pid_file = repo / "cache" / "linear-fetch-loop.pid"
        pid_file.write_text(f"{sleeper.pid}\n", encoding="utf-8")
        subprocess.run(
            [str(repo / "scripts" / "stop_conky_overlays.sh")],
            check=True,
            env={**os.environ, "CONKY_LIFECYCLE_LOCKED": "0"},
        )
        assert sleeper.poll() is None
        assert not pid_file.exists()
        log = (repo / "cache" / "conky-linear.log").read_text(encoding="utf-8")
        assert "without signaling" in log
    finally:
        os.killpg(sleeper.pid, signal.SIGTERM)
        sleeper.wait(timeout=5)


def test_log_rotation_caps_the_retained_tail_and_shifts_generations(tmp_path):
    log = tmp_path / "conky-demo.log"
    log.write_text("".join(f"line-{index:02d}\n" for index in range(30)), encoding="utf-8")
    (tmp_path / "conky-demo.log.1").write_text("older\n", encoding="utf-8")
    (tmp_path / "conky-demo.log.3").write_text("obsolete\n", encoding="utf-8")
    (tmp_path / "conky-demo.log.5").write_text("obsolete\n", encoding="utf-8")
    subprocess.run(
        [
            "bash",
            "-c",
            'source "$1"; rotate_log_file "$2" 50 2',
            "bash",
            str(LIFECYCLE_HELPER),
            str(log),
        ],
        check=True,
    )
    retained = tmp_path / "conky-demo.log.1"
    assert not log.exists()
    assert retained.stat().st_size <= 50
    assert retained.read_text(encoding="utf-8").startswith("line-")
    assert (tmp_path / "conky-demo.log.2").read_text(encoding="utf-8") == "older\n"
    assert not (tmp_path / "conky-demo.log.3").exists()
    assert not (tmp_path / "conky-demo.log.5").exists()


def test_generate_only_preserves_processes_logs_and_pid_files_and_honors_env(
    tmp_path,
):
    xrandr = (
        "Monitors: 2\n"
        " 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
        " 1: +DP-2 1920/1x1080/1-1920+0 DP-2\n"
    )
    repo, bin_dir = make_launcher_repo(tmp_path, xrandr)
    (repo / ".env").write_text(
        "MINECRAFT_GAP_X=123\nCONKY_LOG_MAX_BYTES=20\n",
        encoding="utf-8",
    )
    pid_file = repo / "cache" / "linear-fetch-loop.pid"
    pid_file.write_text("99999999\n", encoding="utf-8")
    log = repo / "cache" / "conky-linear.log"
    original_log = "an existing live log that is intentionally oversized\n"
    log.write_text(original_log, encoding="utf-8")
    env = launcher_env(repo, bin_dir, tmp_path)
    env["MINECRAFT_GAP_X"] = "77"

    result = subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )

    assert "Generated 18 overlay config(s) for 2 monitor(s)" in result.stdout
    assert pid_file.read_text(encoding="utf-8") == "99999999\n"
    assert not Path(env["PROCESS_CALLS"]).exists()
    assert not (repo / "cache" / "conky-linear.log.1").exists()
    assert log.read_text(encoding="utf-8").startswith(original_log)
    minecraft = (repo / "conky" / "generated" / "minecraft-overlay-0.conkyrc").read_text()
    assert "  gap_x = 77," in minecraft
    assert not list((repo / "conky" / "generated").glob("*.tmp.*"))


@pytest.mark.parametrize(
    "arguments",
    [("--generateonly",), ("foo", "--generate-only"), ("--generate-only", "extra")],
)
def test_start_launcher_rejects_unknown_or_extra_arguments_without_mutation(
    tmp_path, arguments
):
    repo, bin_dir = make_launcher_repo(
        tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
    )

    result = subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), *arguments],
        capture_output=True,
        text=True,
        env=launcher_env(repo, bin_dir, tmp_path),
    )

    assert result.returncode == 2
    assert "usage:" in result.stderr
    assert not list((repo / "cache").glob("conky-*.log"))
    assert not (repo / "conky" / "generated").exists()
    assert not Path(launcher_env(repo, bin_dir, tmp_path)["PROCESS_CALLS"]).exists()


def test_stop_launcher_rejects_arguments_without_stopping(tmp_path):
    repo = tmp_path / "repo"
    (repo / "scripts").mkdir(parents=True)
    (repo / "cache").mkdir()
    shutil.copy2(ROOT / "scripts" / "stop_conky_overlays.sh", repo / "scripts")
    shutil.copy2(LIFECYCLE_HELPER, repo / "scripts")

    result = subprocess.run(
        [str(repo / "scripts" / "stop_conky_overlays.sh"), "--help"],
        capture_output=True,
        text=True,
        env={**os.environ, "CONKY_LIFECYCLE_LOCKED": "0"},
    )

    assert result.returncode == 2
    assert "usage:" in result.stderr
    assert not list((repo / "cache").glob("conky-*.log"))


def test_generate_only_uses_cached_negative_coordinate_layout(tmp_path):
    repo, bin_dir = make_launcher_repo(tmp_path)
    (repo / "cache" / "monitor-layout.json").write_text(
        json.dumps(
            [
                {"index": 0, "name": "DP-1", "x": 0, "y": 0,
                 "width": 1920, "height": 1080},
                {"index": 1, "name": "DP-2", "x": -1920, "y": -200,
                 "width": 1920, "height": 1080},
            ]
        ),
        encoding="utf-8",
    )
    result = subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
        check=True,
        capture_output=True,
        text=True,
        env=launcher_env(repo, bin_dir, tmp_path),
    )
    assert "for 2 monitor(s)" in result.stdout
    assert (repo / "conky" / "generated" / "git-overlay-1.conkyrc").is_file()
    assert not list((repo / "conky" / "generated").glob("sessions-overlay-*.conkyrc"))


@pytest.mark.parametrize("git,sessions,expected", [
    ("1", "1", {"git"}), ("0", "1", {"sessions"}),
    ("1", "0", {"git"}), ("0", "0", set()), ("off", "1", {"sessions"}),
])
def test_launcher_merges_session_window_and_prunes_previous_configs(tmp_path, git, sessions, expected):
    repo, bin_dir = make_launcher_repo(tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n")
    generated = repo / "conky" / "generated"
    generated.mkdir()
    (generated / "sessions-overlay-0.conkyrc").write_text("previous standalone window")
    env = {**launcher_env(repo, bin_dir, tmp_path), "GIT_OVERLAY_ENABLED": git,
           "SESSIONS_OVERLAY_ENABLED": sessions}
    subprocess.run([str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
                   check=True, capture_output=True, env=env)
    assert {key for key in ("git", "sessions") if (generated / f"{key}-overlay-0.conkyrc").exists()} == expected
    assert not Path(env["PROCESS_CALLS"]).exists()


@pytest.mark.parametrize("generate_only", [True, False])
def test_failed_generation_preserves_live_state_and_last_usable_configs(
    tmp_path, generate_only
):
    repo, bin_dir = make_launcher_repo(
        tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
    )
    generated = repo / "conky" / "generated"
    generated.mkdir()
    earlier_last_good = generated / "linear-overlay-0.conkyrc"
    earlier_last_good.write_text("earlier last known good\n", encoding="utf-8")
    last_good = generated / "weather-overlay-0.conkyrc"
    last_good.write_text("last known good\n", encoding="utf-8")
    stale_but_usable = generated / "sessions-overlay-9.conkyrc"
    stale_but_usable.write_text("previous layout\n", encoding="utf-8")
    (repo / "conky" / "weather-overlay.conkyrc").unlink()
    pid_file = repo / "cache" / "linear-fetch-loop.pid"
    pid_file.write_text("99999999\n", encoding="utf-8")
    command = [str(repo / "scripts" / "start_conky_overlays.sh")]
    if generate_only:
        command.append("--generate-only")

    result = subprocess.run(
        command,
        capture_output=True,
        text=True,
        env=launcher_env(repo, bin_dir, tmp_path),
    )

    assert result.returncode != 0
    assert earlier_last_good.read_text(encoding="utf-8") == "earlier last known good\n"
    assert last_good.read_text(encoding="utf-8") == "last known good\n"
    assert stale_but_usable.read_text(encoding="utf-8") == "previous layout\n"
    assert pid_file.read_text(encoding="utf-8") == "99999999\n"
    assert not list(generated.glob("*.tmp.*"))
    assert not list(generated.glob(".generation.*"))


def test_launcher_validates_every_configurable_fetch_interval(tmp_path):
    repo, bin_dir = make_launcher_repo(
        tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
    )
    variables = (
        "RATE_LIMIT_CHANGED_INTERVAL",
        "RATE_LIMIT_UNCHANGED_INTERVAL",
        "RATE_LIMIT_RECENT_CHANGE_WINDOW",
        "MINECRAFT_REFRESH_SECONDS",
        "GITHUB_REFRESH_SECONDS",
        "WEATHER_REFRESH_SECONDS",
        "WORKOUTS_REFRESH_SECONDS",
        "WEIGHT_REFRESH_SECONDS",
        "BILLING_REFRESH_SECONDS",
        "GIT_REFRESH_SECONDS",
        "SESSIONS_REFRESH_SECONDS",
    )
    (repo / ".env").write_text(
        "".join(f"{variable}=0\n" for variable in variables), encoding="utf-8"
    )
    subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
        check=True,
        env=launcher_env(repo, bin_dir, tmp_path),
    )
    combined_logs = "".join(
        path.read_text(encoding="utf-8")
        for path in (repo / "cache").glob("conky-*.log")
    )
    for variable in variables:
        assert f"invalid {variable}=0" in combined_logs


def test_launcher_validates_every_arithmetic_geometry_input(tmp_path):
    repo, bin_dir = make_launcher_repo(
        tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
    )
    variables = (
        "RATE_LIMIT_PANEL_GAP_Y",
        "MINECRAFT_GAP_X",
        "MINECRAFT_GAP_Y",
        "GITHUB_GAP_X",
        "GITHUB_GAP_Y",
        "SESSIONS_GAP_X",
        "SESSIONS_GAP_Y",
        "WEATHER_GAP_X",
        "WEATHER_GAP_Y",
        "BILLING_GAP_X",
        "BILLING_GAP_Y",
        "RESOURCE_MONITOR_GAP_X",
        "RESOURCE_MONITOR_GAP_Y",
        "GIT_GAP_X",
        "GIT_GAP_Y",
    )
    (repo / ".env").write_text(
        "".join(f"{variable}=not-a-number\n" for variable in variables),
        encoding="utf-8",
    )

    subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
        check=True,
        env=launcher_env(repo, bin_dir, tmp_path),
    )

    combined_logs = "".join(
        path.read_text(encoding="utf-8")
        for path in (repo / "cache").glob("conky-*.log")
    )
    for variable in variables:
        assert f"invalid {variable}=not-a-number" in combined_logs


def test_launcher_rejects_zero_padded_bash_arithmetic_values(tmp_path):
    repo, bin_dir = make_launcher_repo(
        tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
    )
    variables = (
        "RATE_LIMIT_PANEL_GAP_Y",
        "LINEAR_PRIMARY_MONITOR_INDEX",
        "PRIMARY_WAIT_SECONDS",
    )
    (repo / ".env").write_text(
        "".join(f"{variable}=08\n" for variable in variables), encoding="utf-8"
    )

    subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
        check=True,
        env=launcher_env(repo, bin_dir, tmp_path),
    )

    combined_logs = "".join(
        path.read_text(encoding="utf-8")
        for path in (repo / "cache").glob("conky-*.log")
    )
    for variable in variables:
        assert f"invalid {variable}=08" in combined_logs


def test_live_start_rotates_logs_but_launches_nothing_when_overlays_disabled(tmp_path):
    repo, bin_dir = make_launcher_repo(
        tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
    )
    disabled = "\n".join(
        (
            "LINEAR_OVERLAY_ENABLED=0",
            "RATE_LIMIT_PANEL_ENABLED=0",
            "MINECRAFT_OVERLAY_ENABLED=0",
            "GITHUB_OVERLAY_ENABLED=0",
            "WEATHER_OVERLAY_ENABLED=0",
            "RESOURCE_MONITOR_OVERLAY_ENABLED=0",
            "BILLING_OVERLAY_ENABLED=0",
            "GIT_OVERLAY_ENABLED=0",
            "SESSIONS_OVERLAY_ENABLED=0",
            "CONKY_LOG_MAX_BYTES=80",
        )
    )
    (repo / ".env").write_text(disabled + "\n", encoding="utf-8")
    log = repo / "cache" / "conky-linear.log"
    log.write_text("old line\n" * 100, encoding="utf-8")

    subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh")],
        check=True,
        env=launcher_env(repo, bin_dir, tmp_path),
    )

    assert (repo / "cache" / "conky-linear.log.1").stat().st_size <= 80
    calls_path = Path(launcher_env(repo, bin_dir, tmp_path)["PROCESS_CALLS"])
    calls = calls_path.read_text(encoding="utf-8") if calls_path.exists() else ""
    assert "conky " not in calls
    assert "pkill " not in calls


def test_theme_listener_runs_without_linear_and_stops_with_the_suite(tmp_path):
    repo, bin_dir = make_launcher_repo(
        tmp_path, "Monitors: 1\n 0: +*DP-1 1920/1x1080/1+0+0 DP-1\n"
    )
    for name in ("stop_conky_overlays.sh", "watch_desktop_theme.py", "fetch_common.py"):
        shutil.copy2(ROOT / "scripts" / name, repo / "scripts")
    write_executable(
        bin_dir / "uv",
        """
        #!/usr/bin/env bash
        while [[ "$1" != "python" ]]; do shift; done
        shift
        exec python "$@"
        """,
    )
    write_executable(
        bin_dir / "gsettings",
        """
        #!/usr/bin/env python3
        import signal
        import sys
        if sys.argv[1] == "monitor":
            while True:
                signal.pause()
        print("'prefer-light'" if sys.argv[-1] == "color-scheme" else "'Adwaita'")
        """,
    )
    env = launcher_env(repo, bin_dir, tmp_path)
    env.update({f"{key.upper().replace('-', '_')}_OVERLAY_ENABLED": "0"
                for key in OVERLAY_KEYS})
    env.update({"RATE_LIMIT_PANEL_ENABLED": "0", "RESOURCE_MONITOR_OVERLAY_ENABLED": "1"})
    pid_file = repo / "cache" / "theme-fetch-loop.pid"
    script = repo / "scripts" / "watch_desktop_theme.py"
    try:
        subprocess.run(
            [str(repo / "scripts" / "start_conky_overlays.sh")],
            check=True, capture_output=True, text=True, env=env, timeout=30,
        )
        assert (repo / "cache" / "desktop-theme").read_text() == "light\n"
        # The launcher backgrounds setsid before the child execs its loop shell.
        # Wait for that transition rather than classifying the intermediate PID.
        deadline = time.monotonic() + 5
        status = lifecycle_status(pid_file, script, repo)
        while status != "owned" and time.monotonic() < deadline:
            time.sleep(0.01)
            status = lifecycle_status(pid_file, script, repo)
        assert status == "owned"
        assert not (repo / "cache" / "linear-fetch-loop.pid").exists()
    finally:
        subprocess.run(
            [str(repo / "scripts" / "stop_conky_overlays.sh")],
            check=True, capture_output=True, text=True, env=env, timeout=30,
        )
    assert not pid_file.exists()


def test_autostart_installer_writes_a_valid_direct_exec_entry(tmp_path):
    config_home = tmp_path / "config"
    subprocess.run(
        [str(ROOT / "scripts" / "install_autostart.sh")],
        check=True,
        env={**os.environ, "XDG_CONFIG_HOME": str(config_home)},
    )
    desktop_file = config_home / "autostart" / "linear-conky-overlay.desktop"
    content = desktop_file.read_text(encoding="utf-8")
    assert f'Exec="{ROOT / "scripts" / "start_conky_overlays.sh"}"' in content
    assert "bash -lc" not in content
    assert "X-GNOME-Autostart-Delay=5" in content
    validator = shutil.which("desktop-file-validate")
    if validator:
        subprocess.run([validator, str(desktop_file)], check=True)


def test_aws_bootstrap_creates_terraform_state_private_from_first_write(tmp_path):
    repo = tmp_path / "repo"
    scripts = repo / "scripts"
    terraform_dir = repo / "terraform" / "aws-billing"
    bin_dir = tmp_path / "bin"
    scripts.mkdir(parents=True)
    terraform_dir.mkdir(parents=True)
    bin_dir.mkdir()
    shutil.copy2(ROOT / "scripts" / "apply_aws_billing_iam.sh", scripts)
    shutil.copy2(ROOT / "scripts" / "fetch_common.py", scripts)
    write_executable(bin_dir / "aws", "#!/usr/bin/env bash\nexit 0\n")
    write_executable(bin_dir / "uv", "#!/usr/bin/env bash\nexit 0\n")
    write_executable(
        bin_dir / "terraform",
        """
        #!/usr/bin/env bash
        terraform_dir="${1#-chdir=}"
        : > "$terraform_dir/terraform.tfstate"
        stat -c '%a' "$terraform_dir/terraform.tfstate" > "$STATE_MODE_RECORD"
        exit 1
        """,
    )
    mode_record = tmp_path / "state-mode"

    result = subprocess.run(
        [str(scripts / "apply_aws_billing_iam.sh")],
        env={
            **os.environ,
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "STATE_MODE_RECORD": str(mode_record),
        },
    )

    assert result.returncode != 0
    assert mode_record.read_text(encoding="utf-8").strip() == "600"
    assert stat.S_IMODE((terraform_dir / "terraform.tfstate").stat().st_mode) == 0o600


def test_aws_bootstrap_preserves_env_selector_symlink(tmp_path):
    repo = tmp_path / "repo"
    scripts = repo / "scripts"
    terraform_dir = repo / "terraform" / "aws-billing"
    bin_dir = tmp_path / "bin"
    scripts.mkdir(parents=True)
    terraform_dir.mkdir(parents=True)
    bin_dir.mkdir()
    shutil.copy2(ROOT / "scripts" / "apply_aws_billing_iam.sh", scripts)
    shutil.copy2(ROOT / "scripts" / "fetch_common.py", scripts)
    env_target = repo / "env.actual"
    env_target.write_text("KEEP_ME=yes\n", encoding="utf-8")
    env_target.chmod(0o600)
    (repo / ".env").symlink_to(env_target.name)
    write_executable(bin_dir / "aws", "#!/usr/bin/env bash\nexit 0\n")
    write_executable(
        bin_dir / "uv",
        """
        #!/usr/bin/env bash
        while [[ "$1" != "python" ]]; do shift; done
        shift
        exec python "$@"
        """,
    )
    write_executable(
        bin_dir / "terraform",
        """
        #!/usr/bin/env bash
        if [[ "$*" == *"output -raw access_key_id"* ]]; then
          printf 'AKIATEST'
        elif [[ "$*" == *"output -raw secret_access_key"* ]]; then
          printf 'secret-test-value'
        fi
        """,
    )

    subprocess.run(
        [str(scripts / "apply_aws_billing_iam.sh"), "-auto-approve"],
        check=True,
        env={**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}"},
    )

    assert (repo / ".env").is_symlink()
    content = env_target.read_text(encoding="utf-8")
    assert "KEEP_ME=yes" in content
    assert "BILLING_AWS_ACCESS_KEY_ID=AKIATEST" in content
    assert "BILLING_AWS_SECRET_ACCESS_KEY=secret-test-value" in content
    assert stat.S_IMODE(env_target.stat().st_mode) == 0o600


@pytest.fixture
def managed_webdav_service(tmp_path, monkeypatch):
    unit = tmp_path / "rclone-workouts.service"
    unit.write_text("[Service]\n", encoding="utf-8")
    monkeypatch.setattr(webdav, "MANAGED_SYSTEM_UNIT", unit)
    monkeypatch.setattr(webdav.shutil, "which", lambda _name: "/usr/bin/systemctl")

    def unexpected_mutation(*_args, **_kwargs):
        pytest.fail("managed service must skip every legacy installer mutation")

    for name in ("ensure_auth", "write_private", "write_service_environment", "install_unit", "run"):
        monkeypatch.setattr(webdav, name, unexpected_mutation)
    return unit


def test_webdav_active_managed_service_preserves_setup(
    managed_webdav_service, monkeypatch, capsys
):
    calls = []

    def systemctl_status(args, **kwargs):
        calls.append((args, kwargs))
        return subprocess.CompletedProcess(args, 0)

    monkeypatch.setattr(webdav.subprocess, "run", systemctl_status)
    monkeypatch.setenv("WEBDAV_PUBLIC_URL", "https://phone.example.test/")

    assert webdav.main() == 0
    assert calls == [
        (("systemctl", "is-active", "--quiet", "rclone-workouts.service"), {"check": False})
    ]
    captured = capsys.readouterr()
    assert "Managed system service: rclone-workouts.service" in captured.out
    assert str(managed_webdav_service) in captured.out
    assert "https://phone.example.test/" in captured.out
    assert str(webdav.PASSWORD_PATH) in captured.out
    assert str(webdav.WORKOUTS_DIR) not in captured.out
    assert captured.err == ""


def test_webdav_inactive_managed_service_requires_administrator(
    managed_webdav_service, monkeypatch, capsys
):
    calls = []

    def systemctl_status(args, **kwargs):
        calls.append((args, kwargs))
        return subprocess.CompletedProcess(args, 3)

    monkeypatch.setattr(webdav.subprocess, "run", systemctl_status)

    assert webdav.main() == 1
    assert calls == [
        (("systemctl", "is-active", "--quiet", "rclone-workouts.service"), {"check": False})
    ]
    captured = capsys.readouterr()
    assert "not active" in captured.err
    assert "sudo systemctl start rclone-workouts.service" in captured.err
    assert captured.out == ""


def test_webdav_private_write_is_atomic_and_repairs_permissions(tmp_path):
    path = tmp_path / "secret"
    path.write_text("old", encoding="utf-8")
    path.chmod(0o644)
    webdav.write_private(path, "new\n")
    assert path.read_text(encoding="utf-8") == "new\n"
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert not list(tmp_path.glob(".secret.*"))


def test_webdav_existing_hash_without_plaintext_password_is_rejected(tmp_path, monkeypatch):
    htpasswd = tmp_path / "webdav.htpasswd"
    password = tmp_path / "webdav-password.txt"
    htpasswd.write_text("kian:hash\n", encoding="utf-8")
    monkeypatch.setattr(webdav, "HTPASSWD_PATH", htpasswd)
    monkeypatch.setattr(webdav, "PASSWORD_PATH", password)
    try:
        webdav.ensure_auth()
    except RuntimeError as error:
        assert "missing" in str(error)
    else:
        raise AssertionError("orphaned htpasswd should require explicit rotation")


def test_webdav_service_environment_quotes_dynamic_paths(tmp_path, monkeypatch):
    service_env = tmp_path / "webdav-service.env"
    monkeypatch.setattr(webdav, "WORKOUTS_DIR", tmp_path / "workouts with space")
    monkeypatch.setattr(webdav, "HTPASSWD_PATH", tmp_path / 'auth "file"')
    monkeypatch.setattr(webdav, "SERVICE_ENV_PATH", service_env)
    webdav.write_service_environment()
    content = service_env.read_text(encoding="utf-8")
    assert 'RCLONE_WEBDAV_WORKOUTS_DIR="' in content
    assert "workouts with space" in content
    assert '\\"file\\"' in content
    assert stat.S_IMODE(service_env.stat().st_mode) == 0o600


def make_aws_apply_repo(tmp_path: Path) -> tuple[Path, Path]:
    repo = tmp_path / "aws-repo"
    scripts = repo / "scripts"
    terraform_dir = repo / "terraform" / "aws-billing"
    bin_dir = tmp_path / "aws-bin"
    scripts.mkdir(parents=True)
    terraform_dir.mkdir(parents=True)
    bin_dir.mkdir()
    shutil.copy2(ROOT / "scripts" / "apply_aws_billing_iam.sh", scripts)
    shutil.copy2(ROOT / "scripts" / "fetch_common.py", scripts)
    write_executable(
        bin_dir / "aws",
        """
        #!/usr/bin/env bash
        exit 0
        """,
    )
    write_executable(
        bin_dir / "uv",
        """
        #!/usr/bin/env bash
        while (($#)); do
          if [[ "$1" == "python" ]]; then
            shift
            exec python "$@"
          fi
          shift
        done
        exit 2
        """,
    )
    write_executable(
        bin_dir / "terraform",
        """
        #!/usr/bin/env bash
        terraform_dir=""
        command_name=""
        output_name=""
        for argument in "$@"; do
          case "$argument" in
            -chdir=*) terraform_dir="${argument#-chdir=}" ;;
            init|apply|output) command_name="$argument" ;;
            access_key_id|secret_access_key) output_name="$argument" ;;
          esac
        done
        case "$command_name" in
          init) exit 0 ;;
          apply)
            printf '{"sensitive":"state"}\n' > "$terraform_dir/terraform.tfstate"
            chmod 0644 "$terraform_dir/terraform.tfstate"
            if [[ "${TF_FAKE_FAIL:-0}" == "1" ]]; then exit 1; fi
            ;;
          output)
            if [[ "$output_name" == "access_key_id" ]]; then
              printf 'AKIATEST'
            else
              printf 'test-secret-value'
            fi
            ;;
        esac
        exit 0
        """,
    )
    return repo, bin_dir


def test_aws_apply_secures_state_and_atomically_preserves_env(tmp_path):
    repo, bin_dir = make_aws_apply_repo(tmp_path)
    env_path = repo / ".env"
    env_path.write_text("KEEP=this line survives\n", encoding="utf-8")
    env_path.chmod(0o644)
    result = subprocess.run(
        [str(repo / "scripts" / "apply_aws_billing_iam.sh"), "-auto-approve"],
        check=True,
        capture_output=True,
        text=True,
        env={**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}"},
    )
    state_path = repo / "terraform" / "aws-billing" / "terraform.tfstate"
    assert stat.S_IMODE(state_path.stat().st_mode) == 0o600
    assert stat.S_IMODE(env_path.stat().st_mode) == 0o600
    content = env_path.read_text(encoding="utf-8")
    assert "KEEP=this line survives" in content
    assert "BILLING_AWS_ACCESS_KEY_ID=AKIATEST" in content
    assert "BILLING_AWS_SECRET_ACCESS_KEY=test-secret-value" in content
    assert "test-secret-value" not in result.stdout + result.stderr
    assert not list(repo.glob(".env.*"))


def test_aws_apply_secures_state_even_when_terraform_fails(tmp_path):
    repo, bin_dir = make_aws_apply_repo(tmp_path)
    result = subprocess.run(
        [str(repo / "scripts" / "apply_aws_billing_iam.sh")],
        capture_output=True,
        text=True,
        env={
            **os.environ,
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "TF_FAKE_FAIL": "1",
        },
    )
    assert result.returncode != 0
    state_path = repo / "terraform" / "aws-billing" / "terraform.tfstate"
    assert stat.S_IMODE(state_path.stat().st_mode) == 0o600


def test_stop_and_start_launchers_clean_up_retired_rate_limit_fetch_loops(tmp_path):
    repo = tmp_path / "repo"
    (repo / "scripts").mkdir(parents=True)
    (repo / "cache").mkdir()
    (repo / "conky" / "generated").mkdir(parents=True)
    shutil.copy2(ROOT / "scripts" / "stop_conky_overlays.sh", repo / "scripts")
    shutil.copy2(ROOT / "scripts" / "start_conky_overlays.sh", repo / "scripts")
    shutil.copy2(LIFECYCLE_HELPER, repo / "scripts")

    script = repo / "scripts" / "fetch_grok_usage.py"
    pid_file = repo / "cache" / "grok-fetch-loop.pid"
    body = 'project_root="$8"; while true; do sleep 10; done'
    process = subprocess.Popen(
        [
            "bash",
            "-c",
            body,
            "bash",
            str(script),
            str(repo / "cache" / "conky-rate-limit-panel.log"),
            "300",
            str(repo / "cache" / "grok-usage-render.tsv"),
            "60",
            "300",
            "600",
            str(repo),
        ],
        start_new_session=True,
    )
    pid_file.write_text(f"{process.pid}\n", encoding="utf-8")
    try:
        subprocess.run(
            [str(repo / "scripts" / "stop_conky_overlays.sh")],
            check=True,
            env={**os.environ, "CONKY_LIFECYCLE_LOCKED": "0"},
            timeout=20,
        )
        process.wait(timeout=5)
        log = (repo / "cache" / "conky-rate-limit-panel.log").read_text(encoding="utf-8")
        assert f"stopped Grok fetch loop pid={process.pid}" in log
        assert not pid_file.exists()
    finally:
        if process.poll() is None:
            os.killpg(process.pid, signal.SIGTERM)
            process.wait(timeout=5)


def test_adaptive_fingerprint_strips_volatile_columns_by_meta_schema(tmp_path):
    script_text = (ROOT / "scripts" / "start_conky_overlays.sh").read_text(encoding="utf-8")
    start_marker = "    compute_fingerprint() {"
    end_marker = "\n    while true; do"
    start_idx = script_text.index(start_marker)
    end_idx = script_text.index(end_marker, start_idx)
    compute_fn = script_text[start_idx:end_idx]

    def fingerprint_for(content: str) -> str:
        tsv_path = tmp_path / "render.tsv"
        tsv_path.write_text(content, encoding="utf-8")
        result = subprocess.run(
            [
                "bash",
                "-c",
                f'render_path="$1"\n{compute_fn}\ncompute_fingerprint\n',
                "bash",
                str(tsv_path),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        return result.stdout.strip()

    shifted_meta = (
        "meta\tok\t1\tupdatedAt\t2026-12-02T14:46:50+00:00\terror\t"
        "\taccountColumns\tlabel,planType,isSelected,ok,error,staleCache,"
        "localAvailable,accountId,availabilityGeneratedAt,observedAt,"
        "maxAgeSeconds,freshness,rateLimitResetsAvailable"
        "\tbarColumns\taccount,planType,isSelected,window,usedPercent,"
        "remainingPercent,extraFlag,resetsAt,resetAtEpoch,resetAfterSeconds,"
        "windowSeconds,accountId,sourceName"
    )
    first = "\n".join(
        [
            shifted_meta,
            "account\taryk\tplus\t0\t1\t\t0\t1\tabc\t1700000001\t1700000001\t300\tfresh\t2",
            "bar\taryk\tplus\t0\t5h\t10.0\t90.0\tflag\t2026-12-02T17:00:00+00:00\t1700018000\t8000\t18000\tabc\t",
        ]
    )
    second_same_usage = "\n".join(
        [
            shifted_meta.replace("14:46:50", "14:47:50"),
            "account\taryk\tplus\t0\t1\t\t0\t1\tabc\t1700000061\t1700000061\t300\tfresh\t2",
            "bar\taryk\tplus\t0\t5h\t10.0\t90.0\tflag\t2026-12-02T17:00:01+00:00\t1700018001\t7940\t18000\tabc\t",
        ]
    )
    third_changed_usage = second_same_usage.replace("\t10.0\t90.0\t", "\t15.0\t85.0\t")

    fp_first = fingerprint_for(first)
    fp_second = fingerprint_for(second_same_usage)
    fp_third = fingerprint_for(third_changed_usage)
    assert fp_first == fp_second
    assert fp_first != fp_third


def make_git_hook_repo(tmp_path: Path) -> tuple[Path, Path, Path]:
    repo = tmp_path / "repo"
    scripts = repo / "scripts"
    hooks = repo / ".githooks"
    conky = repo / "conky" / "generated"
    cache = repo / "cache"
    scripts.mkdir(parents=True)
    hooks.mkdir(parents=True)
    conky.mkdir(parents=True)
    cache.mkdir(parents=True)

    shutil.copy2(ROOT / "scripts" / "install_git_hooks.sh", scripts)
    shutil.copy2(ROOT / "scripts" / "reload_overlays_if_running.sh", scripts)
    shutil.copy2(LIFECYCLE_HELPER, scripts)
    for hook_name in ("post-merge", "post-rewrite", "post-checkout"):
        shutil.copy2(ROOT / ".githooks" / hook_name, hooks / hook_name)

    calls_file = tmp_path / "reload-calls.log"
    write_executable(
        scripts / "start_conky_overlays.sh",
        """
        #!/usr/bin/env bash
        printf 'reloaded DISPLAY=%s GIT_DIR=%s GIT_WORK_TREE=%s\\n' \
          "${DISPLAY:-}" "${GIT_DIR:-}" "${GIT_WORK_TREE:-}" >> "$RELOAD_CALLS"
        if [[ "${FAKE_START_FAIL:-0}" == "1" ]]; then
          exit 1
        fi
        """,
    )
    (repo / "conky" / "rate-limit-panel-renderer.lua").write_text("-- v1\n", encoding="utf-8")
    (repo / "README.md").write_text("docs v1\n", encoding="utf-8")

    git_env = {
        **os.environ,
        "GIT_AUTHOR_NAME": "Test",
        "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test",
        "GIT_COMMITTER_EMAIL": "test@example.com",
        "RELOAD_CALLS": str(calls_file),
    }
    subprocess.run(["git", "-C", str(repo), "init", "-b", "main"], check=True, env=git_env)
    subprocess.run(["git", "-C", str(repo), "add", "."], check=True, env=git_env)
    subprocess.run(["git", "-C", str(repo), "commit", "-m", "initial"], check=True, env=git_env)
    subprocess.run([str(scripts / "install_git_hooks.sh")], check=True, env=git_env)

    # Create a real executable named "conky" so /proc/<pid>/exe matches conky_lifecycle.sh.
    fake_bin = tmp_path / "fake-bin"
    fake_bin.mkdir()
    fake_conky = fake_bin / "conky"
    shutil.copy2(shutil.which("bash"), fake_conky)
    fake_conky.chmod(0o755)
    return repo, calls_file, fake_conky


def spawn_fake_conky(
    tmp_path: Path, repo: Path, fake_conky: Path, display: str = ":99"
) -> subprocess.Popen:
    sleeper = tmp_path / "fake-conky-body.sh"
    write_executable(sleeper, "#!/usr/bin/env bash\nsleep 60\n")
    config = repo / "conky" / "generated" / "rate-limit-panel-overlay-0.conkyrc"
    config.write_text("-- config\n", encoding="utf-8")
    return subprocess.Popen(
        [str(fake_conky), str(sleeper), "-c", str(config)],
        env={**os.environ, "DISPLAY": display},
        start_new_session=True,
    )


def test_install_git_hooks_configures_core_hooks_path(tmp_path):
    repo, _calls_file, _fake_conky = make_git_hook_repo(tmp_path)
    configured = subprocess.run(
        ["git", "-C", str(repo), "config", "--get", "core.hooksPath"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()
    assert configured == ".githooks"


def test_git_hooks_reload_live_overlays_on_merge_rebase_and_checkout(tmp_path):
    repo, calls_file, fake_conky = make_git_hook_repo(tmp_path)
    base_env = {
        **os.environ,
        "GIT_AUTHOR_NAME": "Test",
        "GIT_AUTHOR_EMAIL": "test@example.com",
        "GIT_COMMITTER_NAME": "Test",
        "GIT_COMMITTER_EMAIL": "test@example.com",
        "RELOAD_CALLS": str(calls_file),
        "DISPLAY": ":42",
    }

    # Create a docs-only branch and a runtime-change branch before starting fake conky.
    subprocess.run(["git", "-C", str(repo), "checkout", "-b", "docs-only"], check=True, env=base_env)
    (repo / "README.md").write_text("docs v2\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(repo), "commit", "-am", "docs change"], check=True, env=base_env)

    subprocess.run(["git", "-C", str(repo), "checkout", "main"], check=True, env=base_env)
    subprocess.run(["git", "-C", str(repo), "checkout", "-b", "runtime-change"], check=True, env=base_env)
    (repo / "conky" / "rate-limit-panel-renderer.lua").write_text("-- v2\n", encoding="utf-8")
    subprocess.run(["git", "-C", str(repo), "commit", "-am", "renderer change"], check=True, env=base_env)

    subprocess.run(["git", "-C", str(repo), "checkout", "main"], check=True, env=base_env)
    # With no live overlay running, checkouts/merges never invoke start_conky_overlays.sh.
    assert not calls_file.exists()

    conky_proc = spawn_fake_conky(tmp_path, repo, fake_conky, display=":77")
    try:
        # 1. Docs-only merge does not reload live overlays.
        subprocess.run(["git", "-C", str(repo), "merge", "--ff-only", "docs-only"], check=True, env=base_env)
        assert not calls_file.exists()

        # 2. Runtime branch checkout reloads live overlays and clears git env vars.
        subprocess.run(["git", "-C", str(repo), "checkout", "runtime-change"], check=True, env=base_env)
        lines = calls_file.read_text(encoding="utf-8").splitlines()
        assert len(lines) == 1
        assert lines[0] == "reloaded DISPLAY=:42 GIT_DIR= GIT_WORK_TREE="

        # 3. Switching back to main with DISPLAY unset inherits DISPLAY=:77 from live Conky.
        ssh_env = {k: v for k, v in base_env.items() if k != "DISPLAY"}
        subprocess.run(["git", "-C", str(repo), "checkout", "main"], check=True, env=ssh_env)
        lines = calls_file.read_text(encoding="utf-8").splitlines()
        assert len(lines) == 2
        assert lines[1] == "reloaded DISPLAY=:77 GIT_DIR= GIT_WORK_TREE="

        # 4. Rebase of a local commit onto runtime-change fires reload exactly once (not mid-rebase).
        (repo / "README.md").write_text("docs v3\n", encoding="utf-8")
        subprocess.run(["git", "-C", str(repo), "commit", "-am", "local docs"], check=True, env=base_env)
        subprocess.run(["git", "-C", str(repo), "rebase", "runtime-change"], check=True, env=base_env)
        lines = calls_file.read_text(encoding="utf-8").splitlines()
        assert len(lines) == 3

        # 5. git commit --amend does not reload live overlays.
        subprocess.run(
            ["git", "-C", str(repo), "commit", "--amend", "-m", "local docs amended"],
            check=True,
            env=base_env,
        )
        assert len(calls_file.read_text(encoding="utf-8").splitlines()) == 3

        # 6. Opt-out env var suppresses reload.
        subprocess.run(
            ["git", "-C", str(repo), "checkout", "docs-only"],
            check=True,
            env={**base_env, "CONKY_SKIP_GIT_HOOK_RELOAD": "1"},
        )
        assert len(calls_file.read_text(encoding="utf-8").splitlines()) == 3

        # 7. A merge that brings in runtime changes fires post-merge, and a
        # failing start_conky_overlays.sh never fails the git command.
        subprocess.run(
            ["git", "-C", str(repo), "merge", "--no-edit", "runtime-change"],
            check=True,
            env={**base_env, "FAKE_START_FAIL": "1"},
        )
        assert len(calls_file.read_text(encoding="utf-8").splitlines()) == 4
    finally:
        os.killpg(conky_proc.pid, signal.SIGTERM)
        conky_proc.wait(timeout=5)


def test_launcher_scales_hidpi_monitors_to_logical_coords_and_exports_ui_scale(tmp_path):
    xrandr = (
        "Monitors: 2\n"
        " 0: +*eDP-1 3840/340x2400/210+0+0 eDP-1\n"
        " 1: +DP-1 3840/950x2160/540+3840+0 DP-1\n"
    )
    repo, bin_dir = make_launcher_repo(tmp_path, xrandr)
    (tmp_path / "xrdb-output").write_text("Xft.dpi:\t192\n", encoding="utf-8")
    scale_log = tmp_path / "conky-scales"
    write_executable(
        bin_dir / "conky",
        f"""
        #!/usr/bin/env bash
        printf '%s %s\\n' "${{CONKY_UI_SCALE:-unset}}" "$*" >> "{scale_log}"
        """,
    )
    env = launcher_env(repo, bin_dir, tmp_path)
    env.update(
        {
            "LINEAR_OVERLAY_ENABLED": "0",
            "MINECRAFT_OVERLAY_ENABLED": "0",
            "GITHUB_OVERLAY_ENABLED": "0",
            "RATE_LIMIT_PANEL_ENABLED": "0",
            "RESOURCE_MONITOR_OVERLAY_ENABLED": "0",
            "BILLING_OVERLAY_ENABLED": "0",
            "GIT_OVERLAY_ENABLED": "0",
            "SESSIONS_OVERLAY_ENABLED": "0",
            "WEATHER_OVERLAY_ENABLED": "1",
        }
    )

    subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )

    weather0 = (repo / "conky" / "generated" / "weather-overlay-0.conkyrc").read_text(encoding="utf-8")
    weather1 = (repo / "conky" / "generated" / "weather-overlay-1.conkyrc").read_text(encoding="utf-8")
    # Logical 1920x1200 (head 0) and 1920x1080 (head 1), not double-scaled 3840x2400/2160.
    assert "  gap_x = 136," in weather0
    assert "  gap_y = 1080," in weather0
    assert "  minimum_width = 188," in weather0
    assert "  minimum_height = 112," in weather0
    assert "  gap_x = 136," in weather1
    assert "  gap_y = 960," in weather1

    # Also confirm live launch exports CONKY_UI_SCALE=2 to each Conky process.
    write_executable(
        repo / "scripts" / "watch_desktop_theme.py",
        "#!/usr/bin/env python3\nimport sys\nif '--once' not in sys.argv: import time; time.sleep(0.1)\n",
    )
    for fetcher in ("fetch_weather.py", "fetch_workouts.py", "fetch_weight.py"):
        write_executable(repo / "scripts" / fetcher, "#!/usr/bin/env python3\n")
    env["WEATHER_REFRESH_SECONDS"] = "3600"
    env["WORKOUTS_REFRESH_SECONDS"] = "3600"
    env["WEIGHT_REFRESH_SECONDS"] = "3600"
    subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh")],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )
    # Wait briefly for setsid conky stubs to write their lines.
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if scale_log.exists() and len(scale_log.read_text(encoding="utf-8").splitlines()) >= 4:
            break
        time.sleep(0.05)
    # Stop spawned background loops from this temp repo.
    shutil.copy2(ROOT / "scripts" / "stop_conky_overlays.sh", repo / "scripts")
    subprocess.run([str(repo / "scripts" / "stop_conky_overlays.sh")], check=True, env=env)

    lines = scale_log.read_text(encoding="utf-8").splitlines()
    assert len(lines) == 4
    assert all(line.startswith("2 -c ") for line in lines)


def _setup_display_watcher_repo(tmp_path: Path, xrandr_text: str):
    repo, bin_dir = make_launcher_repo(tmp_path, xrandr_text)
    for name in (
        "stop_conky_overlays.sh",
        "watch_desktop_theme.py",
        "watch_display_layout.py",
        "fetch_common.py",
    ):
        shutil.copy2(ROOT / "scripts" / name, repo / "scripts")
    write_executable(
        bin_dir / "uv",
        """
        #!/usr/bin/env bash
        while [[ "$1" != "python" ]]; do shift; done
        shift
        exec python "$@"
        """,
    )
    write_executable(
        bin_dir / "gsettings",
        """
        #!/usr/bin/env python3
        import signal
        import sys
        if sys.argv[1] == "monitor":
            while True:
                signal.pause()
        print("'prefer-dark'" if sys.argv[-1] == "color-scheme" else "'Adwaita'")
        """,
    )
    for fetcher in ("fetch_weather.py", "fetch_workouts.py", "fetch_weight.py"):
        write_executable(repo / "scripts" / fetcher, "#!/usr/bin/env python3\n")
    env = launcher_env(repo, bin_dir, tmp_path)
    env.update(
        {
            f"{key.upper().replace('-', '_')}_OVERLAY_ENABLED": "0"
            for key in OVERLAY_KEYS
        }
    )
    env.update(
        {
            "RATE_LIMIT_PANEL_ENABLED": "0",
            "WEATHER_OVERLAY_ENABLED": "1",
            "WEATHER_REFRESH_SECONDS": "3600",
            "WORKOUTS_REFRESH_SECONDS": "3600",
            "WEIGHT_REFRESH_SECONDS": "3600",
        }
    )
    return repo, bin_dir, env


def test_launcher_writes_display_layout_state_on_live_start_only(tmp_path):
    xrandr = (
        "Monitors: 2\n"
        " 0: +*eDP-1 3840/340x2400/210+0+0 eDP-1\n"
        " 1: +DP-1 3840/950x2160/540+3840+0 DP-1\n"
    )
    repo, _bin_dir, env = _setup_display_watcher_repo(tmp_path, xrandr)
    (tmp_path / "xrdb-output").write_text("Xft.dpi:\t192\n", encoding="utf-8")
    state_path = repo / "cache" / "display-layout-state.json"

    subprocess.run(
        [str(repo / "scripts" / "start_conky_overlays.sh"), "--generate-only"],
        check=True,
        capture_output=True,
        text=True,
        env=env,
        timeout=30,
    )
    assert not state_path.exists()

    try:
        subprocess.run(
            [str(repo / "scripts" / "start_conky_overlays.sh")],
            check=True,
            capture_output=True,
            text=True,
            env={
                **env,
                "CONKY_DISPLAY_WATCHER_ENABLED": "0",
                "CONKY_DISPLAY_RELOAD_REASON": "health",
                "CONKY_DISPLAY_HEALTH_RETRIES": "2",
            },
            timeout=30,
        )
        state = json.loads(state_path.read_text(encoding="utf-8"))
        assert state["display_scale"] == "2"
        assert state["fallback"] is False
        assert state["reload_reason"] == "health"
        assert state["consecutive_health_reloads"] == 2
        assert [m["name"] for m in state["monitors"]] == ["eDP-1", "DP-1"]
        assert len(state["expected_configs"]) == 4

        subprocess.run(
            [str(repo / "scripts" / "start_conky_overlays.sh")],
            check=True,
            capture_output=True,
            text=True,
            env={
                **env,
                "CONKY_DISPLAY_WATCHER_ENABLED": "0",
                "CONKY_DISPLAY_RELOAD_REASON": "topology",
                "CONKY_DISPLAY_HEALTH_RETRIES": "2",
            },
            timeout=30,
        )
        state = json.loads(state_path.read_text(encoding="utf-8"))
        assert state["reload_reason"] == "topology"
        assert state["consecutive_health_reloads"] == 0
    finally:
        subprocess.run(
            [str(repo / "scripts" / "stop_conky_overlays.sh")],
            check=True,
            capture_output=True,
            text=True,
            env=env,
            timeout=30,
        )


def test_display_watcher_automatically_reloads_live_overlays_on_monitor_hotplug(tmp_path):
    dual_xrandr = (
        "Monitors: 2\n"
        " 0: +*eDP-1 3840/340x2400/210+0+0 eDP-1\n"
        " 1: +DP-1 3840/950x2160/540+3840+0 DP-1\n"
    )
    single_xrandr = "Monitors: 1\n 0: +*eDP-1 3840/340x2400/210+0+0 eDP-1\n"
    repo, _bin_dir, env = _setup_display_watcher_repo(tmp_path, dual_xrandr)
    (tmp_path / "xrdb-output").write_text("Xft.dpi:\t192\n", encoding="utf-8")
    env.update(
        {
            "DISPLAY": "",
            "CONKY_DISPLAY_POLL_SECONDS": "0.15",
            "CONKY_DISPLAY_DEBOUNCE_SECONDS": "0.05",
            "CONKY_DISPLAY_COOLDOWN_SECONDS": "0.05",
            "CONKY_DISPLAY_STARTUP_GRACE_SECONDS": "0.1",
        }
    )

    state_path = repo / "cache" / "display-layout-state.json"
    weather0 = repo / "conky" / "generated" / "weather-overlay-0.conkyrc"
    weather1 = repo / "conky" / "generated" / "weather-overlay-1.conkyrc"
    pid_file = repo / "cache" / "theme-fetch-loop.pid"
    theme_script = repo / "scripts" / "watch_desktop_theme.py"

    def wait_for(predicate, timeout_s=15.0):
        deadline = time.monotonic() + timeout_s
        while time.monotonic() < deadline:
            if predicate():
                return
            time.sleep(0.05)
        raise AssertionError("timed out waiting for expected display watcher state")

    try:
        subprocess.run(
            [str(repo / "scripts" / "start_conky_overlays.sh")],
            check=True,
            capture_output=True,
            text=True,
            env=env,
            timeout=30,
        )
        assert weather0.exists() and weather1.exists()
        assert len(json.loads(state_path.read_text(encoding="utf-8"))["monitors"]) == 2
        wait_for(lambda: lifecycle_status(pid_file, theme_script, repo) == "owned")

        # Unplug DP-1 -> watcher must spawn detached reload and prune weather1.
        (tmp_path / "xrandr-output").write_text(single_xrandr, encoding="utf-8")
        wait_for(
            lambda: state_path.exists()
            and len(json.loads(state_path.read_text(encoding="utf-8"))["monitors"]) == 1
            and not weather1.exists()
        )
        state_1 = json.loads(state_path.read_text(encoding="utf-8"))
        assert state_1["reload_reason"] == "topology"
        wait_for(lambda: lifecycle_status(pid_file, theme_script, repo) == "owned")

        # Replug DP-1 -> new watcher must reload again and restore weather1.
        (tmp_path / "xrandr-output").write_text(dual_xrandr, encoding="utf-8")
        wait_for(
            lambda: state_path.exists()
            and len(json.loads(state_path.read_text(encoding="utf-8"))["monitors"]) == 2
            and weather1.exists()
        )
        state_2 = json.loads(state_path.read_text(encoding="utf-8"))
        assert state_2["reload_reason"] == "topology"
        assert state_2["consecutive_health_reloads"] == 0
    finally:
        subprocess.run(
            [str(repo / "scripts" / "stop_conky_overlays.sh")],
            check=True,
            capture_output=True,
            text=True,
            env=env,
            timeout=30,
        )
    assert not pid_file.exists()



