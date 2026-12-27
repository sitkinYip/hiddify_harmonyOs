#include "owner.h"

#include <chrono>
#include <condition_variable>
#include <cstring>
#include <mutex>
#include <string>
#include <unordered_map>
#include <utility>

namespace {
using Clock = std::chrono::steady_clock;
constexpr auto TIMEOUT = std::chrono::milliseconds(60);
constexpr size_t MAX_PENDING = 32;
constexpr size_t MAX_BUNDLE = 128;

struct Tuple {
    int protocol;
    std::string source;
    int sourcePort;
    std::string destination;
    int destinationPort;
};

struct Query {
    explicit Query(Tuple flow) : tuple(std::move(flow)) {}
    Tuple tuple;
    Clock::time_point deadline = Clock::now() + TIMEOUT;
    std::condition_variable ready;
    bool done = false;
    std::string result;
};

// Only an opaque nonzero token crosses the event queue. A timeout can
// immediately retire the tuple even if the event loop never runs again.
struct Finder {
    std::mutex mutex;
    napi_env owner = nullptr;
    napi_threadsafe_function queue = nullptr;
    SetOwnerFinder setter = nullptr;
    uint64_t generation = 0;
    uintptr_t lastToken = 0;
    std::unordered_map<uintptr_t, Query *> pending;
};
Finder finder;

int Lookup(uint64_t generation, int protocol, const char *local, int localPort, const char *remote,
    int remotePort, char *out, int capacity)
{
    Query query({protocol, local, localPort, remote, remotePort});
    std::unique_lock<std::mutex> lock(finder.mutex);
    if (!finder.queue || generation != finder.generation || finder.pending.size() >= MAX_PENDING) {
        return 0;
    }
    const uintptr_t token = ++finder.lastToken;
    if (!token || !finder.pending.emplace(token, &query).second) {
        return 0;
    }
    // Serialize the nonblocking enqueue with queue destruction. Never hold
    // this lock during the ArkTS call or the wait for its result.
    if (napi_call_threadsafe_function(finder.queue, reinterpret_cast<void *>(token), napi_tsfn_nonblocking) == napi_ok) {
        query.ready.wait_until(lock, query.deadline, [&] { return query.done || generation != finder.generation; });
    }
    finder.pending.erase(token);
    if (generation != finder.generation || Clock::now() >= query.deadline || !query.done ||
        query.result.empty() || capacity <= 0 || query.result.size() >= static_cast<size_t>(capacity)) {
        return 0;
    }
    std::memcpy(out, query.result.data(), query.result.size());
    return static_cast<int>(query.result.size());
}

std::string CallFinder(napi_env env, napi_value callback, const Tuple &flow)
{
    napi_value args[5]{};
    napi_value receiver = nullptr;
    napi_value value = nullptr;
    if (napi_get_undefined(env, &receiver) != napi_ok ||
        napi_create_int32(env, flow.protocol, &args[0]) != napi_ok ||
        napi_create_string_utf8(env, flow.source.data(), flow.source.size(), &args[1]) != napi_ok ||
        napi_create_int32(env, flow.sourcePort, &args[2]) != napi_ok ||
        napi_create_string_utf8(env, flow.destination.data(), flow.destination.size(), &args[3]) != napi_ok ||
        napi_create_int32(env, flow.destinationPort, &args[4]) != napi_ok) {
        return {};
    }
    if (napi_call_function(env, receiver, callback, 5, args, &value) != napi_ok) {
        bool pending = false;
        if (napi_is_exception_pending(env, &pending) == napi_ok && pending) {
            napi_value ignored = nullptr;
            napi_get_and_clear_last_exception(env, &ignored);
        }
        return {};
    }
    char name[MAX_BUNDLE + 1]{};
    size_t size = 0, copied = 0;
    if (napi_get_value_string_utf8(env, value, nullptr, 0, &size) != napi_ok ||
        size == 0 || size > MAX_BUNDLE ||
        napi_get_value_string_utf8(env, value, name, sizeof(name), &copied) != napi_ok || copied != size) {
        return {};
    }
    return std::string(name, size);
}

void Dispatch(napi_env env, napi_value callback, void *, void *data)
{
    const auto token = reinterpret_cast<uintptr_t>(data);
    Tuple flow;
    {
        std::lock_guard<std::mutex> lock(finder.mutex);
        auto it = finder.pending.find(token);
        if (!env || !callback || env != finder.owner || it == finder.pending.end() ||
            Clock::now() >= it->second->deadline) {
            return;
        }
        flow = it->second->tuple;
    }
    auto result = CallFinder(env, callback, flow);
    std::lock_guard<std::mutex> lock(finder.mutex);
    auto it = finder.pending.find(token);
    if (it != finder.pending.end()) {
        Query &query = *it->second;
        query.result = std::move(result);
        query.done = true;
        query.ready.notify_one();
    }
}

void Cleanup(void *data);

void Retire(napi_env env, bool cleanup)
{
    napi_threadsafe_function queue = nullptr;
    {
        std::lock_guard<std::mutex> lock(finder.mutex);
        if (env != finder.owner || !finder.queue) {
            return;
        }
        finder.setter(nullptr, 0);
        ++finder.generation;
        finder.owner = nullptr;
        queue = finder.queue;
        finder.queue = nullptr;
        for (auto &entry : finder.pending) {
            entry.second->ready.notify_one();
        }
        finder.pending.clear();
    }
    if (!cleanup) {
        napi_remove_env_cleanup_hook(env, Cleanup, env);
    }
    napi_release_threadsafe_function(queue, napi_tsfn_abort);
}

void Cleanup(void *data)
{
    Retire(static_cast<napi_env>(data), true);
}

bool Bind(napi_env env, napi_callback_info info, SetOwnerFinder setter)
{
    Retire(env, false);
    size_t count = 1;
    napi_value callback = nullptr;
    napi_valuetype type = napi_undefined;
    napi_value name = nullptr;
    if (!setter || napi_get_cb_info(env, info, &count, &callback, nullptr, nullptr) != napi_ok || count != 1 ||
        napi_typeof(env, callback, &type) != napi_ok || type != napi_function ||
        napi_create_string_utf8(env, "HiddifyOwner", NAPI_AUTO_LENGTH, &name) != napi_ok) {
        return false;
    }
    std::lock_guard<std::mutex> lock(finder.mutex);
    napi_threadsafe_function queue = nullptr;
    if (finder.owner || napi_create_threadsafe_function(env, callback, nullptr, name, MAX_PENDING, 1, nullptr,
        nullptr, nullptr, Dispatch, &queue) != napi_ok) {
        return false;
    }
    if (napi_unref_threadsafe_function(env, queue) != napi_ok ||
        napi_add_env_cleanup_hook(env, Cleanup, env) != napi_ok) {
        napi_release_threadsafe_function(queue, napi_tsfn_abort);
        return false;
    }
    finder.owner = env;
    finder.queue = queue;
    finder.setter = setter;
    setter(Lookup, ++finder.generation);
    return true;
}
} // namespace

napi_value RegisterOwnerFinder(napi_env env, napi_callback_info info, SetOwnerFinder setter)
{
    napi_value result = nullptr;
    napi_get_boolean(env, Bind(env, info, setter), &result);
    return result;
}

napi_value UnregisterOwnerFinder(napi_env env, napi_callback_info)
{
    Retire(env, false);
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}
