#pragma once
#include <cstdint>
#include <optional>
#include <string>
#include <type_traits>
#include <vector>

namespace crh::android {

struct ModuleInfo {
    std::string path;
    uintptr_t base = 0;
    uint64_t imageSize = 0;   // span of all PT_LOAD segments
    std::string buildId;      // NT_GNU_BUILD_ID as lowercase hex, empty if the module has none
    bool Contains(uintptr_t a) const { return a >= base && a < base + imageSize; }
};

// Finds a loaded module by file name (e.g. "libg.so").
std::optional<ModuleInfo> FindModule(const std::string& fileName);

// Reads our own memory without faulting: an unmapped or protected address returns false instead of
// crashing the game. Partial reads count as failures.
bool SafeRead(uintptr_t address, void* out, size_t size);

template <typename T>
std::optional<T> ReadMem(uintptr_t address) {
    static_assert(std::is_trivially_copyable_v<T>);
    T value;
    if (!SafeRead(address, &value, sizeof(T))) return std::nullopt;
    return value;
}

// Reads a NUL-terminated string of at most maxLen bytes.
std::optional<std::string> ReadCString(uintptr_t address, size_t maxLen = 64);

// User-space pointers on arm64 Android fit in 48 bits (top byte may carry an MTE/TBI tag).
uintptr_t StripTag(uintptr_t p);
bool PlausiblePointer(uintptr_t p);

// Self-test of SafeRead on a known-good and a known-bad address; logs and returns false if the
// syscall is unavailable in this process.
bool SafeReadSelfTest();

}  // namespace crh::android
