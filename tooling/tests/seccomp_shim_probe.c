/* Regression probe for tooling/seccomp_shim.c.
 *
 * Must run THROUGH the shim (libmuseseccomp.so <this probe>); run
 * natively, the clone3/close_range cases legitimately differ.
 * Covers the openat2 shapes a capability-style loader (cap-std /
 * rustix) uses -- dirfd-relative, RESOLVE_BENEATH, "." directories,
 * and calls from a worker thread -- plus faccessat2 and the
 * ENOSYS-emulated syscalls. Exits nonzero on the first mismatch.
 * The plain flags=0 absolute case alone is not enough: it passed on
 * x86_64 while the arm64 syscall-number translation was broken
 * (kernel dispatched the original openat2 and returned -EINVAL).
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/openat2.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <string.h>
#include <sys/syscall.h>
#include <unistd.h>

static atomic_int failures;

static void expect_fd(const char *name, long fd) {
    if (fd < 0) {
        fprintf(stderr, "FAIL %s fd=%ld errno=%d(%s)\n", name, fd, errno,
                strerror(errno));
        atomic_fetch_add(&failures, 1);
    } else {
        printf("ok %s fd=%ld\n", name, fd);
        close((int)fd);
    }
    fflush(stdout);
}

static long o2(int dirfd, const char *path, unsigned long long flags,
               unsigned long long resolve) {
    struct open_how how = {.flags = flags, .mode = 0, .resolve = resolve};
    return syscall(SYS_openat2, dirfd, path, &how, sizeof(how));
}

static void *worker(void *arg) {
    (void)arg;
    expect_fd("thread-rel",
              o2(AT_FDCWD, "probefile.txt", O_RDONLY | O_CLOEXEC,
                 RESOLVE_BENEATH));
    expect_fd("thread-dotdir",
              o2(AT_FDCWD, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC,
                 RESOLVE_BENEATH));
    return NULL;
}

int main(void) {
    int fd = open("probefile.txt", O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        fprintf(stderr, "FAIL setup create probefile.txt errno=%d\n", errno);
        return 1;
    }
    close(fd);

    expect_fd("plain-abs", o2(AT_FDCWD, "/tmp", 0, 0));

    int ws = open(".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (ws < 0) {
        fprintf(stderr, "FAIL setup open . errno=%d\n", errno);
        return 1;
    }
    expect_fd("rel-beneath",
              o2(ws, "probefile.txt", O_RDONLY | O_CLOEXEC, RESOLVE_BENEATH));
    expect_fd("dot-dir-beneath",
              o2(AT_FDCWD, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC,
                 RESOLVE_BENEATH));
    expect_fd("abs-beneath-dirfd",
              o2(ws, "/tmp", O_RDONLY | O_CLOEXEC, RESOLVE_BENEATH));

    /* Empty path: kernel semantics, matched native and translated
     * (-ENOENT on Linux); only require it not to succeed spuriously
     * with a wrong-error, i.e. fd>=0 or ENOENT are both acceptable. */
    {
        long e = o2(ws, "", O_PATH | O_DIRECTORY | O_CLOEXEC,
                    RESOLVE_BENEATH | RESOLVE_IN_ROOT);
        if (e >= 0) {
            printf("ok empty-path fd=%ld\n", e);
            close((int)e);
        } else if (errno == ENOENT) {
            printf("ok empty-path ENOENT\n");
        } else {
            fprintf(stderr, "FAIL empty-path errno=%d(%s)\n", errno,
                    strerror(errno));
            atomic_fetch_add(&failures, 1);
        }
    }

    pthread_t th;
    if (pthread_create(&th, NULL, worker, NULL) != 0) {
        fprintf(stderr, "FAIL pthread_create\n");
        return 1;
    }
    pthread_join(th, NULL);

    errno = 0;
    long rc = syscall(SYS_faccessat2, AT_FDCWD, "probefile.txt", R_OK, 0);
    if (rc != 0) {
        fprintf(stderr, "FAIL faccessat2-hit rc=%ld errno=%d(%s)\n", rc,
                errno, strerror(errno));
        atomic_fetch_add(&failures, 1);
    } else {
        printf("ok faccessat2-hit\n");
    }
    errno = 0;
    rc = syscall(SYS_faccessat2, AT_FDCWD, "probefile-missing", R_OK, 0);
    if (!(rc == -1 && errno == ENOENT)) {
        fprintf(stderr, "FAIL faccessat2-miss rc=%ld errno=%d(%s)\n", rc,
                errno, strerror(errno));
        atomic_fetch_add(&failures, 1);
    } else {
        printf("ok faccessat2-miss\n");
    }

    /* Emulated syscalls must report -ENOSYS through the shim so
     * callers fall back to the older syscalls. */
    errno = 0;
    rc = syscall(SYS_clone3, NULL, 0);
    if (!(rc == -1 && errno == ENOSYS)) {
        fprintf(stderr, "FAIL clone3-enosys rc=%ld errno=%d(%s)\n", rc,
                errno, strerror(errno));
        atomic_fetch_add(&failures, 1);
    } else {
        printf("ok clone3-enosys\n");
    }
    errno = 0;
    rc = syscall(SYS_close_range, 3, 3, 0);
    if (!(rc == -1 && errno == ENOSYS)) {
        fprintf(stderr, "FAIL close-range-enosys rc=%ld errno=%d(%s)\n", rc,
                errno, strerror(errno));
        atomic_fetch_add(&failures, 1);
    } else {
        printf("ok close-range-enosys\n");
    }

    if (atomic_load(&failures) != 0) {
        fprintf(stderr, "verified-openat2 FAILED (%d)\n",
                atomic_load(&failures));
        return 1;
    }
    printf("verified-openat2\n");
    return 0;
}
