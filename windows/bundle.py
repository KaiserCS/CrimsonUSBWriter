#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Copy an .exe and every library it needs into a folder that runs on its own,
with the libraries' licences and links to their source code.

usage: bundle.py APP.EXE GTK_PREFIX OUTPUT_FOLDER

GTK_PREFIX is the Library folder of a conda environment. The licences come from
the environment's package cache, so build before cleaning that.
"""
import glob, json, os, re, shutil, subprocess, sys

exe, prefix, out = sys.argv[1:]
objdump = os.environ.get("OBJDUMP", "x86_64-w64-mingw32-objdump")
if os.path.exists(out):
    sys.exit(f"{out} already exists")

root = os.path.dirname(os.path.abspath(prefix))
owners = {}     # file in the environment -> its package
for path in glob.glob(os.path.join(root, "conda-meta", "*.json")):
    with open(path, encoding="utf-8") as text:
        package = json.load(text)
    for name in package["files"]:
        owners[name.lower()] = package
if not owners:
    sys.exit(f"{root} isn't a conda environment, so the libraries' licences can't be found")

bundled = {}    # package name -> (package, files taken from it)

def take(source, folder):
    """Copy a file out of the environment and note which package it's from."""
    name = os.path.relpath(os.path.abspath(source), root).replace(os.sep, "/")
    package = owners.get(name.lower())
    if package is None:
        sys.exit(f"{name} doesn't belong to any package, so its licence is unknown")
    bundled.setdefault(package["name"], (package, []))[1].append(os.path.basename(name))
    return shutil.copy(source, folder)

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
waiting += [take(os.path.join(source, n), modules) for n in tls]

done = set()
while waiting:
    text = subprocess.run([objdump, "-p", waiting.pop()], check=True, capture_output=True, text=True).stdout
    for name in re.findall(r"DLL Name: (\S+)", text):
        key = name.lower()
        if key in available and key not in done:
            done.add(key)
            waiting.append(take(available[key], out))

schemas = os.path.join(out, "share", "glib-2.0", "schemas")
os.makedirs(schemas)
for name in os.listdir(os.path.join(prefix, "share", "glib-2.0", "schemas")):
    if name.startswith("org.gtk.gtk4."):
        take(os.path.join(prefix, "share", "glib-2.0", "schemas", name), schemas)
subprocess.run(["glib-compile-schemas", schemas], check=True)
shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "LICENSE"), os.path.join(out, "LICENSE.txt"))

# ── licences ──

def licence_files(package):
    folder = os.path.join(package["extracted_package_dir"], "info", "licenses")
    return [p for p in sorted(glob.glob(os.path.join(folder, "**"), recursive=True)) if os.path.isfile(p)]

def sources(package):
    """The (addresses, SHA-256) of each source archive in the package's build recipe."""
    recipe = os.path.join(package["extracted_package_dir"], "info", "recipe")
    for name in ("rendered_recipe.yaml", "meta.yaml"):
        path = os.path.join(recipe, name)
        if not os.path.exists(path):
            continue
        with open(path, encoding="utf-8") as text:
            block = re.search(r"^( *)source:\n((?:\1[ -].*\n)+)", text.read(), re.M)
        if block:
            found = []
            for item in re.split(r"^(?=\s*- \w+: )", block[2], flags=re.M):     # one per archive
                addresses = re.findall(r"^\s*(?:- )?(?:url: )?(https?://\S+)$", item, re.M)
                digest = re.search(r"sha256: (\w+)", item)
                if addresses and digest:
                    found.append((addresses, digest[1]))
            return found
    return []

# Packages that come without a licence file. SQLite has no licence, only this notice.
SQLITE = "SQLite is in the public domain. See https://www.sqlite.org/copyright.html\n"
notices = os.path.join(out, "licenses")
os.makedirs(notices)
summary = ["""Crimson USB Writer is free software under the GNU General Public License,
version 3 or later (LICENSE.txt). Its source code is at
https://github.com/KaiserCS/CrimsonUSBWriter

This package also contains the third-party components below, each under its own
licence. The full texts are in the folder named after each component. "Source"
is the original source code. "Package" is the exact build used here, and contains
the build recipe and any patches applied to that source.
"""]
for name, (package, files) in sorted(bundled.items()):
    licence, folder = package.get("license", ""), os.path.join(notices, name)
    os.makedirs(folder)
    texts = licence_files(package)
    if not texts and licence.startswith("LGPL-"):
        # the same licence's text, from another library here
        for other, _ in bundled.values():
            if other.get("license") == licence and licence_files(other):
                texts = licence_files(other)
                break
    for path in texts:
        shutil.copy(path, folder)
    if not texts and name == "libsqlite":
        with open(os.path.join(folder, "NOTICE.txt"), "w", encoding="utf-8") as text:
            text.write(SQLITE)
    elif not texts:
        sys.exit(f"{name} ({licence}) has no licence text")
    origin = sources(package)
    if not origin:
        sys.exit(f"{name} has no source address")
    summary.append("\n".join([f"{name} {package['version']}", f"  Licence: {licence}",
                              f"  Files:   {', '.join(sorted(set(files)))}"] +
                             ["  Source:  " + "\n           ".join(addresses + [f"SHA-256 {digest}"]) for addresses, digest in origin] +
                             [f"  Package: {package['url']}\n"]))
with open(os.path.join(notices, "THIRD-PARTY.txt"), "w", encoding="utf-8") as text:
    text.write("\n".join(summary))

print(f"{len(done)} libraries and {len(bundled)} licence notices in {out}")
