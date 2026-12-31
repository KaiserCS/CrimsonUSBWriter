// SPDX-License-Identifier: GPL-3.0-or-later
// The Windows counterpart of ../drives.vala, with the same public interface.
namespace Writer {
[CCode (cprefix = "writer_disk_", lower_case_cprefix = "writer_disk_")]
namespace Disk {
    public enum Failure { NONE, CHANGED, IN_USE, OPEN, SECTOR }
    public extern int open (int number);
    public extern bool info (int handle, out string model, out string id, out uint64 size, out uint32 media);
    public extern bool alive (int handle, int number, uint32 media);
    public extern bool letters (int number, out string text);
    public extern void* begin (int handle, int number, uint32 media, uint64 size, int64 image, out int target, out Failure failure);
    public extern void end (void* session);
}

public class Target : Object {
    public string device = "";
    public string model = "";
    public string id = "";
    public string letters = "";
    public uint64 size;
    public int number;
    public uint32 media;
    // Opened without any access rights when the drive is listed. It stops working
    // when that drive is removed, even if another takes the same number.
    public int handle = -1;
    // Windows mounts nearly every stick, so volumes are locked when writing starts.
    public string blocker = "";
    public GenericArray<string> mounts = new GenericArray<string> ();

    ~Target () { if (handle != -1) Platform.close (handle); }

    public string label () {
        return "%s · %s · %s".printf (model, format_size (size), letters == "" ? device : letters);
    }
    public string entry () { return label (); }

    public bool same (Target other) {
        return number == other.number && size == other.size && media == other.media && id == other.id &&
               letters == other.letters && Disk.alive (handle, number, media) && Disk.alive (other.handle, number, media);
    }

    public void unmount (Cancellable cancel) throws Error {}

    public void write_image (Image image, Cancellable cancel, Report report, ref bool started) throws Error {
        if (image.size > size || image.digest == "") throw new IOError.INVALID_DATA ("Select a verified image and a larger drive.");
        int target;
        Disk.Failure failure;
        void* session = Disk.begin (handle, number, media, size, image.size, out target, out failure);
        string reason = Platform.last_error ();
        switch (failure) {
        case Disk.Failure.NONE: break;
        case Disk.Failure.CHANGED: throw new IOError.FAILED ("The USB drive is gone or changed. Select it again.");
        case Disk.Failure.IN_USE: throw new IOError.BUSY ("Another program is using the USB drive. Close its files and windows, then try again.");
        case Disk.Failure.SECTOR: throw new IOError.NOT_SUPPORTED ("This drive's sector size doesn't suit the image.");
        default: throw new IOError.FAILED ("Cannot open the USB drive: %s", reason);
        }
        try { image.transfer (target, size, cancel, report, ref started); }
        finally { Disk.end (session); }
    }
}

public GenericArray<Target> discover (Cancellable cancel) throws Error {
    var list = new GenericArray<Target> ();
    for (int i = 0; i < 64; i++) {
        cancel.set_error_if_cancelled ();
        var t = new Target ();
        t.handle = Disk.open (i);
        if (t.handle == -1) continue;
        t.number = i;
        t.device = "Disk %d".printf (i);
        // letters () is false for the disk Windows runs from.
        if (!Disk.info (t.handle, out t.model, out t.id, out t.size, out t.media) || !Disk.letters (i, out t.letters)) continue;
        if (t.model == "") t.model = "USB drive";
        list.add (t);
    }
    return list;
}
}
