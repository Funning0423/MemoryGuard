/*
 * disk_guard_gate.c — Zero-resident macOS APFS watermark gatekeeper.
 *
 * Invoked periodically by launchd (0 B resident RAM between runs).
 * Performs a single statvfs("/") syscall (~0.3-1 ms, 0 disk writes, 0 directory scans).
 * Python cleaner is ONLY exec'd when available bytes fall below threshold_bytes
 * and no cooldown / circuit-breaker / pause mute is active (unless available
 * space drops further below emergency_retrigger_bytes).
 *
 * Usage:
 *   disk_guard_gate <threshold_bytes> <recover_bytes> <mute_file> <python_bin> <cleaner_py>
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/statvfs.h>
#include <time.h>
#include <unistd.h>

#define PAUSE_SENTINEL 9999999999LL

static void read_mute_file(const char *path, long long *out_until, uint64_t *out_retrigger_bytes) {
    *out_until = 0;
    *out_retrigger_bytes = 0;
    int fd = open(path, O_RDONLY);
    if (fd < 0) return;
    char buf[64];
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return;
    buf[n] = '\0';
    char *endp = NULL;
    *out_until = strtoll(buf, &endp, 10);
    if (endp && *endp != '\0') {
        *out_retrigger_bytes = strtoull(endp, NULL, 10);
    }
}

int main(int argc, char *argv[]) {
    if (argc < 6) return 2;

    uint64_t threshold_bytes = strtoull(argv[1], NULL, 10);
    uint64_t recover_bytes   = strtoull(argv[2], NULL, 10);
    const char *mute_file    = argv[3];
    const char *python_bin   = argv[4];
    const char *cleaner_py   = argv[5];

    struct statvfs st;
    if (statvfs("/", &st) != 0) return 1;

    uint64_t avail_bytes = (uint64_t)st.f_bavail * (uint64_t)st.f_frsize;
    long long mute_until = 0;
    uint64_t retrigger_bytes = 0;
    read_mute_file(mute_file, &mute_until, &retrigger_bytes);

    /* Healthy fast-path: 0 Python startup, 0 directory scans, 0 disk writes */
    if (avail_bytes >= threshold_bytes) {
        if (mute_until > 0 && mute_until < PAUSE_SENTINEL && avail_bytes >= recover_bytes) {
            unlink(mute_file);
        }
        return 0;
    }

    /* Explicitly paused by user */
    if (mute_until >= PAUSE_SENTINEL) {
        return 0;
    }

    /* Cooldown / circuit-breaker active, UNLESS space dropped further below emergency floor */
    if (mute_until > 0 && (long long)time(NULL) < mute_until) {
        if (retrigger_bytes > 0 && avail_bytes <= retrigger_bytes) {
            unlink(mute_file);
        } else {
            return 0;
        }
    }

    /* Passive handoff: replace process image with Python cleaner */
    char *exec_argv[] = {
        (char *)python_bin,
        (char *)cleaner_py,
        "guard",
        "check",
        NULL
    };
    execv(python_bin, exec_argv);
    return 1;
}
