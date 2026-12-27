#!/usr/bin/env bash
# Check the native static build and test installation without accounts or a network.
set -euo pipefail
dir=$(realpath "$1")
version=$2
arch=$(uname -m)
deb_arch=$(dpkg --print-architecture)
deb="$dir/llimit_${version}_${deb_arch}.deb"
rpm="$dir/llimit-${version/-/\~}-1.$arch.rpm"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

[[ $(dpkg-deb -f "$deb" Architecture) == "$deb_arch" ]]
[[ $(dpkg-deb -f "$deb" Version) == "$version" ]]
[[ $(rpm -qp --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}.rpm' "$rpm") == "${rpm##*/}" ]]
dpkg-deb -x "$deb" "$work/deb"
mkdir "$work/rpm"
(cd "$work/rpm" && rpm2cpio "$rpm" | cpio -id --quiet)

for format in deb rpm; do
  usr="$work/$format/usr"
  binary="$usr/bin/llimit"
  linkage="$(file -b "$binary")"
  echo "$format: $linkage"
  case "$arch:$linkage" in
    x86_64:*x86-64*|aarch64:*aarch64*) ;;
    *) echo "unexpected architecture for $arch" >&2; exit 1 ;;
  esac
  case "$linkage" in
    *"statically linked"* | *"static-pie linked"*) ;;
    *) echo "the packaged llimit is not statically linked" >&2; exit 1 ;;
  esac
  [[ $("$binary" --version) == "llimit $version "* ]]
  python3 -I scripts/test-llimit-secret-input.py "$binary"
  grep -Fxq 'ExecStart=/usr/bin/llimit daemon' "$usr/lib/systemd/user/llimit.service"
  grep -Fxq 'ExecStart=/usr/bin/llimit refresh' "$usr/lib/systemd/user/llimit-refresh.service"
  test -s "$usr/lib/systemd/user/llimit-refresh.timer"
  test -x "$usr/bin/llimit-tray"
  test -s "$usr/share/llimit/tray/llimit_tray.py"
  test -s "$usr/share/llimit/examples/waybar/llimit.jsonc"
  if [[ -f "${SOURCE:-.}/Packages/LLimitd/tray/llimit_desktop.py" ]]; then
    test -x "$usr/bin/llimit-desktop"
    test -s "$usr/share/icons/hicolor/scalable/apps/ch.lkmc.LLimit.svg"
    test -s "$usr/share/llimit/tray/desktop_setup.py"
    test -s "$usr/share/llimit/tray/llimit_desktop.py"
    desktop-file-validate "$usr/share/applications/ch.lkmc.LLimit.desktop" \
      "$work/$format/etc/xdg/autostart/llimit-setup.desktop"
    if [[ -d "${SOURCE:-.}/Packages/LLimitd/tray/gnome" ]]; then
      extension="$usr/share/gnome-shell/extensions/llimit@lkmc.ch"
      test -s "$usr/share/llimit/tray/gnome_panel.py"
      test -s "$extension/llimit-symbolic.svg"
      grep -Fq '"uuid": "llimit@lkmc.ch"' "$extension/metadata.json"
      node --input-type=module --check < "$extension/extension.js"
      test -s "$extension/status.js"
    fi
  fi
  for file in "$usr/share/doc/llimit/"{copyright,Third-Party-Notices.txt}; do
    grep -q 'Daniel Stenberg' "$file"
    grep -q 'BoringSSL' "$file"
    grep -q 'Unicode, Inc' "$file"
    grep -q 'Rich Felker' "$file"
  done
done

if [[ -d "${SOURCE:-.}/Packages/LLimitd/tray/gnome" ]]; then
  gjs -m "${SOURCE:-.}/Packages/LLimitd/tray/tests/gnome-status.js"
  if rpm -qp --requires "$rpm" | grep -F 'libappindicator'; then
    echo 'GNOME must work without libappindicator' >&2
    exit 1
  fi
fi

if [[ -f "${SOURCE:-.}/Packages/LLimitd/tray/llimit_desktop.py" ]]; then
  timeout 90 dbus-run-session -- xvfb-run -a /usr/bin/python3 -I scripts/test-llimit-desktop.py "$work/rpm"
fi

# The distributions' own registries, because Docker Hub rate-limits shared
# runners. zypper insists on a repository, so openSUSE installs with rpm, which
# checks the dependencies just the same.
for image in quay.io/fedora/fedora:45 registry.opensuse.org/opensuse/tumbleweed; do
  echo "== $image"
  for attempt in 1 2 3; do
    docker pull --quiet "$image" && break
    ((attempt < 3)) || exit 1
    sleep $((attempt * 15))
  done
  docker run --rm -i --network none -e VERSION="$version" "$image" bash -ec '
    cat > /tmp/llimit.rpm
    if command -v dnf >/dev/null; then
      dnf -y --disablerepo="*" install /tmp/llimit.rpm
    else
      rpm -i /tmp/llimit.rpm
    fi
    rpm -V llimit
    [[ $(llimit --version) == "llimit $VERSION "* ]]
    llimit paths
  ' < "$rpm"
done
