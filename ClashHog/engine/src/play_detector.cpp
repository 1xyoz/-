#include "crh/play_detector.h"

#include <algorithm>

namespace crh {
namespace {

// Which playable cards each spawner can produce.
bool CanSpawn(Card spawner, Card spawned) {
    switch (spawner) {
        case Card::Witch:
        case Card::Tombstone:
        case Card::Graveyard:
            return spawned == Card::Skeletons;
        case Card::GoblinHut:
            return spawned == Card::SpearGoblins;
        case Card::GoblinBarrel:
        case Card::GoblinDrill:
        case Card::GoblinCage:
            return spawned == Card::Goblins;
        case Card::NightWitch:
            return spawned == Card::Bats;
        case Card::Furnace:
            return spawned == Card::FireSpirit;
        default:
            return false;
    }
}

}  // namespace

void PlayDetector::Reset() {
    seen_.clear();
    liveChampions_.clear();
    recent_.clear();
}

void PlayDetector::Update(BattleSnapshot& snap, std::vector<Card>& championsGone) {
    std::erase_if(recent_, [&](const RecentPlay& r) { return snap.time - r.time > settings_.spawnerSpellWindow; });

    std::unordered_set<uint32_t> present;
    for (const UnitView& u : snap.units) {
        if (u.owner != Side::Enemy) continue;
        present.insert(u.id);
        if (!seen_.insert(u.id).second) continue;
        if (u.card == Card::Unknown) continue;

        const bool sameGroup = std::any_of(recent_.begin(), recent_.end(), [&](const RecentPlay& r) {
            return r.card == u.card && snap.time - r.time <= settings_.groupWindow &&
                   Distance(r.pos, u.pos) <= settings_.groupRadius;
        });
        if (sameGroup) continue;

        bool spawned = false;
        for (const UnitView& other : snap.units) {
            if (other.owner == Side::Enemy && other.id != u.id && CanSpawn(other.card, u.card)) spawned = true;
        }
        for (const RecentPlay& r : recent_) {
            if (CanSpawn(r.card, u.card)) spawned = true;
        }
        if (spawned) continue;

        snap.enemyPlays.push_back(PlayEvent{u.card, u.pos, snap.time, std::nullopt});
        recent_.push_back(RecentPlay{u.card, snap.time, u.pos});
        if (Has(u.card, kChampion)) liveChampions_[u.id] = u.card;
    }

    for (auto it = liveChampions_.begin(); it != liveChampions_.end();) {
        if (!present.contains(it->first)) {
            championsGone.push_back(it->second);
            it = liveChampions_.erase(it);
        } else {
            ++it;
        }
    }
    // Ids of objects that no longer exist can be reused by the game; forget them.
    std::erase_if(seen_, [&](uint32_t id) { return !present.contains(id); });
}

}  // namespace crh
