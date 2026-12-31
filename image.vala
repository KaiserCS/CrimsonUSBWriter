// SPDX-License-Identifier: GPL-3.0-or-later
namespace Writer {
public delegate void Report (string phase, double fraction);

// Files and drives, implemented in linux.c and windows/platform.c. A handle is a
// file descriptor on Linux and a HANDLE on Windows, whose values fit in 32 bits.
[CCode (cprefix = "writer_", lower_case_cprefix = "writer_")]
namespace Platform {
    public enum Space { OK, FULL, UNSUPPORTED, FAILED }
    public extern int stage (string dir);
    public extern Space reserve (int handle, int64 size);
    public extern int64 read_at (int handle, [CCode (array_length_type = "gsize")] uint8[] buffer, int64 offset);
    public extern int64 write_at (int handle, [CCode (array_length_type = "gsize")] uint8[] buffer, int64 offset);
    public extern bool flush (int handle);
    public extern void close (int handle);
    public extern string last_error ();
}

private void write_all (int handle, uint8[] buffer, int64 offset) throws Error {
    int done = 0;
    while (done < buffer.length) {
        int64 n = Platform.write_at (handle, buffer[done:buffer.length], offset + done);
        if (n <= 0) throw new IOError.FAILED ("Write failed: %s", Platform.last_error ());
        done += (int) n;
    }
}

public string digest_line (string text, string name) throws Error {
    var line = text.chomp ();
    if (line.length < 64 || (line.length > 64 && line.substring (64) != "  " + name &&
                             line.substring (64) != " *" + name))
        throw new IOError.INVALID_DATA ("The checksum must identify this ISO.");
    for (int i = 0; i < 64; i++)
        if (!line[i].isxdigit ()) throw new IOError.INVALID_DATA ("Invalid SHA-256 checksum.");
    return line.substring (0, 64).ascii_down ();
}

public string small_text (InputStream input, Cancellable cancel, int limit = 4096) throws Error {
    var bytes = new uint8[limit + 1];
    size_t n;
    input.read_all (bytes, out n, cancel);
    if (n > limit || !((string) bytes).validate ((ssize_t) n))
        throw new IOError.INVALID_DATA ("Unexpected or oversized metadata.");
    bytes[n] = 0;
    return (string) bytes;
}

// Keep the exact bytes we verified on an anonymous file in the user's cache.
// Changing the original or replacing its path cannot change the write.
public class Image : Object {
    private int fd = -1;
    private Checksum hash = new Checksum (ChecksumType.SHA256);
    public string name { get; private set; }
    public string digest { get; private set; default = ""; }
    public string calculated { get; private set; default = ""; }
    public string? edition { get; private set; }
    public int64 size { get; private set; }
    public const int64 MAX_SIZE = 16LL * 1024 * 1024 * 1024;

    public Image (string name, int64 total) throws Error {
        this.name = name;
        if (total <= 0 || total > MAX_SIZE) throw new IOError.INVALID_DATA ("Invalid image size. The limit is 16 GiB.");
#if WINDOWS
        string base_dir = Environment.get_user_data_dir ();     // the cache folder there is Internet Explorer's
#else
        string base_dir = Environment.get_user_cache_dir ();
#endif
        var dir = Path.build_filename (base_dir, "crimson-usb-writer");
        if (DirUtils.create_with_parents (dir, 0700) != 0) throw new IOError.FAILED ("Cannot create the image cache.");
        fd = Platform.stage (dir);
        if (fd == -1) throw new IOError.FAILED ("Cannot create temporary image: %s", Platform.last_error ());
        reserve (dir, total);
    }

    // Fail before a long copy or download instead of partway through it.
    private void reserve (string dir, int64 total) throws Error {
        var space = Platform.reserve (fd, total);
        if (space == Platform.Space.OK) return;
        string reason = Platform.last_error ();
        uint64 available = File.new_for_path (dir).query_filesystem_info (FileAttribute.FILESYSTEM_FREE)
            .get_attribute_uint64 (FileAttribute.FILESYSTEM_FREE);
        // Some filesystems cannot reserve space, so compare the free space instead.
        if (space == Platform.Space.UNSUPPORTED && available >= total) return;
        if (space != Platform.Space.FAILED)
            throw new IOError.NO_SPACE ("Not enough space in %s. The image needs %s and %s is free.",
                Filename.display_name (dir), format_size (total), format_size (available));
        throw new IOError.FAILED ("Cannot reserve %s in %s: %s", format_size (total), Filename.display_name (dir), reason);
    }

    ~Image () { if (fd != -1) Platform.close (fd); }

