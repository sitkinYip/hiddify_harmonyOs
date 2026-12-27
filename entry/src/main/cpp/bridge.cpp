#include "napi/native_api.h"
#include "owner.h"

#include <atomic>
#include <dlfcn.h>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <string>
#include <unistd.h>

napi_value QueuePaste(napi_env env, napi_callback_info info);

namespace {
// A Go runtime is process-wide. Keep the handle alive until process exit.
struct Engine {
    void *handle = dlopen("libhdygo.so", RTLD_NOW | RTLD_LOCAL);
    using Simple = int (*)();
    using Start = int (*)(int);
    using Parse = char *(*)(char *);
    using Stats = char *(*)();
    using Pair = char *(*)(char *, char *);
    using Validate = int (*)(void *, int, int);
    using Free = void (*)(char *);
    using Connect = int (*)(int, char *, char *, char *);
    using ConnectOptions = int (*)(int, char *, char *, char *, char *);
    Simple check = symbol<Simple>("HdyCheck");
    Start start = symbol<Start>("HdyStart");
    Start hasReply = symbol<Start>("HdyHasReply");
    Simple stop = symbol<Simple>("HdyStop");
    Parse parse = symbol<Parse>("HdyParse");
    Pair unlock = symbol<Pair>("HdyUnlock");
    Pair hostID = symbol<Pair>("HdyHostID");
    Stats seed = symbol<Stats>("HdySeed");
    Parse digest = symbol<Parse>("HdyDigest");
    Validate validate = symbol<Validate>("HdyValidateRules");
    Parse command = symbol<Parse>("HdyCommand");
    Stats stats = symbol<Stats>("HdyStats");
    Free release = symbol<Free>("HdyFree");
    Connect connect = symbol<Connect>("HdyConnect");
    ConnectOptions connectOptions = symbol<ConnectOptions>("HdyConnectWithOptions");
    SetOwnerFinder setOwnerFinder = symbol<SetOwnerFinder>("HdySetOwnerFinder");

