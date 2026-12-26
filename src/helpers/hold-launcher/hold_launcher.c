// hold-launcher --start-session WINESERVER_LOG
// hold-launcher --run-game HOLD_LOG NOTE PROGRAM [ARGS...]
//
// Wine session and process lifecycle helper for SWG on Mac (src/wine-wrapper.sh).
// Modeled on jdrly/swtor-on-mac's hold_launcher.c and decoupled from engine
// architecture (supports bin/wine-preloader, lib/wine/x86_64-unix/wine,
// lib/wine/aarch64-unix/wine and bin/wine loaders per ADR 0003). The last two are
// links to Contents/MacOS/wine in Mach9's wine.app.
//
// Environment:
//   SWG_ENGINE    path to the active unpacked Wine engine directory
//   WINEPREFIX    path to the target server instance's isolated Wine prefix
//   SWG_GAMEMODE_APP, SWG_GAMEMODE_EXE
//                 Game Mode bundle and its executable's name (default SWGGame), a
//                 copy of the engine's loader that Wine processes run from. The
//                 arm64 engine's bundle has no executable.
//
// Modes:
//   --start-session WINESERVER_LOG
//     Serializes startup per prefix via flock, reaps leftover Wine processes of
//     this prefix (when no wineserver holds its session lock), starts
//     wineserver -p10 in its own session with no caller fds inherited, and runs
//     a detached bootstrap Wine call so Wine's system processes inherit nothing
//     from the caller. Other server prefixes are never touched. Exit 0 on
//     success, 3 if leftovers were reaped first, 1 on failure.
//
//   --run-game HOLD_LOG NOTE PROGRAM [ARGS...]
//     Clears Rosetta hardware-exception task ports (EXC_BAD_ACCESS,
//     EXC_BAD_INSTRUCTION, EXC_BREAKPOINT) before exec so Rosetta delivers
//     signals directly to Wine instead of suspending on a dead inherited port.
//     Closes inherited fds in the supervisor while waiting, forwards TERM/INT/
//     HUP/QUIT to the child, logs elapsed duration and exit reason to HOLD_LOG,
//     and mirrors the child's exit status or terminating signal.
//
// build (macOS): clang -O2 -Wall -Wextra -arch x86_64 -arch arm64 -o hold-launcher hold_launcher.c
#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <mach/mach.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/proc_info.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static void logf_to(FILE *f, const char *fmt, ...)
{
    char ts[32];
    time_t now = time(NULL);
    struct tm tm_now;
    localtime_r(&now, &tm_now);
    strftime(ts, sizeof(ts), "%Y-%m-%d %H:%M:%S", &tm_now);
    fprintf(f, "%s [%d] ", ts, getpid());
    va_list ap;
    va_start(ap, fmt);
    vfprintf(f, fmt, ap);
    va_end(ap);
    fputc('\n', f);
}

static long long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000LL + ts.tv_nsec / 1000000;
}

static void close_inherited_fds(void)
{
    int size = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, NULL, 0);
    struct proc_fdinfo *fds = size > 0 ? malloc((size_t)size) : NULL;
    if (fds) size = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, fds, size);
    if (!fds || size <= 0) {
        for (int fd = 3; fd < 1024; fd++) close(fd);
        free(fds);
        return;
    }
    int count = size / (int)sizeof(*fds);
    for (int i = 0; i < count; i++) {
        if (fds[i].proc_fd > 2) close(fds[i].proc_fd);
    }
    free(fds);
}

// proc_pidpath returns canonical paths, so the paths compared with it go through realpath
static int resolve_engine_loader(const char *engine, char *real, struct stat *ps)
{
    static const char *const candidates[] = {
        "bin/wine-preloader",
        "lib/wine/x86_64-unix/wine",
        "lib/wine/aarch64-unix/wine",
        "bin/wine",
    };
    for (size_t i = 0; i < sizeof(candidates) / sizeof(*candidates); i++) {
        char path[PATH_MAX];
        snprintf(path, sizeof(path), "%s/%s", engine, candidates[i]);
        if (stat(path, ps) == 0 && realpath(path, real)) return 1;
    }
    return 0;
}

static int resolve_gamemode_exe(char *real)
{
    const char *app = getenv("SWG_GAMEMODE_APP"), *exe = getenv("SWG_GAMEMODE_EXE");
    char path[PATH_MAX];
    if (!app || !*app) return 0;
    snprintf(path, sizeof(path), "%s/Contents/MacOS/%s", app, exe && *exe ? exe : "SWGGame");
    return realpath(path, real) != NULL;
}

