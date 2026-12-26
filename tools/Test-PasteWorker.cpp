// Windows host test, after Use-DevEco.ps1. Never touches any clipboard.
// clang++ -std=c++17 -O2 -ffunction-sections -fuse-ld=lld -Xlinker /OPT:REF -idirafter "$env:DEVECO_SDK_HOME/default/openharmony/native/sysroot/usr/include" tools/Test-PasteWorker.cpp -o "$env:TEMP/test-paste.exe"
// & "$env:TEMP/test-paste.exe"
#include "napi/native_api.h"
#include <database/pasteboard/oh_pasteboard.h>
#include <database/pasteboard/oh_pasteboard_err_code.h>
#include <database/udmf/udmf_err_code.h>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

// Only the worker runs on the host. Give N-API entry points internal linkage
// so that the compiler can discard them without a HarmonyOS runtime.
namespace {
#include "../entry/src/main/cpp/paste.cpp"
}

struct OH_Pasteboard {};
struct OH_UdmfRecord {
    const char *plain = nullptr;
    const char *link = nullptr;
    const char *uri = nullptr;
    const char *htmlText = nullptr;
};
struct OH_UdmfData {
    const char *primary = nullptr;
    std::vector<OH_UdmfRecord> records;
};
static OH_UdmfData clipboard;
static int grants = ERR_OK;
static int objects = 0;

OH_Pasteboard *OH_Pasteboard_Create()
{
    ++objects;
    return new OH_Pasteboard();
}
void OH_Pasteboard_Destroy(OH_Pasteboard *p) { --objects; delete p; }
OH_UdmfData *OH_Pasteboard_GetData(OH_Pasteboard *, int *status)
{
    *status = grants;
    if (grants != ERR_OK) return nullptr;
    ++objects;
    return new OH_UdmfData(clipboard);
}
void OH_UdmfData_Destroy(OH_UdmfData *p) { --objects; delete p; }
int OH_UdmfData_GetRecordCount(OH_UdmfData *p) { return static_cast<int>(p->records.size()); }
OH_UdmfRecord *OH_UdmfData_GetRecord(OH_UdmfData *p, unsigned int i) { return &p->records.at(i); }

// Each missing representation is a failed provider, never a valid stale value.
#define TEST_ALTERNATIVE(Type, field, Getter) \
    struct OH_Uds##Type { const char *value = nullptr; }; \
    OH_Uds##Type *OH_Uds##Type##_Create() { ++objects; return new OH_Uds##Type(); } \
    void OH_Uds##Type##_Destroy(OH_Uds##Type *p) { --objects; delete p; } \
    int OH_UdmfRecord_Get##Type(OH_UdmfRecord *record, OH_Uds##Type *p) { \
        if (!record->field) return UDMF_E_INVALID_PARAM; \
        p->value = record->field; \
        return UDMF_E_OK; \
    } \
    const char *OH_Uds##Type##_Get##Getter(OH_Uds##Type *p) { return p->value; }
TEST_ALTERNATIVE(PlainText, plain, Content)
TEST_ALTERNATIVE(Hyperlink, link, Url)
TEST_ALTERNATIVE(FileUri, uri, FileUri)
TEST_ALTERNATIVE(Html, htmlText, PlainContent)
#undef TEST_ALTERNATIVE
int OH_UdmfData_GetPrimaryPlainText(OH_UdmfData *data, OH_UdsPlainText *out)
{
    if (!data->primary) return UDMF_E_INVALID_PARAM;
    out->value = data->primary;
    return UDMF_E_OK;
}

static void Check(int status, const std::vector<std::string> &expected)
{
    PasteJob job;
    ReadPaste(nullptr, &job);
    assert(job.status == status && job.values == expected);
    assert(objects == 0);
}

int main()
{
    napi_callback entry = QueuePaste;
    assert(entry);
    const char *link = "https://example.invalid/test";
    clipboard = {"primary", {{"primary"}, {nullptr, link}, {}, {nullptr, nullptr, "file:///test", "text"}}};
    grants = ERR_PERMISSION_ERROR;
    Check(ERR_PERMISSION_ERROR, {});
    grants = ERR_BUSY;
    Check(ERR_BUSY, {});
    grants = ERR_OK;
    Check(ERR_OK, {"primary", link, "file:///test", "text"});
    clipboard = {};
    Check(ERR_OK, {});
    clipboard.records.resize(17);
    clipboard.records[15].link = link;
    clipboard.records[16].plain = "ignored";
    Check(ERR_OK, {link});
    std::string full(MAX_TEXT, 'x');
    clipboard = {full.c_str(), {{"ignored"}}};
    Check(ERR_OK, {full});
    full.push_back('x');
    clipboard = {full.c_str(), {}};
    Check(TOO_LARGE, {});
    std::puts("PASS native paste worker, denial, busy, fallbacks, record and byte limits, resource cleanup");
}
