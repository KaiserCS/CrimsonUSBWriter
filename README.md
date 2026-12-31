# Crimson USB Writer

Create a bootable Crimson Banner OS installer on a removable USB flash drive.
This standalone Linux utility checks an ISO before writing and verifies
the USB contents afterward. It works offline with a local image or can
download the latest stable [Crimson Banner OS release](https://github.com/KaiserCS/CrimsonBannerOS/releases/latest).

**Development status** — Version 0.1.1 has been tested with disposable files.
Physical USB writing and boot testing are still pending.

## Use it

Run `crimson-usb-writer` as your normal desktop user. For the standalone
executable, run `./crimson-usb-writer` from its directory. The Arch package
adds **USB Writer** to the applications menu. The x86_64 AppImage uses the
host GTK and other runtime libraries listed below. If FUSE mounting is
unavailable, run `./Crimson-USB-Writer-0.1.1-x86_64.AppImage --appimage-extract-and-run`.

1. Choose **Download latest** to fetch the latest stable x86_64 Linux ISO and
   checksum from the project's GitHub release. Only this button uses the
   network. Split release assets are joined in numerical order and checked
   against the complete image digest.
2. Alternatively use **Choose ISO** for an existing image, including a development
   build. The app loads the ISO even when the checksum is elsewhere.
   If a matching file such as `installer.iso.sha256` is beside `installer.iso`,
   the app checks it and rejects mismatches. Without that file, it recognizes
   the stable 26.12.7 release and Monoceros builds 0966ab53 and 103db9f1 by
   SHA-256. These three images have the same filename but different contents.
   For any other image, paste the publisher's SHA-256 and press **Verify**.
   Never use the calculated value itself as the expected checksum.
   For a local split image, merge the parts first.
   Use a trusted source. An unsigned checksum detects damage but cannot prove
   who published the image. The app checks the hybrid boot and ISO markers,
   not whether a particular computer can boot the image.
3. Leave enough free space in your user cache for one copy of the ISO. The
   app reserves this space before copying or downloading. The
   verified copy lives in an unlinked temporary file until you replace the
   image or close the app. Images larger than 16 GiB are rejected.
4. Back up the target and disconnect unrelated removable drives. Select the
   drive by model, capacity and device path. The list follows drives as they
   are connected and removed. A drive marked **In use** cannot be written.
   If it is mounted, press **Unmount** and leave the stick connected. Free
   swap or unlocked encrypted volumes in Disks. Fixed USB disks and internal
   drives are excluded.
5. Choose **Review drive** and recheck the image and drive. **Erase and write**
   destroys the target's existing partition layout and data. This is not a
   secure erase of unused space. Cancel is the default. UDisks may request
   authentication through the session's polkit agent.
6. Leave the drive connected through the write, flush and SHA-256 readback.
   After success, safely eject it and use your computer's boot menu.
   Cancellation or failure after writing starts can leave the drive unusable.
   Recreate the installer from the beginning before attempting to boot it.

## Windows (experimental)

The Windows version needs 64-bit Windows 10 or later and asks for administrator
rights, because Windows requires them to write to a whole drive. It lists
removable USB drives by model, capacity and drive letter, and never the disk
Windows runs from. Instead of an **Unmount** step, it locks the drive's volumes
when writing starts and stops if another program is using them.

**It has only been run in Wine, against pretend disks.** Writing to a real drive
on Windows has not been tested. The installer is not code signed, so Windows
will warn about an unknown publisher.

Build it on Linux with the tools below plus the MinGW-w64 x86_64 GCC, NSIS,
Python 3.12+, curl and zstd. The first command downloads Windows builds of the
libraries from [MSYS2](https://www.msys2.org):

```sh
windows/fetch-libraries.py windows-libraries
windows/build.sh windows-libraries build-windows
```

This creates a portable zip and a setup program in `build-windows`. Both contain
the bundled libraries' licences and source links in `licenses`, listed in
`THIRD-PARTY.txt`. The build stops if a library's licence can't
be found, or if it would include Microsoft's runtime, which may not be shipped
with a GPL program. The tests are
`writer-test.exe` and `disk-test.exe` in `build-windows/meson`. Run them from the
unpacked app folder so they find its libraries.

## Build and test

Use a recent Linux system with GTK 4.14+, GLib/GIO, JSON-GLib, libsoup 3,
SVG support, UDisks2, polkit and a kernel with disk sequence numbers. The
app uses UDisks2 Block.OpenDevice and Linux BLKGETDISKSEQ. It accepts
removable USB disks named /dev/sd… and refuses an unidentifiable drive.

With Git, Vala, Meson, Ninja, pkg-config and a C compiler installed, run

```sh
git clone https://github.com/KaiserCS/CrimsonUSBWriter.git
cd CrimsonUSBWriter
meson setup build --buildtype=release
meson compile -C build
meson test -C build --print-errorlogs
build/crimson-usb-writer
```

For Arch or CachyOS, run `makepkg -s` from the repository root.
Install the resulting package with pacman only if you want system integration.

The tests use disposable regular files. For a full image test, pass an ISO
path to `build/writer-test` or use `--latest` to exercise the live
download. These tests require free space for the staged image and the test
copy. The optional `--scan` check lists removable USB drives without opening
them for writing. Run the GUI with `--sample` for a noninteractive preview.

Physical-device authorization, write and boot testing remain outstanding.
Use only a disposable test stick for hardware validation. Test cancellation,
removal and replacement before authorization, and full readback and boot.


## License and shared components

USB Writer is licensed under [GPL-3.0-or-later](LICENSE).
The GTK theme and styles in [crimson-gtk](crimson-gtk) come from
[Crimson Banner OS at 103db9f1](https://github.com/KaiserCS/CrimsonBannerOS/tree/103db9f1b55e7267e7ccf79e73a6850f13878186/crimson-gtk).
They are included so this repository builds independently.
