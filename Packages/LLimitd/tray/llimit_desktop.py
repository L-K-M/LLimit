#!/usr/bin/python3
"""LLimit desktop launcher, first-run account chooser and quota viewer."""

from __future__ import annotations

import os
import sys
import threading

import gi

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk, Pango

from desktop_setup import (CLI, ImportSession, SetupError, TrayError, config_dir, remember_prompt,
                           should_prompt, start_tracking)
from llimit_tray import format_metric, read_status

APP_ID = "ch.lkmc.LLimit"


def label(text, *, bold=False, dim=False, title=False):
    widget = Gtk.Label(xalign=0, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR)
    widget.set_max_width_chars(48)
    if title or bold:
        size = ' size="x-large"' if title else ""
        widget.set_markup(f'<span weight="bold"{size}>{GLib.markup_escape_text(text)}</span>')
    else:
        widget.set_text(text)
    if dim:
        widget.get_style_context().add_class("dim-label")
    return widget


def button(text, callback, *, primary=False):
    widget = Gtk.Button.new_with_mnemonic(text)
    if primary:
        widget.get_style_context().add_class("suggested-action")
    widget.connect("clicked", lambda _: callback())
    return widget


class Desktop(Gtk.ApplicationWindow):
    def __init__(self, app):
        super().__init__(application=app, title="LLimit", icon_name=APP_ID)
        self.set_default_size(510, 530)
        self.set_titlebar(Gtk.HeaderBar(title="LLimit", show_close_button=True))
        self.connect("delete-event", self.dismiss)
        self.connect("destroy", self.cleanup)
        self.session = None
        self.busy = False
        self.page = 0
        self.poll = None
        self.folder = config_dir()
        if (self.folder / "quota-settings.json").exists() and (self.folder / "desktop-seen").exists():
            self.overview()
        else:
            self.scan()

    def cleanup(self, *_):
        self.page += 1
        if self.session:
            self.session.close()
            self.session = None
        if self.poll:
            GLib.source_remove(self.poll)
            self.poll = None

    def dismiss(self, *_):
        if self.busy:
            return True
        try:
            remember_prompt(self.folder)
        except OSError:
            # A read-only home must not prevent closing the window.
            pass
        return False

    def work(self, task, done):
        """Keep child processes off the GTK thread, including systemctl."""
        page = self.page

        def deliver(value, error):
            if self.page == page:
                done(value, error)
            elif isinstance(value, ImportSession):
                value.close()
            return False

        def worker():
            try:
                result = task()
            except SetupError as error:
                GLib.idle_add(deliver, None, error)
            except (OSError, ValueError):
                GLib.idle_add(deliver, None, "Couldn’t open LLimit. Check your installation and try again.")
            else:
                GLib.idle_add(deliver, result, None)

        threading.Thread(target=worker, daemon=True).start()

    def layout(self, title, intro):
        self.cleanup()
        if self.get_child():
            self.get_child().destroy()
        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        self.add(root)
        scroll = Gtk.ScrolledWindow(vexpand=True, hscrollbar_policy=Gtk.PolicyType.NEVER)
        root.add(scroll)
        self.body = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=14, margin=22)
        scroll.add(self.body)
        heading = Gtk.Box(spacing=14)
        heading.add(Gtk.Image.new_from_icon_name(APP_ID, Gtk.IconSize.DIALOG))
        heading.add(label(title, title=True))
        self.body.add(heading)
        self.intro = label(intro)
        self.body.add(self.intro)
        self.content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=10)
        self.body.add(self.content)
        root.add(Gtk.Separator())
        self.footer = Gtk.Box(spacing=8, margin=12)
        root.add(self.footer)

    def scan(self):
        self.layout("Choose accounts to track", "Looking for logins on this computer…")
        self.footer.pack_end(button("_Close", self.close), False, False, 0)
        self.show_all()
        self.work(ImportSession, self.show_choices)

    def show_choices(self, session, error):
        self.session = session
        self.footer.pack_start(button("_Scan again", self.scan), False, False, 0)
        if error:
            self.intro.set_text(str(error))
            self.show_all()
            return
        active = session.scan["active"]
        choices = session.scan["choices"]
        self.checks = []
        if not choices and not active:
            self.intro.set_text("No supported logins found. Sign in to a tool such as Claude Code or Codex, then scan again.")
            self.content.add(Gtk.LinkButton.new_with_label(
                "https://github.com/L-K-M/LLimit/tree/main/Packages/LLimitd#usage", "Supported tools and account setup"))
            self.show_all()
            return
        message = []
        if active:
            message.append(f"LLimit already has {active} active account" + ("." if active == 1 else "s."))
        if any(not item["imported"] for item in choices):
            message.append("LLimit saves a local copy of each selected login and uses it to check quota with that provider.")
        self.intro.set_text(" ".join(message))
        if choices:
            rows = Gtk.ListBox(selection_mode=Gtk.SelectionMode.NONE)
            frame = Gtk.Frame()
            frame.add(rows)
            self.content.add(frame)
            for item in choices:
                check = Gtk.CheckButton(margin=10, hexpand=True)
                text = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, margin_start=8, spacing=2)
                name = item["name"]
                if item["imported"]:
                    name += "  ·  Already added"
                elif item["separate"]:
                    name += "  ·  Add separately"
                text.add(label(name, bold=True))
                text.add(label(item["source"], dim=True))
                check.get_accessible().set_name(name + ", " + item["source"])
                check.add(text)
                check.set_sensitive(not item["imported"])
                check.connect("toggled", lambda _: self.update_button())
                row = Gtk.ListBoxRow(activatable=False, selectable=False, can_focus=False)
                row.add(check)
                rows.add(row)
                self.checks.append(check)
        if not active and not any(check.get_sensitive() for check in self.checks):
            self.body.add(label("Your saved accounts are disabled or missing login details."))
            self.show_all()
            return
        self.body.add(label("Tracking will start now and at each login."))
        self.tray = Gtk.CheckButton.new_with_mnemonic("Show the _tray icon at login")
        self.tray.set_active(True)
        self.body.add(self.tray)
        self.apply = button("_Start tracking", self.confirm, primary=True)
        self.footer.pack_end(self.apply, False, False, 0)
        self.footer.reorder_child(self.apply, 0)
        self.update_button()
        self.show_all()
        first = next((check for check in self.checks if check.get_sensitive()), self.tray)
        first.grab_focus()

    def update_button(self):
        selecting = any(check.get_active() for check in self.checks)
        self.apply.set_label("_Import and start" if selecting or not self.session.scan["active"] else "_Start tracking")
        self.apply.set_sensitive(selecting or self.session.scan["active"] > 0)

    def confirm(self):
        indices = [index for index, check in enumerate(self.checks) if check.get_active()]
        session, self.session = self.session, None
        self.want_tray = self.tray.get_active()
        self.busy = True
        self.layout("Setting up LLimit", "Saving your selection…")
        self.show_all()
        self.work(lambda: session.save(indices), self.saved)

    def saved(self, _, error):
        if error:
            self.busy = False
            self.intro.set_text(str(error))
            self.footer.pack_end(button("_Scan again", self.scan, primary=True), False, False, 0)
            self.show_all()
            return
        self.start()

    def start(self):
        self.busy = True
        self.layout("Starting quota tracking", "Setting up background updates for your desktop…")
        self.show_all()
        self.work(lambda: start_tracking(self.want_tray), self.started)

    def started(self, _, error):
        self.busy = False
        if error:
            self.intro.set_text("Your accounts are saved. " + str(error))
            if isinstance(error, TrayError):
                self.footer.pack_start(button("_Skip tray", self.skip_tray), False, False, 0)
            self.footer.pack_end(button("_Try again", self.start, primary=True), False, False, 0)
            self.show_all()
            return
        try:
            remember_prompt(self.folder)
        except OSError:
            pass
        self.overview(started=True)

    def skip_tray(self):
        self.want_tray = False
        self.start()

    def overview(self, started=False):
        self.layout("Remaining quota", "Quota tracking is on." if started else "Reading quota…")
        self.footer.pack_start(button("_Accounts…", self.scan), False, False, 0)
        self.footer.pack_end(button("_Close", self.close), False, False, 0)
        if "GNOME" in os.environ.get("XDG_CURRENT_DESKTOP", "").upper() and (not started or self.want_tray):
            self.body.add(label("GNOME needs the AppIndicator extension to show tray icons.", dim=True))
            self.body.add(Gtk.LinkButton.new_with_label(
                "https://extensions.gnome.org/extension/615/appindicator-support/", "AppIndicator for GNOME"))
        self.show_all()
        self.just_started = started
        self.last_accounts = None
        self.reading = False
        self.refresh()
        self.poll = GLib.timeout_add_seconds(10, self.refresh)

    def refresh(self):
        if not self.reading:
            self.reading = True
            self.work(lambda: read_status(CLI), self.show_status)
        return True

    def show_status(self, status, error):
        self.reading = False
        if status is None or error:
            self.intro.set_text("Couldn’t read quota. LLimit will try again shortly.")
            return
        if not status.get("accounts") and status.get("class") != "error":
            if self.just_started:
                self.intro.set_text("Quota tracking is on. Waiting for the first update…")
            else:
                self.intro.set_text("No quota yet. Open Accounts to add a login or start tracking.")
            for child in self.content.get_children():
                child.destroy()
            self.last_accounts = None
            return
        self.just_started = False
        updated = (status.get("tooltip") or "").split("\n", 1)[0]
        self.intro.set_text(updated)
        accounts = status.get("accounts", [])
        if accounts == self.last_accounts:
            return
        self.last_accounts = accounts
        for child in self.content.get_children():
            child.destroy()
        for index, account in enumerate(accounts):
            if index:
                self.content.add(Gtk.Separator())
            self.content.add(label(account["name"], bold=True))
            if account.get("failed"):
                self.content.add(label(account.get("error") or "Couldn’t refresh this account."))
            if account.get("lastKnown"):
                self.content.add(label("Last known quota", dim=True))
            for metric in account["metrics"]:
                text = format_metric(metric)
                self.content.add(label(text))
                percent = metric.get("remainingPercent")
                if isinstance(percent, int) and not metric.get("unlimited"):
                    bar = Gtk.ProgressBar(fraction=max(0, min(100, percent)) / 100)
                    bar.get_accessible().set_name(text)
                    self.content.add(bar)
            if not account["metrics"] and not account.get("failed"):
                self.content.add(label("No limits reported", dim=True))
        self.content.show_all()


def main():
    if os.geteuid() == 0 or ("--autostart" in sys.argv and not should_prompt(config_dir())):
        return 0
    app = Gtk.Application(application_id=APP_ID)
    app.connect("activate", lambda app: (app.get_active_window() or Desktop(app)).present())
    return app.run([sys.argv[0]])


if __name__ == "__main__":
    sys.exit(main())
