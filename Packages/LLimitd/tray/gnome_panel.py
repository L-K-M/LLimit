"""Manage the packaged LLimit indicator in the current user's GNOME session."""

import os
import time
from enum import Enum
from pathlib import Path

from desktop_setup import SetupError, stop_running_tray

UUID = "llimit@lkmc.ch"
EXTENSION = Path("/usr/share/gnome-shell/extensions") / UUID
PENDING = "enable-gnome-panel"
UNAVAILABLE = "Couldn’t turn on the LLimit indicator. Check LLimit in Extensions and try again."


class Panel(Enum):
    OFF = 0
    ON = 1
    PENDING = 2


def is_gnome():
    return "GNOME" in os.environ.get("XDG_CURRENT_DESKTOP", "").upper().split(":")


def replaces_tray():
    # An enabled tray unit can start before Shell is reachable at login.
    # Read the persisted preference without starting or changing Shell.
    if not is_gnome():
        return False
    from gi.repository import Gio
    source = Gio.SettingsSchemaSource.get_default()
    if not source or not source.lookup("org.gnome.shell", True):
        return False
    settings = Gio.Settings.new("org.gnome.shell")
    return (UUID in settings.get_strv("enabled-extensions")
            and UUID not in settings.get_strv("disabled-extensions")
            and not settings.get_boolean("disable-user-extensions"))


def _call(method):
    from gi.repository import GLib, Gio

    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        interface = "org.gnome.Shell.Extensions"
        result = bus.call_sync(interface, "/org/gnome/Shell/Extensions", interface,
                               method, GLib.Variant("(s)", (UUID,)), None,
                               Gio.DBusCallFlags.NONE, 3000, None)
        return result.unpack()[0]
    except GLib.Error as error:
        raise SetupError("Can’t reach GNOME Shell. Sign in to GNOME and try again.") from error


def _info():
    info = _call("GetExtensionInfo")
    if not info:
        return {}
    # A per-user extension can shadow the system copy under the same UUID.
    if info.get("path") != str(EXTENSION):
        raise SetupError("GNOME found another copy of LLimit. Remove the extra copy in Extensions and sign in again.")
    if info.get("state") == 4:
        raise SetupError("This version of GNOME can’t load the LLimit indicator.")
    if info.get("state") == 3:
        raise SetupError(UNAVAILABLE)
    return info


def status(folder):
    if (folder / PENDING).exists():
        return Panel.PENDING
    return Panel.ON if _info().get("state") == 1 else Panel.OFF


def cancel(folder):
    (folder / PENDING).unlink(missing_ok=True)


def enable(folder, *, retry=False):
    # Shell normally discovers newly installed system extensions at login.
    # Remember only an explicit request, and consume it once, even on failure.
    cancel(folder)
    info = _info()
    if not info:
        if retry or not EXTENSION.is_dir():
            raise SetupError(UNAVAILABLE)
        folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        (folder / PENDING).touch(mode=0o600)
        return Panel.PENDING

    if info.get("state") != 1:
        if not info.get("canChange", True):
            raise SetupError("GNOME has disabled extensions or locked this setting. Check Extensions.")
        if not _call("EnableExtension"):
            raise SetupError(UNAVAILABLE)
        # Success means Shell accepted the request, not that it loaded the code.
        for _ in range(20):
            if _info().get("state") == 1:
                break
            time.sleep(0.1)
        else:
            raise SetupError(UNAVAILABLE)

    stop_running_tray()
    return Panel.ON
