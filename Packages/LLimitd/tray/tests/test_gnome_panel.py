"""The desktop may change only LLimit's own Shell extension, after consent."""
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import call, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import gnome_panel as panel
from desktop_setup import SetupError


class PanelTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        bus = patch.object(panel, "_call")
        self.call = bus.start()
        self.addCleanup(bus.stop)
        self.inactive = dict(path=str(panel.EXTENSION), state=2, canChange=True)
        self.active = dict(self.inactive, state=1)

    def test_session(self):
        for name, expected in (("GNOME", True), ("ubuntu:GNOME", True),
                               ("GNOME-Classic:GNOME", True), ("KDE", False), ("", False)):
            with patch.dict(os.environ, XDG_CURRENT_DESKTOP=name):
                self.assertEqual(panel.is_gnome(), expected)

    def test_check_does_not_enable_or_stop_anything(self):
        self.call.return_value = self.inactive
        self.assertEqual(panel.status(self.folder), panel.Panel.OFF)
        self.call.assert_called_once_with("GetExtensionInfo")

    def test_verify_activation_and_only_then_retire_running_tray(self):
        self.call.side_effect = [self.inactive, True, self.active]
        with patch("desktop_setup._systemctl", return_value=True) as service:
            self.assertEqual(panel.enable(self.folder), panel.Panel.ON)
            self.assertIn(call("stop", "llimit-tray.service"), service.call_args_list)
            self.assertNotIn("disable", str(service.call_args_list))
        self.assertEqual(self.call.call_args_list, [call("GetExtensionInfo"),
                                                   call("EnableExtension"), call("GetExtensionInfo")])

    def test_unrecognized_package_waits_for_a_single_login(self):
        self.call.return_value = {}
        with patch.object(panel, "EXTENSION", self.folder):
            self.assertEqual(panel.enable(self.folder), panel.Panel.PENDING)
            self.assertEqual(panel.status(self.folder), panel.Panel.PENDING)
            self.assertNotIn(call("EnableExtension"), self.call.call_args_list)
            with self.assertRaises(SetupError):
                panel.enable(self.folder, retry=True)
            self.assertEqual(panel.status(self.folder), panel.Panel.OFF)

    def test_no_changes_when_locked_incompatible_or_shadowed(self):
        for changes in [dict(canChange=False), dict(state=4), dict(state=3),
                        dict(path="/home/user/.local/share/gnome-shell/extensions/llimit@lkmc.ch")]:
            self.call.reset_mock()
            self.call.return_value = dict(self.inactive, **changes)
            with self.assertRaises(SetupError):
                panel.enable(self.folder)
            self.call.assert_called_once_with("GetExtensionInfo")

    def test_rejected_request_preserves_tray(self):
        self.call.side_effect = [self.inactive, False]
        with patch("desktop_setup._systemctl") as service:
            with self.assertRaises(SetupError):
                panel.enable(self.folder)
            service.assert_not_called()
