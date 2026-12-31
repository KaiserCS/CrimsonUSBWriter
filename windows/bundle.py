#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Copy an .exe and every library it needs into a folder that runs on its own,
with the libraries' licences and links to their source code.

usage: bundle.py APP.EXE LIBRARIES OUTPUT_FOLDER

LIBRARIES is the folder made by fetch-libraries.py. Needs curl and zstd, as a few
packages leave out their licence, which is then read from their source archive.
"""
import glob, io, json, os, re, shutil, subprocess, sys, tarfile

if len(sys.argv) != 4:
    sys.exit(__doc__)
exe, root, out = sys.argv[1:]
prefix = os.path.join(root, "ucrt64")
objdump = os.environ.get("OBJDUMP", "x86_64-w64-mingw32-objdump")
if os.path.exists(out):
    sys.exit(f"{out} already exists")

owners = {}     # file in the libraries folder -> its package
for path in glob.glob(os.path.join(root, "packages", "*.json")):
    with open(path, encoding="utf-8") as text:
        package = json.load(text)
    for name in package["files"]:
        owners[name] = package

bundled = {}    # package name -> (package, files taken from it)

def take(source, folder):
    """Copy a library file and note which package it's from."""
    name = os.path.relpath(source, root).replace(os.sep, "/")
    package = owners.get(name)
    if package is None:
        sys.exit(f"{name} doesn't belong to any package, so its licence is unknown")
    bundled.setdefault(package["name"], (package, []))[1].append(os.path.basename(name))
    return shutil.copy(source, folder)

# ── files ──

# Windows' own DLLs aren't in this folder and are left out.
available = {n.lower(): os.path.join(prefix, "bin", n) for n in os.listdir(os.path.join(prefix, "bin"))
             if n.lower().endswith(".dll")}
modules = os.path.join(out, "lib", "gio", "modules")
os.makedirs(modules)
# For HTTPS. The proxy modules and the GnuTLS alternative aren't needed.
waiting = [shutil.copy(exe, out), take(os.path.join(prefix, "lib", "gio", "modules", "libgioopenssl.dll"), modules)]
done = set()
while waiting:
    text = subprocess.run([objdump, "-p", waiting.pop()], check=True, capture_output=True, text=True).stdout
    for name in re.findall(r"DLL Name: (\S+)", text):
        key = name.lower()
        if key in available and key not in done:
            done.add(key)
            waiting.append(take(available[key], out))

# Microsoft's runtime may not be shipped with a GPL program.
for name in done:
    if re.match(r"(msvcp|vcruntime|concrt|ucrtbase|api-ms-)", name):
        sys.exit(f"{name} is part of Microsoft's runtime and can't be bundled")

schemas = os.path.join(out, "share", "glib-2.0", "schemas")
os.makedirs(schemas)
for path in glob.glob(os.path.join(prefix, "share", "glib-2.0", "schemas", "org.gtk.gtk4.*")):
    take(path, schemas)
subprocess.run(["glib-compile-schemas", schemas], check=True)
shutil.copy(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "LICENSE"), os.path.join(out, "LICENSE.txt"))

# ── licences ──

def from_source(package):
    """The licence files at the top of the original source: {name: contents}."""
    data = subprocess.run(["curl", "-fsS", "--proto", "=https", "--retry", "4", package["source"]],
                          check=True, capture_output=True).stdout
    plain = subprocess.run(["zstd", "-dc"], input=data, check=True, capture_output=True).stdout
    found = {}
    with tarfile.open(fileobj=io.BytesIO(plain)) as archive:
        for member in archive.getmembers():
            if not re.search(r"\.(tar\.\w+|tgz)$", member.name) or not member.isfile():
                continue
            with tarfile.open(fileobj=io.BytesIO(archive.extractfile(member).read())) as original:
                for item in original:
                    match = re.fullmatch(r"(?:\./)?[^/]+/((?:COPYING|LICEN[SC]E)[\w.-]*)", item.name)
                    if match and item.isfile():
                        found[match[1]] = original.extractfile(item).read()
    return found

notices = os.path.join(out, "licenses")
os.makedirs(notices)
summary = ["""Crimson USB Writer is free software under the GNU General Public License,
version 3 or later (LICENSE.txt). Its source code is at
https://github.com/KaiserCS/CrimsonUSBWriter

This package also contains the third-party components below, each under its own
licence. The full texts are in the folder named after each component. "Source"
has the original source code with the build recipe and any patches. "Package" is
the exact build used here.
"""]
for name, (package, files) in sorted(bundled.items()):
    texts = [f for f in package["files"] if f.startswith("ucrt64/share/licenses/")]
    if not texts:
        found = from_source(package) or sys.exit(f"{name} ({package['license']}) has no licence text")
        os.makedirs(os.path.join(notices, name))
        for file, data in found.items():
            with open(os.path.join(notices, name, file), "wb") as target:
                target.write(data)
    for path in texts:
        # keep subfolders: some packages have several files with the same name
        target = os.path.join(notices, name, *path.split("/")[4:])
        os.makedirs(os.path.dirname(target), exist_ok=True)
        shutil.copy(os.path.join(root, path), target)
    summary.append(f"""{name} {package['version']}
  Licence: {package['license']}
  Files:   {', '.join(sorted(files))}
  Website: {package['homepage']}
  Source:  {package['source']}
  Package: {package['url']}
           SHA-256 {package['sha256']}
""")
with open(os.path.join(notices, "THIRD-PARTY.txt"), "w", encoding="utf-8") as text:
    text.write("\n".join(summary))

print(f"{len(done)} libraries and {len(bundled)} licence notices in {out}")
