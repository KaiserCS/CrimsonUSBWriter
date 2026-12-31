// SPDX-License-Identifier: GPL-3.0-or-later
using Writer;

class WriterWindow : Gtk.ApplicationWindow {
    private Gtk.Button local = Crimson.pill ("Choose ISO…");
    private Gtk.Button online = Crimson.pill ("Download latest");
    private Gtk.Button refresh = Crimson.pill ("Refresh");
    private Gtk.Button unmount = Crimson.pill ("Unmount");
    private Gtk.Button review = Crimson.pill ("Review drive…", true);
    private Gtk.Button cancel = Crimson.pill ("Cancel");
    private Gtk.DropDown drives = new Gtk.DropDown (null, null);
    private Gtk.Label source = Crimson.muted ("Choose a local ISO or download the latest stable x86_64 release from GitHub.");
    private Gtk.Box manual = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
    private Gtk.Entry expected = new Gtk.Entry ();
    private Gtk.Label hint = Crimson.muted ("Looking for removable USB drives…");
    private Gtk.Label status = Crimson.muted ("Writing replaces all partitions on the selected drive.");
    private Gtk.ProgressBar progress = new Gtk.ProgressBar ();
    private GenericArray<Target> targets = new GenericArray<Target> ();
    private Writer.Image? image;
    private Cancellable? task;
    private bool demo;
    private uint inhibit_id;
    private DBusConnection? bus;
    private uint rescan_id;
    private bool rescanning;
    private bool stale;

    public WriterWindow (Gtk.Application app, bool sample) {
        Object (application: app, title: "USB Writer");
        demo = sample;
        set_default_size (640, 518);
        var page = new Gtk.Box (Gtk.Orientation.VERTICAL, 14);
        page.margin_top = page.margin_bottom = 18;
        page.margin_start = page.margin_end = 22;
        var head = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 14);
        var icon = new Gtk.Image.from_resource ("/org/redstaros/USBWriter/crimson-usb-writer.svg");
        icon.pixel_size = 52;
        head.append (icon);
        var heading = new Gtk.Box (Gtk.Orientation.VERTICAL, 2);
        heading.append (Crimson.kicker ("Crimson Banner OS", true));
        heading.append (Crimson.display ("Create an installer USB"));
        head.append (heading);

        var first = Crimson.panel ();
        first.append (Crimson.kicker ("01   Installer image"));
        source.wrap_mode = Pango.WrapMode.WORD_CHAR;
        source.max_width_chars = 55;
        first.append (source);
        var choose = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
        choose.append (local);
        choose.append (online);
        first.append (choose);
        expected.placeholder_text = "Paste the published SHA-256";
        expected.update_property (Gtk.AccessibleProperty.LABEL, "Expected SHA-256 checksum", -1);
        expected.hexpand = true;
        var verify = Crimson.pill ("Verify", true);
        manual.append (expected);
        manual.append (verify);
        manual.visible = false;
        first.append (manual);
        expected.activate.connect (() => verify.activate ());
        verify.clicked.connect (() => {
            if (image == null || task != null) return;
            try {
                image.check_digest (expected.text);
                show_image ();
                update_buttons ();
            } catch (Error e) { status.label = e.message; }
        });
        page.append (first);

        var second = Crimson.panel ();
        second.append (Crimson.kicker ("02   USB drive"));
        var row = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
        drives.hexpand = true;
        drives.update_property (Gtk.AccessibleProperty.LABEL, "USB drive", -1);
        row.append (drives);
        row.append (unmount);
        row.append (refresh);
        second.append (row);
        hint.wrap = true;
        hint.wrap_mode = Pango.WrapMode.WORD_CHAR;
        hint.max_width_chars = 55;
        second.append (hint);
        page.append (second);
        progress.visible = false;
        progress.show_text = true;
        page.append (progress);
        status.wrap_mode = Pango.WrapMode.WORD_CHAR;
        page.append (status);
        var foot = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
        var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
        spacer.hexpand = true;
        foot.append (spacer);
        foot.append (cancel);
        foot.append (review);
        var scroll = new Gtk.ScrolledWindow ();
        scroll.hscrollbar_policy = Gtk.PolicyType.NEVER;
        scroll.child = Crimson.glass_page (this, page, head, foot);
        child = scroll;

