/* AntiGravity Go seccomp shim for the static `muse` binary.
 *
 * Android's zygote seccomp filter blocks newer syscalls (openat2,
 * faccessat2, clone3, close_range, epoll_pwait2) for app processes.
 * The static Linux `muse` binary's agent-definition filesystem loader
 * uses openat2/faccessat2 and aborts the whole turn with "Agent
 * Definition filesystem source failed: IoError" when they fail.
 * Termux avoids this by running muse under proot; this shim does the
 * same job minimally via ptrace:
 *   - openat2    -> openat   (how.flags/mode carried over, resolve dropped)
 *   - faccessat2 -> faccessat (args map 1:1)
 *   - clone3 / close_range / epoll_pwait2 -> -ENOSYS (callers fall back)
 * The tracee is killed if the tracer dies (PTRACE_O_EXITKILL), so turn
 * cancellation (destroyForcibly on this process) also stops `muse`.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ptrace.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <sys/user.h>
#include <sys/wait.h>
#include <unistd.h>

#ifndef __NR_openat2
#define __NR_openat2 437
#endif
#ifndef __NR_faccessat2
#define __NR_faccessat2 439
#endif
#ifndef __NR_clone3
#define __NR_clone3 435
#endif
#ifndef __NR_close_range
#define __NR_close_range 436
#endif
#ifndef __NR_epoll_pwait2
#define __NR_epoll_pwait2 441
#endif

#ifndef PTRACE_GETREGSET
#define PTRACE_GETREGSET 0x4204
#endif
#ifndef PTRACE_SETREGSET
#define PTRACE_SETREGSET 0x4205
#endif
#ifndef NT_PRSTATUS
#define NT_PRSTATUS 1
#endif
/* arm64 only: regset holding the kernel-cached syscall number. */
#ifndef NT_ARM_SYSTEM_CALL
#define NT_ARM_SYSTEM_CALL 0x404
#endif

#if defined(__aarch64__)
typedef struct {
    uint64_t regs[31];
    uint64_t sp;
    uint64_t pc;
    uint64_t pstate;
} regs_t;
#define REG_NR(r) ((r).regs[8])
#define REG_RET(r) ((r).regs[0])
static uint64_t reg_arg(regs_t *r, int i) { return r->regs[i]; }
static void set_reg_arg(regs_t *r, int i, uint64_t v) { r->regs[i] = v; }
#elif defined(__x86_64__)
typedef struct {
    uint64_t r15, r14, r13, r12, rbp, rbx, r11, r10, r9, r8;
    uint64_t rax, rcx, rdx, rsi, rdi, orig_rax, rip, cs, eflags, rsp, ss;
    uint64_t fs_base, gs_base;
    uint64_t ds, es, fs, gs;
} regs_t;
#define REG_NR(r) ((r).orig_rax)
#define REG_RET(r) ((r).rax)
static uint64_t reg_arg(regs_t *r, int i) {
    switch (i) {
        case 0: return r->rdi;
        case 1: return r->rsi;
        case 2: return r->rdx;
        case 3: return r->rcx;
        case 4: return r->r8;
        default: return r->r9;
    }
}
static void set_reg_arg(regs_t *r, int i, uint64_t v) {
    switch (i) {
        case 0: r->rdi = v; break;
        case 1: r->rsi = v; break;
        case 2: r->rdx = v; break;
        case 3: r->rcx = v; break;
        case 4: r->r8 = v; break;
        default: r->r9 = v; break;
    }
}
#else
#error "unsupported arch"
#endif

static long translated_openat2;
static long translated_faccessat2;
static long emulated_enosys;

typedef struct {
    pid_t tid;
    int in_syscall;
    int emulate_errno;
    long last_nr;
} tracee_t;

static tracee_t *tracees;
static size_t tracees_len;
static size_t tracees_cap;

