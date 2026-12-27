Name:           llimit
Version:        %{llimit_version}
Release:        1
Summary:        LLM subscription quota tracking for Linux status bars
License:        Unlicense AND (Apache-2.0 WITH Swift-exception) AND Unicode-3.0 AND curl AND OpenSSL AND ISC AND MIT AND Zlib AND BSD-3-Clause
URL:            https://github.com/L-K-M/LLimit
Requires:       ca-certificates
%if 0%{?llimit_desktop}
# Supply the chooser and tray on graphical systems. Keep the static CLI
# usable on minimal servers with no desktop packages installed. openSUSE has
# the GTK bindings in packages of their own, and its GTK library also answers
# to the name gtk3.
%if 0%{?llimit_gnome}
Requires:       ((python3-gobject and (girepository-1_0 if rpm-config-SUSE else gobject-introspection) and (typelib-1_0-Gtk-3_0 if rpm-config-SUSE else gtk3)) if (gtk4 or gtk3 or xdg-desktop-portal or plasma-workspace))
Recommends:     ((typelib-1_0-AyatanaAppIndicator3-0_1 if rpm-config-SUSE else libappindicator-gtk3) if (plasma-workspace or plasma6-workspace or cinnamon or xfce4-panel or mate-panel))
%else
Requires:       ((python3-gobject and gobject-introspection and libappindicator-gtk3) if (gtk3 or gtk4 or xdg-desktop-portal or plasma-workspace))
%endif
%endif
Suggests:       python3-gobject
Suggests:       gobject-introspection
Suggests:       libappindicator-gtk3

%description
Track remaining LLM subscription quota with a CLI, a refresh daemon,
systemd user units, status bar examples and an optional tray icon.
%if 0%{?llimit_desktop}
Open LLimit to choose local accounts and start tracking at login.
%endif

%install
mkdir -p "%{buildroot}"
cp -a "%{_topdir}/../payload/usr" "%{buildroot}/"

%if 0%{?llimit_desktop}
cp -a "%{_topdir}/../payload/etc" "%{buildroot}/"
%endif

%files
%if 0%{?llimit_gnome}
/usr/share/gnome-shell/extensions/llimit@lkmc.ch
%endif
%if 0%{?llimit_desktop}
/usr/bin/llimit-desktop
/usr/share/applications/ch.lkmc.LLimit.desktop
/usr/share/icons/hicolor/scalable/apps/ch.lkmc.LLimit.svg
/etc/xdg/autostart/llimit-setup.desktop
%endif
/usr/bin/llimit
/usr/bin/llimit-tray
/usr/lib/systemd/user/llimit*.service
/usr/lib/systemd/user/llimit-refresh.timer
/usr/share/llimit
%dir /usr/share/doc/llimit
%doc /usr/share/doc/llimit/README.md
%license /usr/share/doc/llimit/copyright
%license /usr/share/doc/llimit/Third-Party-Notices.txt
