#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>
#include <string.h>

enum { THREADS = 4, CALLS = 5 };
typedef int (*Probe)(void);

struct Job {
    Probe probe;
    int successes;
};

static void *run(void *arg) {
    struct Job *job = arg;
    for (int i = 0; i < CALLS; i++) {
        if (job->probe() == 42) {
            job->successes++;
        }
    }
    return NULL;
}

static int repeat(Probe probe) {
    struct Job jobs[THREADS] = {0};
    pthread_t workers[THREADS];
    int total = 0;
    for (int i = 0; i < THREADS; i++) {
        jobs[i].probe = probe;
        if (pthread_create(&workers[i], NULL, run, &jobs[i]) != 0) {
            fprintf(stderr, "pthread_create failed\n");
            for (int j = 0; j < i; j++) {
                pthread_join(workers[j], NULL);
            }
            return 6;
        }
    }
    for (int i = 0; i < THREADS; i++) {
        if (pthread_join(workers[i], NULL) != 0) {
            return 6;
        }
        total += jobs[i].successes;
    }
    printf("Concurrent calls passed: %d/%d\n", total, THREADS * CALLS);
    return total == THREADS * CALLS ? 0 : 5;
}

// Run in a disposable process. The Go runtime stays loaded until process exit.
int main(int argc, char **argv) {
    if (argc != 2 && !(argc == 3 && strcmp(argv[2], "--repeat") == 0)) {
        fprintf(stderr, "Usage: %s <absolute path to probe library> [--repeat]\n", argv[0]);
        return 2;
    }
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        fprintf(stderr, "dlopen failed: %s\n", dlerror());
        return 3;
    }
    Probe probe = (Probe)dlsym(lib, "ProbeCore");
    if (!probe) {
        fprintf(stderr, "dlsym failed: %s\n", dlerror());
        return 4;
    }
    int result = probe();
    printf("ProbeCore=%d\n", result);
    if (result != 42) {
        return 5;
    }
    return argc == 3 ? repeat(probe) : 0;
}
