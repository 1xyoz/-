#pragma once
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "crh/battle_state.h"

namespace crh {

// Fallback for bridges that can only see objects, not the opponent's card commands: turns newly
// appearing enemy objects into PlayEvents and notices dead champions. Units that share a card with
// something an enemy spawner produces (Witch skeletons, Goblin Hut spear goblins, Night Witch bats,
// Furnace fire spirits, Graveyard skeletons, Goblin Barrel goblins) are not counted while a spawner is
// active. A bridge that reads real play commands should fill enemyPlays itself and not use this.
class PlayDetector {
public:
    struct Settings {
        double groupWindow = 0.8;    // units of one card appearing this close in time and space are one play
        float groupRadius = 3.5f;
        double spawnerSpellWindow = 10.0;  // Graveyard / Goblin Barrel spawns stay attributed this long
    };

    PlayDetector() = default;
    explicit PlayDetector(Settings s) : settings_(s) {}

    // Appends detected plays to snap.enemyPlays and dead champions to championsGone.
    void Update(BattleSnapshot& snap, std::vector<Card>& championsGone);
    void Reset();

private:
    struct RecentPlay {
        Card card;
        double time;
        Vec2 pos;
    };

    Settings settings_;
    std::unordered_set<uint32_t> seen_;
    std::unordered_map<uint32_t, Card> liveChampions_;
    std::vector<RecentPlay> recent_;
};

}  // namespace crh
