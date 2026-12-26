#!/usr/bin/env python3
"""Run the staged GTK chooser with the real CLI, disposable logins and a fake service manager.

Usage: xvfb-run -a /usr/bin/python3 scripts/test-llimit-desktop.py <extracted package root>
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

root = Path(sys.argv.pop(1)).resolve()
sys.path.insert(0, str(root / "usr/share/llimit/tray"))
import desktop_setup as setup
import llimit_desktop as desktop

binary = str(root / "usr/bin/llimit")
setup.CLI = desktop.CLI = binary


class DesktopTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = desktop.Gtk.Application(application_id="ch.lkmc.LLimit.Test")
        cls.app.register()

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.home = Path(directory.name)
        env = patch.dict(os.environ, {
            "PATH": "/usr/bin:/bin", "HOME": directory.name,
            "XDG_CONFIG_HOME": str(self.home / "config"),
            "XDG_DATA_HOME": str(self.home / "data"),
        }, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.settings = self.home / "config/LLimit/quota-settings.json"
        self.venice = self.home / ".venice/config.json"
        self.venice.parent.mkdir()
        self.venice.write_text('{"api_key":"fixture-venice-secret"}')
        (self.home / ".codex").mkdir()
        (self.home / ".codex/auth.json").write_text(
            '{"tokens":{"access_token":"fixture-codex-secret","refresh_token":"fixture-refresh-secret"}}')
        service = patch.object(setup, "_systemctl", side_effect=lambda *args: "llimit-refresh.timer" not in args)
        self.manager = service.start()
        self.addCleanup(service.stop)

    def window(self):
        window = desktop.Desktop(self.app)
        self.addCleanup(window.destroy)
        window.present()
        self.wait_for(lambda: window.session is not None)
        return window

    def wait_for(self, condition):
        deadline = time.monotonic() + 10
        while not condition():
            if time.monotonic() > deadline:
                self.fail("Desktop operation timed out")
            desktop.GLib.MainContext.default().iteration(False)
            time.sleep(0.005)

    def test_close_does_not_import_or_enable_services(self):
        self.assertTrue(setup.should_prompt(self.settings.parent))
        window = self.window()
        self.assertFalse(window.apply.get_sensitive())
        self.assertFalse(any(check.get_active() for check in window.checks))
        self.assertNotIn("secret", json.dumps(window.session.scan))
        window.checks[0].set_active(True)
        window.close()
        self.wait_for(lambda: not window.get_visible())
        self.assertFalse(self.settings.exists())
        self.assertFalse(setup.should_prompt(self.settings.parent))
        self.manager.assert_not_called()

    def test_confirm_only_selected_then_retry_service_without_import(self):
        window = self.window()
        index = next(i for i, c in enumerate(window.session.scan["choices"]) if c["name"] == "Venice")
        window.checks[index].set_active(True)
        self.assertTrue(window.apply.get_sensitive())
        self.manager.side_effect = lambda *args: "llimit-refresh.timer" not in args and "llimit-tray.service" not in args
        window.apply.clicked()
        self.wait_for(lambda: not window.busy)
        self.assertIn("tray", window.intro.get_text())
        saved = self.settings.read_text()
        self.assertIn("fixture-venice-secret", saved)
        self.assertNotIn("fixture-codex-secret", saved)
        self.assertEqual(self.settings.stat().st_mode & 0o777, 0o600)
        self.manager.assert_any_call("enable", "--now", "llimit.service")
        window.skip_tray()
        self.wait_for(lambda: not window.busy and not window.reading)
        self.assertEqual(saved, self.settings.read_text())
        window.scan()
        self.wait_for(lambda: window.session is not None)
        self.assertFalse(window.checks[index].get_sensitive())
        self.assertEqual(window.session.scan["active"], 1)
        self.assertFalse(setup.should_prompt(self.settings.parent))

    def test_empty_state_can_rescan(self):
        self.venice.unlink()
        (self.home / ".codex/auth.json").unlink()
        window = self.window()
        self.assertIn("No supported logins", window.intro.get_text())
        self.venice.write_text('{"api_key":"fixture-login"}')
        window.scan()
        self.wait_for(lambda: window.session is not None)
        self.assertEqual(len(window.checks), 1)
        self.manager.assert_not_called()

    def test_login_changed_after_prompt(self):
        session = setup.ImportSession()
        self.venice.write_text('{"api_key":"changed-login"}')
        with self.assertRaises(setup.SetupError):
            session.save(list(range(len(session.scan["choices"]))))
        self.assertFalse(self.settings.exists())

    def test_duplicate_or_invalid_input_rejected_before_any_save(self):
        for line in ["[0,0]", "[0,99]", "[-1]", "true"]:
            result = subprocess.run([binary, "accounts", "desktop-import"], input=line,
                                    capture_output=True, text=True, timeout=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("secret", result.stdout + result.stderr)
            self.assertFalse(self.settings.exists())

    def test_concurrent_and_existing_accounts_are_preserved(self):
        first = setup.ImportSession()
        second = setup.ImportSession()
        first.save([0])
        original = self.settings.read_bytes()
        second.save([0])
        self.assertEqual(original, self.settings.read_bytes())
        self.assertFalse(setup.should_prompt(self.settings.parent))
        self.settings.write_text("invalid-settings")
        with self.assertRaises(setup.SetupError):
            setup.ImportSession()
        self.assertEqual(self.settings.read_text(), "invalid-settings")

    def test_existing_timer_and_tray(self):
        self.manager.side_effect = None
        self.manager.return_value = True
        setup.start_tracking(True)
        self.manager.assert_any_call("enable", "--now", "llimit-refresh.timer")
        self.manager.assert_any_call("enable", "llimit-tray.service")
        self.assertNotIn("llimit.service", str(self.manager.call_args_list))

    @unittest.skipUnless(hasattr(desktop, "gnome_panel"), "Package predates the GNOME indicator")
    def test_gnome_opt_in_never_starts_the_tray(self):
        os.environ["XDG_CURRENT_DESKTOP"] = "GNOME"
        panel = desktop.gnome_panel
        with patch.object(panel, "enable", return_value=panel.Panel.PENDING) as enable:
            window = self.window()
            self.assertFalse(window.tray.get_active())
            self.assertIn("GNOME", window.tray.get_label())
            window.checks[0].set_active(True)
            window.tray.set_active(True)
            enable.assert_not_called()
            window.apply.clicked()
            self.wait_for(lambda: not window.busy and not window.reading)
            enable.assert_called_once_with(self.settings.parent)
            self.assertIn("Sign out", window.panel.get_children()[0].get_text())
            self.manager.assert_any_call("enable", "--now", "llimit.service")
            self.assertNotIn("llimit-tray.service", str(self.manager.call_args_list))

    @unittest.skipUnless(hasattr(desktop, "gnome_panel"), "Package predates the GNOME indicator")
    def test_gnome_upgrade_from_quota_window(self):
        os.environ["XDG_CURRENT_DESKTOP"] = "GNOME"
        panel = desktop.gnome_panel
        setup.ImportSession().save([0])
        setup.remember_prompt(self.settings.parent)
        original = self.settings.read_bytes()
        with patch.object(panel, "status", return_value=panel.Panel.OFF), \
                patch.object(panel, "enable", return_value=panel.Panel.ON) as enable:
            window = desktop.Desktop(self.app)
            self.addCleanup(window.destroy)
            self.wait_for(lambda: window.panel.get_children())
            enable.assert_not_called()
            window.panel.get_children()[0].clicked()
            self.wait_for(lambda: not window.busy)
            enable.assert_called_once_with(self.settings.parent)
            self.assertEqual(window.panel.get_children(), [])
            self.assertEqual(original, self.settings.read_bytes())
            self.manager.assert_not_called()


if __name__ == "__main__":
    unittest.main(verbosity=2)
