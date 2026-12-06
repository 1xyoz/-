#include "game_offsets.h"

#include <cstdlib>

namespace crh::android {

std::optional<FieldSpec> ParseFieldSpec(std::string_view text) {
    FieldSpec f;
    const size_t c1 = text.find(':');
    auto off = ParseInteger(text.substr(0, c1));
    if (!off) return std::nullopt;
    f.offset = *off;
    if (c1 == std::string_view::npos) return f;
    std::string_view rest = text.substr(c1 + 1);
    const size_t c2 = rest.find(':');
    std::string_view type = rest.substr(0, c2);
    while (!type.empty() && type.front() == ' ') type.remove_prefix(1);
    while (!type.empty() && type.back() == ' ') type.remove_suffix(1);
    if (type == "i32") f.type = FieldSpec::Type::I32;
    else if (type == "u8") f.type = FieldSpec::Type::U8;
    else if (type == "f32") f.type = FieldSpec::Type::F32;
    else return std::nullopt;
    if (c2 != std::string_view::npos) {
        const std::string scale(rest.substr(c2 + 1));
        char* end = nullptr;
        const double s = std::strtod(scale.c_str(), &end);
        if (end == scale.c_str() || s == 0.0) return std::nullopt;
        f.scale = s;
    }
    return f;
}

namespace {

std::vector<std::string> SplitNames(const std::string& s) {
    std::vector<std::string> out;
    size_t start = 0;
    while (start <= s.size()) {
        const size_t comma = s.find(',', start);
        std::string item = s.substr(start, comma == std::string::npos ? std::string::npos : comma - start);
        const auto b = item.find_first_not_of(' ');
        const auto e = item.find_last_not_of(' ');
        if (b != std::string::npos) out.push_back(item.substr(b, e - b + 1));
        if (comma == std::string::npos) break;
        start = comma + 1;
    }
    return out;
}

}  // namespace

GameOffsets GameOffsets::FromConfig(const ConfigFile& cfg, std::vector<std::string>& badKeys) {
    GameOffsets o;
    if (auto v = cfg.GetString("offsets.module")) o.moduleName = *v;
    o.buildId = cfg.GetString("offsets.buildId");
    o.imageSize = cfg.GetU64("offsets.imageSize");

    auto i64 = [&](const char* key, std::optional<int64_t>& out) {
        if (!cfg.GetString(key)) return;
        out = cfg.GetI64(key);
        if (!out) badKeys.emplace_back(key);
    };
    auto field = [&](const char* key, std::optional<FieldSpec>& out) {
        auto s = cfg.GetString(key);
        if (!s) return;
        out = ParseFieldSpec(*s);
        if (!out) badKeys.emplace_back(key);
    };

    if (cfg.GetString("offsets.battle.chain")) {
        o.battleChain = cfg.GetList("offsets.battle.chain");
        if (!o.battleChain || o.battleChain->empty()) {
            o.battleChain.reset();
            badKeys.emplace_back("offsets.battle.chain");
        }
    }
    field("offsets.battle.time", o.battleTime);
    field("offsets.battle.elixirRate", o.battleElixirRate);
    i64("offsets.battle.localPlayer", o.localPlayer);
    field("offsets.player.index", o.playerIndex);
    field("offsets.player.elixir", o.elixir);
    i64("offsets.player.hand", o.hand);
    i64("offsets.player.handStride", o.handStride);
    i64("offsets.player.handEntryData", o.handEntryData);
    i64("offsets.player.nextCard", o.nextCard);
    i64("offsets.data.name", o.dataName);
    i64("offsets.battle.objectArray", o.objectArray);
    field("offsets.battle.objectCount", o.objectCount);
    field("offsets.obj.id", o.objId);
    field("offsets.obj.owner", o.objOwner);
    field("offsets.obj.x", o.objX);
    field("offsets.obj.y", o.objY);
    field("offsets.obj.hp", o.objHp);
    i64("offsets.obj.data", o.objData);

    if (auto v = cfg.GetString("names.kingTower")) o.kingTowerNames = SplitNames(*v);
    if (auto v = cfg.GetString("names.princessTower")) o.princessTowerNames = SplitNames(*v);
    for (const auto& [name, target] : cfg.WithPrefix("alias.")) {
        if (auto card = CardFromName(target)) {
            o.aliases[NormalizeCardName(name)] = *card;
        } else {
            badKeys.push_back("alias." + name);
        }
    }
    return o;
}

std::vector<std::string> GameOffsets::MissingRequired() const {
    std::vector<std::string> m;
    auto need = [&](bool present, const char* key) {
        if (!present) m.emplace_back(key);
    };
    need(buildId.has_value(), "offsets.buildId");
    need(battleChain.has_value(), "offsets.battle.chain");
    need(battleTime.has_value(), "offsets.battle.time");
    need(localPlayer.has_value(), "offsets.battle.localPlayer");
    need(playerIndex.has_value(), "offsets.player.index");
    need(elixir.has_value(), "offsets.player.elixir");
    need(hand.has_value(), "offsets.player.hand");
    need(handStride.has_value(), "offsets.player.handStride");
    need(dataName.has_value(), "offsets.data.name");
    need(objectArray.has_value(), "offsets.battle.objectArray");
    need(objectCount.has_value(), "offsets.battle.objectCount");
    need(objId.has_value(), "offsets.obj.id");
    need(objOwner.has_value(), "offsets.obj.owner");
    need(objX.has_value(), "offsets.obj.x");
    need(objY.has_value(), "offsets.obj.y");
    need(objHp.has_value(), "offsets.obj.hp");
    need(objData.has_value(), "offsets.obj.data");
    need(!kingTowerNames.empty(), "names.kingTower");
    need(!princessTowerNames.empty(), "names.princessTower");
    return m;
}

}  // namespace crh::android
