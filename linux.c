// SPDX-License-Identifier: GPL-3.0-or-later
#define _GNU_SOURCE
#include <errno.h>
#include <glib.h>
#include <sys/ioctl.h>
#include <linux/fs.h>
#include <sys/stat.h>
#include <unistd.h>
#include <fcntl.h>

// Device names and major/minor numbers can be re-used while polkit is open.
// Check the kernel's disk sequence on the actual descriptor before writing.
gboolean writer_matches_fd(int fd, guint64 number, guint64 sequence, guint64 size)
{
    struct stat st;
    guint64 actual = 0, capacity = 0;
    return sequence && fstat(fd, &st) == 0 && S_ISBLK(st.st_mode) &&
           st.st_rdev == number && ioctl(fd, BLKGETDISKSEQ, &actual) == 0 &&
           sequence == actual && ioctl(fd, BLKGETSIZE64, &capacity) == 0 &&
           capacity == size;
}

// An unlinked file in `dir`, which nothing else can open or replace.
int writer_stage(const char *dir)
{
    char *path = g_build_filename(dir, "image-XXXXXX", NULL);
    int fd = mkostemp(path, O_CLOEXEC);
    if (fd >= 0 && unlink(path) != 0) { close(fd); fd = -1; }
    g_free(path);
    return fd;
}

// Allocate the staging file up front: 0 done, 1 full, 2 unsupported, 3 failed.
// Use fallocate directly: posix_fallocate may fall back to writing every block.
int writer_reserve(int fd, gint64 size)
{
    int result;
    do result = fallocate(fd, 0, 0, size); while (result != 0 && errno == EINTR);
    if (result == 0) return 0;
    return errno == ENOSPC ? 1 : errno == EOPNOTSUPP || errno == ENOSYS ? 2 : 3;
}

gint64 writer_read_at(int fd, guint8 *buffer, gsize length, gint64 offset)
{
    ssize_t n;
    do n = pread(fd, buffer, length, offset); while (n < 0 && errno == EINTR);
    return n;
}

gint64 writer_write_at(int fd, const guint8 *buffer, gsize length, gint64 offset)
{
    ssize_t n;
    do n = pwrite(fd, buffer, length, offset); while (n < 0 && errno == EINTR);
    return n;
}

// Also drop the cached pages, so verification reads the drive itself.
gboolean writer_flush(int fd)
{
    if (fsync(fd) != 0) return FALSE;
    posix_fadvise(fd, 0, 0, POSIX_FADV_DONTNEED);
    return TRUE;
}

void writer_close(int fd) { close(fd); }
char *writer_last_error(void) { return g_strdup(g_strerror(errno)); }
