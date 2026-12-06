#include "crh/config_file.h"

#include <cctype>
#include <charconv>
#include <cmath>
#include <cstdlib>

namespace crh {
namespace {

std::string_view Trim(std::string_view s) {
    while (!s.empty() && std::isspace(static_cast<unsigned char>(s.front()))) s.remove_prefix(1);
    while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back()))) s.remove_suffix(1);
    return s;
}

}  // namespace

std::optional<int64_t> ParseInteger(std::string_view text) {
    text = Trim(text);
    bool negative = false;
    if (!text.empty() && (text.front() == '-' || text.front() == '+')) {
        negative = text.front() == '-';
        text.remove_prefix(1);
    }
    int base = 10;
    if (text.size() > 2 && text[0] == '0' && (text[1] == 'x' || text[1] == 'X')) {
        base = 16;
        text.remove_prefix(2);
    }
    if (text.empty()) return std::nullopt;
    uint64_t value = 0;
    const auto [ptr, ec] = std::from_chars(text.data(), text.data() + text.size(), value, base);
    if (ec != std::errc{} || ptr != text.data() + text.size()) return std::nullopt;
    if (value > static_cast<uint64_t>(INT64_MAX)) return std::nullopt;
    return negative ? -static_cast<int64_t>(value) : static_cast<int64_t>(value);
}

ConfigFile ConfigFile::Parse(std::string_view text) {
    ConfigFile cfg;
    int lineNo = 0;
    while (!text.empty()) {
        const size_t nl = text.find('\n');
        std::string_view line = text.substr(0, nl);
        text = nl == std::string_view::npos ? std::string_view{} : text.substr(nl + 1);
        ++lineNo;
        if (const size_t hash = line.find('#'); hash != std::string_view::npos) line = line.substr(0, hash);
        line = Trim(line);
        if (line.empty()) continue;
        const size_t eq = line.find('=');
        if (eq == std::string_view::npos) {
            cfg.errors_.push_back("line " + std::to_string(lineNo) + ": missing '='");
            continue;
        }
        const std::string key(Trim(line.substr(0, eq)));
        const std::string value(Trim(line.substr(eq + 1)));
        if (key.empty()) {
            cfg.errors_.push_back("line " + std::to_string(lineNo) + ": empty key");
            continue;
        }
        if (value == "unset" || value.empty()) {
            cfg.values_.erase(key);
        } else {
            cfg.values_[key] = value;
        }
    }
    return cfg;
}

std::optional<std::string> ConfigFile::GetString(const std::string& key) const {
    auto it = values_.find(key);
    if (it == values_.end()) return std::nullopt;
    return it->second;
}

std::optional<double> ConfigFile::GetDouble(const std::string& key) const {
    auto s = GetString(key);
    if (!s) return std::nullopt;
    char* end = nullptr;
    const double v = std::strtod(s->c_str(), &end);
    if (end != s->c_str() + s->size() || !std::isfinite(v)) return std::nullopt;
    return v;
}

std::optional<int64_t> ConfigFile::GetI64(const std::string& key) const {
    auto s = GetString(key);
    if (!s) return std::nullopt;
    return ParseInteger(*s);
}

std::optional<uint64_t> ConfigFile::GetU64(const std::string& key) const {
    auto v = GetI64(key);
    if (!v || *v < 0) return std::nullopt;
    return static_cast<uint64_t>(*v);
}

std::optional<std::vector<int64_t>> ConfigFile::GetList(const std::string& key) const {
    auto s = GetString(key);
    if (!s) return std::nullopt;
    std::vector<int64_t> out;
    std::string_view rest = *s;
    while (true) {
        const size_t comma = rest.find(',');
        auto v = ParseInteger(rest.substr(0, comma));
        if (!v) return std::nullopt;
        out.push_back(*v);
        if (comma == std::string_view::npos) break;
        rest.remove_prefix(comma + 1);
    }
    return out;
}

std::map<std::string, std::string> ConfigFile::WithPrefix(const std::string& prefix) const {
    std::map<std::string, std::string> out;
    for (auto it = values_.lower_bound(prefix); it != values_.end() && it->first.starts_with(prefix); ++it) {
        out[it->first.substr(prefix.size())] = it->second;
    }
    return out;
}

}  // namespace crh