    template <typename T> T symbol(const char *name) const
    {
        return handle ? reinterpret_cast<T>(dlsym(handle, name)) : nullptr;
    }
};

const Engine &GetEngine()
{
    static const Engine engine;
    return engine;
}

napi_value RegisterOwner(napi_env env, napi_callback_info info)
{
    return RegisterOwnerFinder(env, info, GetEngine().setOwnerFinder);
}

enum class Operation { CHECK, START, STOP, PARSE, CONNECT, CONNECT_OPTIONS, COMMAND, STATS, REPLY,
    UNLOCK, VALIDATE, HOST_ID, SEED, DIGEST };

bool TextResult(Operation op)
{
    return op == Operation::UNLOCK || op == Operation::HOST_ID || op == Operation::SEED || op == Operation::DIGEST;
}

void Wipe(std::string &text)
{
    volatile char *p = text.data();
    for (size_t i = 0; i < text.size(); ++i) p[i] = 0;
}
constexpr size_t MAX_INPUT = 8 * 1024 * 1024;
// User settings plus one JSON-escaped 8 MiB secondary profile, supplied
// in memory only for connect and offline probes.
constexpr size_t MAX_SETTINGS = 4 * 1024 * 1024 + 2 * MAX_INPUT;
constexpr size_t MAX_COMMAND = (MAX_INPUT + MAX_SETTINGS) * 2 + 8192;
constexpr size_t MAX_NAME = 4096;
std::mutex lifecycle;
std::atomic<unsigned long> generation{0};

struct Job {
    explicit Job(Operation op) : operation(op) {}
    ~Job()
    {
        if (operation == Operation::UNLOCK) Wipe(node);
        if (operation == Operation::HOST_ID) Wipe(content);
        if (TextResult(operation)) Wipe(parsed);
        if (fd >= 0) {
            close(fd);
        }
    }
    Operation operation;
    int fd = -1;
    int port = 0;
    bool binary = false;
    int result = -1;
    unsigned long session = 0;
    std::string content;
    std::string node;
    std::string workDir;
    std::string settings;
    std::string parsed;
    napi_deferred deferred = nullptr;
    napi_async_work work = nullptr;
};

void Execute(napi_env, void *data)
{
    auto &job = *static_cast<Job *>(data);
    const Engine &engine = GetEngine();
    if (!engine.check || !engine.start || !engine.stop) {
        job.result = -2;
        return;
    }
    if (job.operation == Operation::VALIDATE) {
        job.result = engine.validate ? engine.validate(job.content.data(), static_cast<int>(job.content.size()),
            job.binary ? 1 : 0) : -2;
        return;
    }
    if (TextResult(job.operation)) {
        if (!engine.release) return;
        char *raw = nullptr;
        if (job.operation == Operation::UNLOCK && engine.unlock) raw = engine.unlock(job.content.data(), job.node.data());
        if (job.operation == Operation::HOST_ID && engine.hostID) raw = engine.hostID(job.content.data(), job.node.data());
        if (job.operation == Operation::SEED && engine.seed) raw = engine.seed();
        if (job.operation == Operation::DIGEST && engine.digest) raw = engine.digest(job.content.data());
        std::unique_ptr<char, Engine::Free> owned(raw, engine.release);
        if (raw) {
            job.parsed.assign(raw);
            volatile char *p = raw;
            for (size_t i = 0; i < job.parsed.size(); ++i) p[i] = 0;
        }
        return;
    }
    if (job.operation == Operation::CHECK) {
        job.result = engine.check();
        return;
    }
    if (job.operation == Operation::REPLY) {
        job.result = engine.hasReply ? engine.hasReply(job.port) : -2;
        return;
    }
    if (job.operation == Operation::PARSE || job.operation == Operation::STATS || job.operation == Operation::COMMAND) {
        if (engine.parse && engine.stats && engine.release && engine.command) {
            if (job.operation == Operation::COMMAND && job.session != generation.load()) {
                job.parsed = R"({"code":22,"selected":-1,"active":-1,"delays":[],"downloads":[],"uploads":[],"testing":false})";
                return;
            }
            char *raw = job.operation == Operation::STATS ? engine.stats() :
                (job.operation == Operation::PARSE ? engine.parse(job.content.data()) : engine.command(job.content.data()));
            std::unique_ptr<char, Engine::Free> result(raw, engine.release);
            if (result) {
                job.parsed.assign(result.get());
            }
        }
        return;
    }
    std::lock_guard<std::mutex> guard(lifecycle);
    if (job.operation == Operation::STOP) {
        job.result = engine.stop();
    } else {
        // A stop queued while this job was waiting supersedes the pending start.
        if (job.session != generation.load()) {
            job.result = -3;
        } else if (job.operation == Operation::CONNECT) {
            job.result = engine.connect ? engine.connect(job.fd, job.content.data(), job.node.data(),
                job.workDir.data()) : -2;
        } else if (job.operation == Operation::CONNECT_OPTIONS) {
            job.result = engine.connectOptions ? engine.connectOptions(job.fd, job.content.data(), job.node.data(),
                job.workDir.data(), job.settings.data()) : -2;
        } else {
            job.result = engine.start(job.fd);
        }
    }
}

void Complete(napi_env env, napi_status status, void *data)
{
    std::unique_ptr<Job> job(static_cast<Job *>(data));
    napi_value value = nullptr;
    if (TextResult(job->operation)) {
        napi_create_string_utf8(env, status == napi_ok ? job->parsed.c_str() : "", NAPI_AUTO_LENGTH, &value);
    } else if (job->operation == Operation::PARSE || job->operation == Operation::STATS || job->operation == Operation::COMMAND) {
        const char *failure = "{\"code\":-1}";
        if (job->operation == Operation::COMMAND) {
            failure = R"({"code":-1,"selected":-1,"active":-1,"delays":[],"downloads":[],"uploads":[],"testing":false})";
        } else if (job->operation == Operation::PARSE) {
            failure = R"({"code":-1,"nodes":[],"types":[],"invalid":0,"unsupported":0,"dependent":0,"filtered":0})";
        }
        const char *json = status == napi_ok && !job->parsed.empty() ? job->parsed.c_str() : failure;
        napi_create_string_utf8(env, json, NAPI_AUTO_LENGTH, &value);
    } else {
        napi_create_int32(env, status == napi_ok ? job->result : -1, &value);
    }
    napi_resolve_deferred(env, job->deferred, value);
    napi_delete_async_work(env, job->work);
}

// N-API values may only be accessed on the calling ArkTS thread. Copy and
// bound the input before queueing work. Reject embedded C string terminators.
bool StringArg(napi_env env, napi_value arg, std::string &text, size_t limit)
{
    size_t size = 0;
    if (napi_get_value_string_utf8(env, arg, nullptr, 0, &size) != napi_ok || size == 0 || size > limit) {
        return false;
    }
    text.resize(size);
    size_t copied = 0;
    return napi_get_value_string_utf8(env, arg, text.data(), size + 1, &copied) == napi_ok &&
        copied == size && text.find('\0') == std::string::npos;
}

template <Operation op> napi_value Queue(napi_env env, napi_callback_info info)
{
    auto job = std::make_unique<Job>(op);
    napi_value args[6]{};
    size_t count = 6;
    if (napi_get_cb_info(env, info, &count, args, nullptr, nullptr) != napi_ok) {
        napi_throw_type_error(env, nullptr, "Invalid call");
        return nullptr;
    }
    if constexpr (op == Operation::VALIDATE) {
        void *bytes = nullptr;
        size_t length = 0;
        if (count != 2 || napi_get_arraybuffer_info(env, args[0], &bytes, &length) != napi_ok || !bytes ||
            length == 0 || length > 12 * 1024 * 1024 || napi_get_value_bool(env, args[1], &job->binary) != napi_ok) {
            napi_throw_type_error(env, nullptr, "Invalid rule file");
            return nullptr;
        }
        job->content.assign(static_cast<const char *>(bytes), length);
    } else if constexpr (op == Operation::HOST_ID || op == Operation::UNLOCK) {
        if (count != 2 || !StringArg(env, args[0], job->content, op == Operation::HOST_ID ? 256 : MAX_INPUT) ||
            !StringArg(env, args[1], job->node, MAX_NAME)) {
            napi_throw_type_error(env, nullptr, "Invalid arguments");
            return nullptr;
        }
    } else if constexpr (op == Operation::PARSE || op == Operation::COMMAND || op == Operation::DIGEST) {
        if (count != 1 || !StringArg(env, args[0], job->content, op == Operation::PARSE ? MAX_INPUT : MAX_COMMAND)) {
            napi_throw_type_error(env, nullptr, "Invalid command or profile");
            return nullptr;
        }
        job->session = generation.load();
    } else if constexpr (op == Operation::CONNECT || op == Operation::CONNECT_OPTIONS) {
        if (count != (op == Operation::CONNECT ? 4 : 5) || !StringArg(env, args[1], job->content, MAX_INPUT) ||
            !StringArg(env, args[2], job->node, MAX_NAME) || !StringArg(env, args[3], job->workDir, MAX_NAME) ||
            (op == Operation::CONNECT_OPTIONS && !StringArg(env, args[4], job->settings, MAX_SETTINGS))) {
            napi_throw_type_error(env, nullptr, "Invalid profile parameters");
            return nullptr;
        }
    }
    if constexpr (op == Operation::REPLY) {
        if (count != 1 || napi_get_value_int32(env, args[0], &job->port) != napi_ok ||
            job->port < 1 || job->port > 65535) {
            napi_throw_type_error(env, nullptr, "Invalid port");
            return nullptr;
        }
    } else if constexpr (op == Operation::START || op == Operation::CONNECT || op == Operation::CONNECT_OPTIONS) {
        int32_t fd = -1;
        if (count < 1 || napi_get_value_int32(env, args[0], &fd) != napi_ok) {
            napi_throw_type_error(env, nullptr, "Invalid VPN descriptor");
            return nullptr;
        }
        // The core accepts this sentinel only when serviceMode == proxy.
        if (op == Operation::CONNECT_OPTIONS && fd == -2) {
            job->fd = fd;
        } else if (fd < 0 || (job->fd = fcntl(fd, F_DUPFD_CLOEXEC, 0)) < 0) {
            napi_throw_type_error(env, nullptr, "Invalid VPN descriptor");
            return nullptr;
        }
        // Keep a reference while the work item is in flight. Go retains its own copy.
        job->session = generation.load();
    } else if constexpr (op == Operation::STOP) {
        ++generation;
    }
    napi_value promise = nullptr;
    napi_value name = nullptr;
    if (napi_create_string_utf8(env, "HiddifyCore", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_promise(env, &job->deferred, &promise) != napi_ok ||
        napi_create_async_work(env, nullptr, name, Execute, Complete, job.get(), &job->work) != napi_ok ||
        napi_queue_async_work(env, job->work) != napi_ok) {
        if (job->work) {
            napi_delete_async_work(env, job->work);
        }
        napi_throw_error(env, nullptr, "Cannot schedule core operation");
        return nullptr;
    }
    job.release();
    return promise;
}

napi_value Init(napi_env env, napi_value exports)
{
    const napi_property_descriptor methods[] = {
        {"registerOwnerFinder", nullptr, RegisterOwner, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"unregisterOwnerFinder", nullptr, UnregisterOwnerFinder, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"readPaste", nullptr, QueuePaste, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"check", nullptr, Queue<Operation::CHECK>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"start", nullptr, Queue<Operation::START>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stop", nullptr, Queue<Operation::STOP>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"parse", nullptr, Queue<Operation::PARSE>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"unlock", nullptr, Queue<Operation::UNLOCK>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"validateRules", nullptr, Queue<Operation::VALIDATE>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"digest", nullptr, Queue<Operation::DIGEST>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"seed", nullptr, Queue<Operation::SEED>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hostID", nullptr, Queue<Operation::HOST_ID>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"connect", nullptr, Queue<Operation::CONNECT>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"connectWithOptions", nullptr, Queue<Operation::CONNECT_OPTIONS>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"command", nullptr, Queue<Operation::COMMAND>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stats", nullptr, Queue<Operation::STATS>, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hasReply", nullptr, Queue<Operation::REPLY>, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    if (napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods) != napi_ok) {
        return nullptr;
    }
    return exports;
}

napi_module module = {1, 0, nullptr, Init, "hiddify", nullptr, {nullptr}};
} // namespace

extern "C" __attribute__((constructor)) void RegisterHiddify()
{
    napi_module_register(&module);
}