    public static Image local (string path, Cancellable cancel, Report report) throws Error {
        var file = File.new_for_path (path);
        var side = File.new_for_path (path + ".sha256");
        if (!path.down ().has_suffix (".iso") || file.query_file_type (0, cancel) != FileType.REGULAR)
            throw new IOError.INVALID_DATA ("Choose a local .iso file.");
        string? expected = null;
        try {
            var info = side.query_info ("standard::type", FileQueryInfoFlags.NONE, cancel);
            if (info.get_file_type () != FileType.REGULAR)
                throw new IOError.INVALID_DATA ("The checksum must be a regular file.");
            expected = digest_line (small_text (side.read (cancel), cancel), file.get_basename ());
        } catch (IOError.NOT_FOUND e) {
            // A file chooser may only grant access to the selected ISO.
        }
        var length = file.query_info ("standard::size", 0, cancel).get_size ();
        var image = new Image (file.get_basename (), length);
        image.append (file.read (cancel), length, length, cancel, report);
        image.finish (expected);
        return image;
    }

    public void append (InputStream source, int64 length, int64 total, Cancellable cancel, Report report) throws Error {
        if (calculated != "" || length <= 0 || total > MAX_SIZE || length > total - size)
            throw new IOError.INVALID_DATA ("Invalid image size. The limit is 16 GiB.");
        var bytes = new uint8[1024 * 1024];
        int64 remaining = length;
        while (remaining > 0) {
            cancel.set_error_if_cancelled ();
            var n = (int) source.read (bytes[0:(int) int64.min (remaining, bytes.length)], cancel);
            if (n == 0) throw new IOError.INVALID_DATA ("Incomplete ISO.");
            write_all (fd, bytes[0:n], size);
            hash.update (bytes, n);
            size += n;
            remaining -= n;
            report ("Checking image", (double) size / total);
        }
    }

    public void finish (string? expected) throws Error {
        uint8[] header = new uint8[32774];
        if (size % 512 != 0 || Platform.read_at (fd, header, 0) != header.length ||
            header[510] != 0x55 || header[511] != 0xaa ||
            Memory.cmp ((uint8*) header + 32769, "CD001", 5) != 0)
            throw new IOError.INVALID_DATA ("Expected a hybrid bootable ISO image.");
        calculated = hash.get_string ();
        // Stable and development images can have identical filenames.
        // Only an exact content match identifies a previously checked build.
        switch (calculated) {
        case "955df51ba31c30732ec28b9d52e85215cfb346de5488962147c410a9800c8a97":
            edition = "Stable 26.12.7"; break;
        case "0477b235f8271bc76109e30a9e212755a06fa71f57bb1b15f13eb4c4378f87b1":
            edition = "Monoceros · development 0966ab53"; break;
        case "e0b1d0bab1e59e20d6057fc416d39b9922acaea27573ca2c304a5f8c63b79f5d":
            edition = "Monoceros · development 103db9f1"; break;
        }
        if (expected != null) check_digest (expected);
        else if (edition != null) digest = calculated;
    }

    public void check_digest (string expected) throws Error {
        if (calculated == "" || calculated != digest_line (expected.strip (), name))
            throw new IOError.INVALID_DATA ("SHA-256 mismatch. Check the image and its matching checksum.");
        digest = calculated;
    }

    // `started` becomes true just before the first byte is written to the target.
    public void transfer (int target, uint64 capacity, Cancellable cancel, Report report, ref bool started) throws Error {
        if (digest == "" || capacity < size) throw new IOError.INVALID_DATA ("Unverified image or insufficient space.");
        var bytes = new uint8[1024 * 1024];
        for (int64 done = 0; done < size;) {
            cancel.set_error_if_cancelled ();
            int n = (int) Platform.read_at (fd, bytes[0:(int) int64.min (bytes.length, size - done)], done);
            if (n <= 0) throw new IOError.FAILED ("Cannot read the staged image.");
            started = true;
            write_all (target, bytes[0:n], done);
            done += n;
            report ("Writing USB", (double) done / size);
        }
        report ("Flushing writes", 1);
        if (!Platform.flush (target)) throw new IOError.FAILED ("Could not flush the USB drive: %s", Platform.last_error ());
        verify (target, cancel, report);
    }

    public void verify (int target, Cancellable cancel, Report report) throws Error {
        var check = new Checksum (ChecksumType.SHA256);
        var bytes = new uint8[1024 * 1024];
        for (int64 done = 0; done < size;) {
            cancel.set_error_if_cancelled ();
            int n = (int) Platform.read_at (target, bytes[0:(int) int64.min (bytes.length, size - done)], done);
            if (n <= 0) throw new IOError.FAILED ("Could not read back the USB drive.");
            check.update (bytes, n);
            done += n;
            report ("Verifying USB", (double) done / size);
        }
        if (check.get_string () != digest) throw new IOError.INVALID_DATA ("USB verification failed. Do not boot this drive.");
    }
}
}
