#pragma once
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace crh {

// Plain "key = value" file. '#' starts a comment. Numbers may be decimal or 0x-hex.
// A key that is absent or set to "unset" reads as nullopt, so a real 0 is never confused with "missing".
class ConfigFile {
public:
    static ConfigFile Parse(std::string_view text);

    std::optional<std::string> GetString(const std::string& key) const;
    std::optional<double> GetDouble(const std::string& key) const;
    std::optional<uint64_t> GetU64(const std::string& key) const;
    std::optional<int64_t> GetI64(const std::string& key) const;
    // Comma-separated list of integers, e.g. "0x1234, 0x10, 0x8".
    std::optional<std::vector<int64_t>> GetList(const std::string& key) const;
    // All keys that start with prefix, prefix stripped.
    std::map<std::string, std::string> WithPrefix(const std::string& prefix) const;

    const std::vector<std::string>& Errors() const { return errors_; }

private:
    std::map<std::string, std::string> values_;
    std::vector<std::string> errors_;
};

std::optional<int64_t> ParseInteger(std::string_view text);

}  // namespace crh
