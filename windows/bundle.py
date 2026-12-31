#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Copy an .exe and every library it needs into a folder that runs on its own.

usage: bundle.py APP.EXE GTK_PREFIX OUTPUT_FOLDER
"""
import os, re, shutil, subprocess, sys

exe, prefix, out = sys.argv[1:]
objdump = os.environ.get("OBJDUMP", "x86_64-w64-mingw32-objdump")
if os.path.exists(out):
    sys.exit(f"{out} already exists")

# The compiler runtime sits beside the prefix in a conda environment. Windows' own
# DLLs aren't in either folder and are left out.
available = {}
for folder in (os.path.dirname(os.path.normpath(prefix)), os.path.join(prefix, "bin")):
    for name in os.listdir(folder):
        # api-ms-* and ucrtbase are part of Windows 10 and later
        if name.lower().endswith(".dll") and not name.lower().startswith(("api-ms-", "ucrtbase")):
            available[name.lower()] = os.path.join(folder, name)

os.makedirs(out)
waiting = [shutil.copy(exe, out)]
modules = os.path.join(out, "lib", "gio", "modules")
os.makedirs(modules)
source = os.path.join(prefix, "lib", "gio", "modules")
tls = [n for n in os.listdir(source) if n.endswith(".dll")]
if not tls:
    sys.exit("glib-networking is missing: downloads need its TLS module")
waiting += [shutil.copy(os.path.join(source, n), modules) for n in tls]

done = set()
while waiting:
    text = subprocess.run([objdump, "-p", waiting.pop()], check=True, capture_output=True, text=True).stdout
    for name in re.findall(r"DLL Name: (\S+)", text):
        key = name.lower()
        if key in available and key not in done:
            done.add(key)
            waiting.append(shutil.copy(available[key], out))

schemas = os.path.join(out, "share", "glib-2.0", "schemas")
os.makedirs(schemas)
for name in os.listdir(os.path.join(prefix, "share", "glib-2.0", "schemas")):
    if name.startswith("org.gtk.gtk4."):
        shutil.copy(os.path.join(prefix, "share", "glib-2.0", "schemas", name), schemas)
subprocess.run(["glib-compile-schemas", schemas], check=True)
shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "LICENSE"), os.path.join(out, "LICENSE.txt"))
print(f"{len(done)} libraries in {out}")