        local.clicked.connect (() => choose_iso.begin ());
        online.clicked.connect (() => prepare (null));
        refresh.clicked.connect (scan);
        unmount.clicked.connect (unmount_selected);
        drives.notify["selected"].connect (update_buttons);
        review.clicked.connect (() => confirm.begin ());
        cancel.clicked.connect (() => {
            if (task != null) {
                task.cancel ();
                cancel.sensitive = false;
                status.label = "Stopping… Leave the drive connected.";
            }
        });
        close_request.connect (() => {
            if (task == null) return false;
            status.label = "Wait for the operation to finish or cancel it before closing.";
            return true;
        });
        if (demo) {
            source.label = "crimson-banner-26.12.7-x86_64.iso  ·  1.5 GB\nSHA-256 verified";
            drives.model = new Gtk.StringList ({ "Example USB  ·  16 GB  ·  /dev/sdX" });
            hint.label = "Only removable USB drives are listed.";
            status.label = "Preview only. No drives are accessed.";
            update_buttons ();
        } else {
            scan ();
            watch_drives.begin ();
        }
    }

    private Target? selected () {
        uint i = drives.selected;
        return i > 0 && i <= targets.length ? targets[i - 1] : null;
    }

    private void update_buttons () {
        bool free = task == null && !demo;
        local.sensitive = online.sensitive = refresh.sensitive = free;
        drives.sensitive = free && targets.length > 0;
        var target = selected ();
        review.sensitive = free && image != null && image.digest != "" && target != null &&
                           target.blocker == "" && target.size >= image.size;
        unmount.visible = target != null && target.mounts.length > 0;
        unmount.sensitive = free;
        if (image == null) local.add_css_class ("accent"); else local.remove_css_class ("accent");
        manual.sensitive = free;
        cancel.visible = task != null;
        cancel.sensitive = task != null && !task.is_cancelled ();
        if (demo || task != null) return;
        if (target != null && target.blocker != "")
            hint.label = target.blocker + (target.mounts.length > 0 ? " Unmount it to continue." : " Free it in Disks to continue.");
        else if (image != null && target != null && target.size < image.size)
            hint.label = "Too small. Choose a drive with at least %s bytes.".printf (image.size.to_string ());
        else hint.label = "Only removable USB drives are listed.";
    }

    private Cancellable start (string message) {
        task = new Cancellable ();
        status.label = message;
        progress.visible = true;
        progress.fraction = 0;
        update_buttons ();
        return task;
    }

    private void finish (string message) {
        task = null;
        if (inhibit_id != 0) { application.uninhibit (inhibit_id); inhibit_id = 0; }
        status.label = message;
        progress.visible = false;
        update_buttons ();
        if (stale) schedule_rescan ();
    }

    private void scan () {
        if (demo || task != null) return;
        stale = false;
        var job = start ("Checking USB drives…");
        new Thread<void*> ("scan", () => {
            GenericArray<Target>? result = null;
            string message = "Writing replaces all partitions on the selected drive.";
            try { result = discover (job); }
            catch (Error e) { message = "Cannot list drives. " + e.message; }
            Idle.add (() => {
                show_targets (result ?? new GenericArray<Target> ());
                finish (message);
                return Source.REMOVE;
            });
            return null;
        });
    }

    // Keep the selection while the same physical drive is still there.
    private void show_targets (GenericArray<Target> found) {
        bool changed = drives.model == null || found.length != targets.length;
        for (uint i = 0; !changed && i < found.length; i++)
            changed = !found[i].same (targets[i]) || found[i].blocker != targets[i].blocker;
        if (!changed) return;
        var previous = selected ();
        uint index = 0;
        var names = new Gtk.StringList (null);
        names.append (found.length == 0 ? "No available USB drives" : "Select a USB drive");
        for (uint i = 0; i < found.length; i++) {
            names.append (found[i].entry ());
            if (previous != null && previous.same (found[i])) index = i + 1;
        }
        targets = found;
        drives.model = names;
        drives.selected = index;
        update_buttons ();
    }

    // Follow drives as they're plugged in, removed, mounted and unmounted.
    private async void watch_drives () {
#if WINDOWS
        Timeout.add_seconds (3, () => { schedule_rescan (); return Source.CONTINUE; });
#else
        try { bus = yield Bus.get (BusType.SYSTEM); }
        catch (Error e) { return; }     // scan () reports this. Refresh still works.
        const string UDISKS = "org.freedesktop.UDisks2";
        const string MANAGER = "org.freedesktop.DBus.ObjectManager";
        foreach (var name in new string[] { "InterfacesAdded", "InterfacesRemoved" })
            bus.signal_subscribe (UDISKS, MANAGER, name, "/org/freedesktop/UDisks2", null, DBusSignalFlags.NONE,
                () => schedule_rescan ());
        foreach (var name in new string[] { ".Filesystem", ".Block", ".Encrypted", ".Drive" })
            bus.signal_subscribe (UDISKS, "org.freedesktop.DBus.Properties", "PropertiesChanged", null, UDISKS + name,
                DBusSignalFlags.NONE, () => schedule_rescan ());
#endif
    }

    // Plugging in one stick sends many signals. Look once they've settled.
    private void schedule_rescan () {
        stale = true;
        if (task != null || rescanning || rescan_id != 0) return;   // finish () or rescan () picks it up
        rescan_id = Timeout.add (400, () => {
            rescan_id = 0;
            rescan ();
            return Source.REMOVE;
        });
    }

    // Unlike scan (), leaves the status message and controls alone.
    private void rescan () {
        if (task != null || rescanning) return;
        rescanning = true;
        stale = false;
        new Thread<void*> ("rescan", () => {
            GenericArray<Target>? result = null;
            try { result = discover (new Cancellable ()); }
            catch (Error e) { debug ("Drive update: %s", e.message); }
            Idle.add (() => {
                rescanning = false;
                if (task != null) stale = true;
                else {
                    if (result != null) show_targets (result);
                    if (stale) schedule_rescan ();
                }
                return Source.REMOVE;
            });
            return null;
        });
    }

    private void unmount_selected () {
        var target = selected ();
        if (demo || task != null || target == null || target.mounts.length == 0) return;
        var job = start ("Unmounting. Leave the drive connected…");
        new Thread<void*> ("unmount", () => {
            GenericArray<Target>? result = null;
            string message = "Drive unmounted. Writing replaces all partitions on the selected drive.";
            try { target.unmount (job); }
            catch (Error e) {
                DBusError.strip_remote_error (e);
                message = job.is_cancelled () ? "Stopped waiting for the drive to unmount." : "Cannot unmount the drive. " + e.message;
            }
            try { result = discover (new Cancellable ()); }
            catch (Error e) { debug ("Drive update: %s", e.message); }
            Idle.add (() => {
                if (result != null) show_targets (result);
                finish (message);
                return Source.REMOVE;
            });
            return null;
        });
    }

    private async void choose_iso () {
        if (demo || task != null) return;
        var dialog = new Gtk.FileDialog ();
        dialog.title = "Choose a local ISO image";
        var filter = new Gtk.FileFilter ();
        filter.name = "ISO images";
        filter.add_suffix ("iso");
        var filters = new ListStore (typeof (Gtk.FileFilter));
        filters.append (filter);
        dialog.filters = filters;
        try {
            var file = yield dialog.open (this, null);
            if (file.get_path () == null) throw new IOError.FAILED ("Choose a local file.");
            prepare (file.get_path ());
        } catch (Gtk.DialogError.DISMISSED e) {
        } catch (Error e) { status.label = e.message; }
    }

    // Throttle updates from the worker, including on fast local SSDs.
    private int64 last_update;
    private void report (string phase, double fraction) {
        int64 now = get_monotonic_time ();
        if (fraction < 1 && now - last_update < 80000) return;
        last_update = now;
        Idle.add (() => {
            if (task != null && !task.is_cancelled ()) {
                progress.fraction = fraction;
                status.label = phase;
            }
            return Source.REMOVE;
        });
    }

    private void show_image () {
        manual.visible = image.digest == "";
        var label = "%s  ·  %s".printf (image.name, format_size (image.size));
        source.tooltip_text = image.calculated;
        if (manual.visible) {
            source.label = label + "\nCalculated SHA-256: " + image.calculated;
            status.label = "Image loaded. Verify it with the checksum from a trusted source before writing.";
            expected.grab_focus ();
        } else {
            source.label = label + "\n" + (image.edition == null ? "" : image.edition + "  ·  ") + "SHA-256 verified";
            status.label = "Check the drive carefully. All its partitions will be replaced.";
        }
    }

    private void prepare (string? path) {
        if (demo || task != null) return;
        image = null;
        manual.visible = false;
        expected.text = "";
        source.tooltip_text = null;
        drives.selected = 0;
        var job = start (path == null ? "Contacting GitHub…" : "Checking local ISO…");
        source.label = path == null ? "Latest stable release · Linux x86_64" : Path.get_basename (path);
        new Thread<void*> ("prepare", () => {
            Writer.Image? ready = null;
            string message = "Check the drive carefully. All its partitions will be replaced.";
            try {
                ready = path == null ? latest (job, report) : Writer.Image.local (path, job, report);
            } catch (Error e) { message = e.message; }
            Idle.add (() => {
                if (!job.is_cancelled ()) image = ready;
                finish (job.is_cancelled () ? "Image preparation cancelled." : message);
                if (image != null) show_image ();
                else source.label = path == null ? "Download incomplete." : Path.get_basename (path) + " · Not loaded";
                return Source.REMOVE;
            });
            return null;
        });
    }

    private async void confirm () {
        if (!review.sensitive || demo) return;
        var target = selected ();
        var iso = image;
        if (target == null || iso == null || iso.digest == "" || target.blocker != "" || target.size < iso.size) return;
        string warning = "%s\n\nAll files and partitions on this drive will be lost. Back up anything you need first.\n\nImage: %s".printf (target.label (), iso.name + (iso.edition == null ? "" : "\n" + iso.edition));
        if ((yield Crimson.ask (this, "Erase this USB drive?", warning, { "Cancel", "Erase and write" }, 0, 1, true)) != 1) return;
        if (task != null || image != iso) return;
        // The list may have been updated while the question was open.
        var current = selected ();
        if (current == null || !current.same (target) || current.blocker != "") {
            status.label = "The USB drive changed. Nothing was written. Check it and try again.";
            return;
        }
        inhibit_id = application.inhibit (this, Gtk.ApplicationInhibitFlags.SUSPEND, "Writing an installer USB");
        var job = start ("Requesting exclusive access…");
        new Thread<void*> ("write", () => {
            string result = "USB verified. Safely eject it before unplugging, then boot from USB.";
            bool started = false;
            try { target.write_image (iso, job, report, ref started); }
            catch (Error e) {
                DBusError.strip_remote_error (e);
                result = (job.is_cancelled () ? "Cancelled." : e.message) +
                         (started ? " The drive may be incomplete. Do not boot it." : " Nothing was written.");
            }
            Idle.add (() => {
                drives.selected = 0;
                finish (result);
                return Source.REMOVE;
            });
            return null;
        });
    }
}

int main (string[] args) {
    bool light = false, sample = false;
    string? shot = null;
    for (int i = 1; i < args.length; i++) {
        if (args[i] == "--light") light = true;
        else if (args[i] == "--sample") sample = true;
        else if (args[i] == "--screenshot" && i + 1 < args.length) { shot = args[++i]; sample = true; }
        else { print ("crimson-usb-writer [--sample] [--light] [--screenshot FILE]\n"); return 2; }
    }
    var app = new Gtk.Application ("org.redstaros.USBWriter", ApplicationFlags.NON_UNIQUE);
    app.activate.connect (() => {
        if (light) Crimson.Theme.apply_mode (Crimson.Mode.LIGHT); else Crimson.Theme.apply ();
        var win = new WriterWindow (app, sample);
        win.present ();
        if (shot != null) Timeout.add (900, () => { Crimson.save_screenshot (win, shot); app.quit (); return Source.REMOVE; });
    });
    return app.run (new string[] { args[0] });
}
