// setsid-exec PROGRAM [ARGS...]
//
// Runs PROGRAM in a new session, out of reach of signals to the caller's process
// group (used as the Wine wrapper's fallback for starting wineserver when
// hold-launcher --start-session is unavailable).
// A plain binary instead of `perl -e setsid`: macOS strips DYLD_* variables when
// starting SIP-protected system binaries like /usr/bin/perl, and Wine needs them.
//
// Closes fds 3 to 4095 first so a wineserver never keeps caller pipes or sockets
// open, then calls setsid() and execv. If setsid() fails (already a process-group
// leader), forks so the child gets a new session and waits for it.
//
// build (macOS): clang -O2 -Wall -Wextra -arch x86_64 -arch arm64 -o setsid-exec setsid_exec.c
#include <errno.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

static void close_extra_fds(void)
{
    long max_fd = sysconf(_SC_OPEN_MAX);
    if (max_fd < 0) max_fd = 1024;
    else if (max_fd > 4096) max_fd = 4096;
    for (int fd = 3; fd < (int)max_fd; fd++) close(fd);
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
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) {
            perror("waitpid");
            return 1;
        }
    }
    return WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
}

int main(int argc, char **argv)
{
    char **prog = argv + 1;
    if (argc < 2) {
        fprintf(stderr, "usage: setsid-exec PROGRAM [ARGS...]\n");
        return 2;
    }
    close_extra_fds();
    if (setsid() < 0) {
        pid_t pid = fork();
        if (pid == 0) {
            setsid();
            _exit(run(prog));
        }
        if (pid > 0) return wait_status(pid);
        perror("fork");
    }
    return run(prog);
}
