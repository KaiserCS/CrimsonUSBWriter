// SPDX-License-Identifier: GPL-3.0-or-later
using Writer;

private void quiet (string phase, double fraction) { assert (fraction >= 0 && fraction <= 1); }

private void round_trip (Writer.Image image) throws Error {
    int fd = Platform.stage (Environment.get_tmp_dir ());
    assert (fd != -1);
    var first = new uint8[1];
    try {
#if !WINDOWS
        assert (!matches_fd (fd, 1, 1, image.size));
#endif
        var job = new Cancellable ();
        bool started = false;
        try { image.transfer (fd, image.size - 1, job, quiet, ref started); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
        var stopped = new Cancellable ();
        stopped.cancel ();
        try { image.transfer (fd, image.size, stopped, quiet, ref started); assert_not_reached (); }
        catch (IOError.CANCELLED e) {}
        assert (Platform.read_at (fd, first, 0) == 0);
        assert (!started);
        image.transfer (fd, image.size, job, quiet, ref started);
        assert (started);
        assert (Platform.read_at (fd, first, image.size - 1) == 1 && Platform.read_at (fd, first, image.size) == 0);
        assert (Platform.write_at (fd, { 0x78 }, 510) == 1);
        try { image.verify (fd, job, quiet); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
    } finally { Platform.close (fd); }
}

private void images () throws Error {
    var bytes = new uint8[2099200];
    bytes[510] = 0x55;
    bytes[511] = 0xaa;
    Memory.copy ((uint8*) bytes + 32769, "CD001", 5);
    bytes[bytes.length - 1] = 42;
    var sum = Checksum.compute_for_data (ChecksumType.SHA256, bytes);
    string dir = DirUtils.make_tmp ("usb-writer-XXXXXX");
    var file = Path.build_filename (dir, "test.iso");
    var side = file + ".sha256";
    var job = new Cancellable ();
    foreach (int64 size in new int64[] { 0, Writer.Image.MAX_SIZE + 1 }) {
        try { new Writer.Image ("bad.iso", size); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
    }
    try {
        FileUtils.set_data (file, bytes);
        var alone = Writer.Image.local (file, job, quiet);
        assert (alone.calculated == sum && alone.digest == "");
        bool started = false;
        try { alone.transfer (-1, alone.size, job, quiet, ref started); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
        try { alone.check_digest (sum.substring (1)); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
        assert (alone.digest == "");
        alone.check_digest (sum.up ());
        assert (alone.digest == sum);
        round_trip (alone);
        FileUtils.set_contents (side, string.nfill (64, '0'));
        try { Writer.Image.local (file, job, quiet); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
        FileUtils.set_contents (side, sum + "  test.iso\n");
        var image = Writer.Image.local (file, job, quiet);
        assert (image.digest == sum && image.size == bytes.length);
        bytes[510] = 0;
        FileUtils.set_data (file, bytes);
        try { Writer.Image.local (file, job, quiet); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
        FileUtils.set_contents (side, Checksum.compute_for_data (ChecksumType.SHA256, bytes));
        try { Writer.Image.local (file, job, quiet); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
        round_trip (image);
        try { digest_line (sum + "  other.iso", "test.iso"); assert_not_reached (); }
        catch (IOError.INVALID_DATA e) {}
        assert (digest_line (sum.up () + " *test.iso", "test.iso") == sum);
    } finally { FileUtils.unlink (side); FileUtils.unlink (file); DirUtils.remove (dir); }
}

private void releases () throws Error {
    string name = "crimson-banner-1.2.3-x86_64.iso";
    string info = """{"tag_name":"v1.2.3","draft":false,"prerelease":false,"assets":[
        {"name":"ISO.part02","size":2},{"name":"ISO.sha256","size":100},{"name":"ISO.part01","size":3}]}""".replace ("ISO", name);
    var parts = new Release (info);
    assert (parts.files.length == 2 && parts.files[0] == name + ".part01" && parts.total == 5);
    var single = new Release (info.replace (".part02", ""));
    assert (single.files.length == 1 && single.total == 2);
    try { new Release (info.replace (".sha256", ".txt")); assert_not_reached (); }
    catch (IOError.INVALID_DATA e) {}
    try { new Release (info.replace ("false", "true")); assert_not_reached (); }
    catch (IOError.INVALID_DATA e) {}
}

#if !WINDOWS
private Variant props (string text) throws Error {
    return Variant.parse (VariantType.VARDICT, text, null, null);
}

private void safeguards () throws Error {
    var drive = props ("{'ConnectionBus': <'usb'>, 'Optical': <false>, 'MediaAvailable': <true>}");
    string flags = "{'HintSystem': <false>, 'HintIgnore': <false>, 'ReadOnly': <false>}";
    assert (eligible (drive, props (flags)));
    foreach (var key in new string[] { "HintSystem", "ReadOnly", "HintIgnore" })
        assert (!eligible (drive, props (flags.replace (key + "': <false>", key + "': <true>"))));
    assert (!eligible (drive, props ("{}")));
    assert (!eligible (props ("{'ConnectionBus': <'sata'>, 'MediaAvailable': <true>, 'Optical': <false>}"), props (flags)));
    var mounted = Variant.parse (new VariantType ("a{oa{sa{sv}}}"),
        "{'/part': {'org.freedesktop.UDisks2.Block': {'Drive': <objectpath '/disk'>}, 'org.freedesktop.UDisks2.Filesystem': {'MountPoints': <[b'/home']>}}}", null, null);
    var mounts = new GenericArray<string> ();
    assert (busy (mounted, "/disk", mounts) == "Mounted at /home." && busy (mounted, "/other") == "");
    assert (mounts.length == 1 && mounts[0] == "/part");
    // Unmounting isn't enough for these, so it must not be offered.
    foreach (var extra in new string[] { "Swapspace': {}", "Encrypted': {'CleartextDevice': <objectpath '/clear'>}" }) {
        var held = Variant.parse (new VariantType ("a{oa{sa{sv}}}"), mounted.print (false).replace ("}}}",
            "}}, '/held': {'org.freedesktop.UDisks2.Block': {'Drive': <objectpath '/disk'>}, 'org.freedesktop.UDisks2." + extra + "}}"), null, null);
        mounts = new GenericArray<string> ();
        assert (busy (held, "/disk", mounts) != "" && mounts.length == 0);
    }
    var locked = Variant.parse (new VariantType ("a{oa{sa{sv}}}"),
        "{'/part': {'org.freedesktop.UDisks2.Block': {'Drive': <objectpath '/disk'>}, 'org.freedesktop.UDisks2.Encrypted': {'CleartextDevice': <objectpath '/'>}}}", null, null);
    assert (busy (locked, "/disk") == "");
    var a = new Target ();
    a.sequence = 2; a.path = "/disk"; a.device = "/dev/sdz"; a.model = "USB"; a.size = 124; a.number = 10;
    var b = new Target ();
    b.sequence = 3; b.path = a.path; b.device = a.device; b.model = a.model; b.size = a.size; b.number = a.number;
    assert (!a.same (b));
    b.sequence = 2;
    assert (a.same (b));
}
#endif

int main (string[] args) {
    try {
#if !WINDOWS
        safeguards ();
#endif
        releases ();
        images ();
        if (args.length == 2 && args[1] == "--scan") {
            foreach (var target in discover (new Cancellable ()))
                print ("%s %s\n", target.label (), target.blocker);
        } else if (args.length == 2) {
            var cancel = new Cancellable ();
            var image = args[1] == "--latest" ? latest (cancel, quiet) : Writer.Image.local (args[1], cancel, quiet);
            print ("%s %s\n", image.name, image.digest);
            round_trip (image);
        }
        print ("Passed release selection, drive guards, staging, cancellation, readback and corruption checks.\n");
        return 0;
    } catch (Error e) { printerr ("%s\n", e.message); return 1; }
}