static int engine_procs(const char *engine, pid_t *pids, int max)
{
    char loader[PATH_MAX], gamemode[PATH_MAX];
    struct stat ps;
    int have_loader = resolve_engine_loader(engine, loader, &ps);
    int have_gamemode = resolve_gamemode_exe(gamemode);

    int n = proc_listpids(PROC_ALL_PIDS, 0, NULL, 0);
    pid_t *all = n > 0 ? malloc((size_t)n) : NULL;
    if (!all) return 0;
    n = proc_listpids(PROC_ALL_PIDS, 0, all, n) / (int)sizeof(pid_t);

    int found = 0;
    for (int i = 0; i < n && found < max; i++) {
        char path[PROC_PIDPATHINFO_MAXSIZE];
        struct stat st;
        if (all[i] <= 1 || all[i] == getpid() || proc_pidpath(all[i], path, sizeof(path)) <= 0)
            continue;
        if ((have_loader && !strcmp(path, loader)) ||
            (have_gamemode && !strcmp(path, gamemode)) ||
            (have_loader && strstr(path, "/winetemp-") != NULL && stat(path, &st) == 0 &&
             st.st_dev == ps.st_dev && st.st_ino == ps.st_ino))
            pids[found++] = all[i];
    }
    free(all);
    return found;
}

struct session {
    char dir[PATH_MAX], key[128], drive_c[PATH_MAX];
    dev_t dev;
    ino_t ino;
};

static int session_of(const char *prefix, struct session *s)
{
    struct stat st;
    char real[PATH_MAX];
    if (!prefix || !*prefix || stat(prefix, &st) != 0 || !realpath(prefix, real)) return 0;
    s->dev = st.st_dev;
    s->ino = st.st_ino;
    snprintf(s->key, sizeof(s->key), "/.wine-%u/server-%llx-%llx/", getuid(),
             (unsigned long long)st.st_dev, (unsigned long long)st.st_ino);
    snprintf(s->dir, sizeof(s->dir), "/tmp%.*s", (int)strlen(s->key) - 1, s->key);
    snprintf(s->drive_c, sizeof(s->drive_c), "%s/drive_c", real);
    return 1;
}

static pid_t session_server(const struct session *s)
{
    char lock[PATH_MAX + 8];
    snprintf(lock, sizeof(lock), "%s/lock", s->dir);
    int fd = open(lock, O_RDONLY);
    if (fd < 0) return 0;
    struct flock fl = { .l_type = F_WRLCK, .l_whence = SEEK_SET, .l_start = 0, .l_len = 1 };
    pid_t holder = fcntl(fd, F_GETLK, &fl) == 0 && fl.l_type != F_UNLCK ? fl.l_pid : 0;
    close(fd);
    return holder;
}

static int in_session(pid_t pid, const struct session *s)
{
    struct proc_vnodepathinfo vpi;
    size_t len = strlen(s->drive_c);
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &vpi, sizeof(vpi)) == (int)sizeof(vpi)) {
        const char *cwd = vpi.pvi_cdir.vip_path;
        if (strncmp(cwd, s->drive_c, len) == 0 && (cwd[len] == '\0' || cwd[len] == '/')) return 1;
    }

    struct proc_regionwithpathinfo rp;
    uint64_t addr = 0;
    for (int i = 0; i < 100000; i++) {
        int r = proc_pidinfo(pid, PROC_PIDREGIONPATHINFO, addr, &rp, sizeof(rp));
        if (r != (int)sizeof(rp)) break;
        if (rp.prp_vip.vip_path[0] && strstr(rp.prp_vip.vip_path, s->key) != NULL) return 1;
        uint64_t next = rp.prp_prinfo.pri_address + rp.prp_prinfo.pri_size;
        if (next <= addr) break;
        addr = next;
    }
    return 0;
}

static int end_leftover(pid_t pid)
{
    char name[2 * MAXCOMLEN + 1] = "?";
    struct proc_bsdinfo bi;
    int ppid = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, sizeof(bi)) == (int)sizeof(bi)
                   ? (int)bi.pbi_ppid : -1;
    proc_name(pid, name, sizeof(name));
    if (kill(pid, SIGKILL) == 0) {
        logf_to(stderr, "ended leftover Wine process %d (%s, parent %d)", pid, name, ppid);
        return 1;
    }
    if (errno != ESRCH)
        logf_to(stderr, "could not end leftover Wine process %d (%s): %s", pid, name, strerror(errno));
    return 0;
}

