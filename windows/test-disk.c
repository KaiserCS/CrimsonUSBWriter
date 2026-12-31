// SPDX-License-Identifier: GPL-3.0-or-later
// Runs the drive safeguards in platform.c against pretend disks: \\.\PhysicalDrive0
// is an internal disk and PhysicalDrive1 a USB stick backed by a temporary file.
// No real disk is opened.
#include <windows.h>
#include <winioctl.h>
#include <stdio.h>

static struct { BOOL usb, removable, readonly, gone, busy, system, swapped_on_lock; DWORD media, sector; } fake;
static wchar_t image[MAX_PATH];
static HANDLE volume = INVALID_HANDLE_VALUE;
static int locks, dismounts;

static HANDLE fake_open(const wchar_t *path, DWORD access, DWORD share, void *a, DWORD how, DWORD flags, HANDLE t)
{
    if (wcscmp(path, L"\\\\.\\PhysicalDrive1") == 0 && !fake.gone)
        return CreateFileW(image, access, share, a, how, flags, t);
    if (wcscmp(path, L"\\\\?\\Volume{stick}") == 0) return volume = CreateFileW(L"NUL", access, share, a, how, 0, t);
    SetLastError(ERROR_FILE_NOT_FOUND);
    return INVALID_HANDLE_VALUE;
}

static BOOL fake_control(HANDLE h, DWORD code, void *in, DWORD in_size, void *out, DWORD out_size, DWORD *n, void *o)
{
    if (fake.gone) { SetLastError(ERROR_DEVICE_NOT_CONNECTED); return FALSE; }
    switch (code) {
    case IOCTL_STORAGE_QUERY_PROPERTY: {
        STORAGE_DEVICE_DESCRIPTOR *d = out;
        d->BusType = fake.usb ? BusTypeUsb : BusTypeSata;
        d->RemovableMedia = fake.removable;
        d->ProductIdOffset = 100;
        strcpy((char *) out + 100, "Stick  ");
        return TRUE; }
    case IOCTL_STORAGE_CHECK_VERIFY2: *(ULONG *) out = fake.media; return TRUE;
    case IOCTL_DISK_IS_WRITABLE: return !fake.readonly;
    case IOCTL_DISK_GET_DRIVE_GEOMETRY_EX:
        ((DISK_GEOMETRY_EX *) out)->DiskSize.QuadPart = 1 << 20;
        ((DISK_GEOMETRY_EX *) out)->Geometry.BytesPerSector = fake.sector;
        return TRUE;
    case IOCTL_STORAGE_GET_DEVICE_NUMBER:
        ((STORAGE_DEVICE_NUMBER *) out)->DeviceType = FILE_DEVICE_DISK;
        ((STORAGE_DEVICE_NUMBER *) out)->DeviceNumber = 1;
        return TRUE;
    case FSCTL_LOCK_VOLUME:
        if (fake.busy) return FALSE;
        if (fake.swapped_on_lock) fake.media++;
        locks++; return TRUE;
    case FSCTL_DISMOUNT_VOLUME: dismounts++; return TRUE;
    case IOCTL_DISK_UPDATE_PROPERTIES: return TRUE;
    }
    return FALSE;
}

static HANDLE fake_first(wchar_t *root, DWORD n) { wcscpy(root, L"\\\\?\\Volume{stick}\\"); return (HANDLE) 1; }
static BOOL fake_next(HANDLE f, wchar_t *root, DWORD n) { return FALSE; }
static BOOL fake_done(HANDLE f) { return TRUE; }
static BOOL fake_names(const wchar_t *root, wchar_t *names, DWORD size, DWORD *n) { memcpy(names, L"E:\\\0", 5 * sizeof(wchar_t)); return TRUE; }
static BOOL fake_system(const wchar_t *mount, wchar_t *name, DWORD n)
{ wcscpy(name, fake.system ? L"\\\\?\\Volume{stick}\\" : L"\\\\?\\Volume{windows}\\"); return TRUE; }
static void fake_sleep(DWORD ms) {}

#define CreateFileW fake_open
#define DeviceIoControl fake_control
#define FindFirstVolumeW fake_first
#define FindNextVolumeW fake_next
#define FindVolumeClose fake_done
#define GetVolumePathNamesForVolumeNameW fake_names
#define GetVolumeNameForVolumeMountPointW fake_system
#define Sleep fake_sleep
#include "platform.c"

static void reset(void)
{
    memset(&fake, 0, sizeof fake);
    fake.usb = fake.removable = TRUE;
    fake.media = 3; fake.sector = 512;
    locks = dismounts = 0;
}

static gboolean listed(void)
{
    char *model, *id, *letters = NULL;
    guint64 size; guint32 media;
    int fd = writer_disk_open(1);
    gboolean ok = fd != -1 && writer_disk_info(fd, &model, &id, &size, &media) && writer_disk_letters(1, &letters);
    if (ok) g_assert(!strcmp(model, "Stick") && !strcmp(letters, "E:") && size == 1 << 20 && media == 3);
    if (fd != -1) writer_close(fd);
    return ok;
}

static int attempt(int held, guint64 size, gint64 length)
{
    int fd, failure;
    Session *s = writer_disk_begin(held, 1, 3, size, length, &fd, &failure);
    g_assert((s != NULL) == (failure == NONE) && (fd != -1) == (failure == NONE));
    if (s) {
        guint8 data[4096], back[4096];
        memset(data, 0x5a, sizeof data);
        g_assert(locks == 1 && dismounts == 1);
        g_assert(writer_write_at(fd, data, 4096, 8192) == 4096 && writer_flush(fd));
        g_assert(writer_read_at(fd, back, 4096, 8192) == 4096 && !memcmp(data, back, 4096));
        writer_disk_end(s);
    }
    return failure;
}

int main(void)
{
    wchar_t dir[MAX_PATH];
    GetTempPathW(MAX_PATH, dir);
    GetTempFileNameW(dir, L"usb", 0, image);
    reset(); g_assert(listed());
    fake.usb = FALSE; g_assert(!listed());
    reset(); fake.removable = FALSE; g_assert(!listed());
    reset(); fake.readonly = TRUE; g_assert(!listed());
    reset(); fake.system = TRUE; g_assert(!listed());
    reset();
    int held = writer_disk_open(1);
    g_assert(writer_disk_open(0) == -1);
    g_assert(attempt(held, 1 << 20, 4096) == NONE);
    reset(); g_assert(attempt(held, 2 << 20, 4096) == CHANGED);
    reset(); fake.busy = TRUE; g_assert(attempt(held, 1 << 20, 4096) == IN_USE);
    reset(); fake.media = 4; g_assert(attempt(held, 1 << 20, 4096) == CHANGED && locks == 0);
    reset(); fake.swapped_on_lock = TRUE; g_assert(attempt(held, 1 << 20, 4096) == CHANGED);
    reset(); fake.gone = TRUE; g_assert(attempt(held, 1 << 20, 4096) == CHANGED);
    reset(); fake.sector = 4096; g_assert(attempt(held, 1 << 20, 2560) == SECTOR);
    writer_close(held);
    DeleteFileW(image);
    puts("Passed Windows drive selection, identity, locking and sector checks.");
    return 0;
}
