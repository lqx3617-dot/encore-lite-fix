#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;

static const char *GAME = "/Library/ThermalUnlock/D73AP-Info-game.plist";
static const char *TARGET = "/rootfs/System/Library/ThermalMonitor/D73AP-Info.plist";
static const char *TARGET2 = "/System/Library/ThermalMonitor/D73AP-Info.plist";

static int is_mounted(const char *path) {
    struct statfs *mnts; int n = getmntinfo(&mnts, MNT_NOWAIT);
    for (int i = 0; i < n; i++) if (strcmp(mnts[i].f_mntonname, path) == 0) return 1;
    return 0;
}
static void restart_daemon(void) {
    const char *cmds[][5] = {
        {"/bin/launchctl","kickstart","-k","user/501/com.apple.thermalmonitord",NULL},
        {"/bin/launchctl","kickstart","-k","system/com.apple.thermalmonitord",NULL},
        {"/usr/bin/killall","-9","thermalmonitord",NULL,NULL},
    };
    for (int i = 0; i < 3; i++) {
        pid_t pid; int st;
        if (posix_spawn(&pid, cmds[i][0], NULL, NULL, (char *const *)cmds[i], environ) == 0) {
            waitpid(pid, &st, 0);
            if (WIFEXITED(st) && WEXITSTATUS(st) == 0) return;
        }
    }
}
int main(int argc, char **argv) {
    if (argc < 2) { printf("usage: thermalunlock on|off|status\n"); return 2; }
    if (strcmp(argv[1], "status") == 0) {
        printf("%s\n", (is_mounted(TARGET) || is_mounted(TARGET2)) ? "on" : "off");
        return 0;
    }
    if (strcmp(argv[1], "on") == 0) {
        if (access(GAME, R_OK) != 0) { perror("game plist"); return 1; }
        int ok = 0;
        const char *targets[] = {TARGET, TARGET2};
        for (int i = 0; i < 2; i++) {
            if (access(targets[i], F_OK) != 0) continue;
            if (is_mounted(targets[i])) { ok = 1; continue; }
            if (mount("bindfs", targets[i], MNT_RDONLY, (void *)GAME) == 0) ok = 1;
            else fprintf(stderr, "mount %s: %s\n", targets[i], strerror(errno));
        }
        if (!ok) return 1;
        restart_daemon();
        printf("on\n"); return 0;
    }
    if (strcmp(argv[1], "off") == 0) {
        const char *targets[] = {TARGET, TARGET2};
        for (int i = 0; i < 2; i++)
            while (is_mounted(targets[i])) {
                if (unmount(targets[i], MNT_FORCE) != 0) { perror("unmount"); break; }
            }
        restart_daemon();
        printf("off\n"); return 0;
    }
    return 2;
}