static int reap(const char *engine, const struct session *s)
{
    if (session_server(s)) return 0;
    pid_t pids[256], mine[256];
    int n = engine_procs(engine, pids, 256), m = 0;
    for (int i = 0; i < n; i++) {
        if (in_session(pids[i], s)) mine[m++] = pids[i];
    }
    if (m == 0 || session_server(s)) return 0;
    int ended = 0;
    for (int i = 0; i < m; i++) ended += end_leftover(mine[i]);
    return ended;
}

static void clear_exception_ports(void)
{
    task_set_exception_ports(mach_task_self(),
                             EXC_MASK_BAD_ACCESS | EXC_MASK_BAD_INSTRUCTION | EXC_MASK_BREAKPOINT,
                             MACH_PORT_NULL, EXCEPTION_DEFAULT, THREAD_STATE_NONE);
}

static int run_detached(const char *path, char *const argv[], const char *errpath, int timeout)
{
    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        close_inherited_fds();
        int nullfd = open("/dev/null", O_RDWR);
        int errfd = errpath ? open(errpath, O_WRONLY | O_CREAT | O_APPEND, 0644) : -1;
        if (nullfd >= 0) {
            dup2(nullfd, 0);
            dup2(nullfd, 1);
            if (errfd < 0) dup2(nullfd, 2);
        }
        if (errfd >= 0) dup2(errfd, 2);
        if (nullfd > 2) close(nullfd);
        if (errfd > 2) close(errfd);
        if (timeout > 0) alarm((unsigned int)timeout);
        clear_exception_ports();
        execv(path, argv);
        _exit(127);
    }
    if (pid < 0) return -1;
    int st = 0;
    while (waitpid(pid, &st, 0) < 0) {
        if (errno != EINTR) return -1;
    }
    return st;
}

static void on_alarm(int sig) { (void)sig; }

static int start_session(const char *wslog)
{
    const char *engine = getenv("SWG_ENGINE");
    const char *prefix = getenv("WINEPREFIX");
    struct session s;
    if (!engine || !*engine || !session_of(prefix, &s)) {
        logf_to(stderr, "start-session: no engine or prefix (SWG_ENGINE, WINEPREFIX)");
        return 1;
    }

    char lockdir[PATH_MAX], lock[PATH_MAX + 64];
    snprintf(lockdir, sizeof(lockdir), "/tmp/.wine-%u", getuid());
    mkdir(lockdir, 0700);
    snprintf(lock, sizeof(lock), "%s/swg-on-mac-%llx-%llx.lock", lockdir,
             (unsigned long long)s.dev, (unsigned long long)s.ino);
    int lfd = open(lock, O_RDWR | O_CREAT, 0600);
    if (lfd >= 0) {
        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_handler = on_alarm;
        sigaction(SIGALRM, &sa, NULL);
        alarm(150);
        if (flock(lfd, LOCK_EX) != 0)
            logf_to(stderr, "start-session: lock: %s, continuing without lock", strerror(errno));
        alarm(0);
    }

    int reaped = reap(engine, &s);
    char server[PATH_MAX], wine[PATH_MAX];
    snprintf(server, sizeof(server), "%s/bin/wineserver", engine);
    snprintf(wine, sizeof(wine), "%s/bin/wine", engine);
    char *sargv[] = { "wineserver", "-p10", NULL };
    int st = run_detached(server, sargv, wslog, 30);
    int code = st >= 0 && WIFEXITED(st) ? WEXITSTATUS(st) : -1;
    int ret = 0;
    if (code == 0) {
        long long t0 = now_ms();
        char *bargv[] = { "wine", "reg", "query", "HKCU\\Software\\Wine", "/v", "SWGonMacSession", NULL };
        int bst = run_detached(wine, bargv, NULL, 120);
        double took = (now_ms() - t0) / 1000.0;
        char boot[64];
        if (bst < 0 || (WIFEXITED(bst) && WEXITSTATUS(bst) == 127))
            snprintf(boot, sizeof(boot), "bootstrap could not run");
        else if (WIFSIGNALED(bst) && WTERMSIG(bst) == SIGALRM)
            snprintf(boot, sizeof(boot), "bootstrap timed out");
        else if (WIFSIGNALED(bst))
            snprintf(boot, sizeof(boot), "bootstrap ended by signal %d", WTERMSIG(bst));
        else
            snprintf(boot, sizeof(boot), "bootstrap done");
        logf_to(stderr, "Wine session started (wineserver %d, -p10); %s after %.1f s",
              session_server(&s), boot, took);
    } else if (code != 2) {
        logf_to(stderr, "start-session: wineserver -p10 failed (%s %d)", code < 0 ? "signal" : "exit",
              code < 0 && st >= 0 && WIFSIGNALED(st) ? WTERMSIG(st) : code);
        ret = 1;
    }
    if (lfd >= 0) close(lfd);
    return ret == 0 && reaped ? 3 : ret;
}

