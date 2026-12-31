#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Download the Windows builds of the app's libraries from MSYS2 (UCRT64).

usage: fetch-libraries.py OUTPUT_FOLDER

Every package is checked against the SHA-256 in MSYS2's package index. The folder
gets the libraries in ucrt64 and a record of each package in packages, which
bundle.py uses for the licences. Needs curl, tar and zstd.
"""
import concurrent.futures, hashlib, io, json, os, re, subprocess, sys, tarfile

SITE = "https://repo.msys2.org/mingw/ucrt64/"
PREFIX = "mingw-w64-ucrt-x86_64-"
WANTED = ["gtk4", "json-glib", "libsoup3", "glib-networking", "librsvg"]
# Only needed to build packages or run tools, never by the app's libraries.
SKIPPED = {"python", "adwaita-icon-theme", "gsettings-desktop-schemas"}

if len(sys.argv) != 2:
    sys.exit(__doc__)
out = sys.argv[1]
os.makedirs(os.path.join(out, "packages"))

def fetch(name):
    return subprocess.run(["curl", "-fsS", "--proto", "=https", "--retry", "4", SITE + name],
                          check=True, capture_output=True).stdout

def unpack(data):
    plain = subprocess.run(["zstd", "-dc"], input=data, check=True, capture_output=True).stdout
    return tarfile.open(fileobj=io.BytesIO(plain))

index, providers = {}, {}
with unpack(fetch("ucrt64.db.tar.zst")) as archive:
    for member in archive:
        if os.path.basename(member.name) != "desc":
            continue
        fields = {}
        for block in archive.extractfile(member).read().decode().strip().split("\n\n"):
            key, *values = block.split("\n")
            fields[key.strip("%")] = values
        index[fields["NAME"][0]] = fields
        for name in fields.get("PROVIDES", []):
            providers.setdefault(re.split("[<>=]", name)[0], fields["NAME"][0])

chosen, waiting = {}, [PREFIX + name for name in WANTED]
while waiting:
    name = re.split("[<>=]", waiting.pop())[0]
    name = name if name in index else providers.get(name) or sys.exit(f"MSYS2 has no package {name}")
    if name in chosen or name.removeprefix(PREFIX) in SKIPPED:
        continue
    chosen[name] = index[name]
    waiting += index[name].get("DEPENDS", [])

def download(name):
    fields = chosen[name]
    data = fetch(fields["FILENAME"][0])
    if hashlib.sha256(data).hexdigest() != fields["SHA256SUM"][0]:
        sys.exit(f"{name}: the download doesn't match MSYS2's checksum")
    return name, data

with concurrent.futures.ThreadPoolExecutor(6) as pool:
    for name, data in pool.map(download, sorted(chosen)):
        fields = chosen[name]
        with unpack(data) as archive:
            members = [m for m in archive.getmembers() if m.name.startswith("ucrt64/")]
            archive.extractall(out, members, filter="data")
        version = fields["VERSION"][0]
        record = {
            "name": name.removeprefix(PREFIX),
            "version": version,
            "license": " AND ".join(l.removeprefix("spdx:") for l in fields.get("LICENSE", [])),
            "homepage": fields.get("URL", [""])[0],
            "url": SITE + fields["FILENAME"][0],
            "sha256": fields["SHA256SUM"][0],
            "source": f"https://repo.msys2.org/mingw/sources/{fields['BASE'][0]}-{version}.src.tar.zst",
            "files": [m.name for m in members if not m.isdir()],
        }
        with open(os.path.join(out, "packages", record["name"] + ".json"), "w", encoding="utf-8") as text:
            json.dump(record, text, indent=1)
print(f"{len(chosen)} packages in {out}")
