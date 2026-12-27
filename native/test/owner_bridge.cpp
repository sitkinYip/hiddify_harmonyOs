// Host-only N-API fixture. Exercise the actual queue and callback lifecycle
// against Node's event loop without invoking the system network service.
#include "../../entry/src/main/cpp/owner.h"

#include <array>
#include <memory>
#include <string>
#include <thread>
#include <vector>

namespace {
OwnerLookup lookup = nullptr;
uint64_t generation = 0;

void Set(OwnerLookup fn, uint64_t id)
{
    lookup = fn;
    generation = id;
}

napi_value Register(napi_env env, napi_callback_info info)
{
    return RegisterOwnerFinder(env, info, Set);
}

struct Job {
    OwnerLookup fn = lookup;
    uint64_t id = generation;
    std::vector<std::string> results;
    napi_async_work work = nullptr;
    napi_deferred completion = nullptr;
};

void Run(napi_env, void *data)
{
    auto &job = *static_cast<Job *>(data);
    if (!job.fn) return;
    std::vector<std::thread> workers;
    for (size_t i = 0; i < job.results.size(); ++i) {
        workers.emplace_back([&job, i] {
            std::array<char, 129> name{};
            const int result = job.fn(job.id, 6, "172.19.0.1", 50000 + static_cast<int>(i),
                "192.0.2.5", 443, name.data(), name.size());
            if (result > 0) job.results[i] = std::string(name.data(), result);
        });
    }
    for (auto &worker : workers) worker.join();
}

void Finish(napi_env env, napi_status, void *data)
{
    std::unique_ptr<Job> job(static_cast<Job *>(data));
    napi_value array = nullptr;
    napi_create_array_with_length(env, job->results.size(), &array);
    for (size_t i = 0; i < job->results.size(); ++i) {
        napi_value value = nullptr;
        const auto &text = job->results[i];
        napi_create_string_utf8(env, text.data(), text.size(), &value);
        napi_set_element(env, array, i, value);
    }
    napi_resolve_deferred(env, job->completion, array);
    napi_delete_async_work(env, job->work);
}

napi_value Query(napi_env env, napi_callback_info info)
{
    auto job = std::make_unique<Job>();
    size_t argc = 1;
    napi_value arg = nullptr, promise = nullptr, label = nullptr;
    int32_t count = 0;
    napi_get_cb_info(env, info, &argc, &arg, nullptr, nullptr);
    napi_get_value_int32(env, arg, &count);
    if (count < 1 || count > 64) return nullptr;
    job->results.resize(count);
    napi_create_promise(env, &job->completion, &promise);
    napi_create_string_utf8(env, "ownerTest", NAPI_AUTO_LENGTH, &label);
    napi_create_async_work(env, nullptr, label, Run, Finish, job.get(), &job->work);
    napi_queue_async_work(env, job->work);
    job.release();
    return promise;
}
} // namespace

extern "C" NAPI_MODULE_EXPORT napi_value napi_register_module_v1(napi_env env, napi_value exports)
{
    const napi_property_descriptor methods[] = {
        {"register", nullptr, Register, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"unregister", nullptr, UnregisterOwnerFinder, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"query", nullptr, Query, nullptr, nullptr, nullptr, napi_default, nullptr}
    };
    napi_define_properties(env, exports, sizeof(methods) / sizeof(methods[0]), methods);
    return exports;
}
