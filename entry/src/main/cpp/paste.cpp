#include "napi/native_api.h"
#include <database/pasteboard/oh_pasteboard.h>
#include <database/pasteboard/oh_pasteboard_err_code.h>
#include <database/udmf/udmf_err_code.h>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace {
constexpr size_t MAX_TEXT = 8 * 1024 * 1024;
constexpr int TOO_LARGE = -8;

struct PasteJob {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    int status = ERR_INNER_ERROR;
    std::vector<std::string> values;
    size_t remaining = MAX_TEXT;

    void Add(const char *text)
    {
        if (!text || !*text || status != ERR_OK) return;
        const auto length = strnlen(text, MAX_TEXT + 1);
        if (length > MAX_TEXT) {
            if (values.empty()) status = TOO_LARGE;
            return;
        }
        if (length > remaining) return;
        for (const auto &value : values) {
            if (value.size() == length && value.compare(0, length, text, length) == 0) return;
        }
        values.emplace_back(text, length);
        remaining -= length;
    }

    ~PasteJob()
    {
        for (auto &value : values) {
            volatile char *bytes = value.data();
            for (size_t i = 0; i < value.size(); ++i) bytes[i] = 0;
        }
    }
};

template <typename T>
auto Own(T *value, void (*destroy)(T *))
{
    return std::unique_ptr<T, void (*)(T *)>(value, destroy);
}

// The system checks the temporary PasteButton grant. Native UDMF lets the
// worker extract only text/URI representations without moving rich content,
// images or remote file data onto the ArkUI thread.
void ReadPaste(napi_env, void *data)
{
    auto &job = *static_cast<PasteJob *>(data);
    auto board = Own(OH_Pasteboard_Create(), OH_Pasteboard_Destroy);
    if (!board) return;
    auto clip = Own(OH_Pasteboard_GetData(board.get(), &job.status), OH_UdmfData_Destroy);
    if (job.status != ERR_OK) return;
    if (!clip) {
        job.status = ERR_PASTEBOARD_GET_DATA_FAILED;
        return;
    }
    auto plain = Own(OH_UdsPlainText_Create(), OH_UdsPlainText_Destroy);
    auto link = Own(OH_UdsHyperlink_Create(), OH_UdsHyperlink_Destroy);
    auto uri = Own(OH_UdsFileUri_Create(), OH_UdsFileUri_Destroy);
    auto html = Own(OH_UdsHtml_Create(), OH_UdsHtml_Destroy);
    if (!plain || !link || !uri || !html) {
        job.status = ERR_INNER_ERROR;
        return;
    }
    if (OH_UdmfData_GetPrimaryPlainText(clip.get(), plain.get()) == UDMF_E_OK) {
        job.Add(OH_UdsPlainText_GetContent(plain.get()));
    }
    const int count = OH_UdmfData_GetRecordCount(clip.get());
    for (int i = 0; i < count && i < 16 && job.remaining && job.status == ERR_OK; ++i) {
        // A record obtained by index belongs to its parent OH_UdmfData.
        auto *record = OH_UdmfData_GetRecord(clip.get(), i);
        if (!record) continue;
        if (OH_UdmfRecord_GetPlainText(record, plain.get()) == UDMF_E_OK) {
            job.Add(OH_UdsPlainText_GetContent(plain.get()));
        }
        if (OH_UdmfRecord_GetHyperlink(record, link.get()) == UDMF_E_OK) {
            job.Add(OH_UdsHyperlink_GetUrl(link.get()));
        }
        if (OH_UdmfRecord_GetFileUri(record, uri.get()) == UDMF_E_OK) {
            job.Add(OH_UdsFileUri_GetFileUri(uri.get()));
        }
        if (OH_UdmfRecord_GetHtml(record, html.get()) == UDMF_E_OK) {
            job.Add(OH_UdsHtml_GetPlainContent(html.get()));
        }
    }
}

napi_value PasteValues(napi_env env, const PasteJob &job)
{
    napi_value list = nullptr;
    if (napi_create_array_with_length(env, job.values.size(), &list) != napi_ok) return nullptr;
    for (size_t i = 0; i < job.values.size(); ++i) {
        napi_value value = nullptr;
        const auto &text = job.values[i];
        if (napi_create_string_utf8(env, text.data(), text.size(), &value) != napi_ok ||
            napi_set_element(env, list, i, value) != napi_ok) return nullptr;
    }
    return list;
}

void FinishPaste(napi_env env, napi_status status, void *data)
{
    std::unique_ptr<PasteJob> job(static_cast<PasteJob *>(data));
    napi_delete_async_work(env, job->work);
    auto values = status == napi_ok && job->status == ERR_OK ? PasteValues(env, *job) : nullptr;
    if (values) {
        napi_resolve_deferred(env, job->deferred, values);
        return;
    }
    napi_value error = nullptr;
    napi_value code = nullptr;
    napi_create_object(env, &error);
    napi_create_int32(env, job->status == ERR_OK ? ERR_INNER_ERROR : job->status, &code);
    napi_set_named_property(env, error, "code", code);
    napi_reject_deferred(env, job->deferred, error);
}
} // namespace

napi_value QueuePaste(napi_env env, napi_callback_info)
{
    auto job = std::make_unique<PasteJob>();
    napi_value name = nullptr;
    napi_value promise = nullptr;
    if (napi_create_string_utf8(env, "HiddifyPaste", NAPI_AUTO_LENGTH, &name) != napi_ok ||
        napi_create_promise(env, &job->deferred, &promise) != napi_ok ||
        napi_create_async_work(env, nullptr, name, ReadPaste, FinishPaste, job.get(), &job->work) != napi_ok ||
        napi_queue_async_work(env, job->work) != napi_ok) {
        if (job->work) napi_delete_async_work(env, job->work);
        napi_throw_error(env, nullptr, "Cannot schedule paste");
        return nullptr;
    }
    job.release();
    return promise;
}
