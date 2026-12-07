// setsid-exec [--daemon] PROGRAM [ARGS...]
//
// Runs PROGRAM in a new session, out of reach of signals to the caller's process
// group (used as the Wine wrapper's fallback for starting wineserver when
// hold-launcher --start-session is unavailable).
// A plain binary instead of `perl -e setsid`: macOS strips DYLD_* variables when
// starting SIP-protected system binaries like /usr/bin/perl, and Wine needs them.
//
// default   setsid() + execv, with every fd above stderr closed first so a
//           wineserver never keeps caller pipes or sockets open. If setsid()
//           fails (already a process-group leader), forks so the child gets a
//           new session and waits for it.
// --daemon  fully detach via double-fork: stdin/stdout on /dev/null and stderr
//           on $SWG_GAME_STDERR (or /dev/null). Parent waits up to
//           SWG_DETACH_WAIT seconds (default 45) or until the detached process
//           exits.
//
// build (macOS): clang -O2 -Wall -Wextra -arch x86_64 -arch arm64 -o setsid-exec setsid_exec.c
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

// SWG_SETSID_LOG=path: append diagnostic events when set
static void logf_(const char *fmt, ...)
{
    const char *path = getenv("SWG_SETSID_LOG");
    FILE *f = path && *path ? fopen(path, "a") : NULL;
    if (!f) return;
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    fprintf(f, "%ld.%03ld pid=%d ppid=%d pgid=%d ", (long)ts.tv_sec, ts.tv_nsec / 1000000,
            getpid(), getppid(), getpgrp());
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
    fclose(f);
}

static void close_extra_fds(int keep)
{
    long max_fd = sysconf(_SC_OPEN_MAX);
    if (max_fd < 0 || max_fd > 4096) max_fd = 1024;
    for (int fd = 3; fd < (int)max_fd; fd++) {
        if (fd != keep) close(fd);
    }
}

static int run(char **argv)
{
    execv(argv[0], argv);
    perror(argv[0]);
    return 127;
}

static int wait_status(pid_t pid)
{
    int status = 0;
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR)
        ;
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return 1;
}

int main(int argc, char **argv)
{
    int daemon = argc > 1 && !strcmp(argv[1], "--daemon");
    char **prog = argv + 1 + daemon;
    if (!*prog) {
        fprintf(stderr, "usage: setsid-exec [--daemon] PROGRAM [ARGS...]\n");
        return 2;
    }
    logf_("start%s %s", daemon ? " --daemon" : "", prog[0]);

    if (daemon) {
        int fds[2];
        if (pipe(fds) < 0) {
            perror("pipe");
            return run(prog);
        }
        pid_t child = fork();
        if (child < 0) {
            perror("fork");
            close(fds[0]);
            close(fds[1]);
            return run(prog);
        }
        if (child > 0) {
            close(fds[1]);
            pid_t target = 0;
            if (read(fds[0], &target, sizeof(target)) != (ssize_t)sizeof(target)) target = 0;
            close(fds[0]);
            int st = wait_status(child);
            logf_("detached (middle %d exited %d, program pid %d)", child, st, target);
            const char *w = getenv("SWG_DETACH_WAIT");
            int limit = w && *w ? atoi(w) : 45;
            if (limit < 0) limit = 0;
            int waited = 0;
            while (target > 0 && waited < limit && (kill(target, 0) == 0 || errno == EPERM)) {
                sleep(1);
                waited++;
            }
            logf_("stopped waiting after %ds (program %s)", waited,
                  target > 0 && (kill(target, 0) == 0 || errno == EPERM) ? "still running" : "gone");
            return 0;
        }
        close(fds[0]);
        setsid();
        pid_t grandchild = fork();
        if (grandchild < 0) {
            close(fds[1]);
            _exit(run(prog));
        }
        if (grandchild > 0) {
            ssize_t n = write(fds[1], &grandchild, sizeof(grandchild));
            (void)n;
            close(fds[1]);
            _exit(0);
        }
        close(fds[1]);
        close_extra_fds(-1);
        int devnull = open("/dev/null", O_RDWR);
        const char *errpath = getenv("SWG_GAME_STDERR");
        int errfd = errpath && *errpath ? open(errpath, O_WRONLY | O_CREAT | O_TRUNC, 0644) : -1;
        if (devnull >= 0) {
            dup2(devnull, 0);
            dup2(devnull, 1);
            if (errfd < 0) dup2(devnull, 2);
        }
        if (errfd >= 0) dup2(errfd, 2);
        if (devnull > 2) close(devnull);
        if (errfd > 2) close(errfd);
        logf_("daemon running %s", prog[0]);
        _exit(run(prog));
    }

    close_extra_fds(-1);
    if (setsid() < 0) {
        logf_("setsid failed (group leader): forking");
        pid_t pid = fork();
        if (pid == 0) {
            setsid();
            _exit(run(prog));
        }
        if (pid > 0) {
            int st = wait_status(pid);
            logf_("child %d ended with %d", pid, st);
            return st;
        }
        perror("fork");
    }
    return run(prog);
}
