#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

// Only reserved test names and loopback addresses. Starting the engine never
// dials a proxy until a packet is injected. No real subscription is needed.
struct Fixture {
    const char *content;
    const char *tag;
    const char *type;
};

static const struct Fixture fixtures[] = {
    {"{\"outbounds\":["
     "{\"type\":\"selector\",\"tag\":\"choose\",\"outbounds\":[\"automatic\",\"Local\"]},"
     "{\"type\":\"urltest\",\"tag\":\"automatic\",\"outbounds\":[\"Local\"]},"
     "{\"type\":\"direct\",\"tag\":\"bypass\"},"
     "{\"type\":\"socks\",\"tag\":\"Local\",\"server\":\"127.0.0.1\",\"server_port\":1080}]}",
     "Local", "socks"},
    {"trojan://fake@example.invalid:443#Single", "Single", "trojan"},
    {"dHJvamFuOi8vZmFrZUBleGFtcGxlLmludmFsaWQ6NDQzI0Jhc2U2NA==", "Base64", "trojan"},
    {"proxies:\n  - {name: Clash, type: socks5, server: 127.0.0.1, port: 1080}\n", "Clash", "socks"},
    {"vless://11111111-2222-4333-8444-555555555555@example.invalid:443?security=tls#VLESS", "VLESS", "vless"},
    {"ss://YWVzLTI1Ni1nY206ZmFrZQ==@127.0.0.1:12345#Shadowsocks", "Shadowsocks", "shadowsocks"}
};

int main(int argc, char **argv)
{
    if (argc != 2) return 2;
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!lib) {fprintf(stderr, "%s\n", dlerror()); return 3;}
    char *(*parse)(const char *) = dlsym(lib, "HdyParse");
    char *(*command)(const char *) = dlsym(lib, "HdyCommand");
    int (*connectWithOptions)(int, const char *, const char *, const char *, const char *) =
        dlsym(lib, "HdyConnectWithOptions");
    int (*start)(int, const char *, const char *, const char *) = dlsym(lib, "HdyConnect");
    int (*stop)(void) = dlsym(lib, "HdyStop");
    char *(*stats)(void) = dlsym(lib, "HdyStats");
    int (*hasReply)(int) = dlsym(lib, "HdyHasReply");
    void (*release)(char *) = dlsym(lib, "HdyFree");
    if (!parse || !start || !stop || !stats || !hasReply || !release || !command || !connectWithOptions) return 4;
    int failed = 0;
    for (unsigned i = 0; i < sizeof fixtures / sizeof fixtures[0]; i++) {
        int fds[2];
        if (socketpair(AF_UNIX, SOCK_DGRAM, 0, fds) != 0) return 5;
        const struct Fixture item = fixtures[i];
        char expected[224];
        snprintf(expected, sizeof expected, "{\"code\":0,\"nodes\":[\"%s\"],\"types\":[\"%s\"],"
                 "\"invalid\":0,\"unsupported\":0,\"dependent\":0,\"filtered\":0}", item.tag, item.type);
        char *data = parse(item.content);
        int code = i % 2 ? start(fds[0], item.content, item.tag, "/data/local/tmp") :
            connectWithOptions(fds[0], item.content, item.tag, "/data/local/tmp", "{\"mtu\":1400}");
        char *state = command("{\"op\":\"status\"}");
        char *counters = stats();
        int valid = !strcmp(data, expected) && code == 0 &&
                    strstr(state, "\"active\":0") && strstr(state, "\"selected\":0") &&
                    strstr(state, "\"delays\":[0]") && strstr(state, "\"testing\":false") &&
                    !hasReply(-1) && !hasReply(0) && !hasReply(65535) && !hasReply(65536) &&
                    strstr(counters, "\"up\":0") && strstr(counters, "\"down\":0") &&
                    strstr(counters, "\"answered\":0");
        printf("%s labels=%s start=%d\n", item.tag, data, code);
        release(data);
        release(counters);
        release(state);
        if (stop() != 0 || !valid || hasReply(49151)) ++failed;
        if (start(fds[0], item.content, "missing", "/data/local/tmp") != 14) ++failed;
        close(fds[0]);
        close(fds[1]);
    }
    const char *rejected[] = {"", "https://example.invalid/subscription",
                              "{\"outbounds\":[{\"type\":\"direct\",\"tag\":\"bypass\"}]}"};
    for (unsigned i = 0; i < sizeof rejected / sizeof rejected[0]; i++) {
        char *data = parse(rejected[i]);
        if (strstr(data, "\"code\":0") || !strstr(data, "\"nodes\":[]")) ++failed;
        release(data);
    }
    // The parser must not include a rejected line, its arbitrary scheme, or
    // any text from an upstream error in the information passed to ArkTS.
    char *summary = parse("socks://127.0.0.1:1080#Demo\n"
                          "secret-scheme://secret@example.invalid/test\n"
                          "vless://secret@example.invalid:443?type=nonesuch#secret");
    if (!summary || strcmp(summary, "{\"code\":0,\"nodes\":[\"Demo\"],\"types\":[\"socks\"],"
                           "\"invalid\":1,\"unsupported\":1,\"dependent\":0,\"filtered\":0,"
                           "\"reason\":\"unsupportedScheme\"}")) ++failed;
    release(summary);
    printf("Failures=%d\n", failed);
    return failed ? 6 : 0;
}
