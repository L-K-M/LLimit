"""First-run operations for the packaged Linux desktop app. No GTK or tokens here."""

from __future__ import annotations

import json
import os
import select
import subprocess
from pathlib import Path

CLI = "/usr/bin/llimit"
SYSTEMCTL = "/usr/bin/systemctl"


class SetupError(Exception):
    """Only fixed, user-facing explanations may cross into the window."""


class TrayError(SetupError):
    """Account setup succeeded. Only the tray needs another attempt."""


def config_dir() -> Path:
    base = Path(os.environ.get("XDG_CONFIG_HOME", ""))
    return (base if base.is_absolute() else Path.home() / ".config") / "LLimit"


def should_prompt(folder: Path) -> bool:
    # Upgrades must not change an existing CLI user's startup choices.
    return not any((folder / name).exists() for name in ("desktop-seen", "quota-settings.json"))


def remember_prompt(folder: Path) -> None:
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    (folder / "desktop-seen").touch(mode=0o600)


class ImportSession:
    """One child owns one scan. Only row numbers go back after confirmation."""

    def __init__(self):
        self.child = subprocess.Popen(
            [CLI, "accounts", "desktop-import"], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        )
        try:
            if not select.select([self.child.stdout], [], [], 15)[0]:
                raise TimeoutError()
            self.scan = json.loads(self.child.stdout.readline())
        except (OSError, ValueError) as error:
            self.close()
            raise SetupError("Couldn’t read your local logins or LLimit settings. Check access and scan again.") from error

    def close(self):
        if self.child.poll() is None:
            self.child.kill()
        self.child.wait()
        self.child.stdin.close()
        self.child.stdout.close()

    def save(self, indices: list[int]) -> None:
        try:
            self.child.communicate(json.dumps(indices).encode() + b"\n", timeout=20)
            if self.child.returncode:
                raise SetupError("Some logins changed or couldn’t be saved. Scan again to see which accounts were added.")
        except (OSError, subprocess.TimeoutExpired) as error:
            raise SetupError("Couldn’t finish importing. Scan again to check your accounts.") from error
        finally:
            self.close()


def _systemctl(*args: str) -> bool:
    result = subprocess.run(
        [SYSTEMCTL, "--user", "--no-ask-password", *args], timeout=15,
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    return result.returncode == 0


def start_tracking(tray: bool) -> None:
    """Keep timer users on their existing schedule. Never change other users."""
    message = "Couldn’t start quota tracking. Sign in to your desktop and try again."
    try:
        if not _systemctl("daemon-reload"):
            raise SetupError(message)
        timer = "llimit-refresh.timer"
        if _systemctl("is-enabled", timer) or _systemctl("is-active", timer):
            # Do not run the daemon in parallel with the one-shot refresh.
            if not _systemctl("enable", "--now", timer) or not _systemctl("start", "--no-block", "llimit-refresh.service"):
                raise SetupError(message)
        elif not _systemctl("enable", "--now", "llimit.service") or not _systemctl("is-active", "llimit.service"):
            raise SetupError(message)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise SetupError(message) from error
    if tray:
        message = "Quota tracking is on, but the tray couldn’t start. Try again or continue without the tray."
        try:
            unit = "llimit-tray.service"
            if not _systemctl("start", unit) or not _systemctl("is-active", unit) or not _systemctl("enable", unit):
                raise TrayError(message)
        except (OSError, subprocess.TimeoutExpired) as error:
            raise TrayError(message) from error


def stop_running_tray() -> None:
    # Stop a pre-upgrade process without changing startup on other desktops.
    try:
        if _systemctl("is-active", "llimit-tray.service") and not _systemctl("stop", "llimit-tray.service"):
            raise SetupError("The indicator is on. Sign out and back in to close the old LLimit tray icon.")
    except (OSError, subprocess.TimeoutExpired) as error:
        raise SetupError("The indicator is on. Couldn’t check the old LLimit tray icon.") from error
