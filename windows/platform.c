// SPDX-License-Identifier: GPL-3.0-or-later
#define WIN32_LEAN_AND_MEAN
#define _WIN32_WINNT 0x0A00
#include <windows.h>
#include <winioctl.h>
#include <string.h>
#include <glib.h>

#define H(fd) ((HANDLE) (LONG_PTR) (fd))
#define FD(h) ((int) (LONG_PTR) (h))
#define SHARE (FILE_SHARE_READ | FILE_SHARE_WRITE)

// ── files ──

char *writer_last_error(void) { return g_win32_error_message(GetLastError()); }
void writer_close(int fd) { CloseHandle(H(fd)); }

// Shared with nobody and deleted when closed, so nothing else can open or replace it.
int writer_stage(const char *dir)
{
    char *name = g_strdup_printf("image-%08x%08x", g_random_int(), g_random_int());
    char *path = g_build_filename(dir, name, NULL);
    wchar_t *wide = g_utf8_to_utf16(path, -1, NULL, NULL, NULL);
    HANDLE h = wide ? CreateFileW(wide, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_NEW,
                                  FILE_FLAG_DELETE_ON_CLOSE, NULL) : INVALID_HANDLE_VALUE;
    DWORD error = GetLastError();
    g_free(wide); g_free(path); g_free(name);
    SetLastError(error);
    return FD(h);
}

// 0 done, 1 full, 2 unsupported, 3 failed
int writer_reserve(int fd, gint64 size)
{
    FILE_ALLOCATION_INFO info;
    info.AllocationSize.QuadPart = size;
    if (SetFileInformationByHandle(H(fd), FileAllocationInfo, &info, sizeof info)) return 0;
    switch (GetLastError()) {
    case ERROR_DISK_FULL: case ERROR_HANDLE_DISK_FULL: return 1;
    case ERROR_NOT_SUPPORTED: case ERROR_INVALID_FUNCTION: case ERROR_CALL_NOT_IMPLEMENTED: return 2;
    default: return 3;
    }
}

// Drives are opened unbuffered, which needs page-aligned memory.
static gint64 move(int fd, guint8 *buffer, gsize length, gint64 offset, gboolean writing)
{
    OVERLAPPED at = { 0 };
    DWORD n = 0, size = (DWORD) MIN(length, 1024 * 1024), error = 0;
    void *aligned = VirtualAlloc(NULL, 1024 * 1024, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!aligned) return -1;
    at.Offset = (DWORD) offset;
    at.OffsetHigh = (DWORD) (offset >> 32);
    if (writing) memcpy(aligned, buffer, size);
    BOOL ok = writing ? WriteFile(H(fd), aligned, size, &n, &at) : ReadFile(H(fd), aligned, size, &n, &at);
    if (!ok) error = GetLastError();
    if (ok && !writing) memcpy(buffer, aligned, n);
    VirtualFree(aligned, 0, MEM_RELEASE);
    SetLastError(error);
    return ok ? (gint64) n : !writing && error == ERROR_HANDLE_EOF ? 0 : -1;
}

gint64 writer_read_at(int fd, guint8 *buffer, gsize length, gint64 offset) { return move(fd, buffer, length, offset, FALSE); }
gint64 writer_write_at(int fd, guint8 *buffer, gsize length, gint64 offset) { return move(fd, buffer, length, offset, TRUE); }
gboolean writer_flush(int fd) { return FlushFileBuffers(H(fd)) != 0; }

// ── drives ──

static BOOL ask(HANDLE h, DWORD code, void *in, DWORD in_size, void *out, DWORD out_size)
{
    DWORD n = 0;
    return DeviceIoControl(h, code, in, in_size, out, out_size, &n, NULL);
}

static HANDLE open_disk(int number, DWORD access, DWORD flags)
{
    wchar_t path[40];
    wsprintfW(path, L"\\\\.\\PhysicalDrive%d", number);
    return CreateFileW(path, access, SHARE, NULL, OPEN_EXISTING, flags, NULL);
}

int writer_disk_open(int number) { return FD(open_disk(number, 0, 0)); }

static char *text(const char *data, gsize size, DWORD offset)
{
    if (offset == 0 || offset >= size) return g_strdup("");
    char *raw = g_strndup(data + offset, size - offset);
    char *clean = g_utf8_make_valid(g_strstrip(raw), -1);
    g_free(raw);
    return clean;
}

