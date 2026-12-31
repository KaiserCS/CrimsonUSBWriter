#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Cross-build the Windows app and its installer on Linux. See README.md.
# usage: windows/build.sh LIBRARIES BUILD_FOLDER
set -eu
[ $# = 2 ] || { echo "usage: $0 LIBRARIES BUILD_FOLDER" >&2; exit 2; }
root=$(cd "$(dirname "$0")/.." && pwd)
libraries=$(cd "$1" && pwd)
mkdir "$2"
build=$(cd "$2" && pwd)
cat > "$build/cross.ini" <<END
[binaries]
c = 'x86_64-w64-mingw32-gcc'
vala = 'valac'
windres = 'x86_64-w64-mingw32-windres'
strip = 'x86_64-w64-mingw32-strip'
pkg-config = ['pkg-config', '--define-prefix']
glib-compile-resources = '$(command -v glib-compile-resources)'
[properties]
pkg_config_libdir = '$libraries/ucrt64/lib/pkgconfig'
[host_machine]
system = 'windows'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
END
meson setup "$build/meson" "$root" --cross-file "$build/cross.ini" --buildtype=release
meson compile -C "$build/meson"
x86_64-w64-mingw32-strip "$build/meson/crimson-usb-writer.exe"
version=$(meson introspect "$build/meson" --projectinfo | python3 -c 'import json,sys; print(json.load(sys.stdin)["version"])')
name="Crimson-USB-Writer-$version-x86_64"
python3 "$root/windows/bundle.py" "$build/meson/crimson-usb-writer.exe" "$libraries" "$build/$name"
(cd "$build" && python3 -m zipfile -c "$name.zip" "$name")
cd "$root/windows"
makensis -V2 "-DVERSION=$version" "-DSOURCE=$build/$name" "-DOUTPUT=$build/$name-setup.exe" installer.nsi
ls -lh "$build/$name.zip" "$build/$name-setup.exe"
