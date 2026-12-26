import Clutter from 'gi://Clutter';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Pango from 'gi://Pango';
import St from 'gi://St';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

import {quotaView} from './status.js';

function column() {
    // GNOME 48 replaced the vertical property with orientation.
    const direction = 'orientation' in St.BoxLayout.prototype
        ? {orientation: Clutter.Orientation.VERTICAL} : {vertical: true};
    return new St.BoxLayout({...direction, x_expand: true, style: 'spacing: 4px;'});
}

function label(text, style = '') {
    const widget = new St.Label({text, style, x_expand: true});
    widget.clutter_text.line_wrap = true;
    widget.clutter_text.line_wrap_mode = Pango.WrapMode.WORD_CHAR;
    widget.clutter_text.ellipsize = Pango.EllipsizeMode.NONE;
    return widget;
}

function openDesktop(accounts = false) {
    try {
        const argv = ['/usr/bin/llimit-desktop'];
        if (accounts)
            argv.push('--accounts');
        Gio.Subprocess.new(argv, Gio.SubprocessFlags.STDERR_SILENCE);
    } catch {
        Main.notifyError('Couldn’t open LLimit', 'Check your LLimit installation.');
    }
}

// All Shell work runs on the compositor thread. Only one asynchronous read
// or refresh may be outstanding. Refresh is a user unit so closing the Shell
// cannot interrupt credential updates or start another copy of the same job.
class QuotaReader {
    constructor(render) {
        this.render = render;
    }

    load(refresh = false) {
        if (this.child && !refresh)
            return;
        if (this.child) {
            // A user refresh takes precedence over an in-flight snapshot read.
            this.child.force_exit();
            this.clear();
        }
        const argv = refresh
            ? ['/usr/bin/systemctl', '--user', '--no-ask-password', 'start', 'llimit-refresh.service']
            : ['/usr/bin/llimit', 'status', '--json'];
        try {
            this.child = Gio.Subprocess.new(argv,
                Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
            this.deadline = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, refresh ? 120 : 10, () => {
                this.deadline = 0;
                this.child.force_exit();
                return GLib.SOURCE_REMOVE;
            });
            this.child.communicate_utf8_async(null, null, (child, result) => {
                if (child !== this.child)
                    return;
                this.clear();
                try {
                    const [, output] = child.communicate_utf8_finish(result);
                    if (!child.get_successful())
                        throw new Error();
                    if (refresh) {
                        this.load();
                        return;
                    }
                    this.render(quotaView(JSON.parse(output)));
                } catch {
                    this.render(null, refresh);
                }
            });
        } catch {
            this.clear();
            this.render(null, refresh);
        }
    }

    clear() {
        if (this.deadline)
            GLib.Source.remove(this.deadline);
        this.deadline = 0;
        this.child = null;
    }

    stop() {
        this.child?.force_exit();
        this.clear();
        this.render = null;
    }
}

export default class LLimit extends Extension {
    enable() {
        this._button = new PanelMenu.Button(0.5, 'LLimit');
        const panel = new St.BoxLayout({style_class: 'panel-status-menu-box'});
        panel.add_child(new St.Icon({
            gicon: new Gio.FileIcon({file: this.dir.get_child('llimit-symbolic.svg')}),
            style_class: 'system-status-icon',
        }));
        this._percent = new St.Label({y_align: Clutter.ActorAlign.CENTER});
        panel.add_child(this._percent);
        this._button.add_child(panel);

        const menu = this._button.menu;
        const content = new PopupMenu.PopupBaseMenuItem({reactive: false, can_focus: false});
        content.set_style_class_name('llimit-content');
        content.set_style('padding: 0.5em 1em;');
        const body = column();
        body.add_child(label('Remaining quota', 'font-weight: bold;'));
        this._subtitle = label('Reading quota…', 'font-size: 0.9em;');
        body.add_child(this._subtitle);
        this._accounts = column();
        body.add_child(new St.ScrollView({
            child: this._accounts, overlay_scrollbars: false,
            hscrollbar_policy: St.PolicyType.NEVER,
            style: 'max-height: 320px; width: 308px;',
        }));
        content.add_child(body);
        menu.addMenuItem(content);
        menu.addMenuItem(new PopupMenu.PopupSeparatorMenuItem());
        this._reader = new QuotaReader(this._render.bind(this));
        this._refresh = menu.addAction('Refresh now', () => {
            this._refresh.setSensitive(false);
            this._subtitle.text = 'Refreshing quota…';
            this._reader.load(true);
        });
        menu.addAction('Accounts…', () => openDesktop(true));
        menu.addAction('Open LLimit', () => openDesktop());
        menu.connect('open-state-changed', (_menu, open) => {
            if (open)
                this._reader.load();
        });
        Main.panel.addToStatusArea(this.uuid, this._button);
        this._reader.load();
        this._poll = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 60, () => {
            this._reader.load();
            return GLib.SOURCE_CONTINUE;
        });
    }

    _render(view, refreshFailed) {
        this._refresh.setSensitive(true);
        if (!view) {
            this._subtitle.text = refreshFailed ? 'Refresh failed. Try again.' : 'Can’t read quota. Try refreshing.';
            if (refreshFailed)
                Main.notifyError('LLimit couldn’t refresh quota', 'Open LLimit to check your accounts.');
            this._percent.text = '!';
            this._button.accessible_name = 'LLimit needs attention';
            return;
        }
        this._percent.text = view.panel;
        this._button.accessible_name = 'LLimit remaining quota ' + view.panel;
        this._subtitle.text = view.subtitle;
        this._accounts.destroy_all_children();
        for (const account of view.accounts) {
            this._accounts.add_child(label(account.name, 'padding-top: 0.65em; font-weight: bold;'));
            for (const note of account.notes)
                this._accounts.add_child(label(note));
            for (const metric of account.metrics) {
                const row = new St.BoxLayout({style: 'spacing: 1em;'});
                row.add_child(label(metric.label));
                const value = label(metric.value);
                value.x_align = Clutter.ActorAlign.END;
                row.add_child(value);
                this._accounts.add_child(row);
                if (metric.reset)
                    this._accounts.add_child(label(metric.reset, 'font-size: 0.9em;'));
            }
        }
    }

    disable() {
        GLib.Source.remove(this._poll);
        this._reader.stop();
        this._button.destroy();
        this._button = this._percent = this._accounts = this._subtitle = this._refresh = this._reader = null;
    }
}