// Only writable, removable USB disks with media in them.
gboolean writer_disk_info(int fd, char **model, char **id, guint64 *size, guint32 *media)
{
    STORAGE_PROPERTY_QUERY query = { StorageDeviceProperty, PropertyStandardQuery };
    union { STORAGE_DEVICE_DESCRIPTOR d; char bytes[4096]; } u;
    DISK_GEOMETRY_EX geometry;
    ULONG count = 0;
    *model = NULL; *id = NULL; *size = 0; *media = 0;
    memset(&u, 0, sizeof u);
    if (!ask(H(fd), IOCTL_STORAGE_QUERY_PROPERTY, &query, sizeof query, &u, sizeof u) ||
        u.d.BusType != BusTypeUsb || !u.d.RemovableMedia ||
        !ask(H(fd), IOCTL_STORAGE_CHECK_VERIFY2, NULL, 0, &count, sizeof count) ||
        !ask(H(fd), IOCTL_DISK_IS_WRITABLE, NULL, 0, NULL, 0) ||
        !ask(H(fd), IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, NULL, 0, &geometry, sizeof geometry) ||
        geometry.DiskSize.QuadPart <= 0)
        return FALSE;
    char *vendor = text(u.bytes, sizeof u, u.d.VendorIdOffset), *product = text(u.bytes, sizeof u, u.d.ProductIdOffset);
    char *serial = text(u.bytes, sizeof u, u.d.SerialNumberOffset);
    char *name = g_strdup_printf("%s %s", vendor, product);
    *model = g_strdup(g_strstrip(name));
    *id = g_strdup_printf("%s\n%s\n%s", vendor, product, serial);
    *size = geometry.DiskSize.QuadPart;
    *media = count;
    g_free(vendor); g_free(product); g_free(serial); g_free(name);
    return TRUE;
}

// The same drive with the same media, still under the same number.
gboolean writer_disk_alive(int fd, int number, guint32 media)
{
    STORAGE_DEVICE_NUMBER now;
    ULONG count = 0;
    return ask(H(fd), IOCTL_STORAGE_GET_DEVICE_NUMBER, NULL, 0, &now, sizeof now) &&
           now.DeviceType == FILE_DEVICE_DISK && now.DeviceNumber == (DWORD) number &&
           ask(H(fd), IOCTL_STORAGE_CHECK_VERIFY2, NULL, 0, &count, sizeof count) && count == media;
}

static HANDLE open_volume(const wchar_t *root, DWORD access)
{
    wchar_t path[MAX_PATH];
    lstrcpynW(path, root, MAX_PATH);
    int n = lstrlenW(path);
    if (n > 0 && path[n - 1] == L'\\') path[n - 1] = 0;     // with the slash it's the root folder
    return CreateFileW(path, access, SHARE, NULL, OPEN_EXISTING, 0, NULL);
}

static gboolean volume_on(const wchar_t *root, int number)
{
    union { VOLUME_DISK_EXTENTS e; char bytes[4096]; } u;
    STORAGE_DEVICE_NUMBER where;
    gboolean found = FALSE;
    HANDLE h = open_volume(root, 0);
    if (h == INVALID_HANDLE_VALUE) return FALSE;
    if (ask(h, IOCTL_STORAGE_GET_DEVICE_NUMBER, NULL, 0, &where, sizeof where))
        found = where.DeviceType == FILE_DEVICE_DISK && where.DeviceNumber == (DWORD) number;
    if (!found && ask(h, IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS, NULL, 0, &u, sizeof u))
        for (DWORD i = 0; i < u.e.NumberOfDiskExtents; i++)
            if (u.e.Extents[i].DiskNumber == (DWORD) number) found = TRUE;
    CloseHandle(h);
    return found;
}

static GPtrArray *volumes_on(int number)
{
    GPtrArray *list = g_ptr_array_new_with_free_func(g_free);
    wchar_t root[MAX_PATH];
    HANDLE find = FindFirstVolumeW(root, MAX_PATH);
    if (find == INVALID_HANDLE_VALUE) return list;
    do if (volume_on(root, number)) g_ptr_array_add(list, g_memdup2(root, sizeof root));
    while (FindNextVolumeW(find, root, MAX_PATH));
    FindVolumeClose(find);
    return list;
}

