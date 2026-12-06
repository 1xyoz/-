#include "battle_reader.h"

#include <algorithm>
#include <cmath>

namespace crh::android {
namespace {

constexpr int64_t kMaxObjects = 512;

bool NameIn(const std::string& name, const std::vector<std::string>& list) {
    return std::find(list.begin(), list.end(), name) != list.end();
}

}  // namespace

std::optional<double> BattleReader::Field(uintptr_t obj, const std::optional<FieldSpec>& f) const {
    if (!f) return std::nullopt;
    const uintptr_t a = obj + static_cast<uintptr_t>(f->offset);
    double raw = 0.0;
    switch (f->type) {
        case FieldSpec::Type::I32: {
            auto v = ReadMem<int32_t>(a);
            if (!v) return std::nullopt;
            raw = *v;
            break;
        }
        case FieldSpec::Type::U8: {
            auto v = ReadMem<uint8_t>(a);
            if (!v) return std::nullopt;
            raw = *v;
            break;
        }
        case FieldSpec::Type::F32: {
            auto v = ReadMem<float>(a);
            if (!v || !std::isfinite(*v)) return std::nullopt;
            raw = *v;
            break;
        }
    }
    return raw / f->scale;
}

std::optional<uintptr_t> BattleReader::ResolveBattle(std::string& err) {
    const auto& chain = *off_.battleChain;
    uintptr_t addr = module_.base + static_cast<uintptr_t>(chain[0]);
    if (!module_.Contains(addr)) {
        err = "battle.chain[0] RVA가 모듈 범위 밖";
        return std::nullopt;
    }
    for (size_t i = 1; i < chain.size(); ++i) {
        auto p = ReadMem<uintptr_t>(addr);
        if (!p) {
            err = "battle.chain 단계 " + std::to_string(i) + " 읽기 실패";
            return std::nullopt;
        }
        if (*p == 0) return uintptr_t{0};  // not in battle
        if (!PlausiblePointer(*p)) {
            err = "battle.chain 단계 " + std::to_string(i) + " 포인터 비정상";
            return std::nullopt;
        }
        addr = StripTag(*p) + static_cast<uintptr_t>(chain[i]);
    }
    auto battle = ReadMem<uintptr_t>(addr);
    if (!battle) {
        err = "battle 포인터 읽기 실패";
        return std::nullopt;
    }
    if (*battle == 0) return uintptr_t{0};
    if (!PlausiblePointer(*battle)) {
        err = "battle 포인터 비정상";
        return std::nullopt;
    }
    return StripTag(*battle);
}

std::optional<std::string> BattleReader::DataName(uintptr_t data) {
    if (auto it = nameCache_.find(data); it != nameCache_.end()) return it->second;
    auto namePtr = ReadMem<uintptr_t>(data + static_cast<uintptr_t>(*off_.dataName));
    if (!namePtr || !PlausiblePointer(*namePtr)) return std::nullopt;
    auto name = ReadCString(StripTag(*namePtr));
    if (!name || name->empty()) return std::nullopt;
    if (nameCache_.size() > 4096) nameCache_.clear();
    nameCache_[data] = *name;
    return name;
}

Card BattleReader::CardOfData(uintptr_t data) {
    auto name = DataName(data);
    if (!name) return Card::Unknown;
    const std::string key = NormalizeCardName(*name);
    if (auto it = off_.aliases.find(key); it != off_.aliases.end()) return it->second;
    if (auto c = CardFromName(*name)) return *c;
    if (!NameIn(*name, off_.kingTowerNames) && !NameIn(*name, off_.princessTowerNames)) unknownNames_.insert(*name);
    return Card::Unknown;
}

std::set<std::string> BattleReader::TakeUnknownNames() {
    std::set<std::string> out;
    out.swap(unknownNames_);
    return out;
}

BattleReader::Result BattleReader::Read() {
    Result r;
    auto fail = [&](const char* code, std::string detail) {
        r.ok = false;
        r.errorCode = code;
        r.detail = std::move(detail);
        return r;
    };

    std::string err;
    auto battle = ResolveBattle(err);
    if (!battle) return fail("E21", err);
    if (*battle == 0) {
        r.ok = true;
        r.snap.inBattle = false;
        return r;
    }
    BattleSnapshot& s = r.snap;
    s.inBattle = true;

    auto time = Field(*battle, off_.battleTime);
    if (!time || *time < 0.0 || *time > 600.0) return fail("E22", "전투 시간 값 비정상");
    s.time = *time;
    if (auto rate = Field(*battle, off_.battleElixirRate); rate && *rate > 0.0 && *rate < 5.0) {
        r.hasMemoryRate = true;
        r.memoryRate = *rate;
    }

    auto playerPtr = ReadMem<uintptr_t>(*battle + static_cast<uintptr_t>(*off_.localPlayer));
    if (!playerPtr || !PlausiblePointer(*playerPtr)) return fail("E21", "로컬 플레이어 포인터 읽기 실패");
    const uintptr_t player = StripTag(*playerPtr);
    auto myIndex = Field(player, off_.playerIndex);
    if (!myIndex) return fail("E21", "플레이어 인덱스 읽기 실패");
    auto elixir = Field(player, off_.elixir);
    if (!elixir || *elixir < -0.01 || *elixir > 10.5) return fail("E22", "엘릭서 값 비정상");
    s.myElixir = static_cast<float>(std::clamp(*elixir, 0.0, 10.0));

    auto entryCard = [&](uintptr_t entryAddr) -> std::optional<Card> {
        auto entry = ReadMem<uintptr_t>(entryAddr);
        if (!entry || !PlausiblePointer(*entry)) return std::nullopt;
        uintptr_t data = StripTag(*entry);
        if (off_.handEntryData) {
            auto d = ReadMem<uintptr_t>(data + static_cast<uintptr_t>(*off_.handEntryData));
            if (!d || !PlausiblePointer(*d)) return std::nullopt;
            data = StripTag(*d);
        }
        return CardOfData(data);
    };
    for (int i = 0; i < 4; ++i) {
        auto c = entryCard(player + static_cast<uintptr_t>(*off_.hand + i * *off_.handStride));
        if (!c) return fail("E21", "손패 " + std::to_string(i) + "번 읽기 실패");
        s.hand.slots[static_cast<size_t>(i)] = *c;
    }
    if (off_.nextCard) s.hand.next = entryCard(player + static_cast<uintptr_t>(*off_.nextCard)).value_or(Card::Unknown);

    auto arrPtr = ReadMem<uintptr_t>(*battle + static_cast<uintptr_t>(*off_.objectArray));
    auto count = Field(*battle, off_.objectCount);
    if (!arrPtr || !count) return fail("E21", "오브젝트 목록 읽기 실패");
    if (*count < 0 || *count > kMaxObjects) return fail("E22", "오브젝트 개수 비정상: " + std::to_string(*count));
    const auto n = static_cast<int64_t>(*count);
    if (n > 0 && !PlausiblePointer(*arrPtr)) return fail("E22", "오브젝트 배열 포인터 비정상");

    struct Raw {
        uint32_t id;
        bool mine;
        Vec2 pos;
        int hp;
        Card card;
        bool king, princess;
    };
    std::vector<Raw> raws;
    raws.reserve(static_cast<size_t>(n));
    int bad = 0;
    for (int64_t i = 0; i < n; ++i) {
        auto objPtr = ReadMem<uintptr_t>(StripTag(*arrPtr) + static_cast<uintptr_t>(i) * sizeof(uintptr_t));
        if (!objPtr || !PlausiblePointer(*objPtr)) { ++bad; continue; }
        const uintptr_t obj = StripTag(*objPtr);
        auto id = Field(obj, off_.objId);
        auto owner = Field(obj, off_.objOwner);
        auto x = Field(obj, off_.objX);
        auto y = Field(obj, off_.objY);
        auto hp = Field(obj, off_.objHp);
        auto dataPtr = ReadMem<uintptr_t>(obj + static_cast<uintptr_t>(*off_.objData));
        if (!id || !owner || !x || !y || !hp || !dataPtr || !PlausiblePointer(*dataPtr)) { ++bad; continue; }
        const Vec2 p{static_cast<float>(*x), static_cast<float>(*y)};
        if (!p.IsFinite() || p.x < -2 || p.x > arena_.width + 2 || p.y < -2 || p.y > arena_.height + 2) { ++bad; continue; }
        const uintptr_t data = StripTag(*dataPtr);
        const auto name = DataName(data).value_or("");
        Raw raw{static_cast<uint32_t>(*id), *owner == *myIndex, p, static_cast<int>(*hp), Card::Unknown,
                NameIn(name, off_.kingTowerNames), NameIn(name, off_.princessTowerNames)};
        if (!raw.king && !raw.princess) raw.card = CardOfData(data);
        raws.push_back(raw);
    }
    if (n > 4 && bad * 2 > n) return fail("E22", "오브젝트 절반 이상 읽기 실패 (" + std::to_string(bad) + "/" + std::to_string(n) + ")");

    // Orientation: our king tower must end up near y = 0. If it sits at the top, mirror everything.
    bool flip = false;
    bool sawMyKing = false;
    for (const Raw& raw : raws) {
        if (raw.king && raw.mine) {
            flip = raw.pos.y > arena_.height * 0.5f;
            sawMyKing = true;
        }
    }
    if (!sawMyKing) return fail("E22", "내 킹 타워를 찾지 못함 (names.kingTower / obj.owner 확인)");

    for (Raw& raw : raws) {
        if (flip) raw.pos = {arena_.width - raw.pos.x, arena_.height - raw.pos.y};
        const Side side = raw.mine ? Side::Mine : Side::Enemy;
        if (raw.king || raw.princess) {
            TowerView t;
            t.owner = side;
            t.slot = raw.king ? TowerSlot::King
                              : (raw.pos.x < arena_.CenterX() ? TowerSlot::Left : TowerSlot::Right);
            t.hp = raw.hp;
            t.alive = raw.hp > 0;
            s.towers.push_back(t);
            continue;
        }
        UnitView u;
        u.id = raw.id;
        u.card = raw.card;
        u.owner = side;
        u.pos = raw.pos;
        u.isAir = Has(raw.card, kAir);
        u.isSpellEffect = Has(raw.card, kSpell);
        s.units.push_back(u);
    }
    r.ok = true;
    return r;
}

}  // namespace crh::android
