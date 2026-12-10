#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

int __wrap_faccessat(int fd, const char *path, int amode, int flag) {
    if ((flag & ~AT_EACCESS) == 0 &&
        (flag == 0 || (getuid() == geteuid() && getgid() == getegid()))) {
        return (int)syscall(SYS_faccessat, fd, path, amode);
    }
    struct stat st;
    if (fstatat(fd, path, &st,
                (flag & AT_SYMLINK_NOFOLLOW) ? AT_SYMLINK_NOFOLLOW : 0) != 0) {
        return -1;
    }
    if (amode == F_OK) return 0;
    uid_t uid = (flag & AT_EACCESS) ? geteuid() : getuid();
    gid_t gid = (flag & AT_EACCESS) ? getegid() : getgid();
    if (uid == 0) {
        if (!(amode & X_OK) || (st.st_mode & 0111) || S_ISDIR(st.st_mode)) return 0;
        errno = EACCES;
        return -1;
    }
    mode_t mode = st.st_mode;
    int shift = (uid == st.st_uid) ? 6 : (gid == st.st_gid ? 3 : 0);
    int bits = (mode >> shift) & 7;
    if ((amode & R_OK) && !(bits & 4)) { errno = EACCES; return -1; }
    if ((amode & W_OK) && !(bits & 2)) { errno = EACCES; return -1; }
    if ((amode & X_OK) && !(bits & 1)) { errno = EACCES; return -1; }
    return 0;
}
