#pragma once
#include <array>
#include <cstdint>
#include <optional>
#include <vector>

#include "crh/cards.h"
#include "crh/geometry.h"

namespace crh {

enum class TowerSlot { King, Left, Right };

struct UnitView {
    uint32_t id = 0;          // stable per-object id from the game (or object address if no id exists)
    Card card = Card::Unknown;
    Side owner = Side::Enemy;
    Vec2 pos{};               // engine tiles
    float hpFraction = 1.0f;  // 0..1, 1 if unknown
    bool isAir = false;
    bool isSpellEffect = false;  // area effect / projectile of a spell rather than a troop or building
};

struct TowerView {
    Side owner = Side::Enemy;
    TowerSlot slot = TowerSlot::King;
    int hp = 0;
    bool alive = true;
};

// A card the opponent played, as reported by the bridge (or reconstructed by PlayDetector).
struct PlayEvent {
    Card card = Card::Unknown;
    Vec2 pos{};
    double time = 0.0;
    std::optional<int> elixirCost;  // from game data when the bridge can read it
};

struct HandView {
    std::array<Card, 4> slots{Card::Unknown, Card::Unknown, Card::Unknown, Card::Unknown};
    Card next = Card::Unknown;

    std::optional<int> SlotOf(Card c) const {
        for (int i = 0; i < 4; ++i) {
            if (slots[static_cast<size_t>(i)] == c) return i;
        }
        return std::nullopt;
    }
    bool Holds(Card c) const { return SlotOf(c).has_value(); }
};

struct BattleSnapshot {
    bool inBattle = false;
    double time = 0.0;            // seconds since battle start (game clock, not wall clock)
    double elixirPerSecond = 0.0; // current regeneration rate for both players
    float myElixir = 0.0f;
    HandView hand;
    std::vector<UnitView> units;
    std::vector<TowerView> towers;
    std::vector<PlayEvent> enemyPlays;  // plays since the previous snapshot

    const TowerView* Tower(Side owner, TowerSlot slot) const {
        for (const TowerView& t : towers) {
            if (t.owner == owner && t.slot == slot) return &t;
        }
        return nullptr;
    }
};

}  // namespace crh