static tracee_t *tracee_find(pid_t tid, int create) {
    size_t i;
    for (i = 0; i < tracees_len; i++) {
        if (tracees[i].tid == tid) return &tracees[i];
    }
    if (!create) return NULL;
    if (tracees_len == tracees_cap) {
        size_t ncap = tracees_cap ? tracees_cap * 2 : 64;
        tracee_t *nb = realloc(tracees, ncap * sizeof(tracee_t));
        if (!nb) return NULL;
        tracees = nb;
        tracees_cap = ncap;
    }
    tracee_t *t = &tracees[tracees_len++];
    t->tid = tid;
    t->in_syscall = 0;
    t->emulate_errno = -1;
    t->last_nr = -1;
    return t;
}

static void tracee_remove(pid_t tid) {
    size_t i;
    for (i = 0; i < tracees_len; i++) {
        if (tracees[i].tid == tid) {
            tracees[i] = tracees[tracees_len - 1];
            tracees_len--;
            return;
        }
    }
}

static int get_regs(pid_t tid, regs_t *out) {
    struct iovec io = {.iov_base = out, .iov_len = sizeof(*out)};
    return ptrace(PTRACE_GETREGSET, tid, (void *)(uintptr_t)NT_PRSTATUS, &io) == 0;
}

static int set_regs(pid_t tid, regs_t *in) {
    struct iovec io = {.iov_base = in, .iov_len = sizeof(*in)};
    return ptrace(PTRACE_SETREGSET, tid, (void *)(uintptr_t)NT_PRSTATUS, &io) == 0;
}

/* Change the syscall number the kernel will dispatch.
 * x86_64 dispatches on orig_rax in the user regs, so REG_NR via
 * set_regs is enough there. arm64 caches the number in a separate
 * kernel field (regs->syscallno) copied from regs[8] before the
 * syscall-entry stop: writing regs[8] alone leaves the kernel
 * dispatching the original number (verified on arm64: translated
 * openat2 still returned -EINVAL from the real openat2). The
 * NT_ARM_SYSTEM_CALL regset exposes that cached number directly. */
static void set_syscall_nr(pid_t tid, long nr) {
#if defined(__aarch64__)
    uint64_t v = (uint64_t)nr;
    struct iovec io = {.iov_base = &v, .iov_len = sizeof(v)};
    ptrace(PTRACE_SETREGSET, tid, (void *)(uintptr_t)NT_ARM_SYSTEM_CALL, &io);
#else
    (void)tid;
    (void)nr;
#endif
}

static int read_child(pid_t tid, unsigned long addr, void *buf, size_t len) {
    size_t done = 0;
    while (done < len) {
        errno = 0;
        long w = ptrace(PTRACE_PEEKTEXT, tid, (void *)(uintptr_t)(addr + done), NULL);
        if (w == -1 && errno != 0) return -1;
        size_t chunk = len - done < sizeof(long) ? len - done : sizeof(long);
        memcpy((char *)buf + done, &w, chunk);
        done += chunk;
    }
    return 0;
}

static void handle_syscall_entry(pid_t tid, tracee_t *t) {
    regs_t r;
    if (!get_regs(tid, &r)) return;
    long nr = (long)REG_NR(r);
    t->last_nr = nr;

    if (nr == __NR_openat2) {
        uint64_t how[3] = {0, 0, 0};
        unsigned long how_ptr = (unsigned long)reg_arg(&r, 2);
        if (how_ptr != 0 && read_child(tid, how_ptr, how, sizeof(how)) != 0) {
            return;
        }
        REG_NR(r) = __NR_openat;
        set_reg_arg(&r, 2, (uint64_t)(uint32_t)how[0]);
        set_reg_arg(&r, 3, how[1]);
        set_syscall_nr(tid, __NR_openat);
        set_regs(tid, &r);
        translated_openat2++;
    } else if (nr == __NR_faccessat2) {
        REG_NR(r) = __NR_faccessat;
        set_syscall_nr(tid, __NR_faccessat);
        set_regs(tid, &r);
        translated_faccessat2++;
    } else if (nr == __NR_clone3 || nr == __NR_close_range ||
               nr == __NR_epoll_pwait2) {
        t->emulate_errno = ENOSYS;
        REG_NR(r) = __NR_getpid;
        set_syscall_nr(tid, __NR_getpid);
        set_regs(tid, &r);
        emulated_enosys++;
    }
}

