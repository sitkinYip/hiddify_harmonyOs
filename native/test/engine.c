#include <dlfcn.h>
#include <fcntl.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

static int countLowDescriptors(void)
{
    int total = 0;
    for (int i = 0; i < 256; ++i) {
        if (fcntl(i, F_GETFD) >= 0) {
            ++total;
        }
    }
    return total;
}

// Run in a disposable shell process. No traffic leaves the device.
int main(int argc, char **argv)
{
    if (argc != 2) {
        return 2;
    }
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (lib == NULL) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 3;
    }
    int (*check)(void) = (int (*)(void))dlsym(lib, "HdyCheck");
    int (*start)(int) = (int (*)(int))dlsym(lib, "HdyStart");
    int (*stop)(void) = (int (*)(void))dlsym(lib, "HdyStop");
    if (!check || !start || !stop) {
        return 4;
    }
    int code = check();
    printf("HdyCheck=%d\n", code);
    if (code != 42 || stop() != 0 || start(-1) != 2) {
        return 5;
    }
    int before = countLowDescriptors();
    for (int i = 0; i < 20; ++i) {
        code = check();
        if (code != 42) {
            fprintf(stderr, "Round trip %d failed with %d\n", i, code);
            return 5;
        }
        int fds[2];
        if (socketpair(AF_UNIX, SOCK_DGRAM, 0, fds) != 0) {
            return 6;
        }
        code = start(fds[0]);
        if (code != 0 || start(fds[0]) != 1 || stop() != 0 || stop() != 0 ||
            fcntl(fds[0], F_GETFD) < 0) {
            fprintf(stderr, "Session %d failed, start=%d\n", i, code);
            return 7;
        }
        close(fds[0]);
        close(fds[1]);
    }
    int after = countLowDescriptors();
    printf("Descriptors in [0,255] before=%d after=%d\n", before, after);
    if (after > before) {
        return 8;
    }
    puts("Round trips and session cycles passed: 20/20");
    return 0;
}