// The disk's drive letters. FALSE for a disk that Windows runs from, or if that's unknown.
gboolean writer_disk_letters(int number, char **letters)
{
    wchar_t windows[MAX_PATH], mount[MAX_PATH], system[MAX_PATH], names[1024];
    GString *text = g_string_new(NULL);
    gboolean safe = GetSystemWindowsDirectoryW(windows, MAX_PATH) && GetVolumePathNameW(windows, mount, MAX_PATH) &&
                    GetVolumeNameForVolumeMountPointW(mount, system, MAX_PATH);
    GPtrArray *list = volumes_on(number);
    for (guint i = 0; i < list->len; i++) {
        const wchar_t *root = g_ptr_array_index(list, i);
        DWORD n = 0;
        if (safe && lstrcmpiW(root, system) == 0) safe = FALSE;
        if (!GetVolumePathNamesForVolumeNameW(root, names, G_N_ELEMENTS(names), &n)) continue;
        for (wchar_t *p = names; *p; p += lstrlenW(p) + 1)
            if (p[1] == L':' && p[2] == L'\\' && !p[3])
                g_string_append_printf(text, "%s%c:", text->len ? ", " : "", (char) p[0]);
    }
    g_ptr_array_unref(list);
    *letters = g_string_free(text, FALSE);
    return safe;
}

typedef struct { HANDLE disk; GArray *locks; } Session;
enum { NONE, CHANGED, IN_USE, OPEN_FAILED, SECTOR };

void writer_disk_end(Session *s)
{
    if (!s) return;
    DWORD error = GetLastError();
    if (s->disk != INVALID_HANDLE_VALUE) {
        ask(s->disk, IOCTL_DISK_UPDATE_PROPERTIES, NULL, 0, NULL, 0);
        CloseHandle(s->disk);
    }
    for (guint i = 0; i < s->locks->len; i++) CloseHandle(g_array_index(s->locks, HANDLE, i));   // also unlocks
    g_array_unref(s->locks);
    g_free(s);
    SetLastError(error);
}

// Lock and dismount every volume on the disk. Never forces one that's in use.
static gboolean lock_volumes(Session *s, int number)
{
    gboolean ok = TRUE;
    GPtrArray *list = volumes_on(number);
    for (guint i = 0; ok && i < list->len; i++) {
        HANDLE h = open_volume(g_ptr_array_index(list, i), GENERIC_READ | GENERIC_WRITE);
        if (h == INVALID_HANDLE_VALUE) { ok = FALSE; break; }
        g_array_append_val(s->locks, h);
        // Explorer and virus scanners often hold a volume for a moment.
        for (int tries = 0; !(ok = ask(h, FSCTL_LOCK_VOLUME, NULL, 0, NULL, 0)) && tries < 10; tries++) Sleep(300);
        ok = ok && ask(h, FSCTL_DISMOUNT_VOLUME, NULL, 0, NULL, 0);
    }
    g_ptr_array_unref(list);
    return ok;
}

// Open the disk for writing. `held` was opened when the person saw it listed: while
// it's alive the number still belongs to that drive, so check it after opening.
Session *writer_disk_begin(int held, int number, guint32 media, guint64 size, gint64 image, int *target, int *failure)
{
    DISK_GEOMETRY_EX geometry;
    Session *s = g_new0(Session, 1);
    s->locks = g_array_new(FALSE, FALSE, sizeof(HANDLE));
    *target = -1;
    s->disk = open_disk(number, GENERIC_READ | GENERIC_WRITE, FILE_FLAG_NO_BUFFERING | FILE_FLAG_WRITE_THROUGH);
    if (!writer_disk_alive(held, number, media)) *failure = CHANGED;
    else if (s->disk == INVALID_HANDLE_VALUE) *failure = OPEN_FAILED;
    else if (!lock_volumes(s, number)) *failure = IN_USE;
    else if (!writer_disk_alive(held, number, media) || !writer_disk_alive(FD(s->disk), number, media) ||
             !ask(s->disk, IOCTL_DISK_GET_DRIVE_GEOMETRY_EX, NULL, 0, &geometry, sizeof geometry) ||
             (guint64) geometry.DiskSize.QuadPart != size) *failure = CHANGED;
    else if (geometry.Geometry.BytesPerSector == 0 || image % geometry.Geometry.BytesPerSector != 0) *failure = SECTOR;
    else { *failure = NONE; *target = FD(s->disk); return s; }
    writer_disk_end(s);
    return NULL;
}