static void handle_syscall_exit(pid_t tid, tracee_t *t) {
    if (t->emulate_errno < 0) return;
    regs_t r;
    if (get_regs(tid, &r)) {
        REG_RET(r) = (uint64_t)(-(int64_t)t->emulate_errno);
        set_regs(tid, &r);
    }
    t->emulate_errno = -1;
}

static void set_trace_options(pid_t tid) {
    ptrace(PTRACE_SETOPTIONS, tid, NULL,
           (void *)(uintptr_t)(PTRACE_O_TRACESYSGOOD | PTRACE_O_TRACEFORK |
                               PTRACE_O_TRACEVFORK | PTRACE_O_TRACECLONE |
                               PTRACE_O_EXITKILL));
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "usage: %s <program> [args...]\n", argv[0]);
        return 2;
    }
    const char *prog = argv[1];

    pid_t child = fork();
    if (child < 0) {
        perror("fork");
        return 1;
    }
    if (child == 0) {
        ptrace(PTRACE_TRACEME, 0, NULL, NULL);
        raise(SIGSTOP);
        execv(prog, &argv[1]);
        perror("execv");
        _exit(127);
    }

    int status;
    if (waitpid(child, &status, 0) < 0) {
        perror("waitpid");
        return 1;
    }
    set_trace_options(child);
    tracee_find(child, 1);
    /* Resume the pre-exec SIGSTOP so the child actually execs; the loop
       then receives the exec SIGTRAP/syscall stops. */
    ptrace(PTRACE_SYSCALL, child, NULL, NULL);

    for (;;) {
        pid_t tid = waitpid(-1, &status, __WALL);
        if (tid < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (WIFEXITED(status) || WIFSIGNALED(status)) {
            tracee_remove(tid);
            if (tid == child) {
                if (translated_openat2 || translated_faccessat2 || emulated_enosys) {
                    fprintf(stderr,
                            "[seccomp-shim] openat2=%ld faccessat2=%ld enosys=%ld\n",
                            translated_openat2, translated_faccessat2, emulated_enosys);
                }
                if (WIFEXITED(status)) return WEXITSTATUS(status);
                return 128 + WTERMSIG(status);
            }
            continue;
        }
        if (!WIFSTOPPED(status)) continue;

        int sig = WSTOPSIG(status);
        tracee_t *t = tracee_find(tid, 1);
        if (t == NULL) {
            ptrace(PTRACE_SYSCALL, tid, NULL, NULL);
            continue;
        }
        if (sig == (SIGTRAP | 0x80)) {
            if (!t->in_syscall) {
                handle_syscall_entry(tid, t);
                t->in_syscall = 1;
            } else {
                handle_syscall_exit(tid, t);
                t->in_syscall = 0;
            }
            ptrace(PTRACE_SYSCALL, tid, NULL, NULL);
        } else if (sig == SIGTRAP) {
            unsigned int event = (unsigned int)status >> 16;
            if (event == PTRACE_EVENT_FORK || event == PTRACE_EVENT_VFORK ||
                event == PTRACE_EVENT_CLONE) {
                unsigned long newtid = 0;
                ptrace(PTRACE_GETEVENTMSG, tid, NULL, &newtid);
                if (newtid) {
                    tracee_find((pid_t)newtid, 1);
                    set_trace_options((pid_t)newtid);
                }
            }
            ptrace(PTRACE_SYSCALL, tid, NULL, NULL);
        } else if (sig == SIGSTOP) {
            ptrace(PTRACE_SYSCALL, tid, NULL, NULL);
        } else {
            ptrace(PTRACE_SYSCALL, tid, NULL, (void *)(uintptr_t)sig);
        }
    }
    return 1;
}
