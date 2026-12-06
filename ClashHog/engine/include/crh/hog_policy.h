#pragma once
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

#include "crh/battle_state.h"
#include "crh/config_file.h"
#include "crh/opponent_model.h"

namespace crh {

// Every tunable of the Hog 2.6 playbook. Placements are in engine tiles (see geometry.h) and are
// starting values from general Hog 2.6 play, not calibrated against a game build: tune them from
// replays of the bot. Values that need game data (spell damage to crown towers) stay unset and the
// rules that need them are off until they are set.
struct PolicyConfig {
    ArenaLayout arena;

    double minActionInterval = 0.45;  // s between two deployments
    double respondCooldown = 3.0;     // s before the same enemy unit can trigger another defence
    double followUpDelay = 0.6;       // s between the main card and its support card

    float threatLineY = 18.5f;      // enemy objects below this row are handled by defence
    float cannonTriggerY = 17.0f;   // place Cannon when a building-targeter reaches this row
    float lateDefenceY = 10.0f;     // a threat this deep gets the cheapest blocker, not the ideal one
    float leakElixir = 9.6f;
    float openingElixir = 9.0f;
    bool openWithCycle = true;      // open with a cheap card in the back instead of Hog
    float punishOppElixir = 3.0f;
    int heavyCommitCost = 6;
    float heavyCommitBackY = 24.0f;
    double heavyCommitWindow = 3.0;
    int counterpushMinValue = 3;

    float fireballRadius = 2.5f;
    int fireballMinValue = 5;       // elixir value inside the radius (a princess tower counts as towerValue)
    int towerValue = 2;
    float fireballLeadSec = 0.5f;
    float logHalfWidth = 1.5f;
    float logLength = 10.0f;
    int logMinValue = 3;

    float hogBridgeY = 14.5f;
    float cannonPullY = 11.0f;
    float cannonPullDx = 0.5f;      // from the arena centre toward the threatened lane
    float musketeerDefY = 4.5f;
    float musketeerDefDx = 2.5f;    // from the lane column toward the centre
    float iceGolemKiteY = 12.0f;
    float iceGolemKiteDx = 1.5f;    // past the centre into the other lane
    float blockAheadY = 2.0f;       // Ice Golem / Skeletons placed this far in front of a building-targeter
    float cycleBackY = 1.0f;

    std::optional<int> fireballTowerDamage;  // crown-tower damage at our card level (game data)
    std::optional<int> logTowerDamage;
};

void ApplyPolicyConfig(const ConfigFile& file, PolicyConfig& cfg);

struct Action {
    Card card = Card::Unknown;
    Vec2 tile{};
    double notBefore = 0.0;  // game time
    std::string reason;
};

class HogPolicy {
public:
    explicit HogPolicy(PolicyConfig cfg) : cfg_(std::move(cfg)) {}

    // Decide what to deploy now. The first action is due immediately, the rest are follow-ups with
    // notBefore set; the executor re-checks hand and elixir before each one.
    std::vector<Action> Decide(const BattleSnapshot& snap, const OpponentModel& opp);
    void OnExecuted(const Action& a, double time);
    void Reset();

    const PolicyConfig& Config() const { return cfg_; }

    // Exposed for tests and the debug log.
    static bool IsHogCounter(Card c);

private:
    struct Threat {
        Lane lane;
        std::vector<const UnitView*> units;
        const UnitView* lead = nullptr;
        float depth = 0.0f;  // lowest y of the group: how far it has come
        int value = 0;
    };

    std::vector<Threat> FindThreats(const BattleSnapshot& snap, double now) const;
    std::optional<std::vector<Action>> Defend(const Threat& t, const BattleSnapshot& snap, float elixir, float& reserve);
    std::optional<std::vector<Action>> SpellValue(const BattleSnapshot& snap, const OpponentModel& opp, float elixir) const;
    std::optional<std::vector<Action>> SpellFinish(const BattleSnapshot& snap, float elixir) const;
    std::optional<std::vector<Action>> Offense(const BattleSnapshot& snap, const OpponentModel& opp, float elixir) const;
    std::optional<std::vector<Action>> Cycle(const BattleSnapshot& snap, float elixir, bool opening) const;

    Lane PickAttackLane(const BattleSnapshot& snap, const OpponentModel& opp) const;
    Vec2 Clamp(Vec2 p, bool ourSideOnly) const;
    void MarkResponded(const Threat& t, double now);
    void TrackVelocities(const BattleSnapshot& snap);
    Vec2 Predict(const UnitView& u, float seconds) const;

    PolicyConfig cfg_;
    double lastActionTime_ = -1e9;
    std::unordered_map<uint32_t, double> responded_;
    struct Track {
        Vec2 pos;
        double time;
        Vec2 vel;
    };
    std::unordered_map<uint32_t, Track> tracks_;
};

}  // namespace crh
