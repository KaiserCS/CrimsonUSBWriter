# SPDX-License-Identifier: GPL-3.0-or-later
project('crimson-usb-writer', ['vala', 'c'], version: '0.1.1', license: 'GPL-3.0-or-later')
gnome = import('gnome')
windows = host_machine.system() == 'windows'
base = [dependency(windows ? 'gio-2.0' : 'gio-unix-2.0'), dependency('json-glib-1.0'), dependency('libsoup-3.0'),
        meson.get_compiler('c').find_library('m')]
model = files('image.vala', 'release.vala')
app = []
if windows
  add_project_arguments('-D', 'WINDOWS', language: 'vala')
  model += files('windows/drives.vala', 'windows/platform.c')
  app += import('windows').compile_resources('windows/app.rc',
    depend_files: files('windows/app.manifest', 'windows/app.ico'))
  test('Windows drive safeguards', executable('disk-test', 'windows/test-disk.c', dependencies: base))
else
  add_project_arguments('--pkg=posix', language: 'vala')
  model += files('drives.vala', 'linux.c')
endif
test('image and drive safeguards', executable('writer-test', model, 'test.vala', dependencies: base))
theme = files('crimson-gtk/theme.vala')
resources = gnome.compile_resources('crimson-gtk-resources', 'crimson-gtk/data/crimson-gtk.gresource.xml',
  source_dir: 'crimson-gtk/data', c_name: 'crimson_gtk')
resources += gnome.compile_resources('writer-resources', 'writer.gresource.xml')
executable('crimson-usb-writer', model, theme, resources, app, 'window.vala',
  dependencies: base + [dependency('gtk4', version: '>= 4.14')], install: true, win_subsystem: 'windows')
if not windows
  install_data('org.redstaros.USBWriter.desktop', install_dir: get_option('datadir') / 'applications')
  install_data('crimson-usb-writer.svg', install_dir: get_option('datadir') / 'icons/hicolor/scalable/apps')
endif