static const int game_signals[] = { SIGTERM, SIGINT, SIGHUP, SIGQUIT };
static volatile pid_t game_pid;

static void pass_on(int sig)
{
    if (game_pid > 0) kill(game_pid, sig);
}

static int run_game(const char *holdlog, const char *note, char **argv)
{
    sigset_t block, old;
    sigemptyset(&block);
    for (size_t i = 0; i < sizeof(game_signals) / sizeof(*game_signals); i++)
        sigaddset(&block, game_signals[i]);
    sigprocmask(SIG_BLOCK, &block, &old);

    long long t0 = now_ms();
    pid_t pid = fork();
    if (pid == 0) {
        sigprocmask(SIG_SETMASK, &old, NULL);
        clear_exception_ports();
        execv(argv[0], argv);
        _exit(127);
    }
    if (pid < 0) {
        sigprocmask(SIG_SETMASK, &old, NULL);
        clear_exception_ports();
        execv(argv[0], argv);
        return 127;
    }

    game_pid = pid;
    close_inherited_fds();
    int nullfd = open("/dev/null", O_RDWR);
    for (int fd = 0; fd <= 2 && nullfd >= 0; fd++) dup2(nullfd, fd);
    if (nullfd > 2) close(nullfd);

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = pass_on;
    sa.sa_flags = SA_RESTART;
    sigemptyset(&sa.sa_mask);
    for (size_t i = 0; i < sizeof(game_signals) / sizeof(*game_signals); i++)
        sigaction(game_signals[i], &sa, NULL);
    sigprocmask(SIG_SETMASK, &old, NULL);

    // Once the child is reaped its pid may belong to another process, so wait without reaping it
    // and keep pass_on out until game_pid is cleared
    siginfo_t info;
    while (waitid(P_PID, (id_t)pid, &info, WEXITED | WNOWAIT) < 0 && errno == EINTR)
        ;
    sigprocmask(SIG_BLOCK, &block, NULL);
    int st = 0;
    while (waitpid(pid, &st, 0) < 0) {
        if (errno != EINTR) {
            st = -1;
            break;
        }
    }
    game_pid = 0;
    sigprocmask(SIG_SETMASK, &old, NULL);

    long long s = (now_ms() - t0) / 1000;
    char how[64], name[16] = "?";
    if (st == -1) {
        snprintf(how, sizeof(how), "end unknown (%s)", strerror(errno));
    } else if (WIFSIGNALED(st)) {
        if (WTERMSIG(st) < NSIG) {
            for (int i = 0; sys_signame[WTERMSIG(st)][i] && i < (int)sizeof(name) - 1; i++) {
                name[i] = (char)toupper((unsigned char)sys_signame[WTERMSIG(st)][i]);
                name[i + 1] = '\0';
            }
        }
        snprintf(how, sizeof(how), "signal %d (SIG%s)%s", WTERMSIG(st), name,
                 WCOREDUMP(st) ? ", core dumped" : "");
    } else {
        snprintf(how, sizeof(how), "exit code %d", WEXITSTATUS(st));
    }

    FILE *f = fopen(holdlog, "a");
    if (f) {
        logf_to(f, "session ended after %lld:%02lld:%02lld (%s): %s",
                s / 3600, s / 60 % 60, s % 60, note, how);
        fclose(f);
    }

    if (st != -1 && WIFSIGNALED(st)) {
        int sig = WTERMSIG(st);
        if (sig == SIGTERM || sig == SIGINT || sig == SIGHUP || sig == SIGKILL) {
            signal(sig, SIG_DFL);
            sigset_t one;
            sigemptyset(&one);
            sigaddset(&one, sig);
            sigprocmask(SIG_UNBLOCK, &one, NULL);
            raise(sig);
        }
        return 128 + sig;
    }
    return st == -1 ? 1 : WEXITSTATUS(st);
}

int main(int argc, char **argv)
{
    if (argc == 3 && !strcmp(argv[1], "--start-session")) return start_session(argv[2]);
    if (argc >= 5 && !strcmp(argv[1], "--run-game")) return run_game(argv[2], argv[3], argv + 4);
    fprintf(stderr, "usage: hold-launcher --start-session WINESERVER_LOG | --run-game HOLD_LOG NOTE PROGRAM [ARGS...]\n");
    return 2;
}
