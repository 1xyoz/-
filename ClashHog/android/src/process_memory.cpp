#include "process_memory.h"

#include <elf.h>
#include <errno.h>
#include <link.h>
#include <sys/uio.h>
#include <unistd.h>

#include <cstring>

#include "log.h"

namespace crh::android {
namespace {

struct FindCtx {
    const std::string* fileName;
    std::optional<ModuleInfo> result;
};

bool EndsWithFile(const char* path, const std::string& fileName) {
    if (!path) return false;
    const size_t n = std::strlen(path);
    if (n < fileName.size()) return false;
    const char* tail = path + n - fileName.size();
    return std::strcmp(tail, fileName.c_str()) == 0 && (tail == path || tail[-1] == '/');
}

std::string BuildIdFromNotes(const dl_phdr_info* info) {
    for (int i = 0; i < info->dlpi_phnum; ++i) {
        const ElfW(Phdr)& ph = info->dlpi_phdr[i];
        if (ph.p_type != PT_NOTE) continue;
        uintptr_t p = info->dlpi_addr + ph.p_vaddr;
        const uintptr_t end = p + ph.p_memsz;
        while (p + sizeof(ElfW(Nhdr)) <= end) {
            auto nh = ReadMem<ElfW(Nhdr)>(p);
            if (!nh) break;
            const uintptr_t name = p + sizeof(ElfW(Nhdr));
            const uintptr_t desc = name + ((nh->n_namesz + 3u) & ~3u);
            const uintptr_t next = desc + ((nh->n_descsz + 3u) & ~3u);
            if (next > end || nh->n_descsz > 64) break;
            if (nh->n_type == NT_GNU_BUILD_ID && nh->n_namesz == 4) {
                char nm[4];
                unsigned char id[64];
                if (SafeRead(name, nm, 4) && std::memcmp(nm, "GNU", 4) == 0 && SafeRead(desc, id, nh->n_descsz)) {
                    static const char* hex = "0123456789abcdef";
                    std::string out;
                    for (uint32_t k = 0; k < nh->n_descsz; ++k) {
                        out.push_back(hex[id[k] >> 4]);
                        out.push_back(hex[id[k] & 15]);
                    }
                    return out;
                }
            }
            p = next;
        }
    }
    return {};
}

int FindCallback(dl_phdr_info* info, size_t, void* data) {
    auto* ctx = static_cast<FindCtx*>(data);
    if (!EndsWithFile(info->dlpi_name, *ctx->fileName)) return 0;
    uintptr_t lo = UINTPTR_MAX, hi = 0;
    for (int i = 0; i < info->dlpi_phnum; ++i) {
        const ElfW(Phdr)& ph = info->dlpi_phdr[i];
        if (ph.p_type != PT_LOAD) continue;
        lo = std::min<uintptr_t>(lo, ph.p_vaddr);
        hi = std::max<uintptr_t>(hi, ph.p_vaddr + ph.p_memsz);
    }
    if (hi <= lo) return 0;
    ModuleInfo m;
    m.path = info->dlpi_name;
    m.base = info->dlpi_addr + lo;
    m.imageSize = hi - lo;
    m.buildId = BuildIdFromNotes(info);
    ctx->result = std::move(m);
    return 1;
}

}  // namespace

std::optional<ModuleInfo> FindModule(const std::string& fileName) {
    FindCtx ctx{&fileName, std::nullopt};
    dl_iterate_phdr(FindCallback, &ctx);
    return ctx.result;
}

bool SafeRead(uintptr_t address, void* out, size_t size) {
    if (size == 0) return true;
    if (!PlausiblePointer(address)) return false;
    iovec local{out, size};
    iovec remote{reinterpret_cast<void*>(address), size};
    const ssize_t n = process_vm_readv(getpid(), &local, 1, &remote, 1, 0);
    return n == static_cast<ssize_t>(size);
}

std::optional<std::string> ReadCString(uintptr_t address, size_t maxLen) {
    std::string s;
    for (size_t i = 0; i < maxLen; ++i) {
        auto c = ReadMem<char>(address + i);
        if (!c) return std::nullopt;
        if (*c == '\0') return s;
        s.push_back(*c);
    }
    return std::nullopt;  // no terminator within maxLen: not a name
}

uintptr_t StripTag(uintptr_t p) { return p & 0x00FF'FFFF'FFFF'FFFFull; }

bool PlausiblePointer(uintptr_t p) {
    p = StripTag(p);
    return p >= 0x10000 && p < (1ull << 48);
}

bool SafeReadSelfTest() {
    static const uint64_t probe = 0x1122334455667788ull;
    uint64_t got = 0;
    errno = 0;
    const bool goodOk = SafeRead(reinterpret_cast<uintptr_t>(&probe), &got, sizeof(got)) && got == probe;
    const bool badRejected = !SafeRead(0x10008, &got, sizeof(got));
    if (!goodOk || !badRejected) {
        CRH_LOGE("SafeRead self-test failed (good=%d badRejected=%d errno=%d)", goodOk, badRejected, errno);
        return false;
    }
    return true;
}

}  // namespace crh::android
