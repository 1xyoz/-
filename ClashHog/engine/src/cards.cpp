#include "crh/cards.h"

#include <array>
#include <cctype>
#include <string>

namespace crh {
namespace {

constexpr std::array<CardInfo, static_cast<size_t>(Card::Count)> kCards{{
#define CRH_X(id, name, cost, traits) CardInfo{Card::id, name, cost, static_cast<uint32_t>(traits)},
    CRH_CARD_TABLE(CRH_X)
#undef CRH_X
}};

}  // namespace

const CardInfo& Info(Card c) {
    const auto i = static_cast<size_t>(c);
    return i < kCards.size() ? kCards[i] : kCards[0];
}

std::span<const CardInfo> AllCards() { return kCards; }

std::string NormalizeCardName(std::string_view name) {
    std::string out;
    out.reserve(name.size());
    for (unsigned char ch : name) {
        if (std::isalnum(ch)) out.push_back(static_cast<char>(std::tolower(ch)));
    }
    return out;
}

std::optional<Card> CardFromName(std::string_view name) {
    const std::string key = NormalizeCardName(name);
    if (key.empty()) return std::nullopt;
    for (const CardInfo& info : kCards) {
        if (info.id != Card::Unknown && NormalizeCardName(info.name) == key) return info.id;
    }
    return std::nullopt;
}

}  // namespace crh
